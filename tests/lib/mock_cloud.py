#!/usr/bin/env python3
"""Tiny stand-in for the cloud-triage Worker (used because cloud-triage/test/mock-worker.mjs does not exist yet).
usage: mock_cloud.py DIR     writes DIR/port; reads the behaviour from DIR/mode on every request; records DIR/req.N (JSON:
headers + body) and appends "METHOD PATH AUTH LEN" to DIR/access.log.
modes: ok | fallback | evil | dup (409) | 401 | 400 | 413 | 500 | slow (sleeps 6 s)"""
import http.server, json, os, sys, time, threading
D = sys.argv[1]
lock = threading.Lock(); n = [0]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        ln = int(self.headers.get('Content-Length', 0)); body = self.rfile.read(ln).decode('utf-8', 'replace')
        try: mode = open(os.path.join(D, 'mode')).read().strip()
        except Exception: mode = 'ok'
        with lock:
            n[0] += 1; i = n[0]
        json.dump({'path': self.path, 'headers': dict(self.headers), 'body': body}, open(os.path.join(D, 'req.%d' % i), 'w'))
        with open(os.path.join(D, 'access.log'), 'a') as f:
            f.write('POST %s %s %d %s\n' % (self.path, self.headers.get('Authorization', '-'), ln, mode))
        if mode == 'slow': time.sleep(6)
        code, out = 200, {'ok': True, 'id': 'x', 'analysis': {'severity': 'warn', 'title_is': 'Titill prof', 'root_cause_is': 'Orsok prof',
                  'owner_action_is': 'Adgerd prof', 'post_trip_fix': 'Lagfaering', 'confidence': 'high'}, 'fallback': False}
        if mode == 'fallback': out['fallback'] = True; out['analysis']['severity'] = 'critical'
        if mode == 'evil': out['analysis']['title_is'] = 'psk=EVILPSK99 <script>x</script>'; out['analysis']['owner_action_is'] = 'Authorization: Bearer EVILBEARER'
        if mode == 'dup': code = 409
        if mode in ('401', '400', '413', '500'): code = int(mode); out = {'ok': False}
        b = json.dumps(out).encode()
        self.send_response(code); self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(b)))
        try:
            self.end_headers(); self.wfile.write(b)
        except (BrokenPipeError, ConnectionResetError): pass
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
open(os.path.join(D, 'port.tmp'), 'w').write(str(s.server_address[1])); os.rename(os.path.join(D, 'port.tmp'), os.path.join(D, 'port'))
s.serve_forever()
