# Mac OS Anthology Disk 1 startup chooser

The rebuilt disc boots Mac OS 8.1 and opens **Choose Mac OS Version** in Finder. Open a version and then a language folder. Use the named installer document or launcher.

| Version | Language | Open |
| --- | --- | --- |
| System 7.5.3 | US English | Install System Software |
| System 7.5.3 | French | Installation Système |
| Mac OS 8.1 | US English | Install Mac OS 8.1 |

The menus use English labels. Installer text comes from the selected installer. Other releases and languages remain in the source ISO 9660 and UDF archive. They need separate packaging and launch checks before adding them to the chooser.

## Build a chooser from selected media

Open the original anthology in BootInspector in **Mac OS** mode. BootInspector sends recognized Mac OS Anthology images to macOS DiskImageMounter automatically. If the volume does not appear, **Mount Disc Image** retries the request. Once it mounts, click **Browse Anthology Installers**. BootInspector opens the catalog directly when it can read the volume. If macOS requires folder access, click **Grant Installer Folder Access** and choose the **Releases** folder once to open the catalog. Legacy Finder artwork with blank-looking names is part of the original disc and is excluded from the installer catalog. BootInspector ejects volumes it mounted when you switch images or close its window. It leaves independently mounted volumes available. Expand release groups to choose individual languages, or click **Select All**. **Prepare Selected Media** creates a new **Anthology Installer Media** folder with a selection manifest and the media grouped by release and language. Keep that folder local alongside the rebuilt image.

BootInspector converts checksum-valid Disk Copy 4.2 floppies to raw sector images. It reads the native resource fork to decode supported single-segment NDIF images with zero-filled, raw, or Apple Data Compression blocks. Other formats retain their original files. When an identified format fails validation or uses an unsupported NDIF chunk, see **Media Conversion Report.txt**. Keep Disk Copy originals if an emulator needs sector tags or requires the original format.

Build hfsutils 3.2.6 separately. Set `LIBHFS` to the built libhfs directory and use fresh paths for the staged donor and the final hybrid. The staging tools run from the repository. They take the app's exported selection as input.

```sh
cc -O2 -iquote "$LIBHFS" scripts/stage-classic-installer-menu.c \
  "$LIBHFS/libhfs.a" -framework CoreFoundation -o /tmp/stage-classic-installer-menu
python3 scripts/stage-anthology-selection.py /tmp/stage-classic-installer-menu \
  "$PREPARED_MEDIA" "$DONOR" "$DONOR_COPY"
```

Use the boot-tested Mac OS 8.1 Quadra HFS donor described in the app README. Add `--include-donor-installer` if you also want the donor's US English Mac OS 8.1 launcher. In BootInspector, choose **Build Bootable Hybrid Copy** for the original anthology and select the staged donor. The chooser opens at startup and nests languages under their release folders.

Single-volume classic HFS installers can be staged directly within the donor space budget. The staging tool copies their data and resource forks and preserves Finder type, creator and flags. It removes only the optional CD Extras folder from the disposable donor copy. Floppy sets, HFS+ volumes, unsupported images and installers beyond the budget get a **Use Prepared Media** entry.

For a floppy set, choose the first install disk in a compatible emulator's floppy drive. When prompted, eject the current disk and insert the requested image in the same drive. For an HFS+ volume, attach the prepared raw image as a disk to a Mac guest that can read HFS+. BootInspector prepares the media and the instructions. It does not control the emulator's drive or automatically swap disks.

## Prepare a single installer for UTM

**Export → Prepare Installer Media** names files by release and language. For multi-disk sets it also retains the disk's original name. A raw image can contain installer files and still lack a bootable CD layout. Use **Export → Build Bootable Optical Image** for one HFS or supported HFS+ installer volume. Choose an existing optical image that boots the target Mac. In the separate **Choose Export Folder** dialog, the donor filename is shown and the action is **Export Here**. BootInspector keeps the donor's startup system on a separate copy, stages the chosen installer on that same HFS volume, and names the result with the release and language. Attach the file ending **Bootable Optical.iso** to UTM's CD/DVD drive. At startup open the version and language and then launch the installer.

Floppy sets continue to use the prepared-media workflow. For HFS+ media such as Mac OS 7.6.1 US English, the optical export prepares and mounts a temporary read-only volume. If macOS requires folder access, click **Allow and Continue** in **Software Installers** or choose the temporary installer volume itself. The same export then asks for the donor and output folder. It stages installer files and resource forks and ejects the temporary volume after success, failure, cancellation, or a normal Quit. After an unexpected exit, BootInspector attempts to eject a recorded temporary volume when it next starts. For the US English 7.6.1 disc, open the Installer application in the Mac OS 7.6 folder directly to avoid the older donor Installer. Mac OS 7.6.1 US English and International both contain a base Mac OS 7.6 installer and a separate 7.6.1 updater. Optical exports omit updater folders and files identified by their update labels by default. To include them in a separate **Updates** folder in the startup chooser, enable **Export → Include Updates from This Installer**. Releases labeled as update-only remain available through **Prepare Installer Media**. Optical export requires the separately executed classic HFS staging helper. Build it from the pinned hfsutils 3.2.6 archive with `sh scripts/bundle-classic-hfs-stager.sh APP HFSUTILS_SOURCE_TAR`. Include that exact source archive, the staging C source and build script, and the GPL notices alongside any distributed build that includes this helper.

New optical exports arrange files and folders in a Finder icon grid throughout **Choose Mac OS Version**, including within each installer and the optional **Updates** folder. Re-export an existing image to get the new layout.

## UTM verification

A cold boot in the **classic mac OS boot test** Quadra 800 VM opened the chooser automatically. Both System 7.5.3 install documents reached their welcome and destination screens. Mac OS 8.1 reached its welcome screen. The VM used a read-only optical image and no installation was started. The original anthology's SHA-256 remained `9fb87983adad19bf0b31a259cb0dde086949b506a488ff5595f439fe1bcce182`.

## Disc inventory

Disk 1 has 166 release and language combinations with 1,055 nonempty files across 11 release labels. This includes the nested Greek System 7.0.1.1 set, Norwegian System 7.1.1, and the System 7.5.5 update. Catalog inclusion describes media presence. Each installer still needs a compatible Mac and an installation test.
