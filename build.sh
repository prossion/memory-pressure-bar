#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work="$(mktemp -d "${TMPDIR:-/tmp}/memory-pressure-bar.XXXXXX")"
trap 'rm -rf "$work"' EXIT
app="$work/Memory Pressure Bar.app"
bin="Contents/MacOS/MemoryPressureBar"
zip=MemoryPressureBar-macOS-universal.zip
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$work/cache" build
plutil -lint Info.plist
for arch in arm64 x86_64; do
  xcrun swiftc -swift-version 6 -O -target "$arch-apple-macosx13.0" \
    -module-cache-path "$work/cache" -framework AppKit MemoryPressureBar.swift -o "$work/$arch"
done
xcrun lipo -create "$work/arm64" "$work/x86_64" -output "$app/$bin"
cp Info.plist "$app/Contents/Info.plist"
cp AppIcon.icns "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/"
for lang in en fr de ru uk pl ro; do
  dir="$app/Contents/Resources/$lang.lproj"
  mkdir -p "$dir"
  plutil -convert binary1 -o "$dir/Localizable.strings" "$lang.strings"
done
codesign --force --sign - "$app"
ditto -c -k --keepParent --norsrc --noextattr "$app" "$work/$zip"
ditto -x -k "$work/$zip" "$work/test"
testApp="$work/test/Memory Pressure Bar.app"
codesign --verify --strict --all-architectures "$testApp"
archs="$(xcrun lipo -archs "$testApp/$bin")"
echo "Verified architectures: $archs"
[[ "$archs" == "arm64 x86_64" || "$archs" == "x86_64 arm64" ]]
python3 - "$testApp" <<'PYTHON'
import pathlib, plistlib, subprocess, sys
root = pathlib.Path(sys.argv[1]) / "Contents"
exe = root / "MacOS/MemoryPressureBar"
def load(lang):
    return plistlib.loads((root / "Resources" / (lang + ".lproj") / "Localizable.strings").read_bytes())
base = load("en")
for prefs, expected in [("en-GB","en"), ("fr-CA","fr"), ("de-AT","de"), ("ru-RU","ru"),
                        ("uk-UA","uk"), ("pl-PL","pl"), ("ro-RO","ro"), ("ja-JP","en"),
                        ("ja-JP,pl-PL,en","pl")]:
    table = load(expected)
    assert table.keys() == base.keys()
    for k, v in table.items():
        assert v.strip() and v.count("%@") == base[k].count("%@"), (expected,k)
    actual = subprocess.check_output([exe,"--check-language","-AppleLanguages","("+prefs+")"], text=True).strip()
    assert actual == expected+" "+table["pressure"].replace("%@",table["normal"]), (prefs, actual)
    print(prefs, "->", actual)
PYTHON
"$testApp/$bin" --self-test
"$testApp/$bin" --snapshot > "$work/snapshot.json"
python3 -c 'import json, sys; data = json.load(sys.stdin); assert data["memory"]["physicalBytes"] > 0 and data["pressure"] in ("normal", "warning", "critical", "unknown")' < "$work/snapshot.json"
cp "$work/$zip" build/
(cd build && shasum -a 256 "$zip" > "$zip.sha256")
echo "Ready: build/$zip"
