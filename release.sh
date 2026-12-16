#!/usr/bin/env bash
# release.sh — build, sign, notarize, package, and publish a MokaRig release.
#
# Usage:
#   ./release.sh 0.1.1     explicit version (must be > the current published release)
#   ./release.sh           auto-increment the patch of the current published release
#
# One-time prerequisites (already done on your machine unless noted):
#   Terminal allowed to control Finder, which lays out the DMG window (macOS asks once)
#   brew install cmark                                # renders release notes
#   xcrun notarytool store-credentials "mokarig-notary" \
#       --apple-id <apple-id> --team-id G3RSHR4W5U --password <app-specific-pw>
#   npm install -g wrangler && wrangler login        # for R2 upload
#   A "Developer ID Installer" certificate, then set INSTALLER_SIGN_ID below, to sign the
#   guest agent installer. Without it the installer ships unsigned, and the agent inside
#   it is still signed with SIGN_ID.
#
# The script expects to be run from the repo root (where MokaRig.xcodeproj lives).

set -euo pipefail

# ----------------------------- configuration -------------------------------
SCHEME="MokaRig"
PROJECT="MokaRig.xcodeproj"          # switch to -workspace if you adopt one
SIGN_ID="Developer ID Application: GigaRip LLC (G3RSHR4W5U)"
INSTALLER_SIGN_ID=""
NOTARY_PROFILE="mokarig-notary"
BUCKET="mokarig-downloads"
PUBLIC_BASE="https://downloads.mokarig.com"
RELEASES_DIR="$HOME/MokaRigReleases"
# HiDPI-aware background for the DMG window. A single .tiff carrying both the
# 540x360 and 1080x720 reps (built with `tiffutil -cathidpicheck`); Finder picks
# the rep matching the display, so Retina Macs get the sharp 2x image. Finder is
# given one file, so the Retina rep must be baked into this one file rather than
# left as a sibling @2x.png. Everything but the grey
# arrow is transparent, so Finder's own window background shows through and follows
# light and dark mode. Finder draws item names black in light mode and white in
# dark, so an opaque background of any one colour would hide them in one of the two.
BG_IMAGE="packaging/dmg-background.tiff"
# Renders the exported app's icon as macOS draws it, rounded and shaded, for the
# mounted volume's icon and the DMG file's own icon.
RENDER_APP_ICON="packaging/render-app-icon.swift"
# Per-version release notes. Each ReleaseNotes/<x.y.z>.md is the single source of
# truth for that version's changes; cmark renders it into the stylesheet below and
# generate_appcast embeds the result as the appcast item's <description>, which
# Sparkle shows in the update prompt.
RELEASE_NOTES_DIR="ReleaseNotes"
RELEASE_NOTES_CSS="packaging/release-notes.css"
# ---------------------------------------------------------------------------

# --- Require a clean, fully-pushed checkout ---------------------------------
# The archive step builds the working directory and the tag written at the end
# marks HEAD, so a release must come from a commit that is both the whole story
# (nothing uncommitted) and already on the remote (nothing unpushed) — otherwise
# the tag points at code no one else can fetch. Set ALLOW_DIRTY=1 to bypass all
# three checks for a deliberate one-off.
if [ "${ALLOW_DIRTY:-0}" != "1" ]; then
	# (a) nothing unstaged, staged, or untracked.
	if [ -n "$(git status --porcelain)" ]; then
		echo "error: working tree is not clean — commit or stash first." >&2
		echo "       Set ALLOW_DIRTY=1 to override. Changes below:" >&2
		git status --short >&2
		exit 1
	fi
	# (b) on a branch that tracks an upstream — otherwise 'pushed' is unverifiable.
	upstream=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) || {
		echo "error: HEAD has no upstream branch, so it can't be confirmed pushed." >&2
		echo "       Push and set tracking (git push -u origin <branch>), or ALLOW_DIRTY=1." >&2
		exit 1
	}
	# (c) no local commits ahead of the remote.
	unpushed=$(git rev-list --count "$upstream"..HEAD)
	if [ "$unpushed" -ne 0 ]; then
		echo "error: $unpushed local commit(s) not pushed to $upstream — push first." >&2
		echo "       Set ALLOW_DIRTY=1 to override. Unpushed commits below:" >&2
		git log --oneline "$upstream"..HEAD >&2
		exit 1
	fi
fi

