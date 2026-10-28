#!/bin/sh
# Claude Code status line command for AgentIsland. Claude Code passes session
# JSON on stdin, including your plan's rate limits (Pro/Max only, after the
# first response). This saves just that `rate_limits` object to
# ~/.agentisland/claude-rate-limits.json for AgentIsland to read, so it can
# show your 5h/weekly usage without touching your Claude login token.
#
# Install by adding to ~/.claude/settings.json:
#   "statusLine": { "type": "command", "command": "/path/to/claude-statusline.sh" }
# Already have a status line? Pass its command as the first argument and this
# hands the same JSON on to it, printing whatever it prints:
#   "command": "/path/to/claude-statusline.sh 'your-existing-command'"
input=$(cat)
dir="$HOME/.agentisland"

# plutil ships with macOS (jq doesn't on macOS 14). It exits non-zero when
# rate_limits is absent, so the last good file is kept instead of blanked.
if limits=$(printf '%s' "$input" | plutil -extract rate_limits json -o - - 2>/dev/null); then
  mkdir -p "$dir"
  # Write-then-rename, per process, so concurrent sessions never leave a
  # half-written file for AgentIsland to read.
  printf '%s' "$limits" > "$dir/.claude-rate-limits.$$" &&
    mv "$dir/.claude-rate-limits.$$" "$dir/claude-rate-limits.json"
fi

if [ -n "$1" ]; then
  printf '%s' "$input" | sh -c "$1"
fi
