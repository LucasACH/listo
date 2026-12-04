#!/bin/sh
# Makes the disk image to hand out: Listo.app signed with a Developer ID, notarized by Apple and
# stapled, so it opens on any Mac without a Gatekeeper warning.
#
# It needs two things that only the owner of an Apple Developer account has:
#
#   LISTO_SIGN_IDENTITY   the certificate's name, as `security find-identity -v -p codesigning`
#                         prints it: "Developer ID Application: Name (TEAMID)"
#   LISTO_NOTARY_PROFILE  a keychain profile holding the notarization credentials, stored once with
#                         xcrun notarytool store-credentials <profile> --apple-id <id> --team-id <TEAMID>
#
# Without them it still builds the disk image, signed ad hoc, to check the packaging. That image
# only opens on other Macs through System Settings > Privacy & Security > Open Anyway.
#
# LISTO_BUNDLE_ID and LISTO_VERSION are passed on to scripts/build.sh. Choose the bundle identifier before
# the first release and never change it: macOS ties the app's permissions and settings to it.
#
# The result lands in .build/release, a symbolic link to the folder of the latest finished run. Each
# run builds in a folder of its own (.build/release.XXXXXX) and only then swaps the link, which is one
# atomic rename, so two runs at once never delete each other's files and .build/release never shows
# a half-made package. The folder the link pointed to before is removed after the swap.
set -eu
cd "$(dirname "$0")/.."
identity="${LISTO_SIGN_IDENTITY:-}"
profile="${LISTO_NOTARY_PROFILE:-}"
version="${LISTO_VERSION:-$(cat VERSION)}"
link="$PWD/.build/release"
mkdir -p "$PWD/.build"
out=""
stage=""
cleanup() { rm -rf "$out" "$stage" "$link.next.$$"; }
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
out="$(mktemp -d "$PWD/.build/release.XXXXXX")"
app="$out/Listo.app"
# A packaging check is named for what it is, so it is never published by mistake.
dmg="$out/Listo-$version$([ -n "$identity" ] || echo -unsigned).dmg"

if [ -n "$identity" ] && [ -z "$profile" ]; then
    echo "release: LISTO_SIGN_IDENTITY is set but LISTO_NOTARY_PROFILE is not. A signed image that is not" >&2
    echo "notarized is still blocked by Gatekeeper, so this stops here." >&2
    exit 1
fi

LISTO_APP="$app" LISTO_SIGN_IDENTITY="${identity:--}" scripts/build.sh

notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$profile" --wait
}

if [ -n "$identity" ]; then
    # The app first, so the ticket stapled to it travels with every copy dragged out of the image
    # and it opens on a Mac that is offline.
    ditto -c -k --keepParent "$app" "$out/Listo.zip"
    notarize "$out/Listo.zip"
    xcrun stapler staple "$app"
    rm "$out/Listo.zip"
fi

# The image: the app next to a shortcut to Applications.
stage="$(mktemp -d)"
ditto "$app" "$stage/Listo.app"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname "Listo" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$dmg"

if [ -n "$identity" ]; then
    codesign --force --timestamp --sign "$identity" "$dmg"
    notarize "$dmg"
    xcrun stapler staple "$dmg"
    # What Gatekeeper will say on someone else's Mac.
    spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
    spctl --assess --type execute --verbose=2 "$app"
fi

# Publish: point .build/release at this run's folder. mv -h renames the new link over the old one
# instead of moving it into the folder the old one points to. A real folder left there by an older
# version of this script is removed first, once.
chmod 755 "$out"
if [ -d "$link" ] && [ ! -L "$link" ]; then
    rm -rf "$link"
fi
previous="$(readlink "$link" 2>/dev/null || true)"
ln -s "$(basename "$out")" "$link.next.$$"
mv -fh "$link.next.$$" "$link"
published="$out"
out=""
case "$previous" in release.??????) [ "$previous" = "$(basename "$published")" ] || rm -rf "$PWD/.build/$previous" ;; esac
dmg="$link/$(basename "$dmg")"
if [ -n "$identity" ]; then
    echo "Ready to publish: $dmg"
else
    echo "Built $dmg with an ad-hoc signature. It is not ready to hand out: set LISTO_SIGN_IDENTITY and"
    echo "LISTO_NOTARY_PROFILE (see the top of this script) for a release."
fi
