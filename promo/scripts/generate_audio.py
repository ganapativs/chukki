#!/usr/bin/env python3
"""Generate a clean, zero-license-risk 120 BPM launch soundtrack + UI foley
for the 24.0-second Chukki X/Twitter promo video.

Pure Python stdlib (no numpy/scipy required). Outputs:
  - promo/audio/chukki-launch.mp3 (48 kHz stereo, 256 kbps, 24.000s exact; the
    composition's audio track). The script writes a temporary WAV and encodes it with
    ffmpeg -y -i chukki-launch.wav -codec:a libmp3lame -b:a 256k -ar 48000 chukki-launch.mp3
    then removes the WAV.
  - promo/audio/beat-envelope.json (60 fps energy arrays used to shape the EQ motion)

Run from the repo root: python3 promo/scripts/generate_audio.py
"""

import json
import math
import os
import random
import struct
import subprocess
import wave

SR = 48000
DURATION = 24.0
N = int(SR * DURATION)
FPS = 60
BPM = 120.0
BEAT = 60.0 / BPM  # 0.500s exact

RNG = random.Random(202604)

# Stereo float buffers
L = [0.0] * N
R = [0.0] * N


def clamp(v, lo=-1.0, hi=1.0):
    return lo if v < lo else (hi if v > hi else v)


def soft_clip(x):
    return math.tanh(x)


def add_stereo(idx, vl, vr):
    if 0 <= idx < N:
        L[idx] += vl
        R[idx] += vr


def midi_hz(m):
    return 440.0 * (2.0 ** ((m - 69.0) / 12.0))


def synth_kick(start_s, gain=0.82, punch=1.0):
    i0 = int(start_s * SR)
    length = int(0.32 * SR)
    phase = 0.0
    for i in range(length):
        t = i / SR
        # Pitch drops fast from 165 Hz to 46 Hz for crisp Apple-style sub punch
        f = 46.0 + 119.0 * punch * math.exp(-t * 28.0)
        phase += 2.0 * math.pi * f / SR
        env = math.exp(-t * 11.5) * (1.0 - math.exp(-t * 400.0))
        click = math.exp(-t * 220.0) * 0.22 * punch
        s = soft_clip((math.sin(phase) + click) * 1.25) * env * gain
        add_stereo(i0 + i, s, s)


def synth_clap(start_s, gain=0.30):
    i0 = int(start_s * SR)
    length = int(0.20 * SR)
    lp = 0.0
    hp_prev = 0.0
    for i in range(length):
        t = i / SR
        # Three micro-bursts emulate a crisp studio handclap
        burst = 0.0
        for d in (0.0, 0.011, 0.022):
            if t >= d:
                burst += math.exp(-(t - d) * 85.0)
        tail = math.exp(-t * 18.0) * 0.45
        env = (burst * 0.55 + tail) * (1.0 - math.exp(-t * 900.0))
        raw = RNG.uniform(-1.0, 1.0)
        # Band-pass-ish shaping (warm crisp clap, never harsh hiss)
        lp += 0.34 * (raw - lp)
        hp = lp - hp_prev * 0.65
        hp_prev = lp
        s = hp * env * gain
        pan = math.sin(i * 0.013) * 0.18
        add_stereo(i0 + i, s * (1.0 - pan), s * (1.0 + pan))


def synth_hat(start_s, gain=0.12, open_hat=False, pan=0.0):
    i0 = int(start_s * SR)
    dur = 0.16 if open_hat else 0.048
    decay = 24.0 if open_hat else 92.0
    length = int(dur * SR)
    prev = 0.0
    for i in range(length):
        t = i / SR
        raw = RNG.uniform(-1.0, 1.0)
        hp = raw - prev
        prev = raw * 0.92 + prev * 0.08
        env = math.exp(-t * decay) * (1.0 - math.exp(-t * 2500.0))
        s = hp * env * gain
        add_stereo(i0 + i, s * (1.0 - pan * 0.5), s * (1.0 + pan * 0.5))


def synth_bass(start_s, dur_s, midi_note, gain=0.34):
    i0 = int(start_s * SR)
    length = int(dur_s * SR)
    f = midi_hz(midi_note)
    lp = 0.0
    for i in range(length):
        t = i / SR
        att = 1.0 - math.exp(-t * 140.0)
        rel = 1.0 if t < dur_s - 0.04 else max(0.0, (dur_s - t) / 0.04)
        env = att * rel * (0.65 + 0.35 * math.exp(-t * 6.5))
        # Blend sub sine + slightly warm saw-like harmonic
        sub = math.sin(2.0 * math.pi * f * t)
        saw = (2.0 * ((f * t) % 1.0) - 1.0)
        lp += 0.065 * (saw - lp)
        s = soft_clip((sub * 0.78 + lp * 0.52) * 1.15) * env * gain
        add_stereo(i0 + i, s, s)


