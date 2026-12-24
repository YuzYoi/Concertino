#!/bin/bash
set -euo pipefail

app=$1
info="$app/Contents/Info.plist"
resources="$app/Contents/Resources"
cmp Resources/Info.plist "$info"
test "$(plutil -extract ConcertinoUpdatePublicKey raw "$info" | /usr/bin/base64 -D | wc -c | tr -d ' ')" = 32
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/Concertino" --check-tun-package
# The optional proxy core must never ship inside Concertino. Its profile
# reader and the TUN service are separate components.
if [[ -n "$(find "$app/Contents" \( -iname mihomo -o -iname 'mihomo-darwin-*' -o -iname 'mihomo.gz' \) -print -quit)" ]]; then
    echo "Unexpected Mihomo core in app bundle" >&2
    exit 1
fi
if [[ ${CONCERTINO_PRIVATE:-true} == true ]]; then
    test "$(plutil -extract CFBundleShortVersionString raw "$info")" = 0.2.0
    # Keep one source of truth for the alpha number. The app checks also
    # verify the current list and each localized title and description.
    python3 -B - "$info" <<'PY'
import plistlib, re, sys

with open(sys.argv[1], "rb") as file:
    info = plistlib.load(file)
prefix = re.escape(info["CFBundleShortVersionString"]) + r"-alpha\.([1-9][0-9]*)"
numbers = [int(match[1]) for version in info["ConcertinoReleaseNotes"]
           if (match := re.fullmatch(prefix, version))]
if not numbers or info.get("ConcertinoPrerelease") != f"alpha.{max(numbers)}":
    sys.exit("Expected the latest alpha with bundled release notes")
PY
    test "$(plutil -extract ConcertinoPublicUpdates raw "$info")" = false
fi

cmp LICENSE "$resources/LICENSE.txt"
cmp NOTICE "$resources/NOTICE.txt"
cmp Sources/CTOML/LICENSE "$resources/tomlc17-LICENSE.txt"
cmp Sources/CZstd/LICENSE "$resources/zstd-LICENSE.txt"
cmp Scripts/ConfigureSessionHooks.py "$resources/ConfigureSessionHooks.py"
diff -r Sources/Concertino/Marks "$resources/Marks"
diff -r Sources/Concertino/EnsembleApp "$resources/EnsembleApp"
diff -r Sources/Concertino/KaTeX "$resources/KaTeX"
for script in Sources/Concertino/Probe/*.{py,rb}; do
    cmp "$script" "$resources/Probe/${script##*/}"
done
for locale in Sources/Concertino/Localization/*.lproj; do
    diff -r "$locale" "$resources/${locale##*/}"
done

# Decline signing in a disposable directory. An empty identity fails before
# any private key is requested and follows the same error path as cancellation.
if [[ $# -gt 1 ]]; then
    scratch=$(mktemp -d "${TMPDIR:-/tmp}/concertino-package.XXXXXXXX")
    trap 'unlink "$scratch/log"; unlink "$scratch/Concertino.app/marker"; rmdir "$scratch/Concertino.app" "$scratch"' EXIT
    mkdir "$scratch/Concertino.app"
    printf 'original' > "$scratch/Concertino.app/marker"
    status=0
    CONCERTINO_SIGN_IDENTITY='' "$2" "$app/Contents/MacOS/Concertino" "$info" \
        "$scratch/Concertino.app" "$app/Contents/Helpers/ConcertinoTUN" >"$scratch/log" 2>&1 || status=$?
    test "$status" -eq 1
    grep -q 'Signing or verification did not complete' "$scratch/log"
    test "$(cat "$scratch/Concertino.app/marker")" = original
    test -z "$(find "$scratch" -name '.package-*' -print -quit)"
    echo "Signing failure left the original app intact and cleared staging."
fi
