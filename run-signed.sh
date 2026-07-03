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
IDENTITY="YOUR_IDENTITY_HASH"
BINARY=".build/arm64-apple-macosx/debug/AgentIsland"

swift build
codesign --force --sign "$IDENTITY" --identifier "io.github.j-forsman.AgentIsland" "$BINARY"
exec "$BINARY"
