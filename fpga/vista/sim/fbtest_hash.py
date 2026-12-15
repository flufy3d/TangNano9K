"""Expected frame hashes of the Step 2 `fbtest` test pattern.

    python fbtest_hash.py [first_frame] [count]

Prints the 24-bit RGB pattern of fbtest_gen exactly as the RTL computes it and the rolling
frame hash that fb_writer sends over the serial line as "00000000 <frame> <hash>".
"""
import sys

def pattern(x, y, frame):
    if x < 25:       r, g, b = 235, 235, 235
    elif x < 50:     r, g, b = 235, 235, 30
    elif x < 75:     r, g, b = 30, 235, 235
    elif x < 100:    r, g, b = 30, 235, 30
    elif x < 125:    r, g, b = 235, 30, 235
    elif x < 150:    r, g, b = 235, 30, 30
    elif x < 175:    r, g, b = 30, 30, 235
    else:            r, g, b = 20, 20, 24
    rmp = (y >> 1) & 0xFF
    r = (r - rmp) if r > 128 else (r + rmp)
    g = (g - rmp) if g > 128 else (g + rmp)
    b = (b - rmp) if b > 128 else (b + rmp)
    bx = ((frame & 31) << 2) & 0xFF
    by = ((frame & 7) << 4) & 0xFF
    if bx <= x < bx + 16 and by <= y < by + 10:
        r = g = b = 255
    if x == 0 or x == 199 or y == 0 or y == 119:
        r = g = b = 255
    return r, g, b


def frame_hash(frame):
    h = 0
    for y in range(120):
        for x in range(200):
            for byte in pattern(x, y, frame):
                h = (h * 33 + byte + 1) & 0xFFFFFFFF
    return h


if __name__ == "__main__":
    first = int(sys.argv[1], 0) if len(sys.argv) > 1 else 0
    count = int(sys.argv[2]) if len(sys.argv) > 2 else 4
    for f in range(first, first + count):
        print(f"00000000 {f:04X} {frame_hash(f):08X}")
