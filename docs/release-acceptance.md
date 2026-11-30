# BootInspector release acceptance

Run the [signed release verification pipeline](disc-tools-release.md#signed-release-verification-pipeline) on a clean checkout. Record the tested commit, app version and build, macOS version, Xcode version, helper versions, and ZIP SHA-256. Preserve source images and run repairs and emulator boots on copies. Record each check as passed, failed, or deferred, with the reason and a link to any issue.

| Area | Check on the release candidate |
| --- | --- |
| Package and launch | Extract the signed ZIP and verify it recursively. Confirm About reports the intended version and build, one instance survives a second launch, and the three inspection modes open. Confirm FFmpeg, chdman, libchdr, and the optical staging helper are present with the notices and matching source artifacts. |
| File intake and library | Exercise Finder drag-and-drop and Open Image for Mac, PlayStation, and Saturn. Scan a mixed folder and a local playlist with a missing member. Check grouping, errors, and CSV and JSON output. |
| Mac startup and repair | Inspect APM, standalone HFS, and HFS+ fixtures. Compare 68k and PowerPC startup findings with actual boot observations. Save a blessing repair to a copy, reopen it, and check that the original hash is unchanged. Cold-boot a repaired HFS+ fixture when available. |
| Anthology browsing and media | Open 1999 Disk 1, 2000 Disk 1, and 2001 Disk 7. Verify language choices, update-only restrictions, prepared media and floppy ordering, and read-only mount selection. Switch images, cancel export after mounting, and quit. Confirm temporary volumes eject and independently mounted images stay mounted. |
| Anthology optical and hybrid | Verify supported 7.5.3, 8.5, and 9.1 donors, rejection of a 68k-only donor for a PPC-only installer, removal of the old installer, and the selected launcher and resource forks. Export 7.6.1 with updates off and on, check Finder layout, and launch an installer in the verified guest. For the hybrid path, compare ISO and UDF readback and cold-boot a supported output. |
| PlayStation | Inspect a known disc through its CUE, CHD, and a local playlist. Check serial, region, native and extracted hashes, catalog matching, and SBI structure. Exercise raw-sector integrity and preview and save CUE repair on a copy. Real LibCrypt verification needs a known-good protected dump and matching SBI. |
| Saturn and conversion | Prepare a known CUE with MP3 audio and its companions. Export WAV and a verified CHD, compare the data-track hash, confirm Saturn boot metadata in both outputs, and boot the CHD in Kronos. |
| Other formats and error paths | Run regression fixtures for encrypted or unsupported variants, truncated and malformed images, compressed ISOs, ECM, PBP, CCD and MDS. Check missing companion files, declined folder access, an existing output folder, and cancellation. |

Local integration tests use the same app code and the bundled tools. Keep the fixtures local. Use the existing test-runner variables documented in the [app README](../BootInspector/README.md) for LibCrypt and hybrid checks. Set `TEST_RUNNER_BOOTINSPECTOR_SATURN_MP3_CUE` to a known two-track Saturn CUE with MP3 audio to test conversion and native CHD readback. The tests report absent opt-in fixtures as skips. An earlier emulator result can guide testing, but record a new result when the release candidate changes the relevant workflow.


### Wrapped HFS+ blessing repair in UTM

Use a disposable clone of an installed classic PowerPC Mac OS VM with an Apple Partition Map and HFS-wrapped HFS+ startup volume. The Mac OS 9.2.2 IDE drive in UTM’s mac99 profile served as the positive control. Export the stopped clone’s drive as raw. On that disposable control, ensure the embedded primary and alternate HFS+ headers agree, then cold-boot it with the HFS wrapper intact.

Clear Finder info entries 0 and 3 in both embedded HFS+ headers on a separate copy. Confirm that this copy stalls in OpenBIOS with no alternate startup drive attached. In BootInspector, inspect the raw image and use **Preview Blessing Repair** and **Save Repaired Image**. Verify that only the two IDs and the write count in each embedded header changed, and that the input is unchanged. Attach the repaired output as the sole IDE hard disk and cold-boot to Finder. Remove all generated drive images after recording the result.


### HFS Standard optical recovery in UTM

Inspect a copy of an unwrapped HFS+ optical image with a classic PowerPC System Folder. Choose **Recover as HFS Standard CD**, a boot-tested HFS Standard CD donor for the same Mac OS release, and a new ISO filename. The release build must bundle the HFS staging helper built from the current source. Verify that macOS ejects the temporary source volume, that both input images keep their checksums, and that BootInspector identifies the recovered System Folder on an HFS Standard partition. Cold-boot the exported ISO as CD/DVD media with a blank hard disk and confirm it reaches Finder. Clean up the generated images.
