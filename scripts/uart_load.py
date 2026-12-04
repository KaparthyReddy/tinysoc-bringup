#!/usr/bin/env python3
"""uart_load.py - send an image to the tinysoc boot ROM (BOOT_MODE 0).

Protocol (all little-endian): u32 LEN, LEN bytes of image, u32 CRC32(image).

  usage: uart_load.py <serial-port> <image.bin> [--baud 115200] [--monitor]
  e.g.   uart_load.py /dev/tty.usbserial-1234 build/fw/t_smoke.bin --monitor
"""
import argparse
import struct
import sys
import time
import zlib

try:
    import serial  # pip3 install pyserial
except ImportError:
    sys.exit("pyserial is missing: pip3 install pyserial")

MAX_IMAGE = 0xF000  # must match BOOT_MAX_IMAGE in fw/boot/bootrom.c


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("port")
    ap.add_argument("image")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--monitor", action="store_true", help="keep printing UART output until Ctrl-C")
    a = ap.parse_args()

    with open(a.image, "rb") as f:
        data = f.read()
    if not data or len(data) > MAX_IMAGE:
        sys.exit(f"image size {len(data)} is outside 1..{MAX_IMAGE} bytes")

    with serial.Serial(a.port, a.baud, timeout=0.2) as ser:
        # Wait up to 3 s for the ROM prompt; if the board is already waiting, just send.
        seen = b""
        deadline = time.time() + 3
        while time.time() < deadline and b"send LEN" not in seen:
            seen += ser.read(256)
        sys.stdout.write(seen.decode(errors="replace"))

        ser.write(struct.pack("<I", len(data)))
        ser.write(data)
        ser.write(struct.pack("<I", zlib.crc32(data) & 0xFFFFFFFF))
        ser.flush()
        print(f"[sent {len(data)} bytes, crc32=0x{zlib.crc32(data) & 0xFFFFFFFF:08x}]")

        end = None if a.monitor else time.time() + 3
        try:
            while end is None or time.time() < end:
                chunk = ser.read(256)
                if chunk:
                    sys.stdout.write(chunk.decode(errors="replace"))
                    sys.stdout.flush()
        except KeyboardInterrupt:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
