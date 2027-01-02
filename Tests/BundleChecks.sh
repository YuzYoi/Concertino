#!/bin/bash
set -euo pipefail

check_sdk() {
    local expected
    expected=$(xcrun --sdk macosx --show-sdk-version)
    # Check every architecture. AppKit uses the linked SDK independently of minos.
    xcrun otool -arch all -l "$1" | awk -v expected="$expected" '
        /^Load command 0$/ { slices++ }
        $1 == "cmd" { build = ($2 == "LC_BUILD_VERSION"); commands += build }
        build && $1 == "sdk" {
            found++
            if ("v" $2 != "v" expected) {
                print "Linked macOS SDK " $2 " differs from active SDK " expected
                failed = 1
            }
        }
        END {
            if (!found || found != commands || commands != slices) {
                print "Missing LC_BUILD_VERSION SDK"
                failed = 1
            }
            exit failed
        }
    ' >&2
}

if [[ $1 == --check-sdk ]]; then
    check_sdk "$2"
    exit 0
fi

app=$1
info="$app/Contents/Info.plist"
resources="$app/Contents/Resources"
check_sdk "$app/Contents/MacOS/Concertino"
cmp Resources/Info.plist "$info"
cmp Sources/ConcertinoCore/api-prices.json "$resources/api-prices.json"
cmp docs/mihomo.json "$resources/mihomo.json"
test "$(plutil -extract ConcertinoUpdatePublicKey raw "$info" | /usr/bin/base64 -D | wc -c | tr -d ' ')" = 32
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/Concertino" --check-tun-package
# The optional proxy core must never ship inside Concertino. Its profile
# reader and the TUN service are separate components.
if [[ -n "$(find "$app/Contents" \( -iname mihomo -o -iname 'mihomo-darwin-*' -o -iname 'mihomo.gz' \) -print -quit)" ]]; then
    echo "Unexpected Mihomo core in app bundle" >&2
    exit 1
fi
# Check the same packaged metadata locally and on GitHub. Repository
# visibility and the choice between a stable build and an alpha are independent.
python3 -B - "$info" <<'PY'
import datetime, os, plistlib, re, sys

with open(sys.argv[1], "rb") as file:
    info = plistlib.load(file)
base = info["CFBundleShortVersionString"]
suffix = info.get("ConcertinoPrerelease")
notes = info["ConcertinoReleaseNotes"]
updates = info["ConcertinoPublicUpdates"]
date = info["ConcertinoReleaseDate"]
if not isinstance(date, datetime.datetime) or date.time() != datetime.time():
    sys.exit("ConcertinoReleaseDate must be midnight UTC")
if type(updates) is not bool:
    sys.exit("ConcertinoPublicUpdates must be a boolean")
if suffix is not None:
    prefix = re.escape(base) + r"-alpha\.([1-9][0-9]*)"
    numbers = [int(match[1]) for version in notes if (match := re.fullmatch(prefix, version))]
    if not numbers or suffix != f"alpha.{max(numbers)}" or updates:
        sys.exit("Expected the latest alpha with public updates disabled")
elif updates and (os.environ.get("CONCERTINO_PRIVATE") == "true" or tuple(map(int, base.split("."))) <= (0, 1, 0)):
    sys.exit("Public updates require a public release newer than 0.1.0")
key = base if suffix is None else f"{base}-{suffix}"
if not isinstance(notes.get(key), list) or not notes[key]:
    sys.exit(f"Missing ordered release notes for {key}")
print(f"Verified packaged version {key} and {len(notes[key])} release notes.")
PY

cmp LICENSE "$resources/LICENSE.txt"
cmp NOTICE "$resources/NOTICE.txt"
cmp Sources/CTOML/LICENSE "$resources/tomlc17-LICENSE.txt"
cmp Sources/CZstd/LICENSE "$resources/zstd-LICENSE.txt"
cmp Scripts/ConfigureSessionHooks.py "$resources/ConfigureSessionHooks.py"
diff -r Sources/Concertino/Marks "$resources/Marks"
python3 -B - "$resources/Marks" <<'END_AGENT_ART'
import json, sys, xml.etree.ElementTree as ET
from pathlib import Path

def check_artwork(name, asset, tinted, filename=None):
    svg = Path(sys.argv[1], name)
    art = ET.parse(svg).getroot()
    if not art.findall(".//{*}path") or art.findall(".//{*}image") or "data:image" in svg.read_text():
        sys.exit(f"Expected vector paths without embedded bitmaps in {name}")
    filename = filename or svg.name
    catalog = Path("Companion/Assets.xcassets", asset + ".imageset")
    info = json.loads((catalog / "Contents.json").read_text())
    if ([item.get("filename") for item in info["images"]] != [filename] or
            info["properties"].get("template-rendering-intent") != ("template" if tinted else "original") or
            not info["properties"].get("preserves-vector-representation") or
            (catalog / filename).read_bytes() != svg.read_bytes()):
        sys.exit(f"iPhone must preserve the same vector as the Mac for {name}")

for agent in ("Codex", "Antigravity"):
    check_artwork(agent + ".svg", agent, True)
    check_artwork(agent + "Color.svg", "Brand" + agent, False)
check_artwork("Concertino.svg", "Score", True, "Score.svg")
if Path(sys.argv[1], "Concertino.svg").read_bytes() != Path("docs/assets/Concertino.svg").read_bytes():
    sys.exit("The app and site must use the complete Concertino artwork")
END_AGENT_ART
for retired in "$resources/EnsembleApp" "$resources/MenuRefresh.png"; do
    [[ ! -e "$retired" && ! -L "$retired" ]]
done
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
