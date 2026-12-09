#!/bin/sh
# Ferdabeinir v2 installer.
#   ./install.sh [--dry-run] [--cloud-only] [--phone-only]
# Cloud part: token + Gemini key -> wrangler secrets -> deploy -> smoke test -> secrets/fb-cloud.conf
# Phone part: gated by tests/run_all.sh, then `sh deploy.sh v2-install` and push of /etc/fb-cloud.conf.
# --dry-run prints every step and touches nothing (no network, wrangler, ssh, no files written).
# Secret values are never printed.
set -eu
M=$(cd "$(dirname "$0")" && pwd)
SECRETS=${FB_SECRETS_DIR:-$M/secrets}
CONF=$SECRETS/fb-cloud.conf
GKEY=$SECRETS/gemini.key
CT=$M/cloud-triage
KEY=$M/keys/u2_ed25519; HOST=root@172.16.42.1
SSHO="-i $KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o BatchMode=yes -o ConnectTimeout=8"

DRY=0; DO_CLOUD=1; DO_PHONE=1
for a in "$@"; do
  case $a in
    --dry-run) DRY=1 ;;
    --cloud-only) DO_PHONE=0 ;;
    --phone-only) DO_CLOUD=0 ;;
    -h|--help) sed -n 2,7p "$0"; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done
[ $DO_CLOUD = 0 ] && [ $DO_PHONE = 0 ] && { echo "--cloud-only and --phone-only are mutually exclusive" >&2; exit 2; }

say() { echo "[install] $*"; }
step() { echo; echo "== $* =="; }
die() { echo "[install] ERROR: $*" >&2; exit 1; }
# run CMD: in dry-run only print it
run() { if [ $DRY = 1 ]; then echo "  (dry-run) would run: $*"; else "$@"; fi; }
conf_get() { [ -f "$CONF" ] && sed -n "s/^$1=//p" "$CONF" | tail -n1 || true; }

[ $DRY = 1 ] && say "DRY RUN: nothing will be changed, no network, no wrangler, no ssh"

gen_token() {
  if command -v openssl >/dev/null 2>&1; then openssl rand -hex 32
  elif command -v xxd >/dev/null 2>&1; then head -c32 /dev/urandom | xxd -p -c64
  else head -c32 /dev/urandom | od -An -tx1 | tr -d ' \n'; fi
}

write_conf() { # endpoint token
  ( umask 077; mkdir -p "$SECRETS"; chmod 700 "$SECRETS"
    printf 'FB_CLOUD_ENDPOINT=%s\nFB_INGEST_TOKEN=%s\n' "$1" "$2" > "$CONF.tmp"
    chmod 600 "$CONF.tmp"; mv "$CONF.tmp" "$CONF" )
}

