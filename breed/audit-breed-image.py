#!/usr/bin/env python3
"""Check the S1010 Breed uImage and locate the SquashFS for inspection."""
import struct
import sys
import zlib
from pathlib import Path

ERASE_BLOCK = 0x10000
FIRMWARE_SIZE = 0xEF0000
UIMAGE = struct.Struct(">7I4B32s")


def require(ok, message):
    if not ok:
        raise SystemExit(message)


data = Path(sys.argv[1]).read_bytes()
require(UIMAGE.size <= len(data) <= FIRMWARE_SIZE - ERASE_BLOCK,
        "Image exceeds the firmware window with one erase block reserved for overlay")
magic, header_crc, _, size, load, entry, data_crc, os, arch, kind, compression, _ = (
    UIMAGE.unpack_from(data)
)
require(magic == 0x27051956 and (os, arch, kind, compression) == (5, 5, 2, 3),
        "Expected a legacy MIPS Linux LZMA kernel at image offset zero")
require(load == entry == 0x80000000, "Unexpected kernel load or entry address")
header = data[:4] + bytes(4) + data[8:UIMAGE.size]
require(zlib.crc32(header) == header_crc, "Invalid uImage header CRC")
end = UIMAGE.size + size
require(end <= len(data) and zlib.crc32(data[UIMAGE.size:end]) == data_crc,
        "Invalid uImage payload CRC")
rootfs = (end + ERASE_BLOCK - 1) & -ERASE_BLOCK
require(rootfs + 96 <= len(data) and data[rootfs:rootfs + 4] == b"hsqs",
        "Expected SquashFS at the first erase boundary after the kernel")
used = struct.unpack_from("<Q", data, rootfs + 40)[0]
require(96 <= used <= len(data) - rootfs, "SquashFS exceeds the firmware image")
print(rootfs)
