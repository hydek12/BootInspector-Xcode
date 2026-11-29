#!/usr/bin/env python3
"""Set the Finder auto-open folder on a disposable classic HFS donor copy."""

import argparse
import struct


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("donor_copy")
    parser.add_argument("folder_id", type=int)
    args = parser.parse_args()
    if not 16 <= args.folder_id <= 0xFFFFFFFF:
        parser.error("expected a user folder catalog ID")

    block_size = 512
    with open(args.donor_copy, "r+b") as image:
        image.seek(block_size)
        entry = image.read(block_size)
        if entry[:2] != b"PM":
            parser.error("expected a 512-byte Apple partition map")
        count = struct.unpack_from(">I", entry, 4)[0]
        if not 1 <= count <= 63:
            parser.error("unexpected partition count")
        partitions = []
        for index in range(1, count + 1):
            image.seek(index * block_size)
            entry = image.read(block_size)
            if entry[:2] != b"PM":
                parser.error("invalid partition entry")
            if entry[48:80].split(b"\0", 1)[0] == b"Apple_HFS":
                partitions.append(struct.unpack_from(">II", entry, 8))
        if len(partitions) != 1:
            parser.error("expected exactly one Apple_HFS partition")
        start, length = partitions[0]
        if length < 5:
            parser.error("invalid HFS partition length")
        headers = [(start + 2) * block_size, (start + length - 2) * block_size]
        image.seek(0, 2)
        if headers[-1] + block_size > image.tell():
            parser.error("HFS partition exceeds image length")
        for offset in headers:
            image.seek(offset)
            if image.read(2) != b"BD":
                parser.error("expected classic HFS master directory blocks")
        for offset in headers:
            # Classic HFS MDB Finder info starts at byte 92. Slot 2 is the open folder.
            image.seek(offset + 92 + 2 * 4)
            image.write(struct.pack(">I", args.folder_id))


if __name__ == "__main__":
    main()
