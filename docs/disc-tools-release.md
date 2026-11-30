# Bundled disc tools audit

BootInspector is MIT-licensed. The app invokes FFmpeg and chdman as separate executables with command-line arguments and file inputs. The helpers, their libraries, and their sources retain their own licenses. The audited archive is an ad-hoc signed Apple Silicon build for the macOS target configured in Xcode. It contains an app, third-party notices, source archives, build recipes, and checksums.

## Released helpers

| Component | Audited origin | License treatment |
|---|---|---|
| FFmpeg 9.0 | Built locally from the official 9.0 release with `BootInspector/build-ffmpeg-audio.sh`. It enables MP3 input and PCM WAV output without optional external codecs, GPL components, or nonfree components. | LGPL-2.1-or-later, as printed by the built executable. The archive includes the entire release source, license text, and build configuration. |
| chdman 0.289 | Homebrew `rom-tools` 0.289 arm64 Golden Gate bottle. The original extracted executable matches the bottle byte for byte. The relocated helper retains its UUID and machine code and is signed for sandbox inheritance. | Distributed with MAME's GPL-2.0-or-later source and notices. The chdman front-end source file has a BSD-3-Clause header. |
| SDL3 3.4.20 | Homebrew bottle and matching release source. | Zlib. |
| FLAC 1.5.0 | Homebrew bottle and matching Xiph release source. The shipped file is `libFLAC`. | Xiph BSD-3-Clause library terms. The notices also include the accompanying FLAC project license files. |
| libogg 1.3.6 | Homebrew bottle and matching Xiph release source. | BSD-3-Clause. |
| utf8proc 2.12.0 | Homebrew bottle and matching release source. | MIT and Unicode-DFS-2015 notices. |
| zstd 1.5.7, Homebrew revision 1 | Installed Homebrew receipt, formula, and matching archive. | BSD-3-Clause option for the library, plus notices for included code. The source includes the alternative GPL terms. |

Each chdman library was matched to the corresponding bottle or installed keg by its Mach-O UUID and `__TEXT,__text` hash. The packaging process retains the module code, relocates third-party library dependencies to `@loader_path`, and re-signs the helpers. The remaining dynamic imports are macOS system libraries and frameworks.

## Earlier FFmpeg test binary

The earlier QA binary came from `imageio-ffmpeg` 0.8.2 for macOS arm64. The wheel's downloader identifies OSXExperts as its Apple Silicon supplier. The executable reports FFmpeg 9.0, GPL v2 or later, and `--enable-gpl` with statically linked optional libraries. Its SHA-256 is `591260c945d0eef150e3bf82b0ef988bd36a9cecc18ff05d6679617159f0a95e`. The exact dependency revisions and build inputs were not recovered. The audited archive uses the independently built audio helper above.

## Source and build records

- [FFmpeg 9.0 source](https://ffmpeg.org/releases/ffmpeg-9.0.tar.xz) and [licensing](https://ffmpeg.org/legal.html)
- [MAME 0.289 source](https://github.com/mamedev/mame/archive/refs/tags/mame0289.tar.gz), [MAME license](https://docs.mamedev.org/license.html), and [Homebrew rom-tools](https://formulae.brew.sh/formula/rom-tools)
- [SDL3 3.4.20 source](https://github.com/libsdl-org/SDL/releases/download/release-3.4.20/SDL3-3.4.20.tar.gz)
- [FLAC 1.5.0 source](https://ftp.osuosl.org/pub/xiph/releases/flac/flac-1.5.0.tar.xz) and [libogg 1.3.6 source](https://ftp.osuosl.org/pub/xiph/releases/ogg/libogg-1.3.6.tar.gz)
- [utf8proc 2.12.0 source](https://github.com/JuliaStrings/utf8proc/archive/refs/tags/v2.12.0.tar.gz) and [zstd 1.5.7 source](https://github.com/facebook/zstd/archive/refs/tags/v1.5.7.tar.gz)

The release includes actual source files under `Source/`, the Homebrew formulas, pinned package records, and the FFmpeg configure output. Keep `Source/` and the notices with the app when redistributing the archive. The local package is ad-hoc signed and has no Developer ID or notarization. The GitHub PR contains source and packaging instructions.

## Rebuild the local package

1. Build and ad-hoc sign the ARM64 Release app in Xcode. The archive records the Xcode and Clang versions.
2. Run `sh BootInspector/build-ffmpeg-audio.sh Source/ffmpeg-9.0.tar.xz /path/to/new-helper-directory`. The script checks the source checksum and records the configure output.
3. Extract chdman and the five dylibs from the audited Homebrew bottles or kegs indicated in `Source/Homebrew/`. Use the original filenames shown in `Source/Build/binary-provenance.txt`. Run `sh BootInspector/relocate-chdman-tools.sh /path/to/originals /path/to/new-relocated-directory`.
4. Copy the relocated dylibs beside the app executable at `Contents/MacOS/` and the third-party notices to `Contents/Resources/ThirdPartyLicenses/`. Run the existing `BootInspector/bundle-disc-tools.sh` with the app, rebuilt FFmpeg, and relocated chdman. Re-verify the app signature after any bundle changes.
5. Keep the complete `Source/` directory with the distributed app and generate fresh checksums for a rebuilt package.

## Signed release verification pipeline

Run `scripts/verify-signed-build.sh RELOCATED_CHDMAN_DIR FFMPEG HFSUTILS_SOURCE_TAR TOOL_NOTICES_DIR OUTPUT_PARENT [SIGNING_IDENTITY]` with the audited inputs above, the corresponding third-party notice directory, Xcode, and CMake on the path. The script builds and signs a Release test app, bundles libchdr, FFmpeg, chdman and the pinned hfsutils staging helper, runs unit and UI tests, and checks native boot and track hashes against a chdman-verified, extracted CD. It also checks a mixed-mode stored pregap and rejects a malformed metadata chain. After the tests pass, it builds a separate production app, signs and bundles it, verifies an extracted ZIP and the presence of all four components, saves the corresponding optical staging source and records the ZIP SHA-256. See the [release acceptance checklist](release-acceptance.md) for the live checks and local fixtures. Archive the corresponding source and notices before distributing the ZIP.
