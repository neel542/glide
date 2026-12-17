"""Make copies of the accent clips that sound like a Bluetooth headset in call mode, to measure speech models on.
usage: headset_sounds.py <clips dir> <refs.tsv> <out dir>   (16 kHz mono wav in, the same out, one folder per variant)"""
import sys, os, subprocess, numpy as np
from scipy.io import wavfile
from scipy.signal import fftconvolve, stft, istft, butter, sosfilt

src, refs, out = sys.argv[1:4]
R = 16000
rng = np.random.default_rng(7)

def pink(n):
    f = np.fft.rfftfreq(n, 1 / R); f[0] = f[1]
    x = np.fft.irfft(np.fft.rfft(rng.standard_normal(n)) / np.sqrt(f), n)
    return x / np.sqrt(np.mean(x ** 2))

def speech_power(x):
    fr = x[: len(x) // 320 * 320].reshape(-1, 320); p = np.mean(fr ** 2, axis=1)
    return np.mean(p[p > p.max() * 1e-3])

def room(x, snr, wet=0.25, rt60=0.35):
    t = np.arange(int(rt60 * R)) / R
    rir = rng.standard_normal(len(t)) * np.exp(-6.9 * t / rt60); rir /= np.sqrt(np.sum(rir ** 2))
    y = x + wet * fftconvolve(x, rir)[: len(x)]
    y = sosfilt(butter(2, 120, "highpass", fs=R, output="sos"), y)
    return y + pink(len(y)) * np.sqrt(speech_power(y) / 10 ** (snr / 10))

def suppress(x, alpha=2.5, floor=0.08):
    """What a headset's noise suppression does: subtracts the noise it estimates and gates weak frames, which eats soft consonants."""
    f, t, X = stft(x, R, nperseg=512, noverlap=384)
    mag = np.abs(X); e = mag.mean(axis=0)
    noise = np.median(mag[:, e <= np.quantile(e, 0.2)], axis=1, keepdims=True)
    g = np.maximum(1 - alpha * noise / np.maximum(mag, 1e-9), floor)
    g[:, e < 2.0 * noise.mean()] *= 0.15
    return istft(X * g, R, nperseg=512, noverlap=384)[1][: len(x)]

def codec(x, path):
    """Through mSBC, the codec of a wideband Bluetooth call."""
    pcm = (np.clip(x, -1, 1) * 32767).astype("<i2").tobytes()
    sbc = subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "s16le", "-ar", "16000", "-ac", "1", "-i", "-", "-c:a", "sbc", "-msbc", "true", "-f", "sbc", "-"], input=pcm, capture_output=True, check=True).stdout
    raw = subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "sbc", "-i", "-", "-f", "s16le", "-ar", "16000", "-ac", "1", "-"], input=sbc, capture_output=True, check=True).stdout
    return np.frombuffer(raw, "<i2").astype(np.float64) / 32768

def drop(x, share=0.03):
    y = x.copy(); n = len(y) // 120; i = 0
    while i < n:
        if rng.random() < share / 2:
            k = int(rng.integers(1, 4)); y[i * 120:(i + k) * 120] = 0; i += k
        i += 1
    return y

def fast(x, by=1.25):
    pcm = (np.clip(x, -1, 1) * 32767).astype("<i2").tobytes()
    raw = subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "s16le", "-ar", "16000", "-ac", "1", "-i", "-", "-af", f"atempo={by}", "-f", "s16le", "-"], input=pcm, capture_output=True, check=True).stdout
    return np.frombuffer(raw, "<i2").astype(np.float64) / 32768

variants = {
    "msbc": lambda x: codec(x, None),
    "room": lambda x: codec(room(x, 15), None),
    "quiet": lambda x: codec(room(x, 15) * 0.05, None),
    "ns": lambda x: codec(suppress(room(x, 10)), None),
    "drop": lambda x: drop(codec(room(x, 15), None)),
    "fast": lambda x: codec(room(fast(x), 15), None),
    "worst": lambda x: drop(codec(suppress(room(fast(x, 1.15), 8)) * 0.1, None)),
}
names = sorted(f for f in os.listdir(src) if f.endswith(".wav"))
for v, fn in variants.items():
    os.makedirs(f"{out}/{v}/clips", exist_ok=True)
    open(f"{out}/{v}/refs.tsv", "w").write(open(refs).read())
    for n in names:
        r, x = wavfile.read(f"{src}/{n}"); assert r == R and x.ndim == 1
        x = x.astype(np.float64) / 32768
        x = x / max(np.max(np.abs(x)), 1e-6) * 0.5  # every clip starts at the same level, so "quiet" means the same for all
        y = fn(x)
        wavfile.write(f"{out}/{v}/clips/{n}", R, (np.clip(y, -1, 1) * 32767).astype(np.int16))
    print(v, len(names), "clips")
