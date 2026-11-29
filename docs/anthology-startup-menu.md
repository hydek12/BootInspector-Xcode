# Mac OS Anthology Disk 1 startup chooser

The rebuilt disc boots Mac OS 8.1 and opens **Choose Mac OS Version** in Finder. Open a version and then a language folder. Use the named installer document or launcher.

| Version | Language | Open |
| --- | --- | --- |
| System 7.5.3 | US English | Install System Software |
| System 7.5.3 | French | Installation Système |
| Mac OS 8.1 | US English | Install Mac OS 8.1 |

The menus use English labels. Installer text comes from the selected installer. Other releases and languages remain in the source ISO 9660 and UDF archive. They need separate packaging and launch checks before adding them to the chooser.

## Rebuild locally

Use an untouched Mac OS Anthology Disk 1 (1999) image and the boot-tested Mac OS 8.1 Quadra HFS donor described in the app README. Use a UDF reader to extract these two files to local paths. Both are raw HFS images.

- `/Releases/7.5.3/US-US English/006-0299.img`
- `/Releases/7.5.3/F-French/F006-0197.img`

Build hfsutils 3.2.6 separately and set `LIBHFS` to its built libhfs directory, containing `hfs.h` and `libhfs.a`. Set `DONOR`, `DONOR_COPY`, `EN_IMAGE` and `FR_IMAGE` to the local paths. Use a fresh output path for the copy.

```sh
cp -n "$DONOR" "$DONOR_COPY"
chmod u+w "$DONOR_COPY"
cc -O2 -I "$LIBHFS" scripts/stage-classic-installer-menu.c \
  "$LIBHFS/libhfs.a" -o /tmp/stage-classic-installer-menu
menu_id=$(/tmp/stage-classic-installer-menu "$DONOR_COPY" "$EN_IMAGE" "$FR_IMAGE")
python3 scripts/set-classic-open-folder.py "$DONOR_COPY" "$menu_id"
```

The staging tool copies the installer data and resource forks and preserves Finder type, creator and flags. It frees space by removing the optional CD Extras folder from the disposable donor copy. The Python helper updates the Finder auto-open directory in both HFS master directory blocks. Open the original anthology in BootInspector, choose **Build Bootable Hybrid Copy**, and supply the staged donor copy. Save the result at a new path.

## UTM verification

A cold boot in the **classic mac OS boot test** Quadra 800 VM opened the chooser automatically. Both System 7.5.3 install documents reached their welcome and destination screens. Mac OS 8.1 reached its welcome screen. The VM used a read-only optical image and no installation was started. The original anthology's SHA-256 remained `9fb87983adad19bf0b31a259cb0dde086949b506a488ff5595f439fe1bcce182`.