def synth_pad_chord(start_s, dur_s, notes, gain=0.065, cutoff=0.055):
    i0 = int(start_s * SR)
    length = int(dur_s * SR)
    detunes = (-0.0045, 0.0045)
    freqs = [midi_hz(m) for m in notes]
    l_lp = 0.0
    r_lp = 0.0
    att_s = min(0.28, dur_s * 0.25)
    rel_s = min(0.42, dur_s * 0.32)
    for i in range(length):
        t = i / SR
        if t < att_s:
            env = 0.5 - 0.5 * math.cos(math.pi * t / att_s)
        elif t > dur_s - rel_s:
            u = (dur_s - t) / rel_s
            env = 0.5 - 0.5 * math.cos(math.pi * max(0.0, u))
        else:
            env = 1.0
        vl = 0.0
        vr = 0.0
        for fi, f in enumerate(freqs):
            f_l = f * (1.0 + detunes[0] * (1.0 + 0.1 * fi))
            f_r = f * (1.0 + detunes[1] * (1.0 + 0.1 * fi))
            # Soft triangle-saw hybrid
            tri_l = 2.0 * abs(2.0 * ((f_l * t) % 1.0) - 1.0) - 1.0
            tri_r = 2.0 * abs(2.0 * ((f_r * t) % 1.0) - 1.0) - 1.0
            sine_l = math.sin(2.0 * math.pi * f_l * t)
            sine_r = math.sin(2.0 * math.pi * f_r * t)
            vl += tri_l * 0.42 + sine_l * 0.58
            vr += tri_r * 0.42 + sine_r * 0.58
        inv = 1.0 / max(1, len(freqs))
        vl *= inv
        vr *= inv
        l_lp += cutoff * (vl - l_lp)
        r_lp += cutoff * (vr - r_lp)
        add_stereo(i0 + i, l_lp * env * gain * 2.1, r_lp * env * gain * 2.1)


def synth_pluck(start_s, midi_note, gain=0.14, pan=0.0, decay=11.0):
    i0 = int(start_s * SR)
    dur = min(0.65, 5.0 / decay)
    length = int(dur * SR)
    f = midi_hz(midi_note)
    for i in range(length):
        t = i / SR
        att = 1.0 - math.exp(-t * 900.0)
        env = att * math.exp(-t * decay)
        # Glassy bell-pluck overtone ratio
        s = (
            math.sin(2.0 * math.pi * f * t) * 0.72
            + math.sin(2.0 * math.pi * f * 2.0 * t) * 0.22 * math.exp(-t * 14.0)
            + math.sin(2.0 * math.pi * f * 3.0 * t) * 0.08 * math.exp(-t * 24.0)
        ) * env * gain
        add_stereo(i0 + i, s * (1.0 - pan * 0.55), s * (1.0 + pan * 0.55))


def synth_whoosh(start_s, dur_s, gain=0.15, rise=True, pan_sweep=0.0):
    i0 = int(start_s * SR)
    length = int(dur_s * SR)
    lp = 0.0
    bp_prev = 0.0
    for i in range(length):
        p = i / max(1, length - 1)
        env = math.sin(math.pi * p) ** 1.4
        coeff = (0.018 + 0.16 * (p ** 1.6)) if rise else (0.18 - 0.155 * (p ** 0.75))
        raw = RNG.uniform(-1.0, 1.0)
        lp += coeff * (raw - lp)
        bp = lp - bp_prev * 0.72
        bp_prev = lp
        s = bp * env * gain * 2.0
        pan = pan_sweep * (p * 2.0 - 1.0)
        add_stereo(i0 + i, s * (1.0 - pan * 0.5), s * (1.0 + pan * 0.5))


def synth_click(start_s, freq=2200.0, gain=0.08, pan=0.0):
    i0 = int(start_s * SR)
    length = int(0.022 * SR)
    for i in range(length):
        t = i / SR
        env = math.exp(-t * 240.0) * (1.0 - math.exp(-t * 3200.0))
        noise = RNG.uniform(-1.0, 1.0) * 0.25 * math.exp(-t * 500.0)
        s = (math.sin(2.0 * math.pi * freq * t) * 0.75 + noise) * env * gain
        add_stereo(i0 + i, s * (1.0 - pan * 0.4), s * (1.0 + pan * 0.4))


