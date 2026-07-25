#!/usr/bin/env python3
"""bin2hex.py - convert a raw binary image to $readmemh hex format.

Usage:
    python3 bin2hex.py input.bin output.hex

The input is zero-padded up to a multiple of 4 bytes, then every group of
4 bytes is packed little-endian into one 32-bit word:

    word = b[0] | b[1]<<8 | b[2]<<16 | b[3]<<24

Each word is written as one 8-hex-digit line. Line 0 lands at address 0 of
a 32-bit-wide memory, which is exactly what the SoC's boot_rom.sv /
bram_ram.sv expect from $readmemh (RISC-V is little-endian).

Pure standard library; works on Windows and Linux.
"""

import sys


def bin_to_hex_words(data: bytes) -> list:
    pad = (-len(data)) % 4
    if pad:
        data = data + b"\x00" * pad
    words = []
    for off in range(0, len(data), 4):
        words.append(int.from_bytes(data[off:off + 4], "little"))
    return words


def main(argv) -> int:
    if len(argv) != 3:
        sys.stderr.write(__doc__)
        return 2

    in_path, out_path = argv[1], argv[2]

    try:
        with open(in_path, "rb") as f:
            data = f.read()
    except OSError as e:
        sys.stderr.write("bin2hex: cannot read %s: %s\n" % (in_path, e))
        return 1

    words = bin_to_hex_words(data)

    try:
        with open(out_path, "w", newline="\n") as f:
            for w in words:
                f.write("%08x\n" % w)
    except OSError as e:
        sys.stderr.write("bin2hex: cannot write %s: %s\n" % (out_path, e))
        return 1

    print("bin2hex: %s -> %s (%d bytes -> %d words)"
          % (in_path, out_path, len(data), len(words)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
