# BootInspector

BootInspector is a macOS app for inspecting classic Mac OS, PlayStation, and Sega Saturn disc images. It can also prepare Anthology installer media, repair supported disc layouts, and convert supported CUE sets to CHD.

## Inspect a disc or scan a library

1. Choose **Mac OS**, **PlayStation**, or **Sega Saturn** under **Disc type**. Each mode shows checks for that platform.
2. Drop an image onto the window or click **Open Image…**. For a CUE set, select the `.cue` and keep its referenced tracks together. Use **Grant Track Folder Access…** if BootInspector can open the CUE but cannot read its tracks.
3. Read the status banner and the individual checks. These are checks on the image and its metadata. To confirm startup or gameplay, boot the image in the target emulator.
4. To check a folder of images, choose **Scan Library…** and select the folder. Export the scan results as CSV or JSON from the results window.

### Classic Mac OS

Check the Apple Partition Map, HFS or HFS+ volumes, and startup folder details. A Mac filesystem can be readable even when BootInspector cannot verify a startup path for the target Mac. When **Preview Blessing Repair** is available, review the proposed startup folder and use **Save Repaired Image…** to write a copy. For supported ISO 9660/UDF bridge discs, **Build Bootable Hybrid Copy…** is a separate workflow for adding a donor startup volume to a copy of the disc. See the [hybrid copy instructions](BootInspector/README.md#build-a-bootable-hybrid-copy).

### PlayStation and Sega Saturn

Use **PlayStation** for PlayStation boot metadata and **Sega Saturn** for Saturn boot metadata. For PlayStation, use **Catalogs** to load a local DuckStation GameDB or Redump DAT for identification and comparison. An SBI sidecar can pass the structural check without establishing that it matches the original disc. See the [PlayStation catalog and LibCrypt guide](BootInspector/README.md#playstation-catalogs-and-libcrypt).

For a supported CUE with MP3 tracks, use **Convert MP3 Tracks to WAV…** to create a new CUE and WAV set, or **Export Verified CHD…** to create a CHD. Keep the source CUE and tracks. CHD verification checks the exported file before you try it in an emulator. See the [conversion guide](BootInspector/README.md#convert-cue-audio-or-export-a-chd).

## Export an installer from Mac OS Anthology

1. Open a 1999, 2000, or 2001 Mac OS Anthology disc image in **Mac OS** mode. BootInspector recognizes the ISO 9660/UDF editions by disc volume ID and attempts to mount the image automatically. If needed, click **Mount Disc Image** to retry.
2. Click **Browse Anthology Installers…**. If macOS requires folder access, use **Grant Installer Folder Access…** and select the mounted disc's **Releases** folder.
3. Expand a release and select its language. Choose an export option based on how you want to use the media.

| Export option | Use it for |
| --- | --- |
| **Prepare Installer Media** | Extract one or more selections for use in an emulator. Use this for floppy sets and standalone update releases. A prepared `.img` may need to be attached as a floppy or disk rather than as a bootable CD. |
| **Build Bootable Optical Image** | Build a bootable ISO for one eligible installer volume. The export uses a compatible bootable donor image to supply the startup system. |

For optical export, follow the prompts to grant access to the installer files if required, choose the donor image, and then choose the output folder. Attach the resulting **Bootable Optical.iso** to UTM's CD/DVD drive. After startup, open the selected release and language in **Choose Mac OS Version**, then launch the installer. For the Anthology's **7.6.1 International** selection, open the **Installer** application inside **Mac OS 7.6**.

The 2000 Anthology includes larger installers such as Mac OS 8.5. **Prepare Installer Media** extracts the installer volume for use as a secondary disk in a compatible guest. Optical export additionally needs a bootable donor with enough free HFS space and a startup system compatible with the installer. The tested System 7.5.3 Toast donor runs out of space staging the US English Mac OS 8.5 installer. The catalog lists installer files present on the mounted disc. Placeholder entries for releases or languages may require another disc in the set.

### Choose a donor image

A donor is a separate optical image whose startup system boots the exported copy. Use an image that boots your target emulated Mac and that BootInspector recognizes as a classic HFS optical disc with an **Apple Partition Map**. The **System 7.5.3 `.toast`** beginning with `96073-016A-U-Macintosh-System-7-5-Version-7-5-3` was verified as a donor for the **7.6.1 International** export in a UTM Quadra 800. Optical export removes the original installer from supported System 7.5.3, Mac OS 8.5, and Mac OS 9.1 donor layouts on the export copy. It preserves the donor startup system and stages the selected Anthology installer. Match the donor to your emulated Mac. Mac OS 8.5 and later classic releases require a donor with verified PowerPC startup files. The US English Anthology 8.5 installer reached its welcome screen with both the retail 8.5 and 9.1 donors on the same DingusPPC Power Mac 7500. QEMU OpenBIOS can reject the original 8.5 retail CD before startup, so structural donor checks cannot establish emulator compatibility. In a German 9.1 export, open **Mac OS 9.1 Installation** in the **German** folder.

If BootInspector asks for a boot-tested classic HFS optical donor, inspect the donor itself in **Mac OS** mode and check its partition map and HFS volume. A standalone HFS image, such as the tested **Mac OS 8.1.cdr** without a partition map, does not qualify for this workflow. Renaming its extension does not change its disc layout.

### Include optional updates

On builds that offer **Export → Include Updates from This Installer**, the option is off by default. Turn it on after selecting a release and language. It includes recognized updater files or folders already inside that selection. For example, **7.6.1 International** contains the full Mac OS 7.6 installer and the 7.6.1 updater.

In the exported disc, look under **System Folder → Startup Items → Choose Mac OS Version → Updates**. The **Updates** folder appears only when the selected media contains an updater that the export identifies. To extract a separate release such as **7.5.5 Update**, select it in the catalog and choose **Prepare Installer Media**. Update-only entries cannot serve as the primary installer for optical export.

## Reference

- [Full feature list, supported formats, build instructions, and bundled tool licenses](BootInspector/README.md)
- [Anthology startup chooser, prepared floppy sets, and UTM verification](docs/anthology-startup-menu.md)
