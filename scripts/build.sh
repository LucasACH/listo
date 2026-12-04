#!/bin/sh
# Builds Listo.app: one universal app that carries everything it needs except Claude Code.
#
#   LISTO_APP            where to build it (default: Listo.app here)
#   LISTO_BUNDLE_ID      the bundle identifier (default: io.github.LucasACH.listo)
#   LISTO_VERSION        the version shown in Finder (default: the VERSION file)
#   LISTO_SIGN_IDENTITY  a "Developer ID Application: ..." identity for a build to hand out.
#                        The default is an ad-hoc signature, which only suits the Mac it was built on.
set -eu
cd "$(dirname "$0")/.."
app="${LISTO_APP:-Listo.app}"
bundle_id="${LISTO_BUNDLE_ID:-io.github.LucasACH.listo}"
version="${LISTO_VERSION:-$(cat VERSION)}"
identity="${LISTO_SIGN_IDENTITY:--}"
case "$app" in /*) ;; *) app="$PWD/$app" ;; esac
# The bundle is built and checked in a staging directory next to the destination, so a build that
# fails leaves the app that is there untouched, and only a complete, verified one replaces it.
parent="$(dirname "$app")"
mkdir -p "$parent" 2>/dev/null || true
if [ ! -d "$parent" ] || [ ! -w "$parent" ] || [ ! -x "$parent" ]; then
    echo "build: cannot write to $parent, so nothing was built. Pick a folder you can write to with LISTO_APP." >&2
    exit 1
fi
work=""
stage=""
backup=""
swapping=""
# Until the new bundle is in place and verified, a failure puts the old one back.
cleanup() {
    [ -z "$swapping" ] || rm -rf "$app"
    if [ -n "$backup" ]; then
        mv "$backup" "$app" || echo "build: could not restore the previous app, it is at $backup" >&2
    fi
    rm -rf "$work" "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
work="$(mktemp -d)"
# On the destination's volume when possible, so that the last step is a rename.
stage="$(mktemp -d "$parent/.listo-build.XXXXXX" 2>/dev/null)" || stage="$(mktemp -d)"
new="$stage/$(basename "$app")"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources/Licenses"
# Listo's own licence (MIT) has to accompany every copy, so a build without it is not handed out.
# Checked first, before the long tmux build.
if [ ! -s LICENSE ]; then
    echo "build: LICENSE is missing or empty, and the MIT license requires it to accompany every copy of Listo." >&2
    exit 1
fi
cp LICENSE "$new/Contents/Resources/Licenses/LICENSE-Listo.txt"
# tmux, which holds the hidden Claude Code session, ships inside the app with its notices.
scripts/build-tmux.sh "$work/tmux/tmux"
cp "$work/tmux/tmux" "$new/Contents/MacOS/tmux"
cp "$work"/tmux/LICENSE-*.txt "$new/Contents/Resources/Licenses/"
# The app icon and the menu-bar mark, exported from the SVGs next to them and committed.
cp assets/logo/Listo.icns assets/logo/listo-menubar.png "assets/logo/listo-menubar@2x.png" "$new/Contents/Resources/"
# The cues are macOS's own microphone sounds, replayed at a lower sample rate so they sound deeper:
# the two record ticks for "listening" and "recording accepted", and the failed-unmute sound, turned
# down to sit level with the ticks, for a dictation that produced nothing.
sounds=/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system
for cue in begin_record:begin_record:1 end_record:end_record:1 failed:mic_unmute_fail:0.35; do
    name="${cue%%:*}" rest="${cue#*:}"
    afconvert -f WAVE -d LEI16 -c 1 "$sounds/${rest%%:*}.caf" "$new/Contents/Resources/$name.wav"
    /usr/bin/python3 - "$new/Contents/Resources/$name.wav" "${rest#*:}" <<'PY'
import array, struct, sys
data = bytearray(open(sys.argv[1], "rb").read())
at = data.index(b"fmt ") + 12
rate, speed = struct.unpack_from("<II", data, at)
struct.pack_into("<II", data, at, rate * 3 // 4, speed * 3 // 4)
start = data.index(b"data") + 8
samples = array.array("h", bytes(data[start:start + (len(data) - start) // 2 * 2]))
data[start:start + len(samples) * 2] = array.array("h", (int(s * float(sys.argv[2])) for s in samples)).tobytes()
open(sys.argv[1], "wb").write(data)
PY
done
cat > "$new/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Listo</string>
    <key>CFBundleIconFile</key>
    <string>Listo</string>
    <key>CFBundleIdentifier</key>
    <string>$bundle_id</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Listo</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$version</string>
    <key>CFBundleVersion</key>
    <string>$version</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Listo records your voice while you hold the dictation shortcut and sends it to Anthropic for transcription.</string>
</dict>
</plist>
PLIST
# Build for both Apple silicon and Intel and join them into one universal binary, so the app runs on
# either kind of Mac.
for arch in arm64 x86_64; do
    swiftc ${LISTO_SWIFT_FLAGS:-} -target "$arch-apple-macos13.0" -module-cache-path "${TMPDIR:-/tmp}/listo-module-cache-$arch" \
        $(find app -name '*.swift' | sort) -o "$work/Listo-$arch"
done
lipo -create -output "$new/Contents/MacOS/Listo" "$work/Listo-arm64" "$work/Listo-x86_64"

# Sign from the inside out, with the hardened runtime that notarization asks for. The microphone
# entitlement is what lets macOS offer Listo the microphone at all under that runtime: Claude Code
# records on Listo's behalf, and macOS holds Listo responsible for it.
if [ "$identity" = - ]; then stamp="--timestamp=none"; else stamp="--timestamp"; fi
codesign --force --options runtime $stamp --identifier "$bundle_id.tmux" --sign "$identity" \
    "$new/Contents/MacOS/tmux"
codesign --force --options runtime $stamp --entitlements app/Listo.entitlements --sign "$identity" "$new"
codesign --verify --strict "$new"
# Every Mac the app claims to run on must be able to load both programs.
for binary in Listo tmux; do
    for arch in arm64 x86_64; do
        lipo "$new/Contents/MacOS/$binary" -verify_arch "$arch" || { echo "build: $binary lacks $arch" >&2; exit 1; }
    done
done

# Swap it in. A running copy keeps its keyboard tap while the rebuild invalidates its Accessibility
# grant, and removing it from Accessibility in that state can freeze all input. Quit it before
# replacing it. Only this copy: one installed elsewhere is left alone.
pkill -f "^$app/Contents/MacOS/Listo" 2>/dev/null && sleep 1 || true
if [ -e "$app" ] || [ -L "$app" ]; then
    mv "$app" "$stage/previous"
    backup="$stage/previous"
fi
swapping=1
mv "$new" "$app"
# The signature has to hold at the final location too; if not, the cleanup puts the old app back.
codesign --verify --strict "$app"
swapping=""
backup=""
echo "Built $app ($version, $bundle_id)"
