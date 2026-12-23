#!/bin/sh
# Builds and launches AgentIsland signed with a real Apple Development identity
# instead of the ad-hoc signature `swift build` applies by default.
#
# Why this exists: an ad-hoc signature's identifier is derived from the binary's
# own content hash, so it changes on every rebuild. AgentIsland reads the
# "Claude Code-credentials" Keychain item (see ClaudeUsageClient.swift), and
# macOS can only remember an "Always Allow" grant for a *stable* app identity —
# with a hash that changes every build, it can't, so it re-prompts for your
# password on every single launch. Signing with a real certificate (whose Team
# ID stays constant across rebuilds) fixes that: approve the prompt once, and it
# stays approved for future builds too.
#
# Uses the first "Apple Development" identity in your keychain. To pick a
# specific one, set AGENTISLAND_CODESIGN_IDENTITY to its hash from
# `security find-identity -v -p codesigning`. With none, falls back to ad-hoc.
#
# `./run-signed.sh --install` also copies the signed app to
# ~/Applications/AgentIsland.app and launches that copy. "Start with macOS"
# only registers an installed copy: a login item pointing into this
# checkout's .build would run whatever anything with write access to the
# checkout (a coding agent, say) left there, at every login.
set -e
APP=".build/AgentIsland.app"
INSTALL=0
if [ "${1:-}" = "--install" ]; then
  INSTALL=1
fi

mkdir -p .build/cache/clang .build/cache/swiftpm
export CLANG_MODULE_CACHE_PATH="$PWD/.build/cache/clang"
export SWIFTPM_HOME="$PWD/.build/cache/swiftpm"

swift build --disable-sandbox
# Ask SwiftPM where it put the binary — the path changed between toolchains
# (.build/arm64-apple-macosx/debug → .build/out/Products/Debug), and a
# hardcoded one silently kept shipping a stale build.
BINARY="$(swift build --disable-sandbox --show-bin-path)/AgentIsland"

IDENTITY="${AGENTISLAND_CODESIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  # The hash, not the name: a duplicate cert with the same name makes codesign
  # fail as "ambiguous", which aborted this script before relaunching.
  IDENTITY="$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')"
fi
if [ -z "$IDENTITY" ]; then
  echo "run-signed.sh: no Apple Development identity found; signing ad-hoc (expect a Keychain prompt after every rebuild if live Claude usage is on)." >&2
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

# --options runtime = hardened runtime: dyld ignores DYLD_* injection
# variables and only loads libraries from Apple or the same team, so other code
# can't be loaded into this process that way. (It doesn't make the Claude
# token private if Claude Code's Keychain item is readable by `security`.)
codesign --force --deep --options runtime --sign "$IDENTITY" "$APP"
pkill -x AgentIsland 2>/dev/null || true

if [ "$INSTALL" = 1 ]; then
  DEST="$HOME/Applications/AgentIsland.app"
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  ditto "$APP" "$DEST"   # ditto keeps the signature intact
  APP="$DEST"
fi

# `open`, not `exec` — launches the app as its own detached process so it
# keeps running after this terminal closes. To watch live stderr (e.g. for
# debugging), run the binary directly instead:
#   .build/AgentIsland.app/Contents/MacOS/AgentIsland
open "$APP"
