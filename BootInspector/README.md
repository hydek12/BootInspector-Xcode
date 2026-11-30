# BootInspector

BootInspector is a macOS utility for inspecting disc images before mounting them in QEMU, UTM, or a console emulator. It reads classic Mac OS boot metadata, identifies PlayStation and Sega Saturn discs, and can save a portable CUE with WAV audio or build a verified CHD. Inspection is read-only. Conversion and repair create separate output files.

## Quick start

1. Install the signed build using the [installation guide](../README.md#install-the-apple-silicon-build), or build and run `BootInspector.xcodeproj` in Xcode using the **BootInspector** scheme.
2. Drop an image into the window or click **Open Image**. For an ambiguous extension such as ISO, BIN, or IMG, choose **Mac OS**, **PlayStation**, or **Sega Saturn** according to the disc. BootInspector uses signatures and boot metadata to select the inspection mode. Drop files or a folder, or select multiple items in Open Image, to scan the selection and choose a report in the main window.
3. If companion files are unreadable, use **Grant Track Folder Access** to authorize their folder. For playlists, use **Grant Playlist Folder Access**.

## Feature list

| Area | Features |
|---|---|
| Classic Mac OS | Inspect Driver Descriptor Maps, ISO 9660 volume IDs, and Apple Partition Maps with 512- or 2,048-byte entries. Show partition names, types, offsets, and sizes. Read the blessed System Folder ID on HFS, HFS+, and HFSX. Check the classic 68k startup path and the PowerPC startup path. Suggest an OpenBIOS boot command when a blessed partition has verified PowerPC boot catalog entries. |
| Classic Mac recovery | Repair missing or stale HFS+ blessings on separate images, including HFS-wrapped volumes. Recover an unwrapped HFS+ startup system as an HFS Standard optical image using a compatible donor. Build a hybrid copy of supported ISO 9660/UDF discs. |
| Mac OS Anthology | Browse 1999, 2000, and 2001 editions by release and language. Prepare installer media or build a bootable optical copy using a donor, with recognized updates available as an option. |
| PlayStation | Read ISO 9660, SYSTEM.CNF, and the PS-X EXE header. Report the normalized game serial, boot path, executable validation, and region evidence from the boot serial and license area. Flag conflicting region evidence and show SBI or SUB companions where accessible. |
| Sega Saturn | Identify the Saturn boot header in the first data sector. Show the disc title, product code, version, release date, disc number, and region codes. Flag CUE tracks using MP3 audio for Beetle Saturn or chdman. |
| Track inspection | Show backing files, track modes, sector sizes, known starts and lengths, and pregaps. Calculate optional SHA-1 hashes for tracks with known stored boundaries. Verify EDC and ECC on supported raw data sectors and report mismatches and unchecked cases. |
| BIOS tools | Show regional PlayStation BIOS examples and match known firmware by SHA-256 from a user-selected folder. Choose Beetle PSX / HW to verify the expected regional SCPH-5500, SCPH-5501 or SCPH-5502 dump, or PSXONPSP660 with Override BIOS enabled. The exact SCPH-5552 profile remains available for PAL Alundra Recompiled, serial SLES-01135. |
| CUE tools | Preview a repair for a missing PlayStation BIN and save a separate CUE. Decode MP3 audio to CD-quality PCM WAV, rewrite the FILE references, and export the CUE and its companion tracks together. Optionally build and verify a CHD. |
| Library and playlists | Open individual discs from local M3U or M3U8 playlists and flag missing entries. Recursively scan a folder, group descriptors with their companion files, and export results as CSV or JSON. |

## Classic Mac catalog and repair

Standalone HFS, HFS+, and HFSX volumes are visible even when they have no partition map. On HFS Standard volumes the 68k check looks for classic boot blocks that name System and Finder and for matching files in the blessed folder. The PowerPC tbxi profile checks the catalog for System, Finder, and a tbxi boot file. It covers HFS, HFS+, HFSX, and HFS-wrapped HFS+ and reports catalog layouts requiring extents overflow records as unverified. For a missing or stale blessing on clean, non-journaled HFS+ with matching volume headers, **Preview Blessing Repair** checks candidate folders and startup-file metadata. **Save Repaired Image** writes the startup folder IDs to both volume headers of a separate copy and verifies the resulting catalog metadata. The repair also supports HFS+ inside an HFS wrapper, preserving the wrapper and its boot blocks. The preview reports a missing classic boot block signature. Cold-boot the saved image in a compatible Mac or UTM profile to verify startup.

### Recover an unwrapped HFS+ startup CD

Inspect the HFS+ image and choose **Recover as HFS Standard CD** when BootInspector finds a classic PowerPC System Folder. Choose a boot-tested HFS Standard optical donor for the same Mac OS release, then save to a new filename. If prompted, grant access to the System Folder on the temporary read-only mount. BootInspector copies the donor, replaces its System Folder with the one from the HFS+ source, and preserves the donor’s optical drivers and other contents. Cold-boot the exported ISO as CD/DVD media in UTM. This workflow recovers the startup system. Use the original source to access other HFS+ files.

## PlayStation catalogs and LibCrypt

Use **Catalogs** to load a locally supplied DuckStation GameDB YAML or a Redump-compatible Logiqx DAT. The GameDB identifies titles and known LibCrypt flags by serial. **Calculate Track SHA-1** compares individual discs against ordered DAT track sizes and hashes, including native CD CHD tracks with comparable boundaries. **Scan Library** can compare eligible tracks automatically and includes catalog results in CSV and JSON. SBI structure is validated separately from declared SUB or CHD subchannel presence. SBI structural validation does not verify that the Q-channel records match the original disc.

## Image formats

| Input | What BootInspector can read |
|---|---|
| Mac OS ISO, IMG, TOAST, CDR | Raw disc structure, Apple Partition Maps, and standalone HFS-family volumes. Filesystem recognition and the 68k and PowerPC startup checks are reported separately. Compressed DMG and NDIF containers may need conversion first. |
| CUE/BIN, BIN, IMG, ISO, raw MDF | Console boot and track information. Standalone data images omit companion tracks and layout information from a CUE. Recognized raw layouts include 2,352-byte sectors and 2,448-byte sectors with subchannel data. |
| CloneCD CCD/IMG/SUB | Data sectors, audio track boundaries, and SUB presence. Data marked scrambled is descrambled for boot and sector integrity checks. SHA-1 reports the stored bytes. |
| CHD v5 | CD track metadata. Read boot data directly with bundled libchdr, or choose **Inspect With chdman** for the extraction fallback. The batch scanner uses the native decoder when available. |
| TOC, NRG, GDI | Inspect by temporary conversion when the selected chdman supports the layout. |
| ECM | Reconstruct raw sectors temporarily and validate the ECM checksum before inspection. |
| M3U / M3U8 | Inspect local playlist members individually. |
| MDS/MDF | Direct inspection for single-session version 1 CDs with one MDF file per track. Reports explicit track byte offsets, lengths, and pregaps, and reads supported data sectors for boot inspection. |
| PBP | Direct boot inspection for unencrypted single-disc PlayStation EBOOT images with raw or deflated blocks. |
| CSO, ZSO | Direct inspection of version 1 compressed ISO files with 2,048-byte blocks. |
| ISZ | Single-file, unencrypted version 1 images with 2,048-byte sectors. Supports stored, zero, zlib and bzip2 chunks. Convert encrypted or split images to ISO first. |
| DAX | Versions 0 and 1 with zlib or stored frames and 2,048-byte sectors. |

## Convert CUE audio or export a CHD

1. Open the CUE in **PlayStation** or **Sega Saturn** mode and grant access to its track folder if prompted by the report.
2. Choose **Convert MP3 Tracks to WAV** for a rewritten CUE and WAV tracks, or **Export Verified CHD** to also build and verify a CHD. MP3 conversion uses FFmpeg and CHD export uses MAME chdman. The app uses bundled tools when present and offers a tool picker otherwise.
3. Choose an output parent folder. BootInspector saves a new **Converted** folder with the rewritten CUE, copied data and other track files, decoded WAV files, and the CHD when requested. Use **Show Converted Disc in Finder** to locate the result.

The converter keeps the original input files and preserves CUE track order, index, pregap, and postgap directives. WAV output is 44.1 kHz, 16-bit stereo PCM. MP3 decoding retains the quality of the available MP3 audio. CHD export runs chdman verification before publishing the output folder.

## Build and optional tools

- The checked-in Xcode project targets macOS 27.2. Use an Xcode installation with the corresponding macOS SDK and select the **BootInspector** scheme.
- Standard Mac OS, PlayStation, and Saturn inspection uses the app alone.
- For a sandboxed build with conversion enabled, run `sh BootInspector/bundle-disc-tools.sh /path/to/BootInspector.app /path/to/ffmpeg /path/to/chdman` from the repository root after building and signing the app. Supply tools for the app architecture with self-contained dependencies or include their matching, signed libraries at the expected loader paths. The script embeds and signs the helpers with sandbox inheritance and re-signs the app. Pass a signing identity as the fourth argument if needed. A sandbox can block executables selected outside the bundle.
- For native CHD boot reads, build a fresh app and run `sh BootInspector/bundle-libchdr.sh /path/to/BootInspector.app` from the repository root. The script requires CMake and the Xcode command-line tools, builds the pinned libchdr revision for the app architectures, and embeds the dylib and its licenses. It signs ad hoc by default and accepts a signing identity as its second argument.

- For Anthology optical export and HFS Standard optical recovery, bundle the current HFS staging helper with `sh scripts/bundle-classic-hfs-stager.sh /path/to/BootInspector.app /path/to/hfsutils-3.2.6.tar.gz`. Use the checksum-pinned source archive from the release’s corresponding-source package.

Boot metadata, sector integrity, and CHD verification describe image structure. Emulator boot and gameplay tests are separate checks. Use the BIOS required by the selected emulator or recompilation.

## Bundled helper licensing

BootInspector uses the MIT license. Bundled disc tools keep their own licenses. The audited Apple Silicon package includes the exact corresponding source archives and build recipes alongside the app, with notices inside the app under `Contents/Resources/ThirdPartyLicenses`. Its FFmpeg helper comes from the official FFmpeg 9.0 source and uses the LGPL audio-only configuration. Its chdman comes from the verified Homebrew 0.289 bottle. See the [disc tools audit](../docs/disc-tools-release.md) for exact components, provenance, and redistribution details.

## Verified workflows

- **Sega Saturn and Batocera.** BootInspector's audited helpers rebuilt the Japanese Castlevania CUE as a two-track CHD. The original data track matched byte for byte, and chdman verified the CHD. On Batocera 44u2v, RetroArch Kronos 2.7.0 reached the **Press Start** screen. The original CUE, ISO, and MP3 and the previous WAV and CHD kept their pre-test checksums. Test CHD SHA-256 `2a26ab2034db748a21630289e4a764084e8b1afdeaebbc4fc9b4aed7ec247424`.
- **PlayStation.** The clean Japanese Ultima Underworld Rev 1 CUE retained its verified PS-X EXE boot entry, `SLPS-00742` serial, Japan region, and four-track layout.
- **Mac OS.** A wrapped HFS+ IDE drive with a repaired blessing cold-booted to Mac OS 9.2.2 Finder in UTM. The packaged v1.4.2 candidate exported an HFS Standard recovery ISO from the unwrapped HFS+ fixture and a Mac OS 9.1 optical donor. The ISO cold-booted to Finder as CD/DVD media in a UTM mac99 VM with a blank hard disk.

## Project information

[Agent and release rules](../AGENTS.md) · [MIT license](LICENSE)

### Verify LibCrypt with a local reference disc

Use a known clean disc dump with a verified serial and a trusted, matching SBI beside it. Set the variables below to run the opt-in check against the official DuckStation GameDB. Use `unprotected` for a negative control. The check performs the same image and catalog inspection as the app, and checks the protected result with and without the sidecar. The reference dump and SBI stay local. If macOS limits access to Downloads or removable media, run the test against a temporary copy of the disc and its companions.

```sh
TEST_RUNNER_BOOTINSPECTOR_LIBCRYPT_DISC=/path/to/disc.cue \
TEST_RUNNER_BOOTINSPECTOR_LIBCRYPT_GAMEDB=/path/to/gamedb.yaml \
TEST_RUNNER_BOOTINSPECTOR_LIBCRYPT_SERIAL=SCES-02835 \
TEST_RUNNER_BOOTINSPECTOR_LIBCRYPT_EXPECTED=protected \
xcodebuild -project BootInspector.xcodeproj -scheme BootInspector \
  -destination 'platform=macOS' -only-testing:BootInspectorTests/LibCryptDiscTests test
```

### Build a bootable hybrid copy

Open a supported ISO 9660/UDF data disc in **Mac OS** mode, then choose **Build Bootable Hybrid Copy**. Supply a classic HFS optical image already tested on the target Mac, such as the locally rebuilt Mac OS 8.1 Quadra disc, and choose an output folder. BootInspector writes a separate ISO with an early Apple optical driver and HFS startup volume. It relocates the physical UDF partition and updates ISO file extents while retaining the original file bytes.

This writer targets the tested single-primary-volume ISO 9660 bridge with one physical UDF Type 1 partition, matching UDF descriptor sequences, and an unused ISO system area. It rejects layouts that need other relocation rules, including supplementary ISO namespaces and extra UDF anchors. Choose a fresh output name and test on the intended emulator or machine. The app uses the donor supplied by the user and ships no Apple disc data.

The local acceptance fixture is the unchanged Mac OS Anthology Disk 1 (1999) image. Verify the original and output with independent ISO 9660 and UDF readers, compare the file inventories and contents, and cold-boot the output in UTM's Quadra 800 profile. Keep the original and donor local.

See the [Anthology startup chooser](../docs/anthology-startup-menu.md) for the local recipe and the verified version and language choices.

For the opt-in Xcode fixture check, set `TEST_RUNNER_BOOTINSPECTOR_HYBRID_SOURCE`, `TEST_RUNNER_BOOTINSPECTOR_HYBRID_DONOR`, and `TEST_RUNNER_BOOTINSPECTOR_HYBRID_EXPECTED_SHA256` before running the unit tests. Use temporary paths readable by the test runner. With the anthology SHA-256 `9fb87983adad19bf0b31a259cb0dde086949b506a488ff5595f439fe1bcce182` and Mac OS 8.1 donor SHA-256 `968944b2ac0053faac529f8a6e8c72312a4f6bdbeb5187c6309ce71c60a9eb64`, the verified output SHA-256 is `2ba4b31debaa3b2cf6b198fc10bcf17ebb7495ec0180e0c44003b754f608d357`. The host can read both data namespaces. The Quadra boot check verifies the HFS startup volume. It does not establish that classic Finder exposes the ISO/UDF namespace alongside the HFS volume.
