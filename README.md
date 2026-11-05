# AgentIsland

AgentIsland is a local-first macOS floating "Dynamic Island" for keeping an eye
on Claude Code and Codex usage limits and sessions.

![AgentIsland expanding from the notch on hover](docs/demo.gif)

## Run

```sh
./run-signed.sh
```

Builds and launches AgentIsland signed with a real Apple Development identity
instead of `swift build`'s default ad-hoc signature. This only matters if you
turn on the optional live Claude usage (see below): it reads and writes the
"Claude Code-credentials" Keychain item, and macOS needs a *stable*
app identity to remember an "Always Allow" grant for it — an ad-hoc signature's
identifier changes on every rebuild, so without this you'd get a Keychain
password prompt on every single launch. It uses the first "Apple Development"
identity in your keychain; set `AGENTISLAND_CODESIGN_IDENTITY` to a hash from
`security find-identity -v -p codesigning` to pick another.

`swift run AgentIsland` / `swift build` still work for quick iteration — with
live Claude usage on, you'll just eat a Keychain prompt each time the binary
actually changes.

You can also open this folder in Xcode and run the `AgentIsland` executable target.

There is no menu bar icon or Dock icon — the island itself is the whole UI.
Right-click it for Refresh / Settings / Quit.

## Claude usage setup

Claude Code hands its status line command your plan's 5-hour and weekly usage
(Pro/Max). `claude-statusline.sh` saves just that part to
`~/.agentisland/claude-rate-limits.json`, which AgentIsland reads — no login
token involved. Add it to `~/.claude/settings.json`:

```json
"statusLine": { "type": "command", "command": "/path/to/AgentIsland/claude-statusline.sh" }
```

Already have a status line? Pass its command as an argument and the script
hands the same input on to it, so it keeps working:

```json
"statusLine": { "type": "command", "command": "/path/to/AgentIsland/claude-statusline.sh 'your-existing-command'" }
```

The numbers update whenever Claude Code gets a response, so they can lag usage
from claude.ai until your next Claude Code message. Only terminal Claude Code
sessions (including IDE terminals) run the status line — the Claude desktop
app's Code tab doesn't, so if you mostly work there, the numbers only move
when you next use Claude Code in a terminal. A window that has passed
its reset time shows as 0%. Without the script, AgentIsland shows daily token
counts from `~/.claude/stats-cache.json` instead.

Want numbers that also update while Claude Code is idle? Turn on **Live Claude
usage** in Settings. That fetches them with Claude Code's own login token —
see "Data sources & network use".

## What it does

- Sits as a collapsed pill wrapping the physical notch (or a compact pill on
  screens without one), pinned to the top of the screen, and expands on hover.
- Shows Claude's real 5-hour and weekly usage percentage from Claude Code's
  status line data (see "Claude usage setup"), or optionally fetched live.
  Falls back to local daily token counts from `~/.claude/stats-cache.json`.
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

Everything except the usage fetches below is read-only from local files, with
no writes to agent folders, no hook installation, and no approving permissions
or stopping servers. The status line script is something you add yourself; it
only writes `~/.agentisland/claude-rate-limits.json`. No data is sent anywhere
except to Anthropic and OpenAI themselves, and only your own token goes to each.

The network calls:

- **Claude (off by default)** — only with **Live Claude usage** turned on in
  Settings. Calls Anthropic's `api/oauth/usage` with the OAuth token Claude
  Code already stores in your Keychain (`Claude Code-credentials`). That token
  is your full Claude Code login, not a usage-only key, so only turn this on if
  you're comfortable giving AgentIsland Keychain access to it. If the token is
  expired, AgentIsland refreshes it the same way Claude Code does and writes
  the refreshed token back to the Keychain, so your Claude Code login stays
  valid. See `ClaudeUsageClient.swift`. To revoke access later, remove
  AgentIsland from the item's Access Control tab in Keychain Access.
- **Codex** — calls `chatgpt.com/backend-api/wham/usage` with the token the
  Codex CLI stores in `~/.codex/auth.json` (read only, never written). See
  `CodexUsageClient.swift`.

Turn off Live Claude usage, or disable either agent, in Settings to stop its
network call.

## Disclaimer

AgentIsland is an unofficial hobby project, not affiliated with or endorsed by
Anthropic or OpenAI. The Codex fetch and the optional live Claude fetch use
**undocumented internal endpoints** and reuse the official CLIs' own login
tokens (including Claude Code's OAuth client ID). They can change or break
without notice, and using them may not be permitted under your plan's terms of
service — check Anthropic's and OpenAI's terms yourself and use it at your own
risk. The default Claude source, the status line, is Claude Code's documented
interface and uses no token.

## License

MIT — see [LICENSE](LICENSE).

## Tests

```sh
swift test
```
