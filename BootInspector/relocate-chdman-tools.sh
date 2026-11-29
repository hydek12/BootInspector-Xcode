#!/bin/sh
# Prepare the audited Homebrew chdman and its local libraries for app bundling.
set -eu
if [ "$#" -ne 2 ] || [ -e "$2" ]; then
    echo 'Usage: sh relocate-chdman-tools.sh ORIGINAL_BINARY_DIRECTORY NEW_OUTPUT_DIRECTORY' >&2
    exit 2
fi

libraries='libSDL3.0.dylib libzstd.1.dylib libFLAC.14.dylib libogg.0.dylib libutf8proc.3.dylib'
for name in chdman $libraries; do
    test -f "$1/$name"
done

mkdir "$2"
for name in chdman $libraries; do
    cp -L "$1/$name" "$2/$name"
    chmod u+w "$2/$name"
    if [ "$name" != chdman ]; then
        install_name_tool -id "@loader_path/$name" "$2/$name"
    fi
done

for name in chdman $libraries; do
    otool -L "$2/$name" | sed -n '2,$s/^[[:space:]]*\(.*\) (compatibility version.*/\1/p' |
    while IFS= read -r dependency; do
        basename=${dependency##*/}
        case " $libraries " in
            *" $basename "*)
                if [ "$dependency" != "@loader_path/$basename" ]; then
                    install_name_tool -change "$dependency" "@loader_path/$basename" "$2/$name"
                fi
                ;;
        esac
    done
    codesign --force --sign - "$2/$name"
done
