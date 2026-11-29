#!/bin/sh
# Add locally supplied tools to a signed, sandboxed BootInspector build.
set -eu
if [ "$#" -lt 3 ] || [ "$#" -gt 4 ] || [ ! -x "$1/Contents/MacOS/BootInspector" ]; then
    echo 'Usage: sh bundle-disc-tools.sh PATH/BootInspector.app PATH/ffmpeg PATH/chdman [signing-identity]' >&2
    exit 2
fi
app=$1
identity=${4:--}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

codesign -d --entitlements :- "$app" > "$scratch/app.plist" 2>/dev/null
/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$scratch/app.plist" | grep -qx true
cat > "$scratch/helper.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.inherit</key><true/>
</dict></plist>
PLIST

for name in ffmpeg chdman; do
    if [ "$name" = ffmpeg ]; then source=$2; else source=$3; fi
    [ -x "$source" ]
    destination="$app/Contents/MacOS/$name"
    cp -L "$source" "$destination"
    codesign --force --sign "$identity" --entitlements "$scratch/helper.plist" "$destination"
done
codesign --force --sign "$identity" --entitlements "$scratch/app.plist" "$app"
codesign --verify --deep --strict "$app"
