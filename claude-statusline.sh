#!/bin/sh
# Claude Code status line command for AgentIsland. Claude Code passes session
# JSON on stdin, including your plan's rate limits (Pro/Max only, after the
# first response). This saves just that `rate_limits` object to
# ~/.agentisland/claude-rate-limits.json for AgentIsland to read, so it can
# show your 5h/weekly usage without touching your Claude login token.
#
# Install a copy outside the repository (Claude Code runs this on every status
# line refresh, so it shouldn't point into a working tree that agents edit):
#   mkdir -p -m 700 ~/.agentisland && cp claude-statusline.sh ~/.agentisland/
# then add to ~/.claude/settings.json:
#   "statusLine": { "type": "command", "command": "~/.agentisland/claude-statusline.sh" }
# Already have a status line? Pass its command as the first argument and this
# hands the same JSON on to it, printing whatever it prints:
#   "command": "~/.agentisland/claude-statusline.sh 'your-existing-command'"
input=$(cat)
dir="$HOME/.agentisland"

# plutil ships with macOS (jq doesn't on macOS 14). It exits non-zero when
# rate_limits is absent, so the last good file is kept instead of blanked.
if limits=$(printf '%s' "$input" | plutil -extract rate_limits json -o - - 2>/dev/null); then
  # Subshell so the private umask doesn't leak into the wrapped command below.
  (
    umask 077
    mkdir -p "$dir"
    # Write to a fresh mktemp file (unpredictable name, never an existing file
    # or symlink), then rename, so concurrent sessions never leave a
    # half-written file for AgentIsland to read. Clean up on any failure.
    tmp=$(mktemp "$dir/.claude-rate-limits.XXXXXX") || exit 0
    if printf '%s' "$limits" > "$tmp"; then
      mv "$tmp" "$dir/claude-rate-limits.json" || rm -f "$tmp"
    else
      rm -f "$tmp"
    fi
  )
fi

if [ -n "$1" ]; then
  printf '%s' "$input" | sh -c "$1"
fi
