# AgentIsland

AgentIsland is a local-first macOS floating "Dynamic Island" for keeping an eye
on Claude Code and Codex usage limits and sessions.

## Run

```sh
swift run AgentIsland
```

You can also open this folder in Xcode and run the `AgentIsland` executable target.

There is no menu bar icon or Dock icon — the island itself is the whole UI.
Right-click it for Refresh / Settings / Quit.

## What it does

- Sits as a collapsed pill wrapping the physical notch (or a compact pill on
  screens without one), pinned to the top of the screen, and expands on hover.
- Shows Claude's real 5-hour and weekly usage percentage, fetched live from the
  same endpoint the in-app `/usage` panel uses. Falls back to local daily token
  counts from `~/.claude/stats-cache.json` if that call fails.
- Shows Codex's real 5-hour and weekly rate-limit percentage from local session
  `rate_limits` payloads, including a live reset countdown.
- Colors each usage ring by severity (amber approaching the limit, red at/near
  the cap).
- Shows Codex's real app icon (read live from an installed `Codex.app`, with a
  hand-drawn fallback if it's not installed).
- Reads local Codex sessions from `~/.codex/sessions/**/*.jsonl` and local
  Claude sessions from `~/.claude/projects/**/*.jsonl` and
  `~/.claude/sessions/**/*.jsonl`, showing inferred session state and recent
  activity.
- Shows quick routes into the agent config folders and local dev servers on
  ports `3000...9999`.

## Data sources & network use

Everything except one thing is read-only from local files, with no writes to
agent folders, no hook installation, and no approving permissions or stopping
servers.

The one exception: fetching Claude's real usage percentage requires calling
Anthropic's API with the OAuth token Claude Code already stores in your
Keychain (`Claude Code-credentials`). If that token is expired, AgentIsland
refreshes it the same way Claude Code does and writes the refreshed token back
to the Keychain, so your Claude Code login stays valid. See
`ClaudeUsageClient.swift` for the exact endpoints and behavior. If you'd rather
avoid this entirely, disable Claude in Settings — Codex stays fully local
either way.

## Tests

```sh
swift test
```
