#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
#
# mkdtimg - Create device tree (dt.img / dts.img) and device tree overlay
#           (dtbo.img) images from a kernel-generated config file.
#
# The config file format matches what the kernel's
# scripts/drvgen/drvgen.mk generates (dtbimg.cfg / dtboimg.cfg):
#
#     /abs/path/to/file.dtb
#      id=0
#
# Image format (little-endian, all uint32):
#
#   header (32 bytes):
#     magic             : 0xD7B7AB1E
#     total_size        : size of entire image in bytes
#     header_size       : 32
#     dt_entry_size     : 32
#     dt_entry_count    : number of entries
#     dt_entries_offset : 32 (offset of first entry from image start)
#     page_size         : 0
#     version           : 0
#
#   each entry (32 bytes):
#     dt_size   : size of the DTB blob in bytes
#     dt_offset : offset of the DTB blob from image start
#     id        : entry id (from config)
#     custom    : 0
#     reserved  : 16 zero bytes
#
#   then the DTB blobs concatenated in entry order.

import os
import struct
import sys

MAGIC = 0xD7B7AB1E
HEADER_SIZE = 32
ENTRY_SIZE = 32


def parse_config(path):
    """Parse a dtbimg.cfg/dtboimg.cfg into a list of (dtb_path, id) tuples."""
    entries = []
    with open(path, "r") as f:
        lines = [line.rstrip("\n") for line in f]

    i = 0
    while i < len(lines):
        line = lines[i].strip()
        i += 1
        if not line or line.startswith("#"):
            continue
        dtb_path = line
        entry_id = 0
        # The id may appear on the next line (kernel format) or inline.
        if i < len(lines):
            nxt = lines[i].strip()
            if nxt.startswith("id="):
                entry_id = int(nxt.split("=", 1)[1], 0)
                i += 1
        entries.append((dtb_path, entry_id))

    return entries


def build_image(entries, out_path):
    """Build a dt/dtbo image and write it to out_path."""
    dtbs = []
    for dtb_path, entry_id in entries:
        if not os.path.isfile(dtb_path):
            sys.stderr.write(f"mkdtimg: DTB file not found: {dtb_path}\n")
            sys.exit(1)
        with open(dtb_path, "rb") as f:
            dtb_data = f.read()
        dtbs.append((dtb_data, entry_id))

    # Header + entry table come first, then DTB payloads.
    entry_table_size = ENTRY_SIZE * len(dtbs)
    offset = HEADER_SIZE + entry_table_size

    entry_blobs = bytearray()
    for dtb_data, entry_id in dtbs:
        entry_blobs += struct.pack("<IIII", len(dtb_data), offset, entry_id, 0)
        entry_blobs += b"\x00" * 16  # reserved
        offset += len(dtb_data)

    total_size = offset

    header = struct.pack(
        "<IIIIIIII",
        MAGIC,
        total_size,
        HEADER_SIZE,
        ENTRY_SIZE,
        len(dtbs),
        HEADER_SIZE,  # dt_entries_offset
        0,  # page_size
        0,  # version
    )

    with open(out_path, "wb") as f:
        f.write(header)
        f.write(entry_blobs)
        for dtb_data, _ in dtbs:
            f.write(dtb_data)

    print(f"mkdtimg: {out_path} ({total_size} bytes, {len(dtbs)} entr{'y' if len(dtbs) == 1 else 'ies'})")


def main(argv):
    if len(argv) != 4:
        sys.stderr.write(
            f"Usage: {argv[0]} <dt|dtbo> <output.img> <config.cfg>\n"
        )
        return 2

    mode = argv[1]
    out_path = argv[2]
    config_path = argv[3]

    if mode not in ("dt", "dtbo"):
        sys.stderr.write(f"mkdtimg: unknown mode '{mode}' (expected 'dt' or 'dtbo')\n")
        return 2

    if not os.path.isfile(config_path):
        sys.stderr.write(f"mkdtimg: config file not found: {config_path}\n")
        return 1

    entries = parse_config(config_path)
    if not entries:
        sys.stderr.write("mkdtimg: no entries found in config file\n")
        return 1

    # Both dt and dtbo use the same on-disk layout; mode is kept for clarity
    # and future per-mode options. The magic value is identical.
    build_image(entries, out_path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
