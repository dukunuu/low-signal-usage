#!/bin/bash
# Claude Code status-line hook. Save only rate limits, never the full input.
set -eu
umask 077
dir=${CLAUDE_CONFIG_DIR:-"$HOME/.claude"}
[ -d "$dir" ] || exit 0
# Claude Code's GUI-launched shells do not always include Homebrew in PATH.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
tmp=$(mktemp "$dir/.low-signal-limits.XXXXXX")
trap 'rm -f "$tmp"' EXIT
jq -ce '.rate_limits | {five_hour, seven_day}
  | map_values(select(type == "object") | {used_percentage, resets_at}
    | select((.used_percentage | type) == "number" and (.resets_at | type) == "number"))
  | select(length > 0)' > "$tmp" || exit 0
mv -f "$tmp" "$dir/low-signal-limits.json"