# --- Resolve the target version against R2 (the source of truth) -----------
# The appcast in R2 lists every published DMG; the highest version there is the
# current release. Fetch it before anything else — both auto-versioning and the
# no-downgrade guard below must agree with what clients actually see. A missing
# appcast means a genuine first release; any other failure means we can't read
# the source of truth, so we refuse to guess a version and exit.
APPCAST_TMP="$(mktemp)"
R2_ERR="$(mktemp)"
trap 'rm -f "$APPCAST_TMP" "$R2_ERR"' EXIT
if wrangler r2 object get "$BUCKET/appcast.xml" --file "$APPCAST_TMP" --remote 2>"$R2_ERR"; then
	HAVE_APPCAST=1
	CURRENT_VERSION=$(grep -oE 'MokaRig-[0-9]+\.[0-9]+\.[0-9]+\.dmg' "$APPCAST_TMP" \
		| sed -E 's/^MokaRig-([0-9.]+)\.dmg$/\1/' | sort -V | tail -1 || true)
elif grep -qiE 'does not exist|not found|no such key|nosuchkey|404|10007' "$R2_ERR"; then
	# The bucket has no appcast yet — a genuine first release, not an R2 failure.
	HAVE_APPCAST=0
	CURRENT_VERSION=""
else
	echo "error: cannot read the release feed (appcast.xml) from R2 — refusing to guess" >&2
	echo "       the current version. R2 is the source of truth; fix access and retry." >&2
	echo "----- wrangler output -----" >&2
	cat "$R2_ERR" >&2
	exit 1
fi

