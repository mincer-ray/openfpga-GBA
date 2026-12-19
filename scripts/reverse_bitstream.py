#!/usr/bin/env python3
"""Reverse bits in each byte of an RBF file for Analogue Pocket."""
from pathlib import Path
import sys
from tempfile import NamedTemporaryFile


BIT_REVERSE = bytes(int(f'{b:08b}'[::-1], 2) for b in range(256))


def main():
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} input.rbf output.rbf_r")
        sys.exit(1)

    source, output = map(Path, sys.argv[1:])
    data = source.read_bytes()
    if not data:
        sys.exit("Refusing to package an empty bitstream")

    # A failed write must leave the last passing package usable.
    with NamedTemporaryFile(dir=output.parent, delete=False) as temp:
        staged = Path(temp.name)
        try:
            temp.write(data.translate(BIT_REVERSE))
            temp.close()
            staged.chmod(source.stat().st_mode & 0o666)
            staged.replace(output)
        finally:
            staged.unlink(missing_ok=True)

    print(f"Reversed {len(data)} bytes: {sys.argv[1]} -> {sys.argv[2]}")


if __name__ == '__main__':
    main()
