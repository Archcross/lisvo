"""Time-preserving speech gain for short 16 kHz mono clips."""
import numpy as np

RATE = 16000
FRAME = 320


def boost(x):
    """Attenuate rumble and lift quieter speech by up to 12 dB above the noise floor."""
    if len(x) < 7 * FRAME:
        return x.astype(np.float32)
    f = np.fft.rfftfreq(len(x), 1 / RATE)
    y = np.fft.irfft(np.fft.rfft(x) * (f * f / (f * f + 90**2)), len(x))
    blocks = np.pad(y, (0, -len(y) % FRAME)).reshape(-1, FRAME)
    rms = np.sqrt((blocks**2).mean(axis=1))
    env = np.sqrt(np.convolve(rms**2, np.ones(7) / 7, "same"))
    target = np.percentile(env, 90)
    gain = np.clip((target / np.maximum(0.001, env))**0.68, 1, 4)
    gain = 1 + (gain - 1) * np.clip((env - 0.0007) / 0.002, 0, 1)
    curve = np.interp(np.arange(len(y)) / FRAME, np.arange(len(gain)) + 0.5, gain)
    return (y * curve).astype(np.float32)
