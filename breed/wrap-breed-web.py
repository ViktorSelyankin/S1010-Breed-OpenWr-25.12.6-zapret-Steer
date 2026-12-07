#!/usr/bin/env python3
"""Package the verified uImage for the PHICOMM import path in S1010 Breed r1337."""

import argparse
import struct
from pathlib import Path

HEADER_OFFSET = 0x30000
UIMAGE_OFFSET = 0x30500  # Skip the generic nested-uImage probe at 0x30400.
FLASH_START = 0xA0000
FLASH_END = 0xF90000
ERASE_SIZE = 0x10000

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("sysupgrade", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()
payload = args.sysupgrade.read_bytes()
if not payload.startswith(b"\x27\x05\x19\x56"):
    parser.error("expected a legacy uImage at the start of sysupgrade")
erase_end = FLASH_START + ((len(payload) + ERASE_SIZE - 1) & -ERASE_SIZE)
if erase_end >= FLASH_END:
    parser.error("insufficient space in the S1010 firmware region")

header = bytearray(UIMAGE_OFFSET)
header[HEADER_OFFSET:HEADER_OFFSET + 7] = b"PHICOMM"
# This Breed importer uses an absolute end offset, strictly below the upload size.
end = UIMAGE_OFFSET + len(payload)
struct.pack_into(">I", header, HEADER_OFFSET + 0x24, end)
image = bytes(header) + payload + b"\xff"
assert image[UIMAGE_OFFSET:struct.unpack_from(">I", image, HEADER_OFFSET + 0x24)[0]] == payload
args.output.write_bytes(image)
print(f"Web upload: {len(image)} bytes. Flash payload: {len(payload)} bytes.")
print(f"Firmware erase window with 64 KiB sectors: [{FLASH_START:#x}, {erase_end:#x})")
