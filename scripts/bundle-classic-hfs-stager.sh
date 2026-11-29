#!/bin/sh
# Build the separate GPL HFS staging executable and sign it for sandbox inheritance.
set -eu
test "$#" -ge 2 && test "$#" -le 3 || {
    echo "Usage: $0 APP HFSUTILS_SOURCE_TAR [SIGNING_IDENTITY]" >&2
    exit 2
}
app=$1
archive=$2
identity=${3:--}
root=$(cd "$(dirname "$0")/.." && pwd -P)
expected=bc9d22d6d252b920ec9cdf18e00b7655a6189b3f34f42e58d5bb152957289840
test "$(shasum -a 256 "$archive" | awk '{print $1}')" = "$expected"
test -f "$app/Contents/MacOS/BootInspector"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
tar -xzf "$archive" -C "$scratch"
src="$scratch/hfsutils-3.2.6"
archs=$(lipo -archs "$app/Contents/MacOS/BootInspector")
test "$(printf '%s' "$archs" | wc -w | tr -d ' ')" = 1
flags="-arch $archs -O2 -Wno-implicit-int -Wno-implicit-function-declaration -Wno-incompatible-pointer-types -Wno-incompatible-function-pointer-types"
(cd "$src" && CC=clang CFLAGS="$flags" ./configure && make -C libhfs)
helper="$app/Contents/MacOS/stage-classic-installer-menu"
clang -arch "$archs" -O2 -iquote "$src/libhfs" "$root/scripts/stage-classic-installer-menu.c" "$src/libhfs/libhfs.a" -framework CoreFoundation -o "$helper"
cat > "$scratch/entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.inherit</key><true/>
</dict></plist>
PLIST
notices="$app/Contents/Resources/ThirdPartyLicenses/hfsutils"
mkdir -p "$notices"
cp "$src/COPYING" "$notices/COPYING"
codesign --force --sign "$identity" --entitlements "$scratch/entitlements.plist" "$helper"
codesign --force --sign "$identity" --preserve-metadata=entitlements,requirements,flags "$app"
codesign --verify --strict --deep "$app"
