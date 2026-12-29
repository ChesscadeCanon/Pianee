#!/usr/bin/env python3
"""
Pianee Audio Passthrough & CT-360 Detection Bridge
===================================================
Bridges a live Casiotone CT-360 (or any 3.5 mm keyboard) into the Pianee Godot 4 app:
  1. Uses ct360_audio_to_midi.AudioToMidiProcessor as the pitch/chord detection backend.
  2. Plays the ACTUAL incoming keyboard audio straight through to the user's speakers
     or headphones (low-latency audio passthrough) rather than synthesizing MIDI notes.
  3. Streams real-time note events, active notes, RMS level, clipping status, and
     calibration status to Godot over localhost UDP JSON (default port 47360), while
     listening for control commands from Godot on UDP port 47361.

Dependencies:
    pip install numpy sounddevice

Usage:
    python pianee_bridge.py
    python pianee_bridge.py --in-dev 1 --out-dev 3 --mode poly
    python pianee_bridge.py --list-devices
"""

from __future__ import annotations

import argparse
import json
import os
import queue
import signal
import socket
import sys
import threading
import time
from typing import Any, Dict, List, Optional, Set, Tuple

import numpy as np

try:
    import sounddevice as sd
except ImportError:
    sd = None

# Import the existing CT-360 backend from the same repository directory
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)

import ct360_audio_to_midi as ct360  # noqa: E402


DEFAULT_GODOT_PORT = 47360
DEFAULT_CMD_PORT = 47361
DEFAULT_HOST = "127.0.0.1"


def list_audio_devices() -> Dict[str, List[Dict[str, Any]]]:
    """Return available input and output audio devices in JSON-friendly form."""
    inputs: List[Dict[str, Any]] = []
    outputs: List[Dict[str, Any]] = []
    if sd is None:
        return {"inputs": inputs, "outputs": outputs, "default_in": -1, "default_out": -1}

    devices = sd.query_devices()
    hostapis = sd.query_hostapis()
    try:
        def_in, def_out = sd.default.device
    except Exception:
        def_in, def_out = -1, -1

    for idx, dev in enumerate(devices):
        api_name = hostapis[dev["hostapi"]]["name"]
        sr = int(round(dev.get("default_samplerate", 48000)))
        label = f"[{api_name}] {dev['name']} ({sr} Hz)"
        if dev.get("max_input_channels", 0) > 0:
            inputs.append(
                {
                    "index": idx,
                    "name": dev["name"],
                    "hostapi": api_name,
                    "samplerate": sr,
                    "channels": int(dev["max_input_channels"]),
                    "label": label,
                }
            )
        if dev.get("max_output_channels", 0) > 0:
            outputs.append(
                {
                    "index": idx,
                    "name": dev["name"],
                    "hostapi": api_name,
                    "samplerate": sr,
                    "channels": int(dev["max_output_channels"]),
                    "label": label,
                }
            )

    return {
        "inputs": inputs,
        "outputs": outputs,
        "default_in": int(def_in) if def_in is not None else -1,
        "default_out": int(def_out) if def_out is not None else -1,
    }