if [ $DO_CLOUD = 1 ]; then
  step "1. FB_INGEST_TOKEN"
  TOKEN=$(conf_get FB_INGEST_TOKEN)
  if [ -n "$TOKEN" ]; then say "token already in $CONF (kept)"
  elif [ $DRY = 1 ]; then say "(dry-run) would generate a 64-hex token (openssl rand -hex 32) and store it in $CONF, mode 600"
  else
    TOKEN=$(gen_token); [ ${#TOKEN} -ge 32 ] || die "token generation failed"
    write_conf "$(conf_get FB_CLOUD_ENDPOINT)" "$TOKEN"; say "token generated, stored in $CONF (mode 600)"
  fi

  step "2. GEMINI_API_KEY"
  GEMINI=""
  if [ -n "${GEMINI_API_KEY:-}" ]; then GEMINI=$GEMINI_API_KEY; say "using GEMINI_API_KEY from environment"
  elif [ -s "$GKEY" ]; then GEMINI=$(head -n1 "$GKEY"); say "using key from $GKEY"
  elif [ $DRY = 1 ]; then say "(dry-run) would prompt once (hidden input) and store the key in $GKEY, mode 600"
  else
    printf 'GEMINI_API_KEY: ' >&2
    stty -echo 2>/dev/null || true; read -r GEMINI || true; stty echo 2>/dev/null || true; echo >&2
    [ -n "$GEMINI" ] || die "no Gemini key given"
    ( umask 077; mkdir -p "$SECRETS"; printf '%s\n' "$GEMINI" > "$GKEY"; chmod 600 "$GKEY" )
    say "key stored in $GKEY (mode 600)"
  fi

  step "3. Cloudflare Worker (wrangler)"
  if [ $DRY = 1 ]; then
    say "(dry-run) would: cd cloud-triage; [ -d node_modules ] || npm ci (or npm install)"
    say "(dry-run) would: npx wrangler whoami (npx wrangler login only if not logged in)"
    say "(dry-run) would: pipe GEMINI_API_KEY and FB_INGEST_TOKEN via stdin to 'npx wrangler secret put <NAME>'"
    say "(dry-run) would: npx wrangler deploy, parse the https://*.workers.dev URL"
    say "(dry-run) would: write FB_CLOUD_ENDPOINT=<url>/v1/incidents and the token to $CONF"
  else
    command -v npx >/dev/null 2>&1 || die "npx not found (install Node.js)"
    cd "$CT"
    if [ ! -d node_modules/wrangler ]; then
      if [ -f package-lock.json ]; then npm ci || die "npm ci failed (network?)"; else npm install || die "npm install failed (network?)"; fi
    fi
    npx wrangler whoami >/dev/null 2>&1 || { say "not logged in to Cloudflare, running wrangler login"; npx wrangler login || die "wrangler login failed"; }
    printf '%s' "$GEMINI" | npx wrangler secret put GEMINI_API_KEY >/dev/null || die "secret put GEMINI_API_KEY failed"
    printf '%s' "$TOKEN" | npx wrangler secret put FB_INGEST_TOKEN >/dev/null || die "secret put FB_INGEST_TOKEN failed"
    OUT=$(npx wrangler deploy 2>&1) || { echo "$OUT" >&2; die "wrangler deploy failed"; }
    URL=$(printf '%s\n' "$OUT" | grep -o 'https://[A-Za-z0-9._-]*\.workers\.dev' | head -n1)
    [ -n "$URL" ] || { echo "$OUT" >&2; die "could not find the workers.dev URL in deploy output"; }
    ENDPOINT=$URL/v1/incidents
    cd "$M"
    write_conf "$ENDPOINT" "$TOKEN"; say "deployed: $ENDPOINT (saved in $CONF)"
  fi

  step "4. Smoke test (MANUAL_REPORT)"
  if [ $DRY = 1 ]; then
    say "(dry-run) would: curl POST a MANUAL_REPORT incident to FB_CLOUD_ENDPOINT with the bearer token; require HTTP 200 and ok:true"
  else
    ENDPOINT=$(conf_get FB_CLOUD_ENDPOINT); TOKEN=$(conf_get FB_INGEST_TOKEN)
    ID=$(gen_token | cut -c1-16)
    BODY="{\"v\":1,\"id\":\"$ID\",\"code\":\"MANUAL_REPORT\",\"summary\":\"install smoke test\",\"uptime_s\":0,\"utc\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\",\"device\":\"ferdabeinir\",\"state\":{},\"context\":{},\"log\":[]}"
    RESP=$(printf 'header = "Authorization: Bearer %s"\n' "$TOKEN" | curl -sS -K - --max-time 40 -w '\n%{http_code}' \
      -H 'Content-Type: application/json' -d "$BODY" "$ENDPOINT") || die "smoke test: curl failed"
    CODE=$(printf '%s\n' "$RESP" | tail -n1)
    printf '%s\n' "$RESP" | head -n -1 | grep -q '"ok":true' && OKJ=1 || OKJ=0
    [ "$CODE" = 200 ] && [ $OKJ = 1 ] || die "smoke test failed (HTTP $CODE)"
    say "smoke test OK (HTTP 200, ok:true)"
  fi
fi

if [ $DO_PHONE = 1 ]; then
  step "5. Phone"
  if [ $DRY = 1 ]; then
    say "(dry-run) would: run ./tests/run_all.sh and refuse to continue unless it passes"
    say "(dry-run) would: require $CONF with FB_CLOUD_ENDPOINT and FB_INGEST_TOKEN"
    say "(dry-run) would: sh deploy.sh v2-install   (backup to /var/backups/ferdabeinir-pre-v2/, push files, on-device checks, write rollback.sh)"
    say "(dry-run) would: ssh $HOST 'umask 077; cat > /etc/fb-cloud.conf' < $CONF  (mode 600)"
  else
    [ -n "$(conf_get FB_CLOUD_ENDPOINT)" ] && [ -n "$(conf_get FB_INGEST_TOKEN)" ] || die "$CONF lacks FB_CLOUD_ENDPOINT/FB_INGEST_TOKEN: run the cloud part first"
    say "running test gate: ./tests/run_all.sh"
    ( cd "$M" && ./tests/run_all.sh ) || die "tests/run_all.sh failed: refusing to touch the phone"
    # v2 already on the phone (same files): only the config is missing. A second v2-install would back up the
    # v2 files as "originals" and make rollback.sh useless, so skip it then.
    if ( cd "$M" && sh deploy.sh check 2>/dev/null | grep -v "check done" | grep -q . ); then
      ( cd "$M" && sh deploy.sh v2-install ) || die "deploy.sh v2-install failed"
    else say "phone already has this v2: only pushing the config"; fi
    # shellcheck disable=SC2086
    ssh $SSHO $HOST 'umask 077; cat > /etc/fb-cloud.conf; chmod 600 /etc/fb-cloud.conf' < "$CONF" || die "could not push /etc/fb-cloud.conf"
    say "pushed /etc/fb-cloud.conf (mode 600)"
  fi
fi

echo; if [ $DRY = 1 ]; then say "done (dry-run)"; else say "done"; fi
exit 0
