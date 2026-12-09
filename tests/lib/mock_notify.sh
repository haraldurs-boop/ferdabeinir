#!/bin/sh
# test stand-in for notify.sh: logs "title|text|prio" to $FB_TEST_NOTIFY_LOG
printf '%s|%s|%s\n' "$1" "$2" "$3" >> "$FB_TEST_NOTIFY_LOG"
