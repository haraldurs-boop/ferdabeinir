#!/bin/sh
# mock FB_HTTP_POST: post.sh URL DATA BODYFILE HDRFILE. Logs the POST; a POST to the URL in $MOCK/post_ok brings the network online.
printf '%s\n' "POST $1 $2" >> "$MOCK/posts.log"
: > "$3"; printf 'HTTP/1.1 200 OK\r\n\r\n' > "$4"
[ "$1" = "$(cat "$MOCK/post_ok" 2>/dev/null)" ] && : > "$MOCK/online"
exit 0
