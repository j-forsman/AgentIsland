#!/bin/sh
# Builds and launches AgentIsland signed with a real Apple Development identity
# instead of the ad-hoc signature `swift build` applies by default.
#
# Why this exists: an ad-hoc signature's identifier is derived from the binary's
# own content hash, so it changes on every rebuild. AgentIsland reads/writes the
# "Claude Code-credentials" Keychain item (see ClaudeUsageClient.swift), and
# macOS can only remember an "Always Allow" grant for a *stable* app identity —
# with a hash that changes every build, it can't, so it re-prompts for your
# password on every single launch. Signing with a real certificate (whose Team
# ID stays constant across rebuilds) fixes that: approve the prompt once, and it
# stays approved for future builds too.
#
# If this identity stops matching (e.g. it expired or you're on a different
# Mac), run `security find-identity -v -p codesigning` and swap in your own
# "Apple Development" entry's hash below.
set -e
DEFAULT_IDENTITY="YOUR_IDENTITY_HASH"
APP=".build/AgentIsland.app"

mkdir -p .build/cache/clang .build/cache/swiftpm
export CLANG_MODULE_CACHE_PATH="$PWD/.build/cache/clang"
export SWIFTPM_HOME="$PWD/.build/cache/swiftpm"

swift build --disable-sandbox
# Ask SwiftPM where it put the binary — the path changed between toolchains
# (.build/arm64-apple-macosx/debug → .build/out/Products/Debug), and a
# hardcoded one silently kept shipping a stale build.
BINARY="$(swift build --disable-sandbox --show-bin-path)/AgentIsland"

IDENTITY="${AGENTISLAND_CODESIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ] && security find-identity -v -p codesigning | grep -q "$DEFAULT_IDENTITY"; then
  IDENTITY="$DEFAULT_IDENTITY"
fi
if [ -z "$IDENTITY" ]; then
  IDENTITY="$(security find-identity -v -p codesigning | awk -F '"' '/Apple Development/ { print $2; exit }')"
fi
if [ -z "$IDENTITY" ]; then
  IDENTITY="-"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BINARY" "$APP/Contents/MacOS/AgentIsland"
printf 'APPL????' > "$APP/Contents/PkgInfo"

/usr/libexec/PlistBuddy -c 'Clear dict' "$APP/Contents/Info.plist" >/dev/null
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string io.github.j-forsman.AgentIsland' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleName string AgentIsland' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleDisplayName string AgentIsland' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleExecutable string AgentIsland' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundlePackageType string APPL' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleShortVersionString string 1.0' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleVersion string 1' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :LSMinimumSystemVersion string 14.0' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :LSUIElement bool true' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :NSPrincipalClass string NSApplication' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleSupportedPlatforms array' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleSupportedPlatforms:0 string MacOSX' "$APP/Contents/Info.plist"

codesign --force --deep --sign "$IDENTITY" "$APP"
pkill -x AgentIsland 2>/dev/null || true

# `open`, not `exec` — launches the app as its own detached process so it
# keeps running after this terminal closes. To watch live stderr (e.g. for
# debugging), run the binary directly instead:
#   .build/AgentIsland.app/Contents/MacOS/AgentIsland
open "$APP"
