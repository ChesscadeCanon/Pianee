#!/usr/bin/env python3
"""
CT-360 Audio-to-MIDI Realtime Utility for Windows 11
====================================================
Converts live 3.5 mm audio input from a Casiotone CT-360 (or any line/headphone
keyboard) into real-time MIDI Note On/Off messages routed to a virtual MIDI
port (Windows 11 native MIDI Services loopback port or loopMIDI).

Dependencies:
    pip install numpy sounddevice python-rtmidi

Usage:
    python ct360_audio_to_midi.py                  # Launch GUI
    python ct360_audio_to_midi.py --list-devices   # List audio & MIDI ports
    python ct360_audio_to_midi.py --headless --audio-in 1 --midi-out 0 --mode poly
"""

from __future__ import annotations

import argparse
import math
import queue
import sys
import threading
import time
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Set, Tuple

import numpy as np

try:
    import sounddevice as sd
except ImportError:
    sd = None

try:
    import rtmidi
except ImportError:
    rtmidi = None


NOTE_NAMES = ("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")


def midi_to_name(midi_note: int) -> str:
    octave = (midi_note // 12) - 1
    return f"{NOTE_NAMES[midi_note % 12]}{octave}"


def freq_to_midi_float(freq_hz: float, a4_hz: float = 440.0) -> float:
    if freq_hz <= 0.0:
        return 0.0
    return 69.0 + 12.0 * math.log2(freq_hz / a4_hz)


def midi_to_freq(midi_note: float, a4_hz: float = 440.0) -> float:
    return a4_hz * (2.0 ** ((midi_note - 69.0) / 12.0))


def rms_to_db(rms: float) -> float:
    return 20.0 * math.log10(max(rms, 1e-9))


def db_to_linear(db: float) -> float:
    return 10.0 ** (db / 20.0)


@dataclass
class EngineConfig:
    sample_rate: int = 48000
    hop_size: int = 256
    mode: str = "mono"  # "mono" or "poly"
    gate_db: float = -38.0
    release_db_offset: float = 6.0  # hysteresis below gate_db
    a4_hz: float = 440.0
    min_midi: int = 36  # C2 (CT-360 lowest key)
    max_midi: int = 84  # C6 (CT-360 highest key)
    midi_channel: int = 1  # 1..16
    transpose_octaves: int = 0
    velocity_mode: str = "fixed"  # "fixed" or "dynamic"
    fixed_velocity: int = 100
    confirm_frames: int = 2
    release_frames: int = 3
    max_polyphony: int = 6
    yin_threshold: float = 0.22
    retrigger_db_jump: float = 6.0
    harmonic_reject: float = 1.0  # 0.6..1.6 multiplier for poly harmonic subtraction


@dataclass
class FrameDetection:
    active_notes: Set[int] = field(default_factory=set)
    primary_freq: float = 0.0
    cents_offset: float = 0.0
    rms_db: float = -90.0
    confidence: float = 0.0
    clipping: bool = False


class BiquadHighPass:
    """2nd-order Butterworth high-pass filter to strip DC offset and mains hum."""

    def __init__(self, cutoff_hz: float = 55.0, sample_rate: float = 48000.0):
        w0 = 2.0 * math.pi * cutoff_hz / sample_rate
        cos_w0 = math.cos(w0)
        sin_w0 = math.sin(w0)
        alpha = sin_w0 / math.sqrt(2.0)  # Q = 1/sqrt(2) Butterworth
        a0 = 1.0 + alpha
        self.b0 = ((1.0 + cos_w0) * 0.5) / a0
        self.b1 = (-(1.0 + cos_w0)) / a0
        self.b2 = ((1.0 + cos_w0) * 0.5) / a0
        self.a1 = (-2.0 * cos_w0) / a0
        self.a2 = (1.0 - alpha) / a0
        self.z1 = 0.0
        self.z2 = 0.0

    def reset(self) -> None:
        self.z1 = 0.0
        self.z2 = 0.0

    def process(self, x: np.ndarray) -> np.ndarray:
        y = np.empty(len(x), dtype=np.float64)
        b0, b1, b2, a1, a2 = self.b0, self.b1, self.b2, self.a1, self.a2
        z1, z2 = self.z1, self.z2
        for i, sample in enumerate(x):
            s = float(sample)
            out = b0 * s + z1
            z1 = b1 * s - a1 * out + z2
            z2 = b2 * s - a2 * out
            y[i] = out
        self.z1, self.z2 = z1, z2
        return y


class YINDetector:
    """Fast FFT-accelerated YIN monophonic pitch detector."""

    def __init__(self, sample_rate: int = 48000, frame_size: int = 2048):
        self.sample_rate = sample_rate
        self.frame_size = frame_size
        self.half_size = frame_size // 2
        self.fft_size = 1 << (frame_size - 1).bit_length()
        if self.fft_size < frame_size * 2:
            self.fft_size *= 2

    def detect(
        self,
        frame: np.ndarray,
        min_freq: float = 55.0,
        max_freq: float = 1200.0,
        threshold: float = 0.22,
    ) -> Tuple[float, float]:
        """Returns (frequency_hz, confidence_0_to_1). Returns (0.0, 0.0) if unpitched."""
        x = frame.astype(np.float64, copy=False)
        x = x - np.mean(x)
        w = self.half_size

        x_w = np.zeros(self.fft_size, dtype=np.float64)
        x_w[:w] = x[:w]
        x_full = np.zeros(self.fft_size, dtype=np.float64)
        x_full[: self.frame_size] = x

        X_w = np.fft.rfft(x_w)
        X_full = np.fft.rfft(x_full)
        corr = np.fft.irfft(np.conj(X_w) * X_full, n=self.fft_size)[: w + 1]

        sq = x * x
        csum = np.empty(self.frame_size + 1, dtype=np.float64)
        csum[0] = 0.0
        np.cumsum(sq, out=csum[1:])
        e0 = csum[w]
        e_tau = csum[w : w + w + 1] - csum[: w + 1]

        diff = np.maximum(e0 + e_tau - 2.0 * corr, 0.0)

        cmndf = np.ones(w + 1, dtype=np.float64)
        running_sum = np.cumsum(diff[1:])
        taus = np.arange(1, w + 1, dtype=np.float64)
        valid = running_sum > 1e-12
        cmndf[1:][valid] = diff[1:][valid] * taus[valid] / running_sum[valid]

        tau_min = max(2, int(self.sample_rate / max_freq))
        tau_max = min(w - 2, int(self.sample_rate / min_freq))
        if tau_min >= tau_max:
            return 0.0, 0.0

        tau_est = -1
        for tau in range(tau_min, tau_max):
            if cmndf[tau] < threshold:
                while tau + 1 < tau_max and cmndf[tau + 1] < cmndf[tau]:
                    tau += 1
                tau_est = tau
                break

        if tau_est < 0:
            sub = cmndf[tau_min:tau_max]
            idx = int(np.argmin(sub))
            if sub[idx] < min(threshold * 1.4, 0.35):
                tau_est = tau_min + idx
            else:
                return 0.0, max(0.0, 1.0 - float(sub[idx]))

        if 1 <= tau_est < w:
            s0, s1, s2 = cmndf[tau_est - 1], cmndf[tau_est], cmndf[tau_est + 1]
            denom = 2.0 * (2.0 * s1 - s2 - s0)
            if abs(denom) > 1e-12:
                delta = (s0 - s2) / denom
                better_tau = tau_est + delta if abs(delta) < 1.0 else float(tau_est)
            else:
                better_tau = float(tau_est)
        else:
            better_tau = float(tau_est)

        freq = self.sample_rate / better_tau
        confidence = max(0.0, min(1.0, 1.0 - float(cmndf[tau_est])))
        return freq, confidence


class PolyphonicDetector:
    """
    High-resolution real-time polyphonic pitch detector built for hardware keyboards:
      - 6144-sample Hann window (128 ms @ 48 kHz) zero-padded to 16384 (2.93 Hz/bin):
        narrow main lobe resolves close low chords (e.g. C3-D3-E3-G3) cleanly.
      - Vectorized 20th-percentile local noise-floor prominence gate (rejects
        key-click transients, hum, and broadband noise without eating close chords).
      - Parabolic peak frequency & amplitude refinement.
      - Wide-cap harmonic-series subtraction (h=2..14) handling bright patches,
        chorus beating, and PC mic-in low-frequency rolloff (where h2 > h1).
      - Bottom-up (lowest-to-highest) residual verification pass to eliminate
        coincident chord harmonics (e.g. G5 = 3*C4 + 2*G4).
      - 2nd & 3rd-order Intermodulation Distortion (IMD) guard to reject ghost notes
        (|f_a - f_b|, f_a + f_b, |2*f_a - f_b|) when chords clip a hot 3.5 mm input.
      - Optional 1-click timbre calibration ("Learn Tone") for exact per-patch
        harmonic subtraction so doubled octaves/12ths in chords also track cleanly.
    """

    MAX_HARMONICS = 14
    DEFAULT_SUB_CAPS = (
        2.80,  # h2 (octave - handles mic HPF bass rolloff & organ/chorus beating)
        2.10,  # h3 (12th)
        1.55,  # h4 (2 octaves)
        1.20,  # h5
        1.00,  # h6
        0.85,  # h7
        0.75,  # h8
        0.65,  # h9
        0.55,  # h10
        0.48,  # h11
        0.42,  # h12
        0.36,  # h13
        0.32,  # h14
    )

    SPLIT_HZ = 255.0  # Use high-res low band below C4 (261.6 Hz) to separate adjacent bass semitones

    def __init__(self, sample_rate: int = 48000, frame_size: int = 6144, low_frame_size: int = 16384):
        self.sample_rate = sample_rate
        self.frame_size = frame_size
        self.fft_size = 1 << (frame_size * 2 - 1).bit_length()
        self.bin_hz = sample_rate / float(self.fft_size)
        self.window = np.hanning(frame_size).astype(np.float64)
        self.win_norm = float(np.sum(self.window)) / 2.0

        self.low_frame_size = low_frame_size
        self.low_fft_size = 1 << (low_frame_size * 2 - 1).bit_length()
        self.low_bin_hz = sample_rate / float(self.low_fft_size)
        self.low_window = np.hanning(low_frame_size).astype(np.float64)
        self.low_win_norm = float(np.sum(self.low_window)) / 2.0

        self.calibrated_ratios: Optional[Tuple[float, ...]] = None
        self.calibrated_note: Optional[int] = None

    def clear_calibration(self) -> None:
        self.calibrated_ratios = None
        self.calibrated_note = None

    @staticmethod
    def _extract_band_peaks(
        frame: np.ndarray,
        window: np.ndarray,
        win_norm: float,
        fft_size: int,
        bin_hz: float,
        f_lo: float,
        f_hi: float,
        abs_floor: float,
        prominence_ratio: float,
        hw_hz: float = 105.0,
    ) -> Tuple[np.ndarray, np.ndarray, float]:
        x = (frame - np.mean(frame)) * window
        spec = np.abs(np.fft.rfft(x, n=fft_size)) / win_norm

        lo_bin = max(2, int(f_lo / bin_hz))
        hi_bin = min(len(spec) - 2, int(f_hi / bin_hz))
        if lo_bin >= hi_bin:
            return np.empty(0), np.empty(0), 0.0

        sub = spec[lo_bin:hi_bin]
        max_spec = float(np.max(sub)) if len(sub) else 0.0
        if max_spec < abs_floor:
            return np.empty(0), np.empty(0), max_spec

        hw = max(12, int(round(hw_hz / bin_hz)))
        pad_lo = max(0, lo_bin - hw)
        pad_hi = min(len(spec), hi_bin + hw)
        padded = spec[pad_lo:pad_hi]
        left_pad = hw - (lo_bin - pad_lo)
        right_pad = hw - (pad_hi - hi_bin)
        if left_pad > 0 or right_pad > 0:
            padded = np.pad(padded, (left_pad, right_pad), mode="edge")
        win_view = np.lib.stride_tricks.sliding_window_view(padded, 2 * hw + 1)
        kth = max(1, int(0.20 * (2 * hw + 1)))
        local_floor = np.partition(win_view, kth, axis=1)[:, kth]

        dyn_floor = max(abs_floor, max_spec * 0.05)
        is_peak = (
            (sub > spec[lo_bin - 1 : hi_bin - 1])
            & (sub >= spec[lo_bin + 1 : hi_bin + 1])
            & (sub >= dyn_floor)
            & (sub >= local_floor * prominence_ratio)
        )
        peak_bins = np.nonzero(is_peak)[0] + lo_bin
        if len(peak_bins) == 0:
            return np.empty(0), np.empty(0), max_spec

        peak_freqs = np.empty(len(peak_bins), dtype=np.float64)
        peak_amps = np.empty(len(peak_bins), dtype=np.float64)
        for idx, k in enumerate(peak_bins):
            y0 = math.log(max(float(spec[k - 1]), 1e-12))
            y1 = math.log(max(float(spec[k]), 1e-12))
            y2 = math.log(max(float(spec[k + 1]), 1e-12))
            denom = y0 - 2.0 * y1 + y2
            delta = 0.5 * (y0 - y2) / denom if abs(denom) > 1e-12 else 0.0
            delta = max(-0.5, min(0.5, delta))
            peak_freqs[idx] = (k + delta) * bin_hz
            peak_amps[idx] = float(spec[k]) * math.exp(-0.25 * (y0 - y2) * delta)

        return peak_freqs, peak_amps, max_spec

    def _extract_tonal_peaks(
        self,
        frame: np.ndarray,
        min_freq: float,
        max_harm_freq: float,
        abs_floor: float,
        prominence_ratio: float = 4.2,
        min_midi: int = 36,
        max_midi: int = 84,
        a4_hz: float = 440.0,
        prev_active_notes: Optional[Set[int]] = None,
    ) -> Tuple[np.ndarray, np.ndarray, float]:
        low_slice = frame[-self.low_frame_size :]
        hi_slice = frame[-self.frame_size :]

        split = min(self.SPLIT_HZ, max_harm_freq)
        low_spec = None
        if min_freq < split and len(low_slice) == self.low_frame_size:
            x_low = (low_slice - np.mean(low_slice)) * self.low_window
            low_spec = np.abs(np.fft.rfft(x_low, n=self.low_fft_size)) / self.low_win_norm
            lf, la, lmax = self._extract_band_peaks(
                low_slice,
                self.low_window,
                self.low_win_norm,
                self.low_fft_size,
                self.low_bin_hz,
                min_freq,
                split,
                abs_floor,
                prominence_ratio,
                hw_hz=65.0,
            )
        else:
            lf, la, lmax = np.empty(0), np.empty(0), 0.0

        hf, ha, hmax = self._extract_band_peaks(
            hi_slice,
            self.window,
            self.win_norm,
            self.fft_size,
            self.bin_hz,
            max(min_freq, split),
            max_harm_freq,
            abs_floor,
            prominence_ratio,
            hw_hz=105.0,
        )

        max_spec = max(lmax, hmax)
        if len(lf) == 0:
            pf, pa = hf, ha
        elif len(hf) == 0:
            pf, pa = lf, la
        else:
            pf, pa = np.concatenate([lf, hf]), np.concatenate([la, ha])

        # Bass-note harmonic comb recovery (C2..B2, MIDI 36..47):
        # Adjacent bass semitones (3.9-5.5 Hz apart, e.g. C2+C#2, D2+D#2, E2+F2) can merge
        # into a single broadened fundamental lobe, even while their 2nd & 3rd harmonics
        # (7.8-16.5 Hz apart) are cleanly resolved. Recover merged bass fundamentals when
        # real spectral energy sits at f0(m) AND its resolved harmonics confirm the note.
        if low_spec is not None and len(pf) > 0 and max_spec >= abs_floor:
            cents_28 = 2.0 ** (28.0 / 1200.0) - 1.0
            cents_35 = 2.0 ** (35.0 / 1200.0) - 1.0
            extra_f: List[float] = []
            extra_a: List[float] = []
            bass_hi = min(max_midi, 47)
            # Estimate low-band noise floor using 20th percentile of 55..255 Hz
            b_lo = max(2, int(55.0 / self.low_bin_hz))
            b_hi = min(len(low_spec) - 2, int(255.0 / self.low_bin_hz))
            low_floor = float(np.percentile(low_spec[b_lo:b_hi], 20)) if b_hi > b_lo else 0.0

            for m in range(min_midi, bass_hi + 1):
                f0 = midi_to_freq(m, a4_hz)
                if f0 < min_freq or f0 >= split:
                    continue
                # Skip if already present as an isolated local peak within +/-28 cents
                if np.any(np.abs(pf - f0) <= f0 * cents_28):
                    continue
                k0 = int(round(f0 / self.low_bin_hz))
                if k0 < 3 or k0 >= len(low_spec) - 3:
                    continue

                is_held_bass = bool(prev_active_notes and m in prev_active_notes)
                raw_amp = float(np.max(low_spec[k0 - 1 : k0 + 2]))

                # Reject saddle valleys between two neighboring notes (e.g., C#2 sitting in the
                # leakage dip between C2 and D2) unless the note is already held.
                if not is_held_bass:
                    left_nb = float(np.max(low_spec[max(2, k0 - 4) : k0 - 1]))
                    right_nb = float(np.max(low_spec[k0 + 2 : min(len(low_spec) - 1, k0 + 5)]))
                    if low_spec[k0] < left_nb * 0.85 and low_spec[k0] < right_nb * 0.85:
                        continue

                h2_f = 2.0 * f0
                h2_mask = np.abs(pf - h2_f) <= max(self.low_bin_hz * 1.6, h2_f * cents_35)
                h2_amp = float(np.max(pa[h2_mask])) if np.any(h2_mask) else 0.0
                if h2_amp < abs_floor:
                    continue

                h3_f = 3.0 * f0
                h3_mask = np.abs(pf - h3_f) <= max(self.bin_hz * 1.5, h3_f * cents_35)
                h3_amp = float(np.max(pa[h3_mask])) if np.any(h3_mask) else 0.0

                # Held C2..E2 notes ride out brief 3.9 Hz destructive beat troughs via their
                # still-roaring resolved h2+h3 harmonics so upper harmonics never leak out.
                if is_held_bass and m <= 40 and h2_amp >= max_spec * 0.16 and h3_amp >= max_spec * 0.12:
                    extra_f.append(f0)
                    extra_a.append(max(raw_amp, max_spec * 0.08))
                    continue

                min_raw_ratio = 0.08 if m <= 40 else 0.12
                min_floor_mult = 2.8 if m <= 40 else 3.5
                if raw_amp < max(abs_floor * 0.7, max_spec * min_raw_ratio) or raw_amp < low_floor * min_floor_mult:
                    continue

                # Confirmed either by strong (h2 + odd h3) OR by strong merged fundamental lobe + resolved h2
                strong_h2_h3 = (
                    h2_amp >= max(raw_amp * 0.25, max_spec * 0.18)
                    and h3_amp >= max(raw_amp * 0.20, max_spec * 0.14)
                )
                if strong_h2_h3 or (raw_amp >= max_spec * 0.35 and h2_amp >= max(raw_amp * 0.14, max_spec * 0.10)):
                    extra_f.append(f0)
                    extra_a.append(raw_amp)

            if extra_f:
                pf = np.concatenate([pf, np.array(extra_f, dtype=np.float64)])
                pa = np.concatenate([pa, np.array(extra_a, dtype=np.float64)])

        return pf, pa, max_spec

    def calibrate_from_frame(
        self,
        frame: np.ndarray,
        min_midi: int = 36,
        max_midi: int = 84,
        a4_hz: float = 440.0,
        gate_linear: float = 0.012,
    ) -> Optional[Tuple[int, Tuple[float, ...]]]:
        """Measures harmonic ratios (h2..h14 / h1) from a single held note."""
        min_freq = midi_to_freq(min_midi - 1, a4_hz)
        max_fund_freq = midi_to_freq(max_midi + 1, a4_hz)
        max_harm_freq = min(self.sample_rate * 0.45, max_fund_freq * 6.0)
        peak_freqs, peak_amps, _ = self._extract_tonal_peaks(
            frame, min_freq, max_harm_freq, gate_linear * 0.35, prominence_ratio=3.5
        )
        if len(peak_freqs) == 0:
            return None

        max_amp = float(np.max(peak_amps))
        fund_candidates = [
            i
            for i in range(len(peak_freqs))
            if min_freq <= peak_freqs[i] <= max_fund_freq and peak_amps[i] >= max_amp * 0.25
        ]
        if not fund_candidates:
            return None

        fund_idx = min(fund_candidates, key=lambda i: peak_freqs[i])
        f0 = float(peak_freqs[fund_idx])
        a0 = float(peak_amps[fund_idx])
        midi_n = int(round(freq_to_midi_float(f0, a4_hz)))
        if midi_n < min_midi or midi_n > max_midi:
            return None

        cents_tol = 2.0 ** (40.0 / 1200.0) - 1.0
        ratios: List[float] = []
        for h in range(2, self.MAX_HARMONICS + 1):
            fh = f0 * h
            if fh >= max_harm_freq:
                ratios.append(0.15)
                continue
            tol = max(self.bin_hz * 1.6, fh * cents_tol)
            mask = np.abs(peak_freqs - fh) <= tol
            if np.any(mask):
                ratios.append(float(np.max(peak_amps[mask])) / max(a0, 1e-9))
            else:
                ratios.append(0.0)

        self.calibrated_ratios = tuple(ratios)
        self.calibrated_note = midi_n
        return midi_n, self.calibrated_ratios

    @staticmethod
    def _subtract_harmonics(
        peak_freqs: np.ndarray,
        res_amps: np.ndarray,
        f0: float,
        amp: float,
        sub_factors: Tuple[float, ...],
        max_harm_freq: float,
        bin_hz: float,
        cents_tol: float,
    ) -> None:
        # Never let f0_tol exceed +/-48 cents (~2.8%), so a bass note never erases its semitone neighbor
        f0_tol = min(max(bin_hz * 1.2, f0 * cents_tol), f0 * 0.028)
        res_amps[np.abs(peak_freqs - f0) <= f0_tol] = 0.0
        for h_i, sf in enumerate(sub_factors, start=2):
            fh = f0 * h_i
            if fh > max_harm_freq:
                break
            h_cents = cents_tol * (1.0 + 0.04 * (h_i - 2))
            tol = min(max(bin_hz * 1.5, fh * h_cents), fh * 0.032)
            h_mask = np.abs(peak_freqs - fh) <= tol
            if np.any(h_mask):
                res_amps[h_mask] = np.maximum(res_amps[h_mask] - amp * sf, 0.0)

    def detect(
        self,
        frame: np.ndarray,
        min_midi: int = 36,
        max_midi: int = 84,
        a4_hz: float = 440.0,
        gate_linear: float = 0.012,
        max_polyphony: int = 6,
        harmonic_reject: float = 1.0,
        prev_active_notes: Optional[Set[int]] = None,
    ) -> Tuple[Set[int], float]:
        """Returns (set_of_midi_notes, strongest_freq_hz)."""
        min_freq = midi_to_freq(min_midi - 1, a4_hz)
        max_fund_freq = midi_to_freq(max_midi + 1, a4_hz)
        max_harm_freq = min(self.sample_rate * 0.45, max_fund_freq * 6.0)

        abs_floor = gate_linear * 0.45
        peak_freqs, peak_amps, max_spec = self._extract_tonal_peaks(
            frame,
            min_freq,
            max_harm_freq,
            abs_floor,
            prominence_ratio=4.2,
            min_midi=min_midi,
            max_midi=max_midi,
            a4_hz=a4_hz,
            prev_active_notes=prev_active_notes,
        )
        if len(peak_freqs) == 0:
            return set(), 0.0

        res_amps = peak_amps.copy()
        picked_set: Set[int] = set()
        candidates: List[Tuple[int, int]] = []  # (midi_note, peak_idx)
        primary_amp = 0.0

        harmonic_weights = (0.30, 0.20, 0.12, 0.08, 0.05)
        cents_tol = 2.0 ** (40.0 / 1200.0) - 1.0
        reject_scale = max(0.5, min(2.0, float(harmonic_reject)))

        if self.calibrated_ratios is not None:
            sub_factors = tuple(r * 1.30 * reject_scale for r in self.calibrated_ratios)
        else:
            sub_factors = tuple(c * reject_scale for c in self.DEFAULT_SUB_CAPS)

        for iteration in range(max_polyphony + 4):
            best_note = -1
            best_score = 0.0
            best_fund_amp = 0.0
            best_fund_idx = -1

            min_amp_now = max(abs_floor, max_spec * 0.12)
            if iteration > 0:
                min_amp_now = max(min_amp_now, primary_amp * 0.22)

            for idx in range(len(peak_freqs)):
                amp = res_amps[idx]
                f = peak_freqs[idx]
                if f < 88.0:
                    eff_min_amp = max(abs_floor * 0.6, max_spec * 0.05)
                elif f < 135.0:
                    eff_min_amp = max(abs_floor, max_spec * 0.12)
                else:
                    eff_min_amp = min_amp_now
                if amp < eff_min_amp:
                    continue
                if f < min_freq or f > max_fund_freq:
                    continue
                midi_f = freq_to_midi_float(f, a4_hz)
                m = int(round(midi_f))
                if m < min_midi or m > max_midi or m in picked_set:
                    continue
                pitch_tol = 0.36 if (prev_active_notes and m in prev_active_notes) else 0.28
                if abs(midi_f - m) > pitch_tol:
                    continue

                # Anti-subharmonic guard checked against ORIGINAL peak_amps so weak
                # subharmonic/IMD ghosts (e.g. G3 below G4) cannot steal real chord notes.
                h2_tol = max(self.bin_hz * 1.6, (2.0 * f) * cents_tol)
                h2_mask = np.abs(peak_freqs - 2.0 * f) <= h2_tol
                h2_amp = float(np.max(peak_amps[h2_mask])) if np.any(h2_mask) else 0.0
                h3_tol = max(self.bin_hz * 1.6, (3.0 * f) * cents_tol)
                h3_mask = np.abs(peak_freqs - 3.0 * f) <= h3_tol
                h3_amp = float(np.max(peak_amps[h3_mask])) if np.any(h3_mask) else 0.0
                if h2_amp > amp * 2.5 and h3_amp < amp * 0.40:
                    continue

                score = amp
                for h_i, w_h in enumerate(harmonic_weights, start=2):
                    fh = f * h_i
                    if fh > max_harm_freq:
                        break
                    tol = max(self.bin_hz * 1.6, fh * cents_tol)
                    h_mask = np.abs(peak_freqs - fh) <= tol
                    if np.any(h_mask):
                        h_amp = float(np.max(res_amps[h_mask]))
                        score += w_h * min(h_amp, amp * 1.25)

                if score > best_score:
                    best_score = score
                    best_note = m
                    best_fund_amp = amp
                    best_fund_idx = idx

            if best_note < 0:
                break

            best_f0 = float(peak_freqs[best_fund_idx])
            if iteration == 0:
                primary_amp = best_fund_amp

            picked_set.add(best_note)
            candidates.append((best_note, best_fund_idx))
            self._subtract_harmonics(
                peak_freqs,
                res_amps,
                best_f0,
                best_fund_amp,
                sub_factors,
                max_harm_freq,
                self.low_bin_hz if best_f0 < self.SPLIT_HZ else self.bin_hz,
                cents_tol,
            )

        # Pass 2: Bottom-up (lowest-to-highest) harmonic residual verification
        verify_res = peak_amps.copy()
        verified_list: List[Tuple[int, float, float]] = []  # (midi, f0, amp)
        verified_primary = 0.0

        for m, p_idx in sorted(candidates, key=lambda pair: pair[0]):
            if len(verified_list) >= max_polyphony + 2:
                break
            amp = float(verify_res[p_idx])
            f0 = float(peak_freqs[p_idx])
            is_held = bool(prev_active_notes and m in prev_active_notes)

            # For low notes (C2..B2), PC 3.5mm jacks and CT-360 output caps often roll off
            # the fundamental 2-4x below h2/h3. When both h2 and odd h3 confirm a bass note,
            # allow its fundamental down to 14% of max_spec and scale harmonic subtraction
            # accordingly so upper harmonics don't leak through.
            bass_h2_amp = 0.0
            bass_rolloff_confirmed = False
            bass_floor_ratio = 0.05 if m <= 40 else 0.12
            if m <= 47 and amp >= max(abs_floor * 0.6, max_spec * bass_floor_ratio):
                h2_f = 2.0 * f0
                h3_f = 3.0 * f0
                h2_m = np.abs(peak_freqs - h2_f) <= max(self.bin_hz * 1.6, h2_f * cents_tol)
                h3_m = np.abs(peak_freqs - h3_f) <= max(self.bin_hz * 1.6, h3_f * cents_tol)
                bass_h2_amp = float(np.max(peak_amps[h2_m])) if np.any(h2_m) else 0.0
                bass_h3_amp = float(np.max(peak_amps[h3_m])) if np.any(h3_m) else 0.0
                if bass_h2_amp > amp * 1.4 and bass_h3_amp > amp * 1.0:
                    bass_rolloff_confirmed = True

            # Schmitt-trigger hysteresis: brand-new notes must be clearly strong (0.40x primary)
            # to prevent intermittent ghost chatter, while already-held notes stay locked down to 0.22x.
            if bass_rolloff_confirmed:
                spec_ratio = 0.05 if m <= 40 else 0.14
            elif is_held:
                spec_ratio = 0.14
            else:
                spec_ratio = 0.28
            min_req = max(abs_floor * (0.6 if (bass_rolloff_confirmed and m <= 40) else 1.0), max_spec * spec_ratio)
            if verified_list:
                min_req = max(min_req, verified_primary * (0.22 if is_held else 0.40))
            if amp < min_req:
                continue

            verified_list.append((m, f0, amp))
            if amp > verified_primary:
                verified_primary = amp

            sub_amp = max(amp, bass_h2_amp * 0.55) if bass_rolloff_confirmed else amp
            self._subtract_harmonics(
                peak_freqs,
                verify_res,
                f0,
                sub_amp,
                sub_factors,
                max_harm_freq,
                self.low_bin_hz if f0 < self.SPLIT_HZ else self.bin_hz,
                cents_tol,
            )

        # Pass 3: Intermodulation Distortion (IMD) guard for hot/clipped chord inputs.
        # Drops weaker ghost peaks matching |f_a - f_b|, f_a + f_b, |2*f_a - f_b|, |2*f_b - f_a|
        # when the peak sits closer to the IMD frequency than to its equal-temperament pitch.
        if len(verified_list) >= 3:
            by_amp = sorted(verified_list, key=lambda x: x[2], reverse=True)
            kept: List[Tuple[int, float, float]] = []
            imd_tol = 2.0 ** (45.0 / 1200.0) - 1.0
            for m, f0, amp in by_amp:
                if len(kept) >= max_polyphony:
                    break
                is_imd = False
                if len(kept) >= 2:
                    true_f = midi_to_freq(m, a4_hz)
                    dist_midi = abs(f0 - true_f)
                    for i in range(len(kept)):
                        _, fa, aa = kept[i]
                        for j in range(i + 1, len(kept)):
                            _, fb, ab = kept[j]
                            if amp > 0.55 * min(aa, ab):
                                continue
                            imd_freqs = (
                                abs(fa - fb),
                                fa + fb,
                                abs(2.0 * fa - fb),
                                abs(2.0 * fb - fa),
                            )
                            for fi in imd_freqs:
                                if fi > 20.0:
                                    dist_imd = abs(f0 - fi)
                                    if (
                                        dist_imd <= max(self.bin_hz * 1.4, fi * imd_tol)
                                        and dist_imd < dist_midi + 1.5
                                    ):
                                        is_imd = True
                                        break
                            if is_imd:
                                break
                        if is_imd:
                            break
                if not is_imd:
                    kept.append((m, f0, amp))
            verified_list = kept
        else:
            verified_list = verified_list[:max_polyphony]

        verified_notes = {m for m, _, _ in verified_list}
        verified_freq = max(verified_list, key=lambda x: x[2])[1] if verified_list else 0.0
        return verified_notes, verified_freq


class AudioToMidiProcessor:
    """
    Stateful DSP processor that consumes audio blocks, strips DC/hum, runs mono
    or poly detection with temporal hysteresis, and emits MIDI note diffs.
    """

    def __init__(self, config: EngineConfig):
        self.config = config
        sr_scale = max(1, int(round(config.sample_rate / 48000.0)))
        self.mono_size = 2048 * sr_scale
        self.poly_size = 6144 * sr_scale
        self.low_poly_size = 16384 * sr_scale
        self.ring = np.zeros(self.low_poly_size, dtype=np.float64)
        self.hpf = BiquadHighPass(cutoff_hz=35.0, sample_rate=float(config.sample_rate))
        self.yin = YINDetector(sample_rate=config.sample_rate, frame_size=self.mono_size)
        self.poly = PolyphonicDetector(
            sample_rate=config.sample_rate,
            frame_size=self.poly_size,
            low_frame_size=self.low_poly_size,
        )

        self.active_notes: Set[int] = set()
        self._on_counts: Dict[int, int] = {}
        self._off_counts: Dict[int, int] = {}
        self._mono_gate_open: bool = False
        self._poly_gate_open: bool = False
        self._poly_onset_hold: int = 0
        self._poly_last_rms_db: float = -90.0
        self._poly_stable_set: Set[int] = set()
        self._poly_stable_count: int = 0
        self._last_rms_db: float = -90.0
        self._mono_candidate: Optional[int] = None
        self._mono_cand_count: int = 0

    def reset(self) -> Set[int]:
        """Clears internal state and returns any previously active notes to turn off."""
        to_turn_off = set(self.active_notes)
        self.active_notes.clear()
        self._on_counts.clear()
        self._off_counts.clear()
        self._mono_gate_open = False
        self._poly_gate_open = False
        self._poly_onset_hold = 0
        self._poly_last_rms_db = -90.0
        self._poly_stable_set.clear()
        self._poly_stable_count = 0
        self._mono_candidate = None
        self._mono_cand_count = 0
        self._last_rms_db = -90.0
        self.ring.fill(0.0)
        self.hpf.reset()
        return to_turn_off

    def learn_tone_from_ring(self) -> Optional[Tuple[int, Tuple[float, ...]]]:
        """Calibrates polyphonic harmonic subtraction from the currently held single note."""
        cfg = self.config
        return self.poly.calibrate_from_frame(
            self.ring,
            min_midi=cfg.min_midi,
            max_midi=cfg.max_midi,
            a4_hz=cfg.a4_hz,
            gate_linear=db_to_linear(cfg.gate_db),
        )

    def clear_learned_tone(self) -> None:
        self.poly.clear_calibration()

    def compute_velocity(self, rms_db: float) -> int:
        if self.config.velocity_mode == "fixed":
            return max(1, min(127, int(self.config.fixed_velocity)))
        lo = self.config.gate_db
        hi = -6.0
        if hi <= lo:
            return 100
        norm = (rms_db - lo) / (hi - lo)
        norm = max(0.0, min(1.0, norm))
        return int(round(35 + norm * 92))

    def process_block(
        self, block: np.ndarray
    ) -> Tuple[List[Tuple[int, int]], List[int], FrameDetection]:
        """
        Process a 1D float audio block.
        Returns: (notes_on, notes_off, FrameDetection)
        """
        raw_mono = np.mean(block, axis=1) if block.ndim > 1 else block
        peak_raw = float(np.max(np.abs(raw_mono))) if len(raw_mono) else 0.0
        clipping = peak_raw >= 0.90

        # Strip DC offset and sub-55 Hz rumble/hum before metering & tracking
        mono_block = self.hpf.process(raw_mono)

        n = len(mono_block)
        if n >= self.low_poly_size:
            self.ring[:] = mono_block[-self.low_poly_size :]
        else:
            self.ring[:-n] = self.ring[n:]
            self.ring[-n:] = mono_block

        recent = self.ring[-512:]
        recent = recent - np.mean(recent)
        rms = float(np.sqrt(np.mean(recent * recent)))
        rms_db = rms_to_db(rms)

        notes_on: List[Tuple[int, int]] = []
        notes_off: List[int] = []
        primary_freq = 0.0
        cents_offset = 0.0
        confidence = 0.0

        cfg = self.config
        gate_on_db = cfg.gate_db
        gate_off_db = cfg.gate_db - cfg.release_db_offset

        if cfg.mode == "mono":
            if not self._mono_gate_open:
                if rms_db >= gate_on_db:
                    self._mono_gate_open = True
            else:
                if rms_db < gate_off_db:
                    self._mono_gate_open = False

            detected_note: Optional[int] = None
            if self._mono_gate_open:
                min_f = midi_to_freq(cfg.min_midi - 1, cfg.a4_hz)
                max_f = midi_to_freq(cfg.max_midi + 1, cfg.a4_hz)
                freq, conf = self.yin.detect(
                    self.ring[-self.mono_size :],
                    min_freq=min_f,
                    max_freq=max_f,
                    threshold=cfg.yin_threshold,
                )
                confidence = conf
                if freq > 0.0 and conf > 0.45:
                    midi_f = freq_to_midi_float(freq, cfg.a4_hz)
                    midi_int = int(round(midi_f))
                    if cfg.min_midi <= midi_int <= cfg.max_midi:
                        if len(self.active_notes) == 1:
                            cur = next(iter(self.active_notes))
                            if abs(midi_f - cur) < 0.62:
                                midi_int = cur
                        detected_note = midi_int
                        primary_freq = freq
                        cents_offset = (midi_f - midi_int) * 100.0

            retrigger = (
                detected_note is not None
                and detected_note in self.active_notes
                and (rms_db - self._last_rms_db) >= cfg.retrigger_db_jump
                and rms_db > gate_on_db + 3.0
            )

            if retrigger and detected_note is not None:
                notes_off.append(detected_note)
                notes_on.append((detected_note, self.compute_velocity(rms_db)))
            elif detected_note is not None:
                if detected_note in self.active_notes:
                    self._mono_candidate = None
                    self._mono_cand_count = 0
                else:
                    if detected_note == self._mono_candidate:
                        self._mono_cand_count += 1
                    else:
                        self._mono_candidate = detected_note
                        self._mono_cand_count = 1
                    if self._mono_cand_count >= max(1, cfg.confirm_frames):
                        for old in list(self.active_notes):
                            notes_off.append(old)
                            self.active_notes.discard(old)
                        self.active_notes.add(detected_note)
                        notes_on.append((detected_note, self.compute_velocity(rms_db)))
                        self._mono_candidate = None
                        self._mono_cand_count = 0
            else:
                self._mono_candidate = None
                self._mono_cand_count = 0
                if not self._mono_gate_open and self.active_notes:
                    for old in list(self.active_notes):
                        notes_off.append(old)
                        self.active_notes.discard(old)

        else:
            # 2048-sample (~42.6 ms) RMS smooths out semitone beating (8-15 Hz) on adjacent keys
            poly_recent = self.ring[-2048:]
            poly_recent = poly_recent - np.mean(poly_recent)
            poly_rms_db = rms_to_db(float(np.sqrt(np.mean(poly_recent * poly_recent))))

            hi_ring = self.ring[-self.poly_size :]
            q = self.poly_size // 4
            mid = hi_ring[q : 3 * q]
            mid = mid - np.mean(mid)
            mid_rms_db = rms_to_db(float(np.sqrt(np.mean(mid * mid))))

            low_q = self.low_poly_size // 4
            low_mid = self.ring[low_q : 3 * low_q]
            low_mid = low_mid - np.mean(low_mid)
            low_mid_rms_db = rms_to_db(float(np.sqrt(np.mean(low_mid * low_mid))))

            # Track poly gate open/close + fresh-attack hold (skips Casio consonant attack
            # transient so initial notes don't fire extra harmonics before settling).
            if not self._poly_gate_open:
                if poly_rms_db >= gate_on_db:
                    self._poly_gate_open = True
                    self._poly_onset_hold = 8 + cfg.confirm_frames * 2
            else:
                if poly_rms_db < gate_off_db:
                    self._poly_gate_open = False
                    self._poly_onset_hold = 0
                elif (poly_rms_db - self._poly_last_rms_db) >= 6.0 and poly_rms_db >= gate_on_db:
                    self._poly_onset_hold = max(self._poly_onset_hold, 6 + cfg.confirm_frames)
            self._poly_last_rms_db = poly_rms_db

            if self._poly_onset_hold > 0:
                self._poly_onset_hold -= 1

            # Bidirectional settle: wait for the window center to fill on attack and freeze
            # new note-ons during key release. If bass energy (< 260 Hz) is present, also wait
            # for the high-res low-band window center so adjacent bass semitones resolve cleanly.
            attack_settled = (self._poly_onset_hold == 0) and (mid_rms_db >= (poly_rms_db - 4.5))
            if attack_settled and low_mid_rms_db < (poly_rms_db - 1.5):
                x_chk = (hi_ring - np.mean(hi_ring)) * self.poly.window
                sp_chk = np.abs(np.fft.rfft(x_chk, n=self.poly.fft_size))
                split_bin = int(260.0 / self.poly.bin_hz)
                lo_bin_chk = max(2, int(58.0 / self.poly.bin_hz))
                hi_bin_chk = min(len(sp_chk) - 1, int(2500.0 / self.poly.bin_hz))
                if np.max(sp_chk[lo_bin_chk:split_bin]) >= 0.10 * max(
                    float(np.max(sp_chk[lo_bin_chk:hi_bin_chk])), 1e-12
                ):
                    attack_settled = False

            release_falling = poly_rms_db < (mid_rms_db - 5.5)
            allow_new_notes = attack_settled and not release_falling

            frame_notes: Set[int] = set()
            if poly_rms_db >= gate_off_db and (attack_settled or self.active_notes):
                frame_notes, primary_freq = self.poly.detect(
                    self.ring,
                    min_midi=cfg.min_midi,
                    max_midi=cfg.max_midi,
                    a4_hz=cfg.a4_hz,
                    gate_linear=db_to_linear(cfg.gate_db),
                    max_polyphony=cfg.max_polyphony,
                    harmonic_reject=cfg.harmonic_reject,
                    prev_active_notes=self.active_notes,
                )
                confidence = 1.0 if frame_notes else 0.0

            poly_confirm = max(cfg.confirm_frames + 3, 6)
            poly_release = max(cfg.release_frames + 2, 5)

            if not allow_new_notes:
                self._on_counts.clear()
                self._poly_stable_set.clear()
                self._poly_stable_count = 0
            elif not self.active_notes:
                # Fresh note/chord from silence: require the entire detected set to stop
                # churning for `poly_confirm` consecutive frames before emitting initial Note-Ons.
                if frame_notes and frame_notes == self._poly_stable_set:
                    self._poly_stable_count += 1
                    if self._poly_stable_count >= poly_confirm:
                        vel = self.compute_velocity(poly_rms_db)
                        for m in sorted(frame_notes):
                            self.active_notes.add(m)
                            notes_on.append((m, vel))
                        self._poly_stable_count = 0
                else:
                    self._poly_stable_set = set(frame_notes)
                    self._poly_stable_count = 1 if frame_notes else 0
                self._on_counts.clear()
            else:
                self._poly_stable_set.clear()
                self._poly_stable_count = 0
                for m in frame_notes:
                    self._off_counts.pop(m, None)
                    if m not in self.active_notes:
                        c = self._on_counts.get(m, 0) + 1
                        self._on_counts[m] = c
                        if c >= poly_confirm:
                            self.active_notes.add(m)
                            notes_on.append((m, self.compute_velocity(poly_rms_db)))
                            self._on_counts.pop(m, None)

                for m in list(self._on_counts.keys()):
                    if m not in frame_notes:
                        self._on_counts.pop(m, None)

            for m in list(self.active_notes):
                if m not in frame_notes:
                    c = self._off_counts.get(m, 0) + 1
                    self._off_counts[m] = c
                    if c >= poly_release or poly_rms_db < gate_off_db - 6.0:
                        self.active_notes.discard(m)
                        notes_off.append(m)
                        self._off_counts.pop(m, None)

            rms_db = poly_rms_db

        self._last_rms_db = rms_db
        return (
            notes_on,
            notes_off,
            FrameDetection(
                active_notes=set(self.active_notes),
                primary_freq=primary_freq,
                cents_offset=cents_offset,
                rms_db=rms_db,
                confidence=confidence,
                clipping=clipping,
            ),
        )


class MidiOutputManager:
    """Thin wrapper around python-rtmidi for WinMM / Windows MIDI Services ports."""

    def __init__(self) -> None:
        if rtmidi is None:
            raise RuntimeError("python-rtmidi is not installed. Run: pip install python-rtmidi")
        self._midi_out = rtmidi.MidiOut()
        self._lock = threading.Lock()
        self._is_open = False
        self._sent_notes: Set[Tuple[int, int]] = set()

    @staticmethod
    def list_ports() -> List[str]:
        if rtmidi is None:
            return []
        mo = rtmidi.MidiOut()
        ports = list(mo.get_ports())
        del mo
        return ports

    def open_port(self, port_index: int) -> str:
        with self._lock:
            self.close()
            ports = self._midi_out.get_ports()
            if port_index < 0 or port_index >= len(ports):
                raise ValueError(f"Invalid MIDI port index: {port_index}")
            self._midi_out.open_port(port_index)
            self._is_open = True
            return ports[port_index]

    def send_note_on(self, channel_1_16: int, note: int, velocity: int) -> None:
        ch = max(0, min(15, channel_1_16 - 1))
        n = max(0, min(127, note))
        v = max(1, min(127, velocity))
        with self._lock:
            if self._is_open:
                self._midi_out.send_message([0x90 | ch, n, v])
                self._sent_notes.add((ch, n))

    def send_note_off(self, channel_1_16: int, note: int) -> None:
        ch = max(0, min(15, channel_1_16 - 1))
        n = max(0, min(127, note))
        with self._lock:
            if self._is_open:
                self._midi_out.send_message([0x80 | ch, n, 0])
                self._sent_notes.discard((ch, n))

    def all_notes_off(self) -> None:
        with self._lock:
            if not self._is_open:
                return
            for ch, n in list(self._sent_notes):
                self._midi_out.send_message([0x80 | ch, n, 0])
            self._sent_notes.clear()
            for ch in range(16):
                self._midi_out.send_message([0xB0 | ch, 123, 0])

    def close(self) -> None:
        if self._is_open:
            try:
                for ch, n in list(self._sent_notes):
                    self._midi_out.send_message([0x80 | ch, n, 0])
                self._sent_notes.clear()
                self._midi_out.close_port()
            except Exception:
                pass
            self._is_open = False


class RealtimeEngine:
    """Connects sounddevice audio input -> AudioToMidiProcessor -> MidiOutputManager."""

    def __init__(self, config: EngineConfig) -> None:
        self.config = config
        self.processor = AudioToMidiProcessor(config)
        self.midi: Optional[MidiOutputManager] = None
        self._stream = None
        self._audio_q: queue.Queue[np.ndarray] = queue.Queue(maxsize=32)
        self._running = False
        self._worker: Optional[threading.Thread] = None
        self.latest_detection = FrameDetection()
        self._lock = threading.Lock()
        self._active_transposed: Dict[int, int] = {}

    @staticmethod
    def list_audio_inputs() -> List[Tuple[int, str]]:
        if sd is None:
            return []
        devices = sd.query_devices()
        hostapis = sd.query_hostapis()
        out: List[Tuple[int, str]] = []
        for idx, dev in enumerate(devices):
            if dev["max_input_channels"] > 0:
                api_name = hostapis[dev["hostapi"]]["name"]
                sr = int(round(dev["default_samplerate"]))
                out.append((idx, f"[{api_name}] {dev['name']} ({sr} Hz)"))
        return out

    def start(self, audio_device_idx: int, midi_port_idx: int) -> int:
        """Starts audio capture and MIDI output. Returns the negotiated sample rate."""
        if sd is None:
            raise RuntimeError("sounddevice is not installed. Run: pip install sounddevice")
        self.stop()

        dev_info = sd.query_devices(audio_device_idx)
        native_sr = int(round(dev_info.get("default_samplerate", 48000)))
        max_ch = max(1, int(dev_info.get("max_input_channels", 1)))

        candidate_srs: List[int] = []
        for sr in (native_sr, 48000, 44100, 96000):
            if sr > 0 and sr not in candidate_srs:
                candidate_srs.append(sr)
        candidate_chs: List[int] = [1]
        if max_ch >= 2:
            candidate_chs.append(2)

        def _callback(indata, frames, time_info, status):
            mono = indata[:, 0] if indata.shape[1] == 1 else np.mean(indata, axis=1)
            try:
                self._audio_q.put_nowait(mono.copy())
            except queue.Full:
                pass

        stream = None
        chosen_sr = native_sr
        last_err: Optional[Exception] = None
        for sr in candidate_srs:
            for ch in candidate_chs:
                try:
                    stream = sd.InputStream(
                        device=audio_device_idx,
                        channels=ch,
                        samplerate=sr,
                        blocksize=self.config.hop_size,
                        dtype="float32",
                        latency="low",
                        callback=_callback,
                    )
                    chosen_sr = sr
                    break
                except Exception as exc:
                    last_err = exc
                    stream = None
            if stream is not None:
                break

        if stream is None:
            raise RuntimeError(f"Could not open audio input stream: {last_err}")

        self.config.sample_rate = chosen_sr
        self.midi = MidiOutputManager()
        self.midi.open_port(midi_port_idx)
        prev_cal = self.processor.poly.calibrated_ratios
        prev_cal_note = self.processor.poly.calibrated_note
        self.processor = AudioToMidiProcessor(self.config)
        self.processor.poly.calibrated_ratios = prev_cal
        self.processor.poly.calibrated_note = prev_cal_note
        self._active_transposed.clear()

        while not self._audio_q.empty():
            try:
                self._audio_q.get_nowait()
            except queue.Empty:
                break

        self._running = True
        self._worker = threading.Thread(target=self._run_loop, daemon=True)
        self._worker.start()

        self._stream = stream
        self._stream.start()
        return chosen_sr

    def learn_tone(self) -> Optional[int]:
        """Captures harmonic ratios from the currently held single note. Returns MIDI note or None."""
        with self._lock:
            res = self.processor.learn_tone_from_ring()
        return res[0] if res is not None else None

    def clear_learned_tone(self) -> None:
        with self._lock:
            self.processor.clear_learned_tone()

    def test_midi_note(self, midi_port_idx: int) -> None:
        """Plays a brief Middle C (C4) on the selected MIDI port to verify audio output."""
        def _play():
            if self.midi is not None:
                self.midi.send_note_on(self.config.midi_channel, 60, 100)
                time.sleep(0.35)
                if self.midi is not None:
                    self.midi.send_note_off(self.config.midi_channel, 60)
            else:
                mgr = MidiOutputManager()
                try:
                    mgr.open_port(midi_port_idx)
                    mgr.send_note_on(self.config.midi_channel, 60, 100)
                    time.sleep(0.35)
                    mgr.send_note_off(self.config.midi_channel, 60)
                finally:
                    mgr.close()

        threading.Thread(target=_play, daemon=True).start()

    def _run_loop(self) -> None:
        while self._running:
            try:
                block = self._audio_q.get(timeout=0.05)
            except queue.Empty:
                continue

            with self._lock:
                notes_on, notes_off, det = self.processor.process_block(block)
                self.latest_detection = det

            ch = self.config.midi_channel
            shift = self.config.transpose_octaves * 12

            if self.midi is not None:
                for raw_n in notes_off:
                    sent_n = self._active_transposed.pop(raw_n, raw_n + shift)
                    self.midi.send_note_off(ch, sent_n)
                for raw_n, vel in notes_on:
                    sent_n = max(0, min(127, raw_n + shift))
                    self._active_transposed[raw_n] = sent_n
                    self.midi.send_note_on(ch, sent_n, vel)

    def panic(self) -> None:
        with self._lock:
            self.processor.reset()
            self.latest_detection = FrameDetection()
        self._active_transposed.clear()
        if self.midi is not None:
            self.midi.all_notes_off()

    def stop(self) -> None:
        self._running = False
        if self._stream is not None:
            try:
                self._stream.stop()
                self._stream.close()
            except Exception:
                pass
            self._stream = None
        if self._worker is not None:
            self._worker.join(timeout=0.5)
            self._worker = None
        if self.midi is not None:
            self.midi.all_notes_off()
            self.midi.close()
            self.midi = None
        self._active_transposed.clear()


# ---------------------------------------------------------------------------
# Tkinter Desktop GUI
# ---------------------------------------------------------------------------

def launch_gui() -> None:
    import tkinter as tk
    from tkinter import messagebox, ttk

    root = tk.Tk()
    root.title("CT-360 Audio-to-MIDI Controller")
    root.geometry("900x620")
    root.minsize(800, 560)
    root.configure(bg="#181a1f")

    style = ttk.Style(root)
    try:
        style.theme_use("clam")
    except Exception:
        pass
    style.configure("TFrame", background="#181a1f")
    style.configure("Card.TFrame", background="#22252c")
    style.configure("TLabel", background="#181a1f", foreground="#e6e9ef", font=("Segoe UI", 10))
    style.configure("Card.TLabel", background="#22252c", foreground="#e6e9ef", font=("Segoe UI", 10))
    style.configure("Muted.TLabel", background="#22252c", foreground="#9aa3b2", font=("Segoe UI", 9))
    style.configure("Warn.TLabel", background="#22252c", foreground="#ff5c5c", font=("Segoe UI", 9, "bold"))
    style.configure("Title.TLabel", background="#181a1f", foreground="#ffffff", font=("Segoe UI", 14, "bold"))
    style.configure("Note.TLabel", background="#22252c", foreground="#5ce1e6", font=("Consolas", 18, "bold"))
    style.configure("Card.TRadiobutton", background="#22252c", foreground="#e6e9ef", font=("Segoe UI", 9))
    style.map("Card.TRadiobutton", background=[("active", "#2b2f38")], foreground=[("active", "#ffffff")])

    cfg = EngineConfig()
    engine = RealtimeEngine(cfg)

    audio_devices: List[Tuple[int, str]] = []
    midi_ports: List[str] = []
    running_flag = {"active": False}

    top = ttk.Frame(root, padding=(14, 10, 14, 6))
    top.pack(fill="x")
    ttk.Label(top, text="Casiotone CT-360  Audio -> MIDI", style="Title.TLabel").pack(side="left")
    status_var = tk.StringVar(value="Idle")
    ttk.Label(top, textvariable=status_var, foreground="#9aa3b2").pack(side="right")

    tip_frame = ttk.Frame(root, style="Card.TFrame", padding=(12, 8))
    tip_frame.pack(fill="x", padx=14, pady=(0, 8))
    ttk.Label(
        tip_frame,
        text="CT-360 Chord Tip: Turn CT-360 volume to ~30-50% (chords sum louder and will clip a hot jack). Turn Stereo Chorus OFF, use FLUTE (or hold 1 key and click 'Learn Tone' for richer patches).",
        style="Muted.TLabel",
        wraplength=840,
    ).pack(anchor="w")

    dev_card = ttk.Frame(root, style="Card.TFrame", padding=12)
    dev_card.pack(fill="x", padx=14, pady=(0, 8))
    dev_card.columnconfigure(1, weight=1)

    ttk.Label(dev_card, text="Audio Input (3.5mm Line-In):", style="Card.TLabel").grid(row=0, column=0, sticky="w", padx=(0, 8), pady=4)
    audio_var = tk.StringVar()
    audio_combo = ttk.Combobox(dev_card, textvariable=audio_var, state="readonly")
    audio_combo.grid(row=0, column=1, sticky="ew", pady=4)

    ttk.Label(dev_card, text="MIDI Output Port:", style="Card.TLabel").grid(row=1, column=0, sticky="w", padx=(0, 8), pady=4)
    midi_var = tk.StringVar()
    midi_combo = ttk.Combobox(dev_card, textvariable=midi_var, state="readonly")
    midi_combo.grid(row=1, column=1, sticky="ew", pady=4)

    btn_row = ttk.Frame(dev_card, style="Card.TFrame")
    btn_row.grid(row=0, column=2, rowspan=2, padx=(10, 0), sticky="ns")

    def refresh_devices() -> None:
        nonlocal audio_devices, midi_ports
        audio_devices = RealtimeEngine.list_audio_inputs()
        midi_ports = MidiOutputManager.list_ports()

        audio_labels = [label for _, label in audio_devices]
        audio_combo["values"] = audio_labels
        if audio_labels:
            best = 0
            for i, lbl in enumerate(audio_labels):
                low = lbl.lower()
                if "wasapi" in low and "line" in low:
                    best = i
                    break
            else:
                for i, lbl in enumerate(audio_labels):
                    low = lbl.lower()
                    if "wasapi" in low and "mic" in low:
                        best = i
                        break
            audio_combo.current(best)

        midi_combo["values"] = midi_ports
        if midi_ports:
            best_m = 0
            for i, p in enumerate(midi_ports):
                low = p.lower()
                if "loop" in low or "virtual" in low or "ct-360" in low:
                    best_m = i
                    break
            midi_combo.current(best_m)

    def toggle_run() -> None:
        if not running_flag["active"]:
            if not audio_devices or not midi_ports:
                messagebox.showerror(
                    "Missing Device",
                    "Ensure both an Audio Input device and a MIDI Output port (e.g. Windows MIDI loopback or loopMIDI) are available.",
                )
                return
            a_idx = audio_devices[audio_combo.current()][0]
            m_idx = midi_combo.current()
            try:
                sr = engine.start(a_idx, m_idx)
                running_flag["active"] = True
                start_btn.config(text="Stop")
                status_var.set(f"Running @ {sr} Hz -> {midi_ports[m_idx]}")
            except Exception as exc:
                messagebox.showerror("Start Error", str(exc))
        else:
            engine.stop()
            running_flag["active"] = False
            start_btn.config(text="Start")
            status_var.set("Stopped")

    def test_midi() -> None:
        if not midi_ports:
            return
        try:
            engine.test_midi_note(midi_combo.current())
        except Exception as exc:
            messagebox.showerror("MIDI Test Error", str(exc))

    tone_var = tk.StringVar(value="Tone: Default")

    def learn_tone() -> None:
        if not running_flag["active"]:
            messagebox.showinfo("Learn Tone", "Click Start first, hold a single key (e.g. C3 or C4), then click Learn Tone.")
            return
        learned = engine.learn_tone()
        if learned is None:
            messagebox.showwarning("Learn Tone", "No steady note detected. Hold one key firmly above the gate threshold and try again.")
        else:
            tone_var.set(f"Tone: Learned ({midi_to_name(learned)})")

    def reset_tone() -> None:
        engine.clear_learned_tone()
        tone_var.set("Tone: Default")

    btn_top = ttk.Frame(btn_row, style="Card.TFrame")
    btn_top.pack()
    btn_bot = ttk.Frame(btn_row, style="Card.TFrame")
    btn_bot.pack(pady=(4, 0))

    start_btn = ttk.Button(btn_top, text="Start", command=toggle_run, width=11)
    start_btn.pack(side="left", padx=2)
    ttk.Button(btn_top, text="Test MIDI", command=test_midi, width=11).pack(side="left", padx=2)
    ttk.Button(btn_bot, text="Refresh Ports", command=refresh_devices, width=11).pack(side="left", padx=2)
    ttk.Button(btn_bot, text="Panic (Off)", command=engine.panic, width=11).pack(side="left", padx=2)

    ctrl = ttk.Frame(root, style="Card.TFrame", padding=12)
    ctrl.pack(fill="x", padx=14, pady=(0, 8))
    for col in range(5):
        ctrl.columnconfigure(col, weight=1)

    mode_var = tk.StringVar(value=cfg.mode)
    vel_mode_var = tk.StringVar(value=cfg.velocity_mode)
    ch_var = tk.IntVar(value=cfg.midi_channel)
    oct_var = tk.IntVar(value=cfg.transpose_octaves)
    gate_var = tk.DoubleVar(value=cfg.gate_db)
    a4_var = tk.DoubleVar(value=cfg.a4_hz)
    stab_var = tk.IntVar(value=cfg.confirm_frames)
    poly_var = tk.IntVar(value=cfg.max_polyphony)
    hrej_var = tk.DoubleVar(value=cfg.harmonic_reject)

    def sync_cfg(*_args) -> None:
        cfg.mode = mode_var.get()
        cfg.velocity_mode = vel_mode_var.get()
        cfg.midi_channel = int(ch_var.get())
        cfg.transpose_octaves = int(oct_var.get())
        cfg.gate_db = float(gate_var.get())
        cfg.a4_hz = float(a4_var.get())
        cfg.confirm_frames = int(stab_var.get())
        cfg.max_polyphony = int(poly_var.get())
        cfg.harmonic_reject = float(hrej_var.get())
        gate_lbl.config(text=f"Gate: {cfg.gate_db:.0f} dB")
        a4_lbl.config(text=f"Tune A4: {cfg.a4_hz:.1f} Hz")
        stab_lbl.config(text=f"Stability: {cfg.confirm_frames} fr")
        poly_lbl.config(text=f"Max Poly: {cfg.max_polyphony}")
        hrej_lbl.config(text=f"Harmonic Reject: {cfg.harmonic_reject:.2f}x")

    f_mode = ttk.Frame(ctrl, style="Card.TFrame")
    f_mode.grid(row=0, column=0, sticky="w", padx=4, pady=4)
    ttk.Label(f_mode, text="Tracking Mode:", style="Card.TLabel").pack(anchor="w")
    ttk.Radiobutton(f_mode, text="Mono (YIN - Fastest)", variable=mode_var, value="mono", style="Card.TRadiobutton", command=sync_cfg).pack(anchor="w")
    ttk.Radiobutton(f_mode, text="Poly (Chords)", variable=mode_var, value="poly", style="Card.TRadiobutton", command=sync_cfg).pack(anchor="w")

    f_vel = ttk.Frame(ctrl, style="Card.TFrame")
    f_vel.grid(row=0, column=1, sticky="w", padx=4, pady=4)
    ttk.Label(f_vel, text="Velocity:", style="Card.TLabel").pack(anchor="w")
    ttk.Radiobutton(f_vel, text="Fixed (100)", variable=vel_mode_var, value="fixed", style="Card.TRadiobutton", command=sync_cfg).pack(anchor="w")
    ttk.Radiobutton(f_vel, text="Dynamic (Volume)", variable=vel_mode_var, value="dynamic", style="Card.TRadiobutton", command=sync_cfg).pack(anchor="w")

    f_ch = ttk.Frame(ctrl, style="Card.TFrame")
    f_ch.grid(row=0, column=2, sticky="w", padx=4, pady=4)
    ttk.Label(f_ch, text="MIDI Channel:", style="Card.TLabel").pack(anchor="w")
    ttk.Spinbox(f_ch, from_=1, to=16, textvariable=ch_var, width=6, command=sync_cfg).pack(anchor="w", pady=2)

    f_oct = ttk.Frame(ctrl, style="Card.TFrame")
    f_oct.grid(row=0, column=3, sticky="w", padx=4, pady=4)
    ttk.Label(f_oct, text="Octave Shift:", style="Card.TLabel").pack(anchor="w")
    ttk.Spinbox(f_oct, from_=-2, to=2, textvariable=oct_var, width=6, command=sync_cfg).pack(anchor="w", pady=2)

    f_tone = ttk.Frame(ctrl, style="Card.TFrame")
    f_tone.grid(row=0, column=4, sticky="w", padx=4, pady=4)
    ttk.Label(f_tone, textvariable=tone_var, style="Card.TLabel").pack(anchor="w")
    tone_btns = ttk.Frame(f_tone, style="Card.TFrame")
    tone_btns.pack(anchor="w", pady=2)
    ttk.Button(tone_btns, text="Learn Tone", command=learn_tone, width=10).pack(side="left", padx=(0, 3))
    ttk.Button(tone_btns, text="Reset", command=reset_tone, width=6).pack(side="left")

    gate_lbl = ttk.Label(ctrl, text=f"Gate: {cfg.gate_db:.0f} dB", style="Card.TLabel")
    gate_lbl.grid(row=1, column=0, sticky="w", padx=4, pady=(8, 0))
    ttk.Scale(ctrl, from_=-60, to=-12, variable=gate_var, command=sync_cfg).grid(row=2, column=0, sticky="ew", padx=4)

    a4_lbl = ttk.Label(ctrl, text=f"Tune A4: {cfg.a4_hz:.1f} Hz", style="Card.TLabel")
    a4_lbl.grid(row=1, column=1, sticky="w", padx=4, pady=(8, 0))
    ttk.Scale(ctrl, from_=427.0, to=453.0, variable=a4_var, command=sync_cfg).grid(row=2, column=1, sticky="ew", padx=4)

    stab_lbl = ttk.Label(ctrl, text=f"Stability: {cfg.confirm_frames} fr", style="Card.TLabel")
    stab_lbl.grid(row=1, column=2, sticky="w", padx=4, pady=(8, 0))
    ttk.Scale(ctrl, from_=1, to=8, variable=stab_var, command=sync_cfg).grid(row=2, column=2, sticky="ew", padx=4)

    poly_lbl = ttk.Label(ctrl, text=f"Max Poly: {cfg.max_polyphony}", style="Card.TLabel")
    poly_lbl.grid(row=1, column=3, sticky="w", padx=4, pady=(8, 0))
    ttk.Scale(ctrl, from_=2, to=8, variable=poly_var, command=sync_cfg).grid(row=2, column=3, sticky="ew", padx=4)

    hrej_lbl = ttk.Label(ctrl, text=f"Harmonic Reject: {cfg.harmonic_reject:.2f}x", style="Card.TLabel")
    hrej_lbl.grid(row=1, column=4, sticky="w", padx=4, pady=(8, 0))
    ttk.Scale(ctrl, from_=0.6, to=1.6, variable=hrej_var, command=sync_cfg).grid(row=2, column=4, sticky="ew", padx=4)

    mon = ttk.Frame(root, style="Card.TFrame", padding=12)
    mon.pack(fill="both", expand=True, padx=14, pady=(0, 14))

    info_row = ttk.Frame(mon, style="Card.TFrame")
    info_row.pack(fill="x", pady=(0, 8))
    note_var = tk.StringVar(value="---")
    ttk.Label(info_row, textvariable=note_var, style="Note.TLabel").pack(side="left")
    clip_var = tk.StringVar(value="")
    ttk.Label(info_row, textvariable=clip_var, style="Warn.TLabel").pack(side="left", padx=(14, 0))
    freq_var = tk.StringVar(value="0.0 Hz   |   Conf: 0.00   |   -90 dB")
    ttk.Label(info_row, textvariable=freq_var, style="Muted.TLabel").pack(side="right")

    meter_canvas = tk.Canvas(mon, height=18, bg="#111318", highlightthickness=0)
    meter_canvas.pack(fill="x", pady=(0, 10))

    kb_canvas = tk.Canvas(mon, height=110, bg="#111318", highlightthickness=0)
    kb_canvas.pack(fill="both", expand=True)

    black_pcs = {1, 3, 6, 8, 10}

    def draw_keyboard(active_notes: Set[int]) -> None:
        kb_canvas.delete("all")
        w = max(kb_canvas.winfo_width(), 720)
        h = max(kb_canvas.winfo_height(), 100)
        white_notes = [m for m in range(36, 85) if (m % 12) not in black_pcs]
        kw = w / len(white_notes)

        white_x: Dict[int, float] = {}
        for i, m in enumerate(white_notes):
            x0 = i * kw
            white_x[m] = x0
            fill = "#5ce1e6" if m in active_notes else "#f4f6f8"
            kb_canvas.create_rectangle(x0, 0, x0 + kw - 1, h, fill=fill, outline="#2a2d35")

        bw = kw * 0.62
        bh = h * 0.62
        for m in range(36, 85):
            if (m % 12) in black_pcs:
                prev_white = m - 1
                if prev_white in white_x:
                    x0 = white_x[prev_white] + kw - (bw / 2.0)
                    fill = "#ff6b6b" if m in active_notes else "#1e2026"
                    kb_canvas.create_rectangle(x0, 0, x0 + bw, bh, fill=fill, outline="#0e1014")

    def ui_tick() -> None:
        with engine._lock:
            det = engine.latest_detection
        if det.active_notes:
            names = " ".join(midi_to_name(m) for m in sorted(det.active_notes))
            note_var.set(names)
        else:
            note_var.set("---")
        clip_var.set("CLIPPING! Lower CT-360 vol" if det.clipping else "")
        freq_var.set(
            f"{det.primary_freq:6.1f} Hz ({det.cents_offset:+4.0f}c)  |  "
            f"Conf: {det.confidence:.2f}  |  {det.rms_db:5.1f} dB"
        )

        mw = max(meter_canvas.winfo_width(), 400)
        meter_canvas.delete("all")
        norm = max(0.0, min(1.0, (det.rms_db + 60.0) / 60.0))
        bar_col = "#38d39f" if det.rms_db < -6.0 and not det.clipping else "#ff5c5c"
        meter_canvas.create_rectangle(0, 0, norm * mw, 18, fill=bar_col, outline="")
        gate_x = max(0.0, min(1.0, (cfg.gate_db + 60.0) / 60.0)) * mw
        meter_canvas.create_line(gate_x, 0, gate_x, 18, fill="#ffd166", width=2)

        draw_keyboard(det.active_notes)
        root.after(33, ui_tick)

    def on_close() -> None:
        engine.stop()
        root.destroy()

    refresh_devices()
    root.protocol("WM_DELETE_WINDOW", on_close)
    root.after(100, ui_tick)
    root.mainloop()


# ---------------------------------------------------------------------------
# CLI Entry Point
# ---------------------------------------------------------------------------

def main() -> None:
    parser = argparse.ArgumentParser(description="Casiotone CT-360 Realtime Audio-to-MIDI Utility")
    parser.add_argument("--list-devices", action="store_true", help="List available audio inputs and MIDI outputs")
    parser.add_argument("--headless", action="store_true", help="Run in terminal without GUI")
    parser.add_argument("--audio-in", type=int, default=None, help="Audio input device index")
    parser.add_argument("--midi-out", type=int, default=0, help="MIDI output port index")
    parser.add_argument("--mode", choices=("mono", "poly"), default="mono", help="Pitch tracking mode")
    parser.add_argument("--gate-db", type=float, default=-38.0, help="Input gate threshold in dBFS")
    parser.add_argument("--a4", type=float, default=440.0, help="Tuning reference for A4 in Hz")
    parser.add_argument("--channel", type=int, default=1, help="MIDI channel (1-16)")
    parser.add_argument("--harmonic-reject", type=float, default=1.0, help="Poly harmonic rejection multiplier (0.6-1.6)")
    args = parser.parse_args()

    if args.list_devices:
        print("=== Audio Input Devices ===")
        for idx, name in RealtimeEngine.list_audio_inputs():
            print(f"  [{idx}] {name}")
        print("\n=== MIDI Output Ports ===")
        for idx, name in enumerate(MidiOutputManager.list_ports()):
            print(f"  [{idx}] {name}")
        return

    if args.headless:
        if args.audio_in is None:
            print("Error: --audio-in is required in --headless mode. Use --list-devices to find indices.")
            sys.exit(1)
        cfg = EngineConfig(
            mode=args.mode,
            gate_db=args.gate_db,
            a4_hz=args.a4,
            midi_channel=args.channel,
            harmonic_reject=args.harmonic_reject,
        )
        engine = RealtimeEngine(cfg)
        sr = engine.start(args.audio_in, args.midi_out)
        print(f"Running CT-360 Audio->MIDI ({args.mode} @ {sr} Hz)... Press Ctrl+C to stop.")
        try:
            while True:
                time.sleep(0.1)
        except KeyboardInterrupt:
            pass
        finally:
            engine.stop()
            print("\nStopped cleanly (All Notes Off sent).")
    else:
        launch_gui()


if __name__ == "__main__":
    main()