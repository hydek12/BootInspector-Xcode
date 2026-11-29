#!/bin/sh
# Build a signed app with already-audited helpers and exercise its native CD reader.
set -eu

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
    echo 'Usage: scripts/verify-signed-build.sh RELOCATED_CHDMAN_DIR FFMPEG OUTPUT_PARENT [SIGNING_IDENTITY]' >&2
    exit 2
fi
helpers=$(cd "$1" && pwd -P)
ffmpeg=$(cd "$(dirname "$2")" && pwd -P)/$(basename "$2")
output=$(cd "$3" && pwd -P)
identity=${4:--}
root=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$root"
test -z "$(git status --porcelain --untracked-files=no)" || { echo "Build from a clean checkout." >&2; exit 1; }
test -x "$helpers/chdman"
test -x "$ffmpeg"
run=$(mktemp -d "$output/BootInspector-verification.XXXXXX")
echo "Verification directory $run"
git rev-parse HEAD > "$run/source-commit.txt"
derived="$run/test-derived"
build() {
    xcodebuild -project BootInspector.xcodeproj -scheme BootInspector -configuration Release \
        -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" "$@"
}
bundle() {
    app=$1
    for library in "$helpers/"*.dylib; do
        cp "$library" "$app/Contents/MacOS/"
        codesign --force --sign "$identity" "$app/Contents/MacOS/$(basename "$library")"
    done
    codesign --force --sign "$identity" --preserve-metadata=entitlements,requirements,flags "$app"
    sh BootInspector/bundle-disc-tools.sh "$app" "$ffmpeg" "$helpers/chdman" "$identity"
    sh BootInspector/bundle-libchdr.sh "$app" "$identity"
}

build build-for-testing ENABLE_TESTABILITY=YES > "$run/build.log" 2>&1
bundle "$derived/Build/Products/Release/BootInspector.app" > "$run/bundle.log" 2>&1
TEST_RUNNER_BOOTINSPECTOR_VERIFY_CHDMAN=1 build test-without-building -only-testing:BootInspectorTests -parallel-testing-enabled NO > "$run/tests.log" 2>&1
grep 'Test comparesMixedModeCHDAgainstChdman.*passed' "$run/tests.log"
grep 'Test readsNativeCHDBootData.*passed' "$run/tests.log"
grep 'TEST EXECUTE SUCCEEDED' "$run/tests.log"

# Build the shipping binary independently so it has production compiler settings.
derived="$run/release-derived"
build build > "$run/release-build.log" 2>&1
app="$derived/Build/Products/Release/BootInspector.app"
bundle "$app" > "$run/release-bundle.log" 2>&1
ditto -c -k --keepParent "$app" "$run/BootInspector-macOS-arm64.zip"
mkdir "$run/readback"
ditto -x -k "$run/BootInspector-macOS-arm64.zip" "$run/readback"
codesign --verify --deep --strict "$run/readback/BootInspector.app"
(cd "$run" && shasum -a 256 BootInspector-macOS-arm64.zip > SHA256SUMS.txt)
