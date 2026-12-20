#!/bin/bash
set -euo pipefail

app=$1
info="$app/Contents/Info.plist"
resources="$app/Contents/Resources"
cmp Resources/Info.plist "$info"
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/Concertino" --check-tun-package
# The optional proxy core must never ship inside Concertino. Its profile
# reader and the TUN service are separate components.
if [[ -n "$(find "$app/Contents" \( -iname mihomo -o -iname 'mihomo-darwin-*' -o -iname 'mihomo.gz' \) -print -quit)" ]]; then
    echo "Unexpected Mihomo core in app bundle" >&2
    exit 1
fi
if [[ ${CONCERTINO_PRIVATE:-true} == true ]]; then
    test "$(plutil -extract CFBundleShortVersionString raw "$info")" = 0.1.0
    test "$(plutil -extract ConcertinoPublicUpdates raw "$info")" = false
fi

cmp LICENSE "$resources/LICENSE.txt"
cmp NOTICE "$resources/NOTICE.txt"
cmp Sources/CTOML/LICENSE "$resources/tomlc17-LICENSE.txt"
cmp Sources/CZstd/LICENSE "$resources/zstd-LICENSE.txt"
cmp Scripts/ConfigureSessionHooks.py "$resources/ConfigureSessionHooks.py"
diff -r Sources/Concertino/Marks "$resources/Marks"
for script in Sources/Concertino/Probe/*.{py,rb}; do
    cmp "$script" "$resources/Probe/${script##*/}"
done
for locale in Sources/Concertino/Localization/*.lproj; do
    diff -r "$locale" "$resources/${locale##*/}"
done
