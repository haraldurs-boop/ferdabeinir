#!/bin/sh
# fb_json_lines (incident.sh, 9 Dec): log lines with tabs, CR and control characters still give valid JSON strings.
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
t_setup
eval "$(grep '^fb_json_lines()' "$ROOT/rootfs/etc/fb/incident.sh")"
out=$(printf 'a\tb "q" \\ x\001y\r\nz\n' | fb_json_lines)
eq "$(printf '%s\n' "$out" | head -n 1)" '"a\tb \"q\" \\ xy"' "tab escaped, quotes and backslash escaped, control chars and CR dropped"
eq "$(printf '%s\n' "$out" | sed -n 2p)" '"z"' "second line"
check "no raw tab or CR left" sh -c "! printf '%s' '$out' | grep -q \"\$(printf '[\t\r]')\""
t_done