if [ -n "${1:-}" ]; then
	VERSION="$1"
	[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: '$VERSION' is not semver (x.y.z)"; exit 1; }
	if [ -n "$CURRENT_VERSION" ]; then
		if [ "$VERSION" = "$CURRENT_VERSION" ]; then
			echo "error: $VERSION is already the published release — versions are immutable. Bump it."
			exit 1
		fi
		# sort -V puts the newer version last; if that isn't $VERSION, it's a downgrade.
		if [ "$(printf '%s\n%s\n' "$VERSION" "$CURRENT_VERSION" | sort -V | tail -1)" != "$VERSION" ]; then
			echo "error: $VERSION is older than the published release $CURRENT_VERSION."
			echo "       Releases must move forward — choose a version above $CURRENT_VERSION."
			exit 1
		fi
	fi
else
	# No version given: ship the next patch after the current published release.
	if [ -z "$CURRENT_VERSION" ]; then
		echo "error: no published release found in R2 — specify the first version explicitly,"
		echo "       e.g. ./release.sh 0.1.0"
		exit 1
	fi
	IFS=. read -r _maj _min _pat <<< "$CURRENT_VERSION"
	VERSION="$_maj.$_min.$((_pat + 1))"
	echo "==> No version given; auto-incrementing $CURRENT_VERSION -> $VERSION"
fi

# --- Require release notes before the long build (fail fast) ----------------
# Every update shows notes in Sparkle's prompt, so a release without them is a
# mistake. Validate here, not after a 15-minute archive.
NOTES_MD="$RELEASE_NOTES_DIR/$VERSION.md"
command -v cmark >/dev/null || { echo "error: cmark not found — run 'brew install cmark'"; exit 1; }
[ -f "$RELEASE_NOTES_CSS" ] || { echo "error: release-notes stylesheet '$RELEASE_NOTES_CSS' not found"; exit 1; }
[ -f "$NOTES_MD" ] || { echo "error: release notes '$NOTES_MD' not found — write them before releasing $VERSION"; exit 1; }
if grep -q 'RELEASE-NOTES-TODO' "$NOTES_MD"; then
	echo "error: '$NOTES_MD' still has the RELEASE-NOTES-TODO placeholder — fill in the real notes."
	exit 1
fi

WORK="$RELEASES_DIR/MokaRig-$VERSION"
ARCHIVE="$WORK/MokaRig.xcarchive"
EXPORT_DIR="$WORK/export"
DMG="$RELEASES_DIR/MokaRig-$VERSION.dmg"
APP="$EXPORT_DIR/MokaRig.app"

echo "==> Releasing MokaRig $VERSION"
mkdir -p "$WORK"

# --- 1. Stamp version numbers ----------------------------------------------
# CFBundleVersion (build number) must increase monotonically for Sparkle.
# A UTC timestamp (yymmddHHMM) always increases and — unlike a commit count —
# survives history rewrites such as squashing. It stays below 2^32, so it is a
# valid CFBundleVersion component. Don't cut two releases within the same minute.
BUILD_NUMBER=$(date -u +%y%m%d%H%M)
echo "==> Version $VERSION (build $BUILD_NUMBER)"
#xcrun agvtool new-marketing-version "$VERSION" >/dev/null
#xcrun agvtool new-version -all "$BUILD_NUMBER" >/dev/null

# --- 2. Archive (Release, arm64) --------------------------------------------
echo "==> Archiving"
#xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
#  -destination 'generic/platform=macOS' \
#  archive -archivePath "$ARCHIVE" -quiet
# -allowProvisioningUpdates lets Xcode fetch the provisioning profiles that the
# restricted com.apple.vm.networking entitlement needs, using the account signed
# in to Xcode.
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
	-destination 'generic/platform=macOS' \
	-allowProvisioningUpdates \
	MARKETING_VERSION="$VERSION" \
	CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
	AGENT_SIGN_ID="$SIGN_ID" \
	INSTALLER_SIGN_ID="$INSTALLER_SIGN_ID" \
	archive -archivePath "$ARCHIVE" -quiet

# --- 3. Export with Developer ID signing ------------------------------------
echo "==> Exporting signed app"
EXPORT_PLIST="$WORK/ExportOptions.plist"
cat > "$EXPORT_PLIST" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>destination</key>
    <string>export</string>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" \
	-exportOptionsPlist "$EXPORT_PLIST" -exportPath "$EXPORT_DIR" \
	-allowProvisioningUpdates -quiet

[ -d "$APP" ] || { echo "error: export did not produce $APP"; exit 1; }

# A restricted entitlement without a Developer ID provisioning profile that grants
# it signs and notarizes cleanly, but macOS refuses to launch the app.
PROFILE="$APP/Contents/embedded.provisionprofile"
[ -f "$PROFILE" ] || { echo "error: $APP has no embedded provisioning profile"; exit 1; }
security cms -D -i "$PROFILE" 2>/dev/null | grep -q "com.apple.vm.networking" \
	|| { echo "error: the embedded provisioning profile doesn't grant com.apple.vm.networking"; exit 1; }
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "com.apple.vm.networking" \
	|| { echo "error: $APP isn't signed with com.apple.vm.networking"; exit 1; }

# --- 4. Build the DMG --------------------------------------------------------
# Built with diskutil image, which replaces hdiutil's create, attach, resize, and
# convert as of macOS 27: a blank read-write image is mounted out of Finder's
# sight, filled, laid out by Finder, and converted to a compressed read-only
# image. The image is APFS, which every Mac this app runs on reads.
echo "==> Building DMG"
# R2 is the source of truth for what's published, and the guard above already
# rejected any already-released version, so a leftover local DMG from an aborted
# run is safe to discard.
rm -f "$DMG"
[ -f "$BG_IMAGE" ] || { echo "error: DMG background '$BG_IMAGE' is missing"; exit 1; }
[ -f "$RENDER_APP_ICON" ] || { echo "error: '$RENDER_APP_ICON' is missing"; exit 1; }

VOLUME_NAME="MokaRig"
APP_NAME="$(basename "$APP")"
RW_DMG="$WORK/MokaRig-rw.dmg"
rm -f "$RW_DMG"
# Finder names a volume mounted outside /Volumes after its mount point, and the
# layout script finds the volume by that name, so the name is made unique to keep
# it from matching any other volume.
MOUNT_DIR="$(mktemp -u "$WORK/MokaRig-dmg.XXXXXX")"
DMG_DEVICE=""
eject_dmg() {
	if [ -n "$DMG_DEVICE" ]; then
		diskutil eject "$DMG_DEVICE" >/dev/null || true
		DMG_DEVICE=""
	fi
}
# Replaces the trap set when the appcast was fetched, so it keeps that cleanup.
trap 'eject_dmg; rm -f "$APPCAST_TMP" "$R2_ERR"' EXIT

# diskutil reports progress as it goes, so its output is kept in a log and shown
# only if it fails. The read-write image only has to hold the app with room to
# spare; its free space compresses to almost nothing in the final image.
DISKUTIL_LOG="$WORK/diskutil.log"
APP_MEGABYTES=$(du -sm "$APP" | cut -f1)
diskutil image create blank --fs APFS --size "$((APP_MEGABYTES * 2 + 64))m" \
	--volumeName "$VOLUME_NAME" "$RW_DMG" >"$DISKUTIL_LOG" 2>&1 \
	|| { cat "$DISKUTIL_LOG"; exit 1; }
DMG_DEVICE=$(diskutil image attach --nobrowse --mountPoint "$MOUNT_DIR" "$RW_DMG" \
	| awk '/^\/dev\//{ print $1; exit }')
[ -n "$DMG_DEVICE" ] && [ -d "$MOUNT_DIR" ] || { echo "error: the read-write image did not mount"; exit 1; }

ditto "$APP" "$MOUNT_DIR/$APP_NAME"
ln -s /Applications "$MOUNT_DIR/Applications"
mkdir "$MOUNT_DIR/.background"
cp "$BG_IMAGE" "$MOUNT_DIR/.background/dmg-background.tiff"

# The icon shows on the mounted volume (desktop, Finder sidebar, window title bar)
# and, from step 6.5, on the DMG file itself. It is the app's icon as macOS draws
# it, because a volume or file icon is shown exactly as given, without the rounding
# and shading macOS applies when it shows the app.
VOLUME_ICONSET="$WORK/VolumeIcon.iconset"
VOLUME_ICON="$WORK/VolumeIcon.icns"
rm -rf "$VOLUME_ICONSET"
swift "$RENDER_APP_ICON" "$APP" "$VOLUME_ICONSET"
iconutil -c icns -o "$VOLUME_ICON" "$VOLUME_ICONSET"
cp "$VOLUME_ICON" "$MOUNT_DIR/.VolumeIcon.icns"
# The volume shows its icon only with the custom icon flag set on its root. Finder
# flags are bytes 8 and 9 of the 32-byte FinderInfo, and 0x0400 is the custom icon
# flag. Writing it directly avoids SetFile, deprecated since Xcode 6.
xattr -wx com.apple.FinderInfo 0000000000000000040000000000000000000000000000000000000000000000 "$MOUNT_DIR"

# Finder takes a moment to notice a volume that was just mounted, and asking it
# about the volume before then fails, so wait for it.
DISK_NAME="$(basename "$MOUNT_DIR")"
FINDER_SEES_DISK=0
for _ in $(seq 1 30); do
	if [ "$(osascript -e "tell application \"Finder\" to exists disk \"$DISK_NAME\"")" = "true" ]; then
		FINDER_SEES_DISK=1
		break
	fi
	sleep 1
done
[ "$FINDER_SEES_DISK" -eq 1 ] || { echo "error: Finder never saw the DMG volume $DISK_NAME, so it cannot lay out its window"; exit 1; }

# The window is laid out the way create-dmg did it: icon view with no toolbar or
# status bar, the background, every item moved out of sight before the two that
# are shown are placed, so hidden files stay hidden even for someone who shows
# them, and the window closed, reopened, and nudged so Finder takes its size as set
# rather than as it first opened. Unlike create-dmg, the script ends by closing the
# window: Finder writes a window's layout to .DS_Store when it closes, and only
# sometimes before, so leaving it open made the wait for .DS_Store hit or miss.
osascript - "$DISK_NAME" "$APP_NAME" >/dev/null <<'APPLESCRIPT'
on run {diskName, appName}
	tell application "Finder"
		tell disk diskName
			open
			tell container window
				set current view to icon view
				set toolbar visible to false
				set statusbar visible to false
				set the bounds to {10, 60, 550, 420}
				set position of every item to {640, 100}
			end tell
			set viewOptions to the icon view options of container window
			tell viewOptions
				set icon size to 128
				set text size to 16
				set arrangement to not arranged
			end tell
			set background picture of viewOptions to file ".background:dmg-background.tiff"
			set position of item appName to {130, 160}
			set position of item "Applications" to {400, 160}
			close
			open
			delay 1
			tell container window to set the bounds to {10, 60, 540, 410}
			delay 1
			tell container window to set the bounds to {10, 60, 550, 420}
			delay 1
			close
		end tell
	end tell
end run
APPLESCRIPT

# Waits up to the given number of seconds for Finder to have written .DS_Store.
wait_for_layout() {
	for _ in $(seq 1 "$1"); do
		[ -s "$MOUNT_DIR/.DS_Store" ] && return 0
		sleep 1
	done
	return 1
}
if ! wait_for_layout 30; then
	# Opening and closing the window again is another chance for Finder to write
	# what it holds.
	osascript - "$DISK_NAME" >/dev/null <<'APPLESCRIPT'
on run {diskName}
	tell application "Finder"
		tell disk diskName
			open
			delay 1
			close
		end tell
	end tell
end run
APPLESCRIPT
	wait_for_layout 30 || { echo "error: Finder did not save the DMG window's layout"; exit 1; }
fi

chmod -Rf go-w "$MOUNT_DIR" || true
rm -rf "$MOUNT_DIR/.fseventsd"
eject_dmg

diskutil image create from --format ULFO "$RW_DMG" "$DMG" >"$DISKUTIL_LOG" 2>&1 \
	|| { cat "$DISKUTIL_LOG"; exit 1; }
rm -f "$RW_DMG"

# --- 5. Sign, notarize, staple the DMG ---------------------------------------
# Notarizing the DMG scans and notarizes the nested app as well.
echo "==> Signing DMG"
codesign --sign "$SIGN_ID" --timestamp "$DMG"

echo "==> Notarizing (this blocks until Apple responds)"
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait

echo "==> Stapling"
xcrun stapler staple "$DMG"

# --- 6. Verify like a stranger ------------------------------------------------
echo "==> Verifying"
spctl -a -t open --context context:primary-signature -vv "$DMG" 2>&1 | grep -q "accepted" \
	|| { echo "error: Gatekeeper did not accept the DMG"; exit 1; }
xcrun stapler validate "$DMG" >/dev/null

# --- 6.5. Give the DMG file its icon -------------------------------------------
# A file's custom icon lives in its extended attributes, outside the data the
# signature and the stapled ticket cover, so it goes on after stapling and leaves
# both intact. It shows wherever the file is copied Mac to Mac. R2 and every web
# download carry only the data, so a downloaded DMG shows the generic disk image
# icon, while the volume it mounts shows the app's.
echo "==> Setting the DMG's icon"
osascript -l JavaScript - "$VOLUME_ICON" "$DMG" <<'JXA'
ObjC.import('AppKit');
function run(argv) {
	const image = $.NSImage.alloc.initWithContentsOfFile(argv[0]);
	if (!image || image.isNil()) {
		throw new Error('could not read ' + argv[0]);
	}
	if (!$.NSWorkspace.sharedWorkspace.setIconForFileOptions(image, argv[1], 0)) {
		throw new Error('could not set the icon on ' + argv[1]);
	}
}
JXA
codesign --verify "$DMG" || { echo "error: setting the DMG's icon broke its signature"; exit 1; }
xcrun stapler validate "$DMG" >/dev/null || { echo "error: setting the DMG's icon broke its stapled ticket"; exit 1; }

# --- 7. Upload to R2 -----------------------------------------------------------
echo "==> Uploading to R2"
# Wrangler sends a Content-Type only when given one, so each upload names its type.
wrangler r2 object put "$BUCKET/MokaRig-$VERSION.dmg" --file "$DMG" \
	--content-type "application/x-apple-diskimage" --remote
# Stable alias for the website download button:
wrangler r2 object put "$BUCKET/MokaRig.dmg" --file "$DMG" \
	--content-type "application/x-apple-diskimage" --remote

# --- 8. Sync the published feed state from R2 ---------------------------------
# generate_appcast rebuilds the feed from whatever DMGs are in RELEASES_DIR, so a
# release from a machine missing older DMGs would silently drop them from the feed.
# Treat R2 as the source of truth: pull every DMG referenced by the appcast we
# already fetched above, so the regenerated feed stays complete no matter which
# machine releases.
echo "==> Syncing published feed from R2"
mkdir -p "$RELEASES_DIR"
if [ "$HAVE_APPCAST" -eq 1 ]; then
	for name in $(grep -oE 'MokaRig-[0-9.]+\.dmg' "$APPCAST_TMP" | sort -u); do
		[ -f "$RELEASES_DIR/$name" ] && continue
		echo "    fetching $name"
		wrangler r2 object get "$BUCKET/$name" --file "$RELEASES_DIR/$name" --remote 2>/dev/null \
			|| echo "    warning: $name is in the appcast but missing from R2"
	done
else
	echo "    no existing appcast in R2 (first release?) — continuing"
fi

# --- 8.5. Render and upload release notes for every version present -----------
# generate_appcast writes a <sparkle:releaseNotesLink> pointing at a same-basename
# *.html on the download host — it does NOT embed the notes inline — so each file
# must be uploaded next to its DMG or Sparkle shows "An error occurred while
# downloading the release notes". generate_appcast rewrites the whole feed every
# run, so render and upload notes for EVERY DMG in RELEASES_DIR that still has a
# markdown file in the repo; that also heals older versions missing from R2.
echo "==> Rendering and uploading release notes"
for dmg in "$RELEASES_DIR"/MokaRig-*.dmg; do
	[ -e "$dmg" ] || continue
	base=$(basename "$dmg" .dmg)          # MokaRig-x.y.z
	md="$RELEASE_NOTES_DIR/${base#MokaRig-}.md"
	[ -f "$md" ] || continue              # releases predating notes: leave without
	{
		printf '<!doctype html>\n<html>\n<head>\n<meta charset="utf-8">\n<title>%s</title>\n<style>\n' "$base"
		cat "$RELEASE_NOTES_CSS"
		printf '</style>\n</head>\n<body>\n<article class="notes">\n'
		cmark "$md"
		printf '</article>\n</body>\n</html>\n'
	} > "$RELEASES_DIR/$base.html"
	# text/html (not the default octet-stream) so Sparkle's WKWebView renders it.
	wrangler r2 object put "$BUCKET/$base.html" --file "$RELEASES_DIR/$base.html" \
		--content-type "text/html;charset=utf-8" --remote
done

# --- 9. Generate and publish the Sparkle appcast ------------------------------
# generate_appcast (re)writes appcast.xml from the DMGs now in RELEASES_DIR (synced
# from R2 above plus this release), EdDSA-signing each enclosure whose embedded app
# has a SUPublicEDKey matching the login-keychain key.
echo "==> Generating appcast"
# Sparkle's tools ship as an SPM binary artifact, resolved into DerivedData by
# the archive step above. Override SPARKLE_BIN to point elsewhere.
SPARKLE_BIN="${SPARKLE_BIN:-$(ls -td "$HOME"/Library/Developer/Xcode/DerivedData/MokaRig-*/SourcePackages/artifacts/sparkle/Sparkle/bin 2>/dev/null | head -1)}"
GENERATE_APPCAST="$SPARKLE_BIN/generate_appcast"
[ -x "$GENERATE_APPCAST" ] || { echo "error: generate_appcast not found; set SPARKLE_BIN (looked in '$SPARKLE_BIN')"; exit 1; }

# --maximum-deltas 0 keeps every release a single self-contained DMG; enable
# deltas later by also uploading the generated *.delta files alongside appcast.xml.
"$GENERATE_APPCAST" \
	--download-url-prefix "$PUBLIC_BASE/" \
	--maximum-deltas 0 \
	"$RELEASES_DIR"

APPCAST="$RELEASES_DIR/appcast.xml"
[ -f "$APPCAST" ] || { echo "error: generate_appcast did not produce $APPCAST"; exit 1; }

# generate_appcast signs an enclosure only if the app inside the DMG carries a
# SUPublicEDKey matching the keychain key; on mismatch it emits an *unsigned*
# entry with only a warning. Since MokaRig ships SUPublicEDKey, clients reject
# unsigned updates — so refuse to publish a feed whose new entry isn't signed.
if ! grep -F "MokaRig-$VERSION.dmg" "$APPCAST" | grep -q 'edSignature'; then
	echo "error: appcast entry for $VERSION is not EdDSA-signed."
	echo "       The app's SUPublicEDKey likely doesn't match the keychain key."
	echo "       Run '$SPARKLE_BIN/generate_keys -p' and compare to Info.plist."
	exit 1
fi

echo "==> Uploading appcast"
# appcast.xml is mutable (rewritten each release), unlike the immutable versioned
# DMGs — keep its CDN cache TTL short so clients see new versions promptly.
wrangler r2 object put "$BUCKET/appcast.xml" --file "$APPCAST" \
	--content-type "application/xml" --remote

# --- 11. Tag the released commit ----------------------------------------------
# The tree was clean before the build (guard above), so HEAD is exactly what
# shipped. Tag and push it now that the release is live. Best-effort: the release
# is already published, so a tag or push hiccup warns instead of failing.
echo "==> Tagging v$VERSION"
if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
	echo "    tag v$VERSION already exists — leaving it untouched"
elif git tag "v$VERSION"; then
	git push origin "v$VERSION" \
		|| echo "    warning: tag created locally but push failed — run: git push origin v$VERSION"
else
	echo "    warning: could not create tag v$VERSION — tag manually: git tag v$VERSION && git push origin v$VERSION"
fi

echo ""
echo "==> Done."
echo "    $PUBLIC_BASE/MokaRig-$VERSION.dmg"
echo "    $PUBLIC_BASE/MokaRig.dmg  (stable alias)"
echo "    $PUBLIC_BASE/appcast.xml  (Sparkle feed)"
echo ""
echo "    Next: test the download in Safari on another Mac."
