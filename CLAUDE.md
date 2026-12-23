# CLAUDE.md

This file provides guidance to AI coding agents (Claude Code, Codex) when working with code in this repository. `AGENTS.md` is a symlink to this file.

## Commands

```sh
swift build                 # compile
swift run AgentIsland       # build + launch the app (ad-hoc signed — reprompts Keychain every rebuild)
./run-signed.sh             # build + launch signed with a stable dev identity (no repeat Keychain prompts), hardened runtime
./run-signed.sh --install   # same, then copy to ~/Applications and launch that copy (needed for Start with macOS)
swift test                  # run all tests

# single test (XCTest, filter by Suite/Method)
swift test --filter SessionReaderTests
swift test --filter SessionReaderTests/testInferredStateThresholds
```

Can also be opened in Xcode; run the `AgentIsland` executable target.

Requires macOS 14+ / Swift 6 tools (see `Package.swift`). No external dependencies.

## What this is

A local-first macOS floating "Dynamic Island" app (no menu bar or Dock icon)
that observes Codex and Claude Code sessions, mostly by **reading their local
files read-only**. It never installs hooks, writes to agent folders, approves
permissions, or stops servers.

Claude's usage comes by default from `claude-statusline.sh`, a status line
command the user adds to `~/.claude/settings.json` themselves: it saves the
`rate_limits` Claude Code passes it to `~/.agentisland/claude-rate-limits.json`,
which `UsageReader` reads. No token involved.

The deliberate exceptions are the live usage fetches, both undocumented
internal endpoints (see the README disclaimer):

- `ClaudeUsageClient.swift` (opt-in, off by default via
  `claudeLiveUsageEnabled`) calls Anthropic's `api/oauth/usage` using the OAuth
  access token Claude Code already stores in the `Claude Code-credentials`
  Keychain item. The item is **read only**: AgentIsland never refreshes the
  token or writes the item. An expired token just means no new live value
  until Claude Code refreshes it itself. Do not add a refresh/write-back path
  back; it gave this app write authority over another app's login. When there
  is no usable token (signed out: Claude Code empties it on logout and when an
  organization's login time limit ends the session; expired; or Keychain
  access denied), `UsageResult.loginProblem` says which, and the card shows it
  with the fix whenever the status line has no current window.
- `CodexUsageClient.swift` (opt-in, off by default via `codexLiveUsageEnabled`)
  calls `chatgpt.com/backend-api/wham/usage` using the token the Codex CLI
  stores in `~/.codex/auth.json` (read only).

