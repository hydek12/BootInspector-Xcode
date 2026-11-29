#!/usr/bin/env python3
"""Apply a BootInspector media selection to a disposable copy of the Quadra donor."""

import argparse
import csv
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def label(value):
    return value.replace(":", "-").encode("mac_roman", errors="replace")[:31]


def classic_hfs_volume(image):
    with image.open("rb") as source:
        source.seek(1024)
        header = source.read(126)
    return (len(header) == 126 and header[:2] == b"BD"
            and header[124:126] not in (b"H+", b"HX"))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("stager", type=Path)
    p.add_argument("prepared_media", type=Path)
    p.add_argument("donor", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--include-donor-installer", action="store_true")
    p.add_argument("--inline-budget-mib", type=int, default=120,
                   help="budget for directly staged single-volume HFS installers")
    args = p.parse_args()
    if args.output.exists() or args.inline_budget_mib < 0:
        p.error("choose a new output path and a nonnegative inline budget")

    root = args.prepared_media.resolve()
    command = [os.fsencode(args.stager.resolve())]
    entries = []
    budget = args.inline_budget_mib * 1024 * 1024
    with (root / "Installer Selection.tsv").open(encoding="utf-8", newline="") as manifest:
        for row in csv.DictReader(manifest, delimiter="\t"):
            if not row["Language"]:
                continue
            media = (root / row["Media folder"]).resolve()
            if not media.is_relative_to(root) or not media.is_dir():
                p.error(f"Invalid media folder {media}")
            files = [image for image in media.rglob("*") if image.is_file() and not image.is_symlink()]
            source = b"external"
            if len(files) == 1:
                image = files[0]
                size = image.stat().st_size
                if 2_000_000 < size <= budget and classic_hfs_volume(image):
                    source = os.fsencode(image)
                    budget -= size
            entries.extend([label(row["Release"]), label(row["Language"]), source])
    if args.include_donor_installer:
        entries.extend([b"Mac OS 8.1", b"US English", b"donor"])
    if not entries:
        p.error("the selection contains no installers")

    with tempfile.TemporaryDirectory(dir=args.output.parent) as temp:
        copy = Path(temp) / "donor.iso"
        shutil.copyfile(args.donor, copy)
        catalog_id = subprocess.check_output(command + [os.fsencode(copy)] + entries, text=True).strip()
        helper = Path(__file__).with_name("set-classic-open-folder.py")
        subprocess.run(["python3", helper, copy, catalog_id], check=True)
        os.link(copy, args.output)


if __name__ == "__main__":
    main()
