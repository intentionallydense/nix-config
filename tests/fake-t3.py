"""A pretend T3 Code for tests/personal-app.nix: `auth pairing create`, `auth session list|revoke`, and the OAuth sign-in."""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs

D = Path("/var/lib/t3")
S, C = D / "sessions.json", D / "codes.json"


def load(p):
    return json.loads(p.read_text()) if p.exists() else []


class H(BaseHTTPRequestHandler):
    def out(self, body):
        b = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        o = "http://100.65.236.26:3773"
        self.out({"registration_endpoint": o + "/reg", "token_endpoint": o + "/token"})

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        if self.path == "/token":
            s = load(D / "all.json")
            n = len(s) + 1
            now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            (D / "all.json").write_text(json.dumps(s + [n]))
            S.write_text(json.dumps(load(S) + [{"sessionId": f"s{n}", "client": {"label": load(D / "name.json")}, "issuedAt": now, "expiresAt": "later"}]))
            assert parse_qs(raw)["code"]
            return self.out({"access_token": f"token-{n}", "expires_in": 2592000, "scope": "x"})
        body = json.loads(raw)
        if self.path == "/reg":
            (D / "name.json").write_text(json.dumps(body["client_name"]))
            return self.out({"client_id": "c"})
        if self.path == "/oauth/mcp/decision":
            codes, code = load(C), body["decision"]["code"]
            if code not in codes or (D / "refuse").exists():
                return self.send_error(403)
            codes.remove(code)
            C.write_text(json.dumps(codes))
            return self.out({"redirectTo": "http://x/?code=ok&state=" + body["authorization"]["state"]})
        if "id" not in body:
            return self.out({})
        self.out({"jsonrpc": "2.0", "id": body["id"], "result": {"content": [{"type": "text", "text": "{}"}], "structuredContent": {}, "protocolVersion": "2025-06-18", "capabilities": {}, "serverInfo": {}}})


a = sys.argv[1:]
if a == ["serve"]:
    HTTPServer(("0.0.0.0", 3773), H).serve_forever()
elif a[:3] == ["auth", "pairing", "create"]:
    code = f"code-{time.time_ns()}"
    C.write_text(json.dumps(load(C) + [code]))
    print(json.dumps({"credential": code}))
elif a[:3] == ["auth", "session", "list"]:
    print(json.dumps(load(S)))
elif a[:3] == ["auth", "session", "revoke"]:
    S.write_text(json.dumps([s for s in load(S) if s["sessionId"] != a[3]]))
