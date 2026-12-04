#!/bin/sh
# Checks a packaged Listo the way a user's Mac will meet it: the disk image that scripts/release.sh
# made, and the app copied out of that image, never a build lying next to it. It is what CI runs on
# every package, and it can be run here after scripts/release.sh. It reads and mounts; it never
# writes to the image, and it needs no permission: no Accessibility, no microphone, no keyboard tap.
#
#   - the disk image verifies, mounts, and holds Listo.app and the Applications link
#   - what kind of package it is. An image named Listo-<version>.dmg, or one checked with
#     LISTO_SIGN_IDENTITY set, claims to be a release: the image and the app must carry a Developer
#     ID signature, a stapled notarization ticket, and Gatekeeper must accept both as notarized
#     (spctl, type open for the image and execute for the app). Anything less fails. An image signed
#     ad hoc must be named Listo-<version>-unsigned.dmg, and is reported as ad hoc: not a release.
#   - the signature holds (codesign --strict), on the app and on the tmux inside it
#   - both programs hold both architectures, and each slice targets macOS 13.0
#   - Info.plist says LSMinimumSystemVersion 13.0
#   - Listo's own licence and the notices of what is linked into tmux are in the bundle, tmux's with
#     the per-file notices of the files compiled in
#   - the app's own executable loads and serves the engine protocol with the bundled tmux, on every
#     architecture this Mac can run. This is the only part that executes the app, and it does not
#     start the menu-bar app: that is what needs the permissions, which hosted runners cannot grant.
#
# Usage: scripts/verify-package.sh [Listo-*.dmg, or a folder holding exactly one (default .build/release)]
set -eu
cd "$(dirname "$0")/.."
root="$PWD"
given="${1:-.build/release}"
case "$given" in /*) ;; *) given="$PWD/$given" ;; esac
fail() { echo "verify-package: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

if [ -d "$given" ]; then
    set -- "$given"/Listo-*.dmg
    [ -e "$1" ] || fail "no Listo-*.dmg in $given"
    [ $# -eq 1 ] || fail "more than one disk image in $given"
    dmg="$1"
else
    dmg="$given"
fi
[ -f "$dmg" ] || fail "no disk image at $dmg"
case "$(basename "$dmg")" in
    *-unsigned.dmg) release="" ;;
    Listo-*.dmg) release=1 ;;
    *) fail "a disk image to check is named Listo-<version>.dmg or Listo-<version>-unsigned.dmg: $dmg" ;;
esac
[ -z "${LISTO_SIGN_IDENTITY:-}" ] || [ -n "$release" ] || fail "LISTO_SIGN_IDENTITY is set, but $(basename "$dmg") is named as unsigned"

work="$(mktemp -d)"
# The engine's sockets live here. A Unix socket's path is short, so not under $TMPDIR.
sockets="$(mktemp -d /tmp/listo-verify.XXXXXX)"
mounted=""
cleanup() {
    [ -z "$mounted" ] || hdiutil detach -quiet -force "$mounted" >/dev/null 2>&1 || true
    rm -rf "$work" "$sockets"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# The disk image, and the app copied out of it the way a user drags it to Applications. Everything
# after this looks at that copy only.
hdiutil verify -quiet "$dmg" || fail "the disk image does not verify"
mounted="$work/dmg"
mkdir "$mounted"
hdiutil attach -quiet -nobrowse -readonly -noverify -mountpoint "$mounted" "$dmg" || { mounted=""; fail "the disk image does not mount"; }
[ -d "$mounted/Listo.app" ] || fail "the disk image does not hold Listo.app"
[ -L "$mounted/Applications" ] || fail "the disk image has no link to Applications"
app="$work/Listo.app"
ditto "$mounted/Listo.app" "$app" || fail "could not copy Listo.app out of the disk image"
hdiutil detach -quiet "$mounted" && mounted="" || fail "the disk image would not unmount"
pass "$(basename "$dmg") verifies, mounts and holds Listo.app and the Applications link; checking the copy taken from it"

# The signature, on the app (which seals the tmux inside it) and on the tmux alone.
codesign --verify --strict --verbose=1 "$app" || fail "the app's signature does not verify"
codesign --verify --strict "$app/Contents/MacOS/tmux" || fail "tmux's signature does not verify"
pass "signatures verify"

# Which kind of package this is, from the signature itself.
details="$(codesign -d --verbose=2 "$app" 2>&1)"
if printf '%s\n' "$details" | grep -q '^Authority=Developer ID Application: '; then
    [ -n "$release" ] || fail "the app has a Developer ID signature but the image is named -unsigned"
    printf '%s\n' "$details" | grep -q '^Signature=adhoc' && fail "the app's signature is both ad hoc and Developer ID"
    for code in "$dmg" "$app/Contents/MacOS/tmux"; do
        codesign -d --verbose=2 "$code" 2>&1 | grep -q '^Authority=Developer ID Application: ' \
            || fail "$(basename "$code") is not signed with a Developer ID"
    done
    codesign --verify --strict "$dmg" || fail "the disk image's signature does not verify"
    # The tickets are stapled, so Gatekeeper can accept the image and the app on a Mac that is offline.
    xcrun stapler validate -q "$dmg" || fail "no valid notarization ticket is stapled to the disk image"
    xcrun stapler validate -q "$app" || fail "no valid notarization ticket is stapled to the app"
    # What Gatekeeper will say on someone else's Mac: accepted, and as notarized, not only as signed.
    assess() {
        what="$1"
        shift
        verdict="$(spctl --assess --verbose=2 "$@" 2>&1)" || fail "Gatekeeper rejects $what: $verdict"
        printf '%s\n' "$verdict" | grep -q 'source=Notarized Developer ID' \
            || fail "Gatekeeper accepts $what, but not as notarized: $verdict"
    }
    assess "the disk image" --type open --context context:primary-signature "$dmg"
    assess "the app" --type execute "$app"
    pass "Developer ID signed, notarized and stapled: Gatekeeper accepts the image and the app as notarized"
elif printf '%s\n' "$details" | grep -q '^Signature=adhoc'; then
    [ -z "$release" ] || fail "$(basename "$dmg") claims to be a release, but its app is signed ad hoc and not notarized"
    echo "ad hoc: this package is signed ad hoc and not notarized. It is a packaging check, not a release;"
    echo "        on another Mac it opens only through Privacy & Security > Open Anyway."
else
    fail "the app is signed neither ad hoc nor with a Developer ID: $details"
fi

# Both architectures in both programs, each built for macOS 13.0 (so a Mac on 13 can load it).
for binary in Listo tmux; do
    file="$app/Contents/MacOS/$binary"
    for arch in arm64 x86_64; do
        lipo "$file" -verify_arch "$arch" || fail "$binary lacks $arch"
        minos="$(vtool -arch "$arch" -show-build "$file" | awk '$1 == "minos" { print $2 }')"
        [ "$minos" = 13.0 ] || fail "$binary ($arch) targets macOS ${minos:-?}, not 13.0"
    done
done
pass "arm64 and x86_64 in Listo and tmux, both targeting macOS 13.0"

minimum="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app/Contents/Info.plist")"
[ "$minimum" = 13.0 ] || fail "LSMinimumSystemVersion is $minimum, not 13.0"
pass "LSMinimumSystemVersion is 13.0"

# The notices: Listo's own, word for word, and one for each library built into tmux.
licenses="$app/Contents/Resources/Licenses"
cmp -s "$root/LICENSE" "$licenses/LICENSE-Listo.txt" || fail "LICENSE-Listo.txt is missing or differs from LICENSE"
for name in tmux libevent utf8proc; do
    [ -s "$licenses/LICENSE-$name.txt" ] || fail "LICENSE-$name.txt is missing or empty"
done
# tmux's COPYING alone only says the code is under the license at the top of each file, so the
# notice has to go on with the notices of the files themselves (scripts/license-notices.py).
grep -q '^PER-FILE NOTICES$' "$licenses/LICENSE-tmux.txt" && grep -q '^Notice 1 of ' "$licenses/LICENSE-tmux.txt" \
    || fail "LICENSE-tmux.txt holds only tmux's COPYING, not the per-file notices of what is compiled in"
pass "LICENSE-Listo.txt and the tmux (with its per-file notices), libevent and utf8proc notices are in the bundle"

# The app's own executable, run as the engine against a stand-in for Claude Code and with the tmux
# inside the bundle: it has to load (dyld, AppKit, the signature under the hardened runtime), find
# its tmux, start a session and report ready, then quit when its input closes. Started with a bare
# environment, the way Finder starts an app.
smoke() {
    arch="$1"
    if [ "$arch" != "$(uname -m)" ] && ! arch "-$arch" /usr/bin/true 2>/dev/null; then
        echo "skipped: no way to run the $arch half on this Mac (no Rosetta)"
        return 0
    fi
    LISTO_SMOKE_ARCH="$arch" LISTO_SMOKE_APP="$app" LISTO_SMOKE_TMP="$sockets" \
        LISTO_SMOKE_CLAUDE="$root/tests/engine/fake_claude.py" LISTO_SMOKE_DIR="$work" \
        /usr/bin/python3 -B -I - <<'PY' || fail "the app did not start as the engine on $arch"
import json, os, select, subprocess, sys, tempfile, time
arch, app = os.environ["LISTO_SMOKE_ARCH"], os.environ["LISTO_SMOKE_APP"]
workspace = tempfile.mkdtemp(dir=os.environ["LISTO_SMOKE_DIR"])
environment = {
    "HOME": os.environ.get("HOME", "/"), "USER": os.environ.get("USER", ""),
    "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": os.environ.get("TMPDIR", "/tmp"),
    "LISTO_CLAUDE": os.environ["LISTO_SMOKE_CLAUDE"], "LISTO_LOGIN_ENV": "0",
    "LISTO_WORKSPACE": workspace, "LISTO_LOG_DIR": workspace, "LISTO_TMP": os.environ["LISTO_SMOKE_TMP"],
}
process = subprocess.Popen(["arch", f"-{arch}", f"{app}/Contents/MacOS/Listo", "--engine"], text=True, env=environment,
                           stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def stop():
    try:
        process.stdin.close()
    except OSError:
        pass
    try:
        return process.wait(15)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
        return None
events, deadline = [], time.monotonic() + 90
while time.monotonic() < deadline:
    if not select.select([process.stdout], [], [], 1)[0]:
        if process.poll() is not None:
            break
        continue
    line = process.stdout.readline()
    if not line:
        break
    events.append(json.loads(line))
    if events[-1]["state"] == "ready":
        break
if not events or events[-1]["state"] != "ready":
    status = stop()
    sys.exit(f"no ready event on {arch}; events {events}, exit status {status}, stderr: {process.stderr.read()[-500:]}")
# The tmux server that is running is the one inside the bundle, not one found on the PATH.
running = subprocess.run(["ps", "-axo", "comm="], capture_output=True, text=True).stdout
bundled = f"{app}/Contents/MacOS/tmux"
if bundled not in running:
    stop()
    sys.exit(f"the engine did not start the tmux inside the app ({bundled})")
status = stop()
if status != 0:
    sys.exit(f"the engine exited with status {status} after its input closed; stderr: {process.stderr.read()[-500:]}")
print(f"ok: the app's executable served the engine protocol on {arch} with its own tmux")
PY
}
for arch in arm64 x86_64; do smoke "$arch"; done
echo "verify-package: everything checked out for $dmg"