def synth_haptic_tick(start_s, freq=380.0, gain=0.18):
    i0 = int(start_s * SR)
    length = int(0.045 * SR)
    for i in range(length):
        t = i / SR
        env = math.exp(-t * 95.0) * (1.0 - math.exp(-t * 1400.0))
        s = (math.sin(2.0 * math.pi * freq * t) + 0.35 * math.sin(2.0 * math.pi * freq * 2.2 * t)) * env * gain
        add_stereo(i0 + i, s, s)


def synth_sub_drop(start_s, gain=0.55):
    i0 = int(start_s * SR)
    length = int(0.75 * SR)
    phase = 0.0
    for i in range(length):
        t = i / SR
        f = 38.0 + 72.0 * math.exp(-t * 6.0)
        phase += 2.0 * math.pi * f / SR
        env = math.exp(-t * 4.0) * (1.0 - math.exp(-t * 300.0))
        s = soft_clip(math.sin(phase) * 1.2) * env * gain
        add_stereo(i0 + i, s, s)


def main():
    # --- 1. Chord progression (Fmaj9 -> Dm9 -> Bbmaj7 -> C6/9 vibe, crisp & luminous) ---
    # Bar boundaries: 2.0s each
    synth_pad_chord(0.98, 3.05, [53, 57, 60, 64, 67], gain=0.055, cutoff=0.05)   # Fmaj9
    synth_pad_chord(4.00, 4.00, [53, 57, 60, 64, 67], gain=0.068, cutoff=0.07)   # Fmaj9
    synth_pad_chord(8.00, 2.00, [50, 53, 57, 60, 64], gain=0.070, cutoff=0.075)  # Dm9
    synth_pad_chord(10.00, 2.00, [46, 53, 57, 62, 65], gain=0.072, cutoff=0.08)  # Bbmaj9
    synth_pad_chord(12.00, 2.00, [48, 55, 59, 62, 67], gain=0.065, cutoff=0.075) # Cmaj9sus
    # EQ Climax (14-18s)
    synth_pad_chord(14.00, 2.00, [53, 57, 60, 64, 67], gain=0.095, cutoff=0.115) # Fmaj9 wide
    synth_pad_chord(16.00, 2.00, [50, 53, 57, 60, 64], gain=0.095, cutoff=0.12)  # Dm9 wide
    # 5 3D Worlds (0.8s each from 18.0 to 22.0s)
    world_chords = [
        (18.0, [50, 57, 62, 65, 69]),  # Thar: warm Dm9
        (18.8, [52, 59, 64, 67, 71]),  # Kintsugi: golden Em9
        (19.6, [53, 60, 64, 67, 72]),  # Borealis: luminous Fmaj9
        (20.4, [55, 62, 67, 71, 74]),  # Yamuna: bright Gmaj9
        (21.2, [48, 55, 60, 64, 67]),  # Graphite: grounded C
    ]
    for ts, notes in world_chords:
        synth_pad_chord(ts, 0.90, notes, gain=0.088, cutoff=0.105)
        synth_whoosh(ts - 0.08, 0.34, gain=0.10, rise=True, pan_sweep=0.55)
        synth_pluck(ts, notes[-1] + 12, gain=0.11, pan=-0.2, decay=6.5)

    # Final resolve (22.0-24.0s)
    synth_pad_chord(22.00, 1.98, [53, 57, 60, 64, 67, 72], gain=0.092, cutoff=0.09)
    synth_sub_drop(22.00, gain=0.38)
    for idx, n in enumerate([69, 72, 76, 79, 84]):
        synth_pluck(22.02 + idx * 0.055, n, gain=0.09, pan=(idx - 2) * 0.28, decay=3.8)

    # --- 2. Bar 1 Hook Foley (0.0-2.0s): chaotic flutter -> magnetic collapse drop ---
    synth_whoosh(0.05, 0.92, gain=0.13, rise=True, pan_sweep=0.0)
    for k in range(14):
        t = 0.04 + k * 0.062
        synth_click(t, freq=900 + k * 110, gain=0.04 + k * 0.002, pan=math.sin(k * 1.7) * 0.7)
    # 1.00s Chukki 4-dot mark impact!
    synth_sub_drop(1.00, gain=0.62)
    synth_kick(1.00, gain=0.72, punch=1.15)
    synth_pluck(1.00, 72, gain=0.16, pan=-0.3, decay=4.5)
    synth_pluck(1.03, 76, gain=0.14, pan=0.3, decay=4.5)
    synth_pluck(1.06, 79, gain=0.13, pan=0.0, decay=4.0)
    synth_hat(1.50, gain=0.10, open_hat=True)

    # --- 3. Bar 2 (2.0-4.0s): 7 browser badges ascending pentatonic plucks ---
    synth_kick(2.00, gain=0.58, punch=0.85)
    synth_kick(3.00, gain=0.62, punch=0.90)
    synth_whoosh(3.55, 0.45, gain=0.12, rise=True)
    browser_notes = [65, 67, 69, 72, 74, 76, 79]  # F major pentatonic
    for idx, note in enumerate(browser_notes):
        t = 2.18 + idx * 0.125
        synth_pluck(t, note, gain=0.115, pan=(idx - 3) * 0.24, decay=10.5)
        synth_click(t, freq=2600 + idx * 140, gain=0.032, pan=(idx - 3) * 0.25)

    # --- 4. Groove & Rhythm (Bars 3-11: 4.0s to 22.0s) ---
    # 4.0s - 18.0s: crisp 120 BPM four-on-the-floor electronic groove
    for b in range(8, 44):  # beat 8 = 4.0s ... beat 43 = 21.5s
        t = b * BEAT
        is_climax = 14.0 <= t < 18.0
        is_worlds = 18.0 <= t < 22.0
        kick_g = 0.80 if is_climax else (0.52 if is_worlds else 0.68)
        synth_kick(t, gain=kick_g, punch=1.12 if is_climax else 0.95)
        # Off-beat crisp hi-hat
        if not is_worlds:
            synth_hat(t + 0.25, gain=0.135 if is_climax else 0.095, open_hat=is_climax, pan=0.22 if b % 2 == 0 else -0.22)
            # Subtle 16th ghost hat in climax
            if is_climax:
                synth_hat(t + 0.125, gain=0.055, open_hat=False, pan=-0.35)
                synth_hat(t + 0.375, gain=0.068, open_hat=False, pan=0.35)
        else:
            synth_hat(t + 0.25, gain=0.065, open_hat=False, pan=0.18 if b % 2 == 0 else -0.18)
        # Clap on beats 2 & 4 (odd beats in 0-indexed bar)
        if b % 2 == 1 and t < 21.6:
            synth_clap(t, gain=0.29 if is_climax else (0.16 if is_worlds else 0.22))

    # --- 5. Pulsing Bass Line (4.0s - 18.0s) ---
    bass_pattern = [
        (4.0, 2.0, 41), (6.0, 2.0, 41),   # F1
        (8.0, 2.0, 38),                    # D1
        (10.0, 2.0, 34),                   # Bb0
        (12.0, 2.0, 36),                   # C1
        (14.0, 2.0, 41), (16.0, 2.0, 38),  # F1 -> D1 climax
    ]
    for ts, dur, note in bass_pattern:
        steps = int(dur / 0.25)
        for s in range(steps):
            st = ts + s * 0.25
            # Sidechain duck on kick downbeats
            gain = 0.22 if (s % 2 == 0) else 0.35
            if ts >= 14.0:
                gain *= 1.18
            synth_bass(st, 0.22, note, gain=gain)

    # --- 6. Scene-Synced UI Foley ---
    # Scene 3 (4.0-8.0s): 4-finger tap ripple & zoom flight in/out
    synth_haptic_tick(4.96, freq=260, gain=0.22)
    synth_haptic_tick(5.02, freq=340, gain=0.16)
    synth_whoosh(5.00, 0.44, gain=0.18, rise=True, pan_sweep=0.2)
    synth_haptic_tick(6.48, freq=310, gain=0.18)
    synth_whoosh(6.50, 0.42, gain=0.15, rise=False, pan_sweep=-0.2)

    # Scene 4 (8.0-10.0s): Stack fan-out (Ctrl+Opt+S)
    synth_click(8.46, freq=1800, gain=0.07)
    for k in range(4):
        synth_click(8.54 + k * 0.055, freq=1200 + k * 260, gain=0.065, pan=(k - 1.5) * 0.35)
    synth_haptic_tick(8.88, freq=420, gain=0.15)

    # Scene 5 (10.0-12.0s): Split-View Pair Focus & Seam drag (50/50 -> 65/35 -> 50/50)
    synth_click(10.22, freq=1600, gain=0.08)
    synth_whoosh(10.80, 0.42, gain=0.09, rise=True, pan_sweep=0.4)
    synth_haptic_tick(11.24, freq=520, gain=0.20)  # 65/35 detent snap
    synth_whoosh(11.34, 0.38, gain=0.08, rise=False, pan_sweep=-0.4)
    synth_haptic_tick(11.74, freq=460, gain=0.19)  # 50/50 detent snap

    # Scene 6 (12.0-14.0s): Spotlight Ctrl+Opt+K typing "hampi" + filter
    synth_click(12.00, freq=1950, gain=0.09)
    for idx, ch_t in enumerate([12.22, 12.31, 12.40, 12.49, 12.58]):
        synth_click(ch_t, freq=2100 + idx * 120, gain=0.075, pan=-0.12 + idx * 0.06)
    synth_haptic_tick(12.88, freq=620, gain=0.15)  # Switch to Tabs
    synth_pluck(13.25, 79, gain=0.11, pan=0.15, decay=9.0)

    # --- 7. Sparkling Arpeggio during EQ Climax (14.0-18.0s) ---
    arp_f = [69, 72, 76, 79, 84, 79, 76, 72]
    arp_d = [65, 69, 72, 76, 81, 76, 72, 69]
    for step in range(32):  # 16 eighth notes per 2s bar = 32 steps
        t = 14.0 + step * 0.125
        seq = arp_f if t < 16.0 else arp_d
        note = seq[step % len(seq)]
        pan = math.sin(step * 0.85) * 0.52
        synth_pluck(t, note, gain=0.085 + 0.03 * (1 if step % 4 == 0 else 0), pan=pan, decay=13.5)

    # --- 8. Soft master fade out & normalize ---
    fade_len = int(0.08 * SR)
    for i in range(fade_len):
        k = (fade_len - i) / fade_len
        L[N - fade_len + i] *= k
        R[N - fade_len + i] *= k

    # Gentle master limiter (tanh) + target peak 0.88 (~ -1.1 dBFS)
    peak = 0.0
    for i in range(N):
        vl = soft_clip(L[i] * 0.92)
        vr = soft_clip(R[i] * 0.92)
        L[i] = vl
        R[i] = vr
        m = max(abs(vl), abs(vr))
        if m > peak:
            peak = m
    scale = (0.88 / peak) if peak > 1e-6 else 1.0

    os.makedirs("promo/audio", exist_ok=True)
    wav_path = "promo/audio/chukki-launch.wav"
    with wave.open(wav_path, "wb") as wf:
        wf.setnchannels(2)
        wf.setsampwidth(2)
        wf.setframerate(SR)
        frames = bytearray(N * 4)
        for i in range(N):
            sl = int(clamp(L[i] * scale) * 32767)
            sr = int(clamp(R[i] * scale) * 32767)
            struct.pack_into("<hh", frames, i * 4, sl, sr)
        wf.writeframes(frames)

    # Extract deterministic 60 fps energy envelope for EQ visualization (1440 frames)
    win = SR // FPS  # 800 samples per video frame
    bass_env = []
    high_env = []
    total_frames = int(DURATION * FPS)
    for f in range(total_frames):
        s0 = f * win
        e_tot = 0.0
        e_diff = 0.0
        prev = 0.0
        for i in range(s0, min(N, s0 + win)):
            m = (L[i] + R[i]) * 0.5 * scale
            e_tot += m * m
            d = m - prev
            e_diff += d * d
            prev = m
        rms = math.sqrt(e_tot / win)
        hi = math.sqrt(e_diff / win)
        bass_env.append(round(clamp(rms * 2.15, 0.0, 1.0), 4))
        high_env.append(round(clamp(hi * 3.8, 0.0, 1.0), 4))

    env_path = "promo/audio/beat-envelope.json"
    with open(env_path, "w") as ef:
        json.dump({"fps": FPS, "bpm": BPM, "duration": DURATION, "rms": bass_env, "hi": high_env}, ef)

    mp3_path = "promo/audio/chukki-launch.mp3"
    subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-i", wav_path, "-codec:a", "libmp3lame", "-b:a", "256k", "-ar", "48000", mp3_path],
        check=True,
    )
    os.remove(wav_path)

    print(f"Wrote {mp3_path} from {wav_path} ({DURATION:.1f}s @ {SR} Hz, peak normalized to 0.88) and {env_path} ({total_frames} frames)")


if __name__ == "__main__":
    main()
