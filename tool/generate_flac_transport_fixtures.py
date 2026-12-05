"""Generate original, deterministic large 16/24-bit FLAC fixtures for QA.

Requires numpy and soundfile (test tools only, not app dependencies).
Usage: python tool/generate_flac_transport_fixtures.py <output-directory>
"""

import sys
from pathlib import Path

import numpy as np
import soundfile as sf


def main():
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(20261204)
    for name, bits, rate, duration in [
        ("16", 16, 44100, 220),
        ("24", 24, 96000, 80),
        ("24-192", 24, 192000, 16),
    ]:
        path = output / f"{name}.flac"
        with sf.SoundFile(
            path, mode="w", samplerate=rate, channels=2,
            format="FLAC", subtype=f"PCM_{bits}",
        ) as file:
            for _ in range(duration):
                samples = rng.integers(
                    -(1 << 30), 1 << 30, size=(rate, 2), dtype=np.int32,
                )
                file.write(samples)
        print(path, path.stat().st_size, sf.info(path))


if __name__ == "__main__":
    main()
