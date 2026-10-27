# AgentIsland

AgentIsland is a local-first macOS floating "Dynamic Island" for keeping an eye
on Claude Code and Codex usage limits and sessions.

## Run

```sh
./run-signed.sh
```

Builds and launches AgentIsland signed with a real Apple Development identity
instead of `swift build`'s default ad-hoc signature. Since AgentIsland reads
and writes the "Claude Code-credentials" Keychain item, macOS needs a *stable*
app identity to remember an "Always Allow" grant for it — an ad-hoc signature's
identifier changes on every rebuild, so without this you'd get a Keychain
password prompt on every single launch. It uses the first "Apple Development"
identity in your keychain; set `AGENTISLAND_CODESIGN_IDENTITY` to a hash from
`security find-identity -v -p codesigning` to pick another.

`swift run AgentIsland` / `swift build` still work for quick iteration — you'll
just eat a Keychain prompt each time the binary actually changes.

You can also open this folder in Xcode and run the `AgentIsland` executable target.

There is no menu bar icon or Dock icon — the island itself is the whole UI.
Right-click it for Refresh / Settings / Quit.

## What it does

- Sits as a collapsed pill wrapping the physical notch (or a compact pill on
  screens without one), pinned to the top of the screen, and expands on hover.
- Shows Claude's real 5-hour and weekly usage percentage, fetched live from the
  same endpoint the in-app `/usage` panel uses. Falls back to local daily token
  counts from `~/.claude/stats-cache.json` if that call fails.
- Shows Codex's real 5-hour and weekly rate-limit percentage, fetched live from
  the same backend the Codex CLI uses. Falls back to local session
  `rate_limits` payloads if that call fails. Includes a live reset countdown.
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

Everything except two usage fetches is read-only from local files, with no
writes to agent folders, no hook installation, and no approving permissions or
stopping servers. No data is sent anywhere except to Anthropic and OpenAI
themselves, and only your own token goes to each.

The two exceptions:

- **Claude** — calls Anthropic's `api/oauth/usage` with the OAuth token Claude
  Code already stores in your Keychain (`Claude Code-credentials`). If that
  token is expired, AgentIsland refreshes it the same way Claude Code does and
  writes the refreshed token back to the Keychain, so your Claude Code login
  stays valid. See `ClaudeUsageClient.swift`.
- **Codex** — calls `chatgpt.com/backend-api/wham/usage` with the token the
  Codex CLI stores in `~/.codex/auth.json` (read only, never written). See
  `CodexUsageClient.swift`.

Disable either agent in Settings to turn its network call off.

## Disclaimer

AgentIsland is an unofficial hobby project, not affiliated with or endorsed by
Anthropic or OpenAI. Both usage fetches use **undocumented internal
endpoints** and reuse the official CLIs' own login tokens (including Claude
Code's OAuth client ID). They can change or break without notice, and using
them may not be permitted under your plan's terms of service — check
Anthropic's and OpenAI's terms yourself and use it at your own risk. If that
matters to you, disable that agent in Settings and its network call stops.

## License

MIT — see [LICENSE](LICENSE).

## Tests

```sh
swift test
```
