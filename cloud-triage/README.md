# cloud-triage (Ferdabeinir v2)

Cloudflare Worker (TypeScript, zero runtime dependencies). `POST /v1/incidents` takes the phone's incident packet,
asks Gemini `gemini-2.5-flash` for an Icelandic triage and returns it.

## API
- `Authorization: Bearer <FB_INGEST_TOKEN>` (constant-time compare) else 401. Body > 64 KB: 413. Bad JSON or shape
  (needs string `id` [A-Za-z0-9_-]{1,64}, `code` [A-Z0-9_], `summary`): 400. Other paths 404, other methods 405.
- 200: `{"ok":true,"id":...,"analysis":{severity,title_is,root_cause_is,owner_action_is,post_trip_fix,confidence},"fallback":bool}`.
  On Gemini error, timeout (20 s) or invalid/unclampable output the analysis is built deterministically from the
  incident `code` and `fallback` is `true`. Model output is validated (enums) and clamped (title <= 60 chars).
- Prompt-injection defence: fixed `system_instruction` marks the incident as UNTRUSTED data; the incident JSON only
  appears in the user content between `<<<INCIDENT_DATA_BEGIN/END>>>`.
- Idempotency: the Worker remembers ids for 10 min per isolate (memory only, no KV). A repeated id returns the same
  200 body again (no second Gemini call). It never returns 409, so the phone still gets the analysis.
- Optional ntfy: if `NTFY_URL` is an `https://` URL, a short message is POSTed (Bearer `NTFY_TOKEN` if set);
  failures are ignored.
- Env/secrets: `GEMINI_API_KEY`, `FB_INGEST_TOKEN`, optional `NTFY_URL`, `NTFY_TOKEN`; `GEMINI_TIMEOUT_MS` (tests only).

## Tests
`npm test` (Node >= 22.18, here 24; runs the `.ts` directly, no install needed, fully offline, fetch is mocked).
Dev dependency `wrangler` is only for deploy (`../install.sh`).

## test/mock-worker.mjs (for phone-side tests)
```
node cloud-triage/test/mock-worker.mjs [--port N] [--mode MODE] [--delay-ms N] [--token T] [--log FILE] [--once]
```
Listens on 127.0.0.1 (default port 18787, `--port 0` = random) and prints `LISTENING 127.0.0.1:<port>` when ready.
Modes: `ok` (200, default), `dup` (409), `unauthorized` (401), `toolarge` (413), `badjson` (400), `error` (500),
`fallback` (200, fallback:true), `slow` (waits `--delay-ms`, default 30000, then 200), `auth` (200 only if
`Bearer <--token>`, else 401). `--log FILE` appends one JSON line per request (`method,path,auth,len,id,code`).
`--once` exits after the first request. Stop with SIGTERM. Only `POST /v1/incidents` is served, else 404.
Example: `node mock-worker.mjs --port 18787 --mode slow --delay-ms 30000 & P=$!; ...; kill $P`.
