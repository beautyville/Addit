#!/usr/bin/env python3
"""A short song for each example album, so Addit will add them.

Addit only takes a folder as an album if it has audio in it, so each album
gets one title track: ~40 s of pad, arpeggio, bass and drums, in a key, tempo
and progression of its own (by album index), so no two sound alike on camera.
Tagged with title, artist and album. Writes songs/song-NN.m4a, in
`albums.json` order; `upload.py --songs` puts them in the folders.

Needs numpy and ffmpeg. Development only; nothing here ships.
"""
import json, os, subprocess, sys, tempfile, wave
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
RATE = 44100
BARS = 16

PROGRESSIONS = [
    [[0, 4, 7], [7, 11, 14], [9, 12, 16], [5, 9, 12]],    # I V vi IV
    [[9, 12, 16], [5, 9, 12], [0, 4, 7], [7, 11, 14]],    # vi IV I V
    [[0, 3, 7], [8, 12, 15], [3, 7, 10], [10, 14, 17]],   # i VI III VII
    [[0, 4, 7], [4, 7, 11], [5, 9, 12], [5, 8, 12]],      # I iii IV iv
]


def hz(semitones_from_a2):
    return 110.0 * 2 ** (semitones_from_a2 / 12)


def envelope(n, attack, release):
    env = np.ones(n)
    a, r = min(n, int(attack * RATE)), min(n, int(release * RATE))
    if a:
        env[:a] = np.linspace(0, 1, a)
    if r:
        env[-r:] *= np.linspace(1, 0, r)
    return env


def song(i):
    rng = np.random.default_rng(i)
    key = (i * 7) % 12 - 3                     # roots between F#2 and F3
    bpm = 82 + (i * 11) % 34
    prog = PROGRESSIONS[i % len(PROGRESSIONS)]
    beat = 60 / bpm
    bar = 4 * beat
    total = int(BARS * bar * RATE) + int(2.5 * RATE)
    out = np.zeros(total)

    def add(start, signal):
        s = int(start * RATE)
        e = min(total, s + len(signal))
        out[s:e] += signal[: e - s]

    for b in range(BARS):
        chord = prog[(b // 2) % 4]
        t0 = b * bar
        # Pad: a little detuned, three harmonics, slow swell, held two bars.
        if b % 2 == 0:
            n = int(2 * bar * RATE)
            t = np.arange(n) / RATE
            pad = np.zeros(n)
            for st in chord:
                f = hz(key + st + 12)
                for d in (-0.08, 0.08):
                    ff = f * 2 ** (d / 12)
                    pad += np.sin(2 * np.pi * ff * t) + 0.3 * np.sin(4 * np.pi * ff * t) + 0.1 * np.sin(6 * np.pi * ff * t)
            add(t0, 0.035 * pad * envelope(n, 0.9 * bar, 0.6 * bar))
        # Bass on 1 and 3.
        for k in (0, 2):
            n = int(1.8 * beat * RATE)
            t = np.arange(n) / RATE
            f = hz(key + chord[0] - 12)
            add(t0 + k * beat, 0.32 * np.sin(2 * np.pi * f * t) * np.exp(-t * 2.2) * envelope(n, 0.01, 0.1))
        # Arpeggio from bar 3: eighths up and down the chord, an octave up.
        if b >= 2:
            notes = chord + [chord[0] + 12, chord[2], chord[1]] + chord[:2]
            for k, st in enumerate(notes):
                n = int(beat * 1.5 * RATE)
                t = np.arange(n) / RATE
                f = hz(key + st + 24)
                pluck = (np.sin(2 * np.pi * f * t) + 0.25 * np.sin(4 * np.pi * f * t)) * np.exp(-t * 6)
                add(t0 + k * beat / 2, 0.11 * (0.8 + 0.4 * rng.random()) * pluck * envelope(n, 0.004, 0.05))
        # Drums from bar 5: kick on the beat, hats on the off-beat, snare on 2 and 4.
        if 4 <= b < BARS - 1:
            for k in range(4):
                n = int(0.35 * RATE)
                t = np.arange(n) / RATE
                sweep = 2 * np.pi * np.cumsum(48 + 110 * np.exp(-t * 30)) / RATE
                add(t0 + k * beat, 0.55 * np.sin(sweep) * np.exp(-t * 9))
                hn = int(0.06 * RATE)
                hat = rng.standard_normal(hn) * np.exp(-np.arange(hn) / RATE * 70)
                add(t0 + (k + 0.5) * beat, 0.05 * np.diff(hat, prepend=0))
                if b >= 8 and k in (1, 3):
                    sn = int(0.2 * RATE)
                    ts = np.arange(sn) / RATE
                    snare = (0.6 * rng.standard_normal(sn) + np.sin(2 * np.pi * 190 * ts)) * np.exp(-ts * 18)
                    add(t0 + k * beat, 0.16 * snare)

    out *= envelope(total, 1.5, 3.0)
    out = np.tanh(1.4 * out)
    out *= 0.89 / max(1e-9, np.abs(out).max())
    # A touch of width: the arp and pad drift a sample apart between sides.
    left, right = out, np.roll(out, 9)
    return np.stack([left, right], axis=1)


def main():
    albums = json.load(open(os.path.join(HERE, "albums.json")))
    os.makedirs(os.path.join(HERE, "songs"), exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        for i, album in enumerate(albums):
            pcm = (song(i) * 32767).astype("<i2")
            wav = os.path.join(tmp, "s.wav")
            with wave.open(wav, "wb") as w:
                w.setnchannels(2)
                w.setsampwidth(2)
                w.setframerate(RATE)
                w.writeframes(pcm.tobytes())
            dest = os.path.join(HERE, "songs", f"song-{i:02d}.m4a")
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", wav, "-c:a", "aac", "-b:a", "160k",
                            "-metadata", f"title={album['title']}", "-metadata", f"artist={album['artist']}",
                            "-metadata", f"album={album['title']}", "-metadata", "track=1",
                            dest], check=True)
            print(f"  {i + 1:2d}/{len(albums)}  {album['title']}", file=sys.stderr)


if __name__ == "__main__":
    main()
