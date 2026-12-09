#!/bin/sh
# Runs the cloud-triage Worker tests (node --test, offline). Exit 0 = PASS.
M=$(cd "$(dirname "$0")/../.." && pwd)
cd "$M/cloud-triage" || { echo "FAIL cloud: no cloud-triage dir"; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL cloud: node not installed"; exit 1; }
# The tests have zero dependencies (Node >= 22.18 runs the TypeScript directly).
# Dev deps (wrangler) are only needed for deploy; install them best-effort.
if [ ! -d node_modules ] && [ -n "${FB_TEST_INSTALL_DEPS:-}" ]; then
  npm install >/dev/null 2>&1 || { echo "FAIL cloud: npm install failed (network unavailable?)"; exit 1; }
fi
OUT=$(npm test 2>&1); RC=$?
printf '%s\n' "$OUT" | grep -E '^(✔|✖|ℹ (tests|pass|fail))' 
if [ $RC -ne 0 ]; then printf '%s\n' "$OUT" | tail -40; echo "FAIL cloud: worker unit tests"; exit 1; fi
echo "PASS cloud: worker unit tests"
# mock server smoke
PORT=$((20000 + $$ % 20000))
node test/mock-worker.mjs --port $PORT --mode dup --once >/dev/null 2>&1 &
MP=$!; sleep 0.5
CODE=$(curl -s -o /dev/null -w '%{http_code}' -X POST -d '{"id":"a","code":"X","summary":"s"}' http://127.0.0.1:$PORT/v1/incidents)
kill $MP 2>/dev/null; wait $MP 2>/dev/null
if [ "$CODE" = 409 ]; then echo "PASS cloud: mock-worker dup mode -> 409"; else echo "FAIL cloud: mock-worker returned '$CODE'"; exit 1; fi
exit 0