Every other network-shaped path (Codex's real app icon) reads a file already
on disk — it does not fetch anything. Keep any change inside this boundary; if
you add a new network call, document it here and in the README.

## Architecture

Single SwiftUI executable target `AgentIslandApp`. Data flows one direction:
disk/network → `RefreshEngine` → `AgentStore` → SwiftUI views.

- **`AgentStore`** (`@MainActor ObservableObject`, `AgentStore.swift`) is the
  single source of truth, owned by `AppDelegate` (exactly one instance). A
  `Timer` (180 s, 360 s when conserving power) calls `refresh()`, which hands off
  to `RefreshEngine.load()` and publishes the result's `sessions`, `servers`,
  `routes`, `usage`. Views only read the store; user actions (open path/URL,
  copy) go back through store methods. Settings persist to `UserDefaults` and
  mutating them triggers a refresh via `didSet`.

- **`RefreshEngine`** (an `actor`, bottom of `AgentStore.swift`) does all the
  file/network I/O off the main thread and caches parsed sessions keyed by each
  file's modification time — a refresh only re-parses files that actually
  changed. This is load-bearing: an earlier version re-parsed all session files
  on every 2s tick and pinned a CPU core. When adding a new per-session field,
  make sure it's still populated on a cache hit (see `summary(for:now:read:)`).

- **Readers** are plain structs called from `RefreshEngine`:
  - `CodexSessionReader` / `ClaudeSessionReader` (`SessionReaders.swift`) walk
    JSONL session files and produce `SessionSummary`. Shared logic lives in the
    `SessionReaderSupport` enum: file enumeration, tailing the last N lines,
    inferred-state thresholds, attention-word detection, project-name derivation.
  - `UsageReader` produces the two `UsageSnapshot`s (one per agent). Claude
    prefers the live percentage from `ClaudeUsageClient` when opted in, then
    the status line file (with a login problem, only while a window is
    current, else the problem), then daily token totals from `stats-cache.json`; Codex prefers the live
    percentage from `CodexUsageClient` when opted in, then `rate_limits` from recent session
    payloads (cached by newest-file mtime), then summing local session tokens.
  - `ClaudeUsageClient` / `CodexUsageClient` (both opt-in `actor`s) are the
    app's two network paths: they read the agent's stored token and fetch the real
    5h/weekly percentage. Results are cached ~45s and fail soft to the last
    good value; a 429 sets a persisted backoff (`RateLimitBackoff`, capped at
    one hour so a hostile or broken `Retry-After` can't park or crash the app).
  - `LocalServerScanner` shells out to `/usr/sbin/lsof` to find LISTEN sockets on
    ports 3000–9999 and resolves each PID's cwd.
  - `QuickRoutes` builds static Finder shortcuts into the agent config folders.

- **`JSONHelpers`** is the tolerance layer. Codex and Claude JSONL schemas are
  inconsistent and nested differently, so readers extract fields via
  `nestedString(paths:)` (try several key paths) and `findFirstString/Int(matching:)`
  (recursive search by key name) rather than typed decoding. When adding a field,
  add candidate key paths here — do not assume a fixed schema.

- **Views** (`Views.swift`) — all UI is in this one file, driven entirely by the
  floating `NSPanel` (`IslandWindowController` in `AgentIslandApp.swift`)
  wrapped around the physical notch (`NSScreen.notchSize`/`IslandMetrics`) and
  pinned flush to the top of the screen. It is placed from the notch's real
  edges (`NSScreen.notchMidX`), not `frame.midX`, which can be off by a point
  or two. One-sided (Codex disabled), the island only owns the top strip left
  of the notch: the notch and the strip right of it neither open it nor keep
  it open (`isPastNotchInTopStrip`), so an island on the right never stays
  expanded together with it. It expands/collapses on hover, driven
  by a single poll timer (not per-event monitors — those flooded the main
  queue). Expansion state is broadcast to SwiftUI via the
  `.agentIslandExpansionChanged` `NotificationCenter` message.
  `IslandContentView` renders differently for the collapsed pill (content flanks
  the notch, no card chrome) vs. the expanded panel. There is no menu bar item;
  Refresh/Settings/Quit live in a right-click context menu on the island.
  Backgrounds are solid, not `.material` — translucency let the desktop
  wallpaper wash out the UI. Don't add a window-level or blurred `.shadow()`
  back without checking against a saturated wallpaper first (see
  `RenderPreview.swift`).

- **`RenderPreview.swift`** (`--render`/`--render-live` CLI flags) renders the
  real views to PNG without needing screen-recording permission: `--render` uses
  `ImageRenderer` for isolated components (note: `ScrollView` renders blank
  under `ImageRenderer` — that's a harness limitation, not an app bug);
  `--render-live` self-captures the actual `NSPanel` via `cacheDisplay`, which
  does render `ScrollView` correctly, and can composite the result over a solid
  color to check for shadow/material artifacts against a real desktop
  background. Use this instead of asking the user for a screenshot when
  verifying a visual change.

## Conventions

- Session state (`InferredState`) is inferred purely from file mtime age plus
  attention keywords — thresholds live in `SessionReaderSupport.inferredState`.
- Per-agent identity (display name, brand color/gradient) is centralized on
  `AgentKind` (color/gradient extensions in `Views.swift`, base in
  `Models.swift`). The agent glyph is `AgentMark`: Claude is hand-drawn;
  Codex loads its real icon live from an installed `Codex.app` via
  `NSWorkspace`/Launch Services (never copy the icon file into this repo) with
  a hand-drawn fallback (`CodexMark`) when Codex isn't installed. Only a copy
  in /Applications or ~/Applications is used, and only a small regular PNG:
  any bundle can claim the `com.openai.codex` ID.
- Clicking a path (session chip, quick route) goes through `PathOpener`: plain
  folders open in Finder, files and packages (`.app`) are only revealed. Paths
  from session JSONL are agent-written, so never hand them to
  `NSWorkspace.open` directly.
- Usage rings/text use `Severity.tint(_:base:)` to shift from brand color to
  amber (≥80%) to red (≥95%) — apply this to any new usage-percentage UI
  instead of always using the brand color.
- Readers must degrade gracefully: missing roots/files return empty, malformed
  JSONL lines are skipped (logged via `debugPrint`), never crash.
- Numbers from files or servers are untrusted: convert with
  `JSONHelpers.clampedInt` and add with `JSONHelpers.saturatingSum`, never
  `Int(someDouble)` or `reduce(0, +)` (both trap). Recursive JSON walks must
  respect `JSONHelpers.maxNestingDepth`, and small local files are read via
  `SessionReaderSupport.readRegularFile` (a FIFO would hang the refresh actor). Tests in
  `SessionReaderTests`/`UsageReaderTests` build temp fixtures and assert this.
