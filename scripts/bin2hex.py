#!/usr/bin/env python3
"""bin2hex.py - raw binary -> $readmemh file (one 32-bit little-endian word per line)."""
import sys


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: bin2hex.py <in.bin> <out.hex>", file=sys.stderr)
        return 2
    with open(sys.argv[1], "rb") as f:
        data = f.read()
    data += b"\x00" * (-len(data) % 4)
    with open(sys.argv[2], "w") as f:
        for i in range(0, len(data), 4):
            f.write(f"{int.from_bytes(data[i:i + 4], 'little'):08x}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
