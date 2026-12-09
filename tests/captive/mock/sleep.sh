#!/bin/sh
# fake sleep: advances the fake uptime instead of waiting ($MOCK/skew present: the next sleep is 1 s short)
adv=$1; [ -f "$MOCK/skew" ] && { adv=$((adv - 1)); rm -f "$MOCK/skew"; }
u=$(cut -d. -f1 "$FB_UPTIME"); echo "$((u + adv)).00 1.00" > "$FB_UPTIME"
