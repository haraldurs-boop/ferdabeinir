#!/bin/sh
# test transport for fb-incident: same contract as "/bin/sh /etc/fetch.sh --raw MAXSECS CURLARGS..." (curl --fail, stdout passes through)
t=$1; shift
exec curl --silent --show-error --fail --connect-timeout 5 --max-time "$t" --noproxy '*' "$@"