class PianeeBridge:
    """
    Runs real-time audio capture + direct audio passthrough + ct360_audio_to_midi
    detection and communicates with the Godot 4 Pianee frontend via localhost UDP JSON.
    """

    def __init__(
        self,
        host: str = DEFAULT_HOST,
        godot_port: int = DEFAULT_GODOT_PORT,
        cmd_port: int = DEFAULT_CMD_PORT,
    ) -> None:
        self.host = host
        self.godot_port = godot_port
        self.cmd_port = cmd_port

        self.config = ct360.EngineConfig(
            sample_rate=48000,
            hop_size=256,
            mode="poly",
            gate_db=-38.0,
            harmonic_reject=1.0,
            min_midi=36,
            max_midi=84,
            confirm_frames=2,
            release_frames=3,
            max_polyphony=6,
        )
        self.processor = ct360.AudioToMidiProcessor(self.config)
        self._proc_lock = threading.Lock()

        self.monitor_enabled: bool = True
        self.monitor_volume: float = 0.85
        self.input_device_idx: Optional[int] = None
        self.output_device_idx: Optional[int] = None
        self.running_audio: bool = False
        self.status_message: str = "Ready — choose your keyboard audio input"
        self.learned_note: Optional[int] = None

        self._audio_q: queue.Queue[np.ndarray] = queue.Queue(maxsize=48)
        self._passthrough_q: queue.Queue[np.ndarray] = queue.Queue(maxsize=12)
        self._in_stream = None
        self._out_stream = None
        self._duplex_stream = None
        self._worker_thread: Optional[threading.Thread] = None
        self._stop_event = threading.Event()
        self._audio_stop_event = threading.Event()

        self._tx_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self._rx_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self._rx_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._rx_sock.bind((self.host, self.cmd_port))
        self._rx_sock.settimeout(0.1)

        self._last_state_send: float = 0.0
        self._last_detection = ct360.FrameDetection()
        self._last_active_sent: Set[int] = set()

    def send_packet(self, payload: Dict[str, Any]) -> None:
        try:
            raw = json.dumps(payload, separators=(",", ":")).encode("utf-8")
            self._tx_sock.sendto(raw, (self.host, self.godot_port))
        except OSError:
            pass

    def _enqueue_analysis(self, block: np.ndarray) -> None:
        try:
            self._audio_q.put_nowait(block.copy())
        except queue.Full:
            try:
                self._audio_q.get_nowait()
                self._audio_q.put_nowait(block.copy())
            except queue.Empty:
                pass

    def _open_streams(self, in_idx: int, out_idx: Optional[int]) -> int:
        if sd is None:
            raise RuntimeError("sounddevice is not installed. Run: pip install sounddevice")

        in_info = sd.query_devices(in_idx)
        native_sr = int(round(in_info.get("default_samplerate", 48000)))
        in_ch = min(2, max(1, int(in_info.get("max_input_channels", 1))))

        out_ch = 0
        if out_idx is not None and out_idx >= 0:
            out_info = sd.query_devices(out_idx)
            out_ch = min(2, max(1, int(out_info.get("max_output_channels", 1))))

        candidate_srs: List[int] = []
        for sr in (48000, native_sr, 44100):
            if sr not in candidate_srs:
                candidate_srs.append(sr)

        # Try single low-latency duplex stream first (best sync & lowest latency for live passthrough)
        if out_idx is not None and out_idx >= 0 and out_ch > 0:
            def duplex_cb(indata, outdata, frames, time_info, status):
                self._enqueue_analysis(indata)
                if self.monitor_enabled and self.monitor_volume > 0.001:
                    gain = float(self.monitor_volume)
                    if indata.shape[1] == outdata.shape[1]:
                        np.multiply(indata, gain, out=outdata)
                    elif indata.shape[1] == 1 and outdata.shape[1] == 2:
                        mono = indata[:, 0] * gain
                        outdata[:, 0] = mono
                        outdata[:, 1] = mono
                    else:
                        mono = np.mean(indata, axis=1) * gain
                        outdata[:, 0] = mono
                        if outdata.shape[1] > 1:
                            outdata[:, 1] = mono
                    np.clip(outdata, -0.98, 0.98, out=outdata)
                else:
                    outdata.fill(0.0)

            for sr in candidate_srs:
                try:
                    stream = sd.Stream(
                        device=(in_idx, out_idx),
                        samplerate=sr,
                        blocksize=self.config.hop_size,
                        channels=(in_ch, out_ch),
                        dtype="float32",
                        latency="low",
                        callback=duplex_cb,
                    )
                    stream.start()
                    self._duplex_stream = stream
                    return sr
                except Exception:
                    continue

        # Fallback: separate input stream + optional output passthrough stream
        def input_cb(indata, frames, time_info, status):
            self._enqueue_analysis(indata)
            if self._out_stream is not None:
                try:
                    self._passthrough_q.put_nowait(indata.copy())
                except queue.Full:
                    try:
                        self._passthrough_q.get_nowait()
                        self._passthrough_q.put_nowait(indata.copy())
                    except queue.Empty:
                        pass

        opened_sr = None
        last_err: Optional[Exception] = None
        for sr in candidate_srs:
            try:
                in_s = sd.InputStream(
                    device=in_idx,
                    samplerate=sr,
                    blocksize=self.config.hop_size,
                    channels=in_ch,
                    dtype="float32",
                    latency="low",
                    callback=input_cb,
                )
                in_s.start()
                self._in_stream = in_s
                opened_sr = sr
                break
            except Exception as exc:
                last_err = exc

        if opened_sr is None:
            raise RuntimeError(f"Could not open audio input device {in_idx}: {last_err}")

        if out_idx is not None and out_idx >= 0 and out_ch > 0:
            def output_cb(outdata, frames, time_info, status):
                if not self.monitor_enabled or self.monitor_volume <= 0.001:
                    outdata.fill(0.0)
                    return
                try:
                    blk = self._passthrough_q.get_nowait()
                except queue.Empty:
                    outdata.fill(0.0)
                    return
                gain = float(self.monitor_volume)
                n = min(len(blk), frames)
                if blk.shape[1] == outdata.shape[1]:
                    outdata[:n] = blk[:n] * gain
                else:
                    mono = np.mean(blk[:n], axis=1) * gain
                    for c in range(outdata.shape[1]):
                        outdata[:n, c] = mono
                if n < frames:
                    outdata[n:].fill(0.0)
                np.clip(outdata, -0.98, 0.98, out=outdata)

            try:
                out_s = sd.OutputStream(
                    device=out_idx,
                    samplerate=opened_sr,
                    blocksize=self.config.hop_size,
                    channels=out_ch,
                    dtype="float32",
                    latency="low",
                    callback=output_cb,
                )
                out_s.start()
                self._out_stream = out_s
            except Exception:
                self._out_stream = None

        return opened_sr

    def start_audio(
        self,
        in_idx: int,
        out_idx: Optional[int] = None,
    ) -> Dict[str, Any]:
        self.stop_audio()
        self._audio_stop_event.clear()

        while not self._audio_q.empty():
            try:
                self._audio_q.get_nowait()
            except queue.Empty:
                break
        while not self._passthrough_q.empty():
            try:
                self._passthrough_q.get_nowait()
            except queue.Empty:
                break

        try:
            sr = self._open_streams(in_idx, out_idx)
        except Exception as exc:
            self.status_message = f"Audio error: {exc}"
            self.running_audio = False
            return {"ok": False, "error": str(exc)}

        self.input_device_idx = in_idx
        self.output_device_idx = out_idx
        self.config.sample_rate = sr
        with self._proc_lock:
            self.processor = ct360.AudioToMidiProcessor(self.config)
            self.learned_note = None

        self.running_audio = True
        passthrough_active = self._duplex_stream is not None or self._out_stream is not None
        self.status_message = (
            f"Live @ {sr} Hz ({self.config.mode.upper()}"
            + (", passthrough ON)" if passthrough_active else ", input only)")
        )

        self._worker_thread = threading.Thread(target=self._worker_loop, daemon=True)
        self._worker_thread.start()

        return {
            "ok": True,
            "sample_rate": sr,
            "passthrough": passthrough_active,
            "status": self.status_message,
        }

    def stop_audio(self) -> None:
        self._audio_stop_event.set()
        self.running_audio = False

        for attr in ("_duplex_stream", "_in_stream", "_out_stream"):
            stream = getattr(self, attr)
            if stream is not None:
                try:
                    stream.stop()
                    stream.close()
                except Exception:
                    pass
                setattr(self, attr, None)

        if self._worker_thread is not None:
            self._worker_thread.join(timeout=1.0)
            self._worker_thread = None

        with self._proc_lock:
            prev = self.processor.reset()
        if prev:
            self.send_packet(
                {
                    "type": "notes",
                    "t": time.time(),
                    "notes_on": [],
                    "notes_off": sorted(prev),
                    "active": [],
                    "rms_db": -90.0,
                    "clipping": False,
                }
            )
        self._last_active_sent.clear()
        self.status_message = "Stopped"

    def _worker_loop(self) -> None:
        while not self._audio_stop_event.is_set() and not self._stop_event.is_set():
            try:
                block = self._audio_q.get(timeout=0.05)
            except queue.Empty:
                continue

            with self._proc_lock:
                notes_on, notes_off, det = self.processor.process_block(block)

            self._last_detection = det
            now = time.time()
            active_changed = det.active_notes != self._last_active_sent
            if notes_on or notes_off or active_changed or (now - self._last_state_send) >= 0.033:
                self._last_state_send = now
                self._last_active_sent = set(det.active_notes)
                self.send_packet(
                    {
                        "type": "notes",
                        "t": now,
                        "notes_on": [[int(n), int(v)] for n, v in notes_on],
                        "notes_off": [int(n) for n in notes_off],
                        "active": sorted(int(n) for n in det.active_notes),
                        "rms_db": round(float(det.rms_db), 1),
                        "clipping": bool(det.clipping),
                        "primary_freq": round(float(det.primary_freq), 2),
                    }
                )

    def handle_command(self, msg: Dict[str, Any]) -> Dict[str, Any]:
        cmd = str(msg.get("cmd", "")).strip().lower()

        if cmd == "ping":
            return {
                "type": "pong",
                "running": self.running_audio,
                "status": self.status_message,
                "mode": self.config.mode,
                "gate_db": self.config.gate_db,
                "harmonic_reject": self.config.harmonic_reject,
                "monitor_enabled": self.monitor_enabled,
                "monitor_volume": self.monitor_volume,
                "learned_note": self.learned_note,
            }

        if cmd == "list_devices":
            devs = list_audio_devices()
            return {"type": "devices", **devs}

        if cmd == "start":
            in_idx = int(msg.get("in_dev", -1))
            out_raw = msg.get("out_dev", -1)
            out_idx = int(out_raw) if out_raw is not None else -1
            if "mode" in msg and msg["mode"] in ("mono", "poly"):
                self.config.mode = msg["mode"]
            if "gate_db" in msg:
                self.config.gate_db = float(msg["gate_db"])
            if "harmonic_reject" in msg:
                self.config.harmonic_reject = float(msg["harmonic_reject"])
            if "monitor_enabled" in msg:
                self.monitor_enabled = bool(msg["monitor_enabled"])
            if "monitor_volume" in msg:
                self.monitor_volume = max(0.0, min(1.5, float(msg["monitor_volume"])))

            res = self.start_audio(in_idx, out_idx if out_idx >= 0 else None)
            return {"type": "start_result", **res}

        if cmd == "stop":
            self.stop_audio()
            return {"type": "stop_result", "ok": True, "status": self.status_message}

        if cmd == "set_config":
            if "mode" in msg and msg["mode"] in ("mono", "poly"):
                self.config.mode = msg["mode"]
            if "gate_db" in msg:
                self.config.gate_db = float(msg["gate_db"])
            if "harmonic_reject" in msg:
                self.config.harmonic_reject = float(msg["harmonic_reject"])
            if "monitor_enabled" in msg:
                self.monitor_enabled = bool(msg["monitor_enabled"])
            if "monitor_volume" in msg:
                self.monitor_volume = max(0.0, min(1.5, float(msg["monitor_volume"])))
            return {
                "type": "config_updated",
                "mode": self.config.mode,
                "gate_db": self.config.gate_db,
                "harmonic_reject": self.config.harmonic_reject,
                "monitor_enabled": self.monitor_enabled,
                "monitor_volume": self.monitor_volume,
            }

        if cmd == "learn_tone":
            if not self.running_audio:
                return {"type": "learn_tone_result", "ok": False, "error": "Start audio first"}
            with self._proc_lock:
                res = self.processor.learn_tone_from_ring()
            if res is None:
                return {
                    "type": "learn_tone_result",
                    "ok": False,
                    "error": "Hold one clear note (e.g. C4) and click Learn Tone again",
                }
            midi_n, _ratios = res
            self.learned_note = midi_n
            return {
                "type": "learn_tone_result",
                "ok": True,
                "midi": midi_n,
                "note_name": ct360.midi_to_name(midi_n),
            }

        if cmd == "clear_tone":
            with self._proc_lock:
                self.processor.clear_learned_tone()
            self.learned_note = None
            return {"type": "clear_tone_result", "ok": True}

        if cmd == "shutdown":
            self._stop_event.set()
            return {"type": "shutdown_ack", "ok": True}

        return {"type": "error", "error": f"Unknown command: {cmd}"}

    def serve_forever(self) -> None:
        print(
            f"[PianeeBridge] Listening for commands on {self.host}:{self.cmd_port}, "
            f"streaming to Godot on {self.host}:{self.godot_port}",
            flush=True,
        )
        # Announce readiness right away
        self.send_packet({"type": "hello", "status": self.status_message, **list_audio_devices()})

        try:
            while not self._stop_event.is_set():
                try:
                    data, _addr = self._rx_sock.recvfrom(8192)
                except socket.timeout:
                    continue
                except OSError:
                    break

                try:
                    msg = json.loads(data.decode("utf-8"))
                except Exception:
                    continue

                reply = self.handle_command(msg)
                if reply:
                    self.send_packet(reply)
        finally:
            self.stop_audio()
            try:
                self._rx_sock.close()
                self._tx_sock.close()
            except OSError:
                pass


