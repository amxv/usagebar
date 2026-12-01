import json, sys, http.server
# Loopback stand-in for the usage and token endpoints. Modes: ok, 429, 403,
# longtoken (refresh returns tokens too long to save through security -i).
MODE = sys.argv[2] if len(sys.argv) > 2 else "ok"
LONG = "fake-long-" + "x" * 3000
state = {"valid": LONG if MODE == "longtoken" else "fake-new", "refresh": "fake-r1"}
CLIENTS = {"9d1c250a-e61b-44d9-88ed-5944d1962f5e", "fake-client"}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reply(self, code, body, headers={}):
        data = json.dumps(body).encode()
        self.send_response(code)
        for k, v in headers.items(): self.send_header(k, v)
        self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data))); self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        auth = self.headers.get("Authorization", "")
        token = auth.split(" ")[-1]
        print("GET", self.path, "token=" + (token[:12] + "...(%d)" % len(token) if len(token) > 40 else token), flush=True)
        if MODE == "429": return self.reply(429, {"error": {"type": "rate_limit_error"}}, {"Retry-After": "123"})
        if MODE == "403": return self.reply(403, {"error": {"type": "permission_error"}})
        if auth != "Bearer " + state["valid"]: return self.reply(401, {"error": {"type": "authentication_error"}})
        self.reply(200, {"five_hour": None, "seven_day": {"utilization": 18, "resets_at": "2026-12-06T16:00:00+00:00"},
            "limits": [{"kind": "weekly_all", "group": "weekly", "percent": 18, "percent_precise": 17.4, "resets_at": "2026-12-06T16:00:00+00:00"},
                       {"kind": "weekly_scoped", "group": "weekly", "percent": 20, "percent_precise": 19.4, "resets_at": "2026-12-06T16:00:00+00:00", "scope": {"model": {"display_name": "Fable"}}}]})
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        ok = body.get("grant_type") == "refresh_token" and body.get("refresh_token") == state["refresh"] and body.get("client_id") in CLIENTS
        print("POST", self.path, "grant=%s refresh=%s client=%s ok=%s scope=%s" % (body.get("grant_type"), body.get("refresh_token"), body.get("client_id"), ok, body.get("scope")), flush=True)
        if not ok: return self.reply(400, {"error": "invalid_grant"})
        self.reply(200, {"access_token": state["valid"], "refresh_token": LONG if MODE == "longtoken" else "fake-r2", "expires_in": 28800, "token_type": "Bearer"})
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
