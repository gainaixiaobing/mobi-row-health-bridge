#!/usr/bin/env python3
"""Reference decoder for FTMS Rower Data (0x2AD1) as emitted by MB-MRH rowers.

Verified against 131 live frames captured on 2026-12-14 (see docs/protocol-notes.md).
This file is a spec fixture, not part of the app.
"""
from __future__ import annotations


def decode(frame: bytes) -> dict:
    """Decode one 2AD1 notification. Raises ValueError if the frame is malformed."""
    b = frame
    if len(b) < 2:
        raise ValueError("frame too short")

    flags = b[0] | (b[1] << 8)
    pos = 2
    out: dict[str, float | int] = {}

    def u8() -> int:
        nonlocal pos
        v = b[pos]
        pos += 1
        return v

    def u16() -> int:
        nonlocal pos
        v = b[pos] | (b[pos + 1] << 8)
        pos += 2
        return v

    def s16() -> int:
        v = u16()
        return v - 0x10000 if v > 0x7FFF else v

    def u24() -> int:
        nonlocal pos
        v = b[pos] | (b[pos + 1] << 8) | (b[pos + 2] << 16)
        pos += 3
        return v

    def skip(n: int) -> None:
        nonlocal pos
        pos += n

    if not flags & (1 << 0):
        out["cadence_spm"] = u8() / 2.0
        out["strokes"] = u16()
    if flags & (1 << 1):
        skip(1)                       # average stroke rate
    if flags & (1 << 2):
        out["distance_m"] = u24()
    if flags & (1 << 3):
        pace = u16()
        out["pace"] = pace
        out["speed_mps"] = round(500.0 / pace, 2) if pace else 0.0
    if flags & (1 << 4):
        skip(2)                       # average pace
    if flags & (1 << 5):
        out["power_w"] = s16()
    if flags & (1 << 6):
        skip(2)                       # average power
    if flags & (1 << 7):
        skip(1)                       # resistance level (u8, 0.1 unit)
    if flags & (1 << 8):
        out["kcal"] = u16()
        skip(3)                       # kcal/hour, kcal/min
    if flags & (1 << 9):
        out["heart_bpm"] = u8()
    if flags & (1 << 10):
        skip(1)                       # MET
    if flags & (1 << 11):
        out["duration_s"] = u16()
    if flags & (1 << 12):
        skip(2)                       # remaining time

    if pos != len(b):
        raise ValueError(f"layout mismatch: consumed {pos} of {len(b)} bytes")
    return out


# Four frames captured from MB-MRH-<DEVICE_SUFFIX> while rowing.
SAMPLES = [
    ("7E 0D 38 12 00 3C 40 00 00 22 01 0E 01 0E 00 12 00 03 00 39 01 05 34 26 00",
     {"cadence_spm": 28.0, "strokes": 18, "distance_m": 64, "pace": 290,
      "speed_mps": 1.72, "power_w": 14, "kcal": 3, "duration_s": 38}),
    ("7E 0D 48 18 00 3C 57 00 00 FB 00 0B 01 15 00 12 00 04 00 54 01 05 38 32 00",
     {"cadence_spm": 36.0, "strokes": 24, "distance_m": 87, "pace": 251,
      "speed_mps": 1.99, "power_w": 21, "kcal": 4, "duration_s": 50}),
    ("7E 0D 3C 1C 00 3A 6B 00 00 21 01 0E 01 0E 00 11 00 05 00 39 01 05 34 3D 00",
     {"cadence_spm": 30.0, "strokes": 28, "distance_m": 107, "pace": 289,
      "speed_mps": 1.73, "power_w": 14, "kcal": 5, "duration_s": 61}),
    ("7E 0D 00 1E 00 38 7A 00 00 00 00 11 01 00 00 11 00 06 00 2A 01 04 31 47 00",
     {"cadence_spm": 0.0, "strokes": 30, "distance_m": 122, "pace": 0,
      "speed_mps": 0.0, "power_w": 0, "kcal": 6, "duration_s": 71}),
]


def _self_test() -> None:
    for hex_frame, expected in SAMPLES:
        frame = bytes.fromhex(hex_frame)
        assert len(frame) == 25, len(frame)
        got = decode(frame)
        assert got == expected, (hex_frame, got, expected)
    print(f"ok: {len(SAMPLES)} samples")


if __name__ == "__main__":
    _self_test()