def main() -> int:
    parser = argparse.ArgumentParser(description="Pianee Audio Passthrough & CT-360 Bridge")
    parser.add_argument("--list-devices", action="store_true", help="List audio input/output devices")
    parser.add_argument("--in-dev", type=int, default=-1, help="Auto-start audio input device index")
    parser.add_argument("--out-dev", type=int, default=-1, help="Audio output device index for live passthrough")
    parser.add_argument("--mode", choices=("mono", "poly"), default="poly")
    parser.add_argument("--gate-db", type=float, default=-38.0)
    parser.add_argument("--godot-port", type=int, default=DEFAULT_GODOT_PORT)
    parser.add_argument("--cmd-port", type=int, default=DEFAULT_CMD_PORT)
    args = parser.parse_args()

    if args.list_devices:
        devs = list_audio_devices()
        print("Audio Inputs:")
        for d in devs["inputs"]:
            mark = " (default)" if d["index"] == devs["default_in"] else ""
            print(f"  [{d['index']}] {d['label']}{mark}")
        print("\nAudio Outputs (for live keyboard passthrough):")
        for d in devs["outputs"]:
            mark = " (default)" if d["index"] == devs["default_out"] else ""
            print(f"  [{d['index']}] {d['label']}{mark}")
        return 0

    bridge = PianeeBridge(godot_port=args.godot_port, cmd_port=args.cmd_port)
    bridge.config.mode = args.mode
    bridge.config.gate_db = args.gate_db

    def _sig_handler(_signum, _frame):
        bridge._stop_event.set()

    signal.signal(signal.SIGINT, _sig_handler)
    signal.signal(signal.SIGTERM, _sig_handler)

    if args.in_dev >= 0:
        out_dev = args.out_dev if args.out_dev >= 0 else None
        res = bridge.start_audio(args.in_dev, out_dev)
        print(f"[PianeeBridge] Auto-start: {res}", flush=True)

    bridge.serve_forever()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
