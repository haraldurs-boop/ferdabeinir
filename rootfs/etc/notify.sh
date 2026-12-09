#!/bin/sh
# Push notifications to the owner's own ntfy server over Tailscale (3 Dec, owner-approved). OFF until /etc/ntfy.conf exists.
#   notify.sh "title" "message" [priority 1-5, default 3]
#   NOTIFY_WAIT=1 notify.sh ...    send before returning (use right before a reboot); otherwise it returns at once (background)
# Files:
#   /etc/ntfy.conf   ONE line, the full topic URL written by the owner: https://<tailnet host name>:<port>/<topic>
#                    The host name is read from here and from nowhere else in the code. https only (the token travels in it).
#   /etc/ntfy.token  the access token (root, mode 600, written by the owner). Sent as "Authorization: Bearer <token>" from a
#                    header file, never on a command line, never logged or printed. Without the file nothing is authenticated.
#   /etc/ntfy.ip     cache of the server's tailnet IPv4 address (from "tailscale ip -4 <first label of the host name>"); refreshed
#                    when a send fails.
# The router's own DNS cannot resolve MagicDNS names, so curl (Alpine chroot, via fetch.sh --raw: CA bundle, TLS 1.2+, certificate
# and host name VERIFIED) is told the address with --resolve host:port:ip. Without the conf, or while tailscale0 has no address,
# nothing is sent: the message only ever travels through the tunnel to the owner's server, never over the open uplink.
# Limits (state in /run/notify.log, "uptime-seconds key", reset at reboot): the same title+message at most once per 30 min,
# at most 6 per hour for priority 1-3 and, separately, 10 per hour for 4-5 (alarms); over the limit = dropped silently.
# Title and message are UTF-8 (Icelandic is fine); priority goes in the Priority header.
# The call never blocks the caller (background) unless NOTIFY_WAIT=1 and never fails loudly: it always exits 0.
B=/bin/busybox
export PATH=/bin:/sbin:/usr/sbin
umask 077
T=$1; M=$2; P=${3:-3}
CONF=/etc/ntfy.conf; TOK=/etc/ntfy.token; IPF=/etc/ntfy.ip
WL=/data/browser-wpe
TS="/usr/sbin/tailscale --socket=/run/tailscale.sock"
[ -s $CONF ] || exit 0
[ -n "$M" ] || exit 0
case "$P" in [1-5]) ;; *) P=3;; esac
log() { echo "NOTIFY $*" > /dev/kmsg; }
URL=$($B head -n 1 $CONF | $B tr -d '\r ')
case "$URL" in https://*/?*) ;; *) log "bad /etc/ntfy.conf (need https://host[:port]/topic)"; exit 0;; esac
HP=${URL#https://}; HP=${HP%%/*}                       # host[:port]
case "$HP" in *:*) HOST=${HP%%:*}; PORT=${HP##*:};; *) HOST=$HP; PORT=443;; esac
case "$PORT" in ''|*[!0-9]*) log "bad port in /etc/ntfy.conf"; exit 0;; esac
PEER=${HOST%%.*}                                         # the peer's short name for "tailscale ip"
ip -4 addr show tailscale0 2>/dev/null | $B grep -q "inet " || { log "skipped: tailscale0 has no address"; exit 0; }
# rate limit
lock=/run/notify.lock; n=0
until $B mkdir $lock 2>/dev/null; do n=$((n + 1)); [ $n -ge 10 ] && exit 0; $B sleep 1; done
trap 'rm -rf $lock' EXIT
read -r now _ < /proc/uptime; now=${now%.*}
key=$(printf '%s|%s' "$T" "$M" | $B md5sum | $B cut -c1-16)
L=/run/notify.log; [ -f $L ] || : > $L
$B awk -v t=$((now - 3600)) '$1 + 0 >= t' $L > $L.tmp; $B mv $L.tmp $L
if $B awk -v k="$key" -v t=$((now - 1800)) '$2 == k && $1 + 0 >= t {f = 1} END {exit !f}' $L; then log "dropped (same message in the last 30 min)"; exit 0; fi
# 8 Dec (Neon): two buckets, so Wi-Fi chatter can never swallow an alarm: priority 4-5 (heat, battery, gauge hung,
# VPN block, analyses marked warn) has its own 10 per hour; everything else 6 per hour. Old lines (no class) = low.
cls=l; [ "$P" -ge 4 ] && cls=h; lim=6; [ $cls = h ] && lim=10
if [ "$($B awk -v c=$cls '($3 == "" ? "l" : $3) == c' $L | $B wc -l)" -ge $lim ]; then log "dropped ($lim per hour reached, class $cls)"; exit 0; fi
echo "$now $key $cls" >> $L
rm -rf $lock; trap - EXIT

lookup() {   # prints the server's tailnet IPv4 address (100.x) or nothing
  a=$($TS ip -4 "$PEER" 2>/dev/null | $B head -n 1)
  case "$a" in 100.*.*.*) echo "$a";; esac
}
attempt() {  # $1 = ip; the secrets and the text are in files inside the chroot, curl reads them from there
  /bin/sh /etc/fetch.sh --raw 25 -X POST -H "@/tmp/$F.h" --data-binary "@/tmp/$F.m" --resolve "$HOST:$PORT:$1" -o /dev/null "$URL"
}
send() {
  F=ntfy.$$; $B mkdir -p $WL/tmp
  {
    [ -s $TOK ] && printf 'Authorization: Bearer %s\n' "$($B tr -d ' \r\n' < $TOK)"
    printf 'Title: %s\nPriority: %s\n' "$(printf '%s' "$T" | $B tr '\r\n' '  ')" "$P"
  } > $WL/tmp/$F.h
  printf '%s' "$M" | $B tr -d '\r' > $WL/tmp/$F.m
  # 3 Dec (pre-trip audit): one failed send (curl timeout while Wi-Fi was reconnecting) lost the alert for good.
  # Now up to 3 tries: at once, after 60 s and after another 4 min (the send runs in the background).
  ok=0; tries=0
  for wait in 0 60 240; do
    [ $wait -gt 0 ] && { $B sleep $wait; log "retry: $T"; }
    tries=$((tries + 1))
    ip=$($B cat $IPF 2>/dev/null | $B head -n 1); fresh=0
    case "$ip" in 100.*.*.*) ;; *) ip=$(lookup); fresh=1;; esac
    if [ -n "$ip" ]; then
      attempt "$ip" && ok=1
      if [ $ok = 0 ] && [ $fresh = 0 ]; then     # cached address may be stale: ask Tailscale again, once
        ip2=$(lookup); [ -n "$ip2" ] && [ "$ip2" != "$ip" ] && { ip=$ip2; attempt "$ip" && ok=1; fresh=1; }
      fi
    fi
    [ $ok = 1 ] && break
    [ "$NOTIFY_WAIT" = 1 ] && break               # interactive test: no waiting
  done
  rm -f $WL/tmp/$F.h $WL/tmp/$F.m
  if [ $ok = 1 ]; then
    [ "$($B cat $IPF 2>/dev/null)" = "$ip" ] || { echo "$ip" > $IPF.tmp && $B mv $IPF.tmp $IPF; $B fsync $IPF /etc 2>/dev/null; }
    log "sent: $T"
  else log "send failed after $tries tries: $T ($($B cat /run/fetch.why 2>/dev/null | $B head -c 100))"; fi
}
if [ "$NOTIFY_WAIT" = 1 ]; then send; [ "$ok" = 1 ] && exit 0; exit 1   # 8 Dec: the waiting caller learns whether it arrived
else ( send ) </dev/null >/dev/null 2>&1 & fi
exit 0
