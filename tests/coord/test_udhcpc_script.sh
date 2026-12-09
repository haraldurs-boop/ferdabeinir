#!/bin/sh
# udhcpc default.script (9 Dec): a renew with the same address and gateway must not touch the address or the
# default route (removing the address makes the kernel drop every MASQUERADE connection on Ferdanet).
ROOT=${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}; export ROOT
. "$ROOT/tests/lib/t.sh"
t_setup
F=$T_DIR/fakeip; mkdir -p $F/bin
# a stateful fake "ip": the address in $F/addr, the default gateway in $F/gw, every change logged in $F/log
cat > $F/bin/ip <<EOF
#!/bin/sh
case "\$*" in
  "-4 addr show dev wlan0") [ -s $F/addr ] && echo "    inet \$(cat $F/addr) scope global wlan0";;
  "route show default dev wlan0") [ -s $F/gw ] && echo "default via \$(cat $F/gw) metric 10";;
  "addr flush dev wlan0") : > $F/addr; : > $F/gw; echo "\$*" >> $F/log;;
  "addr add "*) echo "\$3" > $F/addr; echo "\$*" >> $F/log;;
  "route del default dev wlan0") : > $F/gw; echo "\$*" >> $F/log;;
  "route add default via "*) echo "\$5" > $F/gw; echo "\$*" >> $F/log;;
  *) echo "\$*" >> $F/log;;
esac
EOF
chmod +x $F/bin/ip
sed -e 's#^B=/bin/busybox#B=#' -e "s#/etc/resolv.conf#$T_DIR/resolv.conf#g" -e 's#/dev/kmsg#/dev/null#' \
    -e "s#/run/#$T_DIR/run/#g" -e 's#/usr/sbin/fb-ctl#true#g' -e 's#/bin/sh /etc/fb/netid.sh auto#true#' \
    -e 's#/bin/busybox sleep 3#true#' "$ROOT/rootfs/usr/share/udhcpc/default.script" > $T_DIR/ds
run() { env PATH="$F/bin:$PATH" interface=wlan0 ip=$1 mask=$2 router=$3 dns=1.1.1.1 serverid=$3 sh $T_DIR/ds $4; }
: > $F/addr; : > $F/gw
run 10.0.0.5 24 10.0.0.1 bound
eq "$(cat $F/addr)" 10.0.0.5/24 "bound: address set"
eq "$(cat $F/gw)" 10.0.0.1 "bound: default route set"
check "bound: resolv.conf written" grep -qx "nameserver 1.1.1.1" $T_DIR/resolv.conf
: > $F/log
run 10.0.0.5 24 10.0.0.1 renew
eq "$(cat $F/log)" "" "renew, same address and gateway: no ip changes at all"
run 10.0.0.5 24 10.0.0.254 renew
check "renew, new gateway: address kept" sh -c "! grep -q flush $F/log"
eq "$(cat $F/gw)" 10.0.0.254 "renew, new gateway: route moved"
: > $F/log
run 10.0.0.9 24 10.0.0.254 renew
check "renew, new address: flushed" grep -q "addr flush" $F/log
eq "$(cat $F/addr)" 10.0.0.9/24 "renew, new address: set"
eq "$(cat $F/gw)" 10.0.0.254 "renew, new address: route back"
: > $F/log
run 10.0.0.9 22 10.0.0.254 renew
eq "$(cat $F/addr)" 10.0.0.9/22 "renew, new mask: applied"
run 10.0.0.9 22 "" renew
eq "$(cat $F/addr)" 10.0.0.9/22 "renew without router: address kept"
t_done
