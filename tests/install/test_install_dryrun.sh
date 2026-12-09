#!/bin/sh
# install.sh --dry-run in a clean temp HOME without secrets: exit 0, nothing written, no secret printed.
M=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
FAKE=sk-FAKE-SECRET-VALUE-1234567890
fail=0
for args in "--dry-run" "--dry-run --cloud-only" "--dry-run --phone-only"; do
  # shellcheck disable=SC2086
  OUT=$(env -i PATH="$PATH" HOME="$T" FB_SECRETS_DIR="$T/secrets" GEMINI_API_KEY=$FAKE "$M/install.sh" $args 2>&1); RC=$?
  if [ $RC -ne 0 ]; then echo "FAIL install: '$args' exit $RC"; fail=1; continue; fi
  case $OUT in *"$FAKE"*) echo "FAIL install: '$args' printed the API key"; fail=1; continue ;; esac
  echo "PASS install: '$args' exit 0, key not printed"
done
[ -e "$T/secrets" ] && { echo "FAIL install: dry-run created secrets dir"; fail=1; } || echo "PASS install: dry-run wrote nothing"
OUT=$(env -i PATH="$PATH" HOME="$T" FB_SECRETS_DIR="$T/secrets" "$M/install.sh" --dry-run 2>&1)
for w in "openssl rand" wrangler "MANUAL_REPORT" "deploy.sh v2-install" "run_all.sh" "fb-cloud.conf"; do
  case $OUT in *"$w"*) ;; *) echo "FAIL install: dry-run output lacks '$w'"; fail=1 ;; esac
done
[ $fail = 0 ] && echo "PASS install: dry-run step coverage"
"$M/install.sh" --bogus >/dev/null 2>&1 && { echo "FAIL install: bogus flag accepted"; fail=1; } || echo "PASS install: bogus flag rejected"
exit $fail
