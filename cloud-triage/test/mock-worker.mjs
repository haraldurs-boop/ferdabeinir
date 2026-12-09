#!/usr/bin/env node
// Mock of the Ferdabeinir triage Worker for phone-side tests. No dependencies.
// Usage: node mock-worker.mjs [--port N] [--mode MODE] [--delay-ms N] [--token T] [--log FILE] [--once]
//   --port N      listen port on 127.0.0.1 (default 18787; 0 = random, printed)
//   --mode MODE   ok (200, default) | dup (409) | unauthorized (401 always) | toolarge (413 always)
//                 | slow (waits --delay-ms, default 30000, then 200) | badjson (400) | error (500)
//                 | fallback (200 with fallback:true) | auth (200 only if Bearer == --token, else 401)
//   --token T     token for mode "auth" (default "test-token")
//   --log FILE    append one JSON line per request: {method,path,auth,len,id,code}
//   --once        exit after the first request
// Prints "LISTENING 127.0.0.1:<port>" on stdout once ready. Stops on SIGTERM/SIGINT.
import http from "node:http";
import fs from "node:fs";

const a = process.argv.slice(2);
const opt = (n, d) => { const i = a.indexOf("--" + n); return i >= 0 && a[i + 1] !== undefined ? a[i + 1] : d; };
const port = Number(opt("port", "18787"));
const mode = opt("mode", "ok");
const delay = Number(opt("delay-ms", "30000"));
const token = opt("token", "test-token");
const logf = opt("log", "");
const once = a.includes("--once");

const analysis = (fb) => ({
  severity: "warn", title_is: "Prufuatvik (mock)", root_cause_is: "Mock svar.",
  owner_action_is: "Ekkert.", post_trip_fix: "Ekkert.", confidence: fb ? "low" : "high",
});
const send = (res, code, obj) => { res.writeHead(code, { "content-type": "application/json" }); res.end(JSON.stringify(obj)); };

const srv = http.createServer((req, res) => {
  const chunks = []; let len = 0;
  req.on("data", (c) => { len += c.length; if (len < 200000) chunks.push(c); });
  req.on("end", () => {
    let id = "", code = "";
    try { const j = JSON.parse(Buffer.concat(chunks).toString()); id = j.id || ""; code = j.code || ""; } catch {}
    if (logf) fs.appendFileSync(logf, JSON.stringify({ method: req.method, path: req.url, auth: req.headers.authorization || "", len, id, code }) + "\n");
    const done = (c, o) => { send(res, c, o); if (once) setTimeout(() => process.exit(0), 50); };
    if (req.method !== "POST" || req.url !== "/v1/incidents") return done(404, { ok: false, error: "not_found" });
    switch (mode) {
      case "dup": return done(409, { ok: false, error: "duplicate", id });
      case "unauthorized": return done(401, { ok: false, error: "unauthorized" });
      case "toolarge": return done(413, { ok: false, error: "too_large" });
      case "badjson": return done(400, { ok: false, error: "bad_json" });
      case "error": return done(500, { ok: false, error: "internal" });
      case "fallback": return done(200, { ok: true, id, analysis: analysis(true), fallback: true });
      case "slow": return setTimeout(() => done(200, { ok: true, id, analysis: analysis(false), fallback: false }), delay);
      case "auth":
        if (req.headers.authorization !== "Bearer " + token) return done(401, { ok: false, error: "unauthorized" });
      // fallthrough
      default: return done(200, { ok: true, id, analysis: analysis(false), fallback: false });
    }
  });
});
srv.listen(port, "127.0.0.1", () => console.log("LISTENING 127.0.0.1:" + srv.address().port));
for (const s of ["SIGTERM", "SIGINT"]) process.on(s, () => process.exit(0));
