"""Unit/integration tests for the Sarrera auth service (stdlib unittest).

Run:  python3 -m unittest discover -s services/auth -p 'test_*.py'
"""

import importlib
import json
import os
import sys
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MASTER = "sk-test-master-key-0123456789"
DEV_KEY = "sk-dev-key"
MFA_KEY = "sk-mfa-key"
MFA_SECRET = "JBSWY3DPEHPK3PXP"


class FakeLiteLLM(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _json(self, status, data):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        auth = self.headers.get("Authorization", "")
        if self.path.startswith("/key/info"):
            if auth == "Bearer " + DEV_KEY:
                return self._json(200, {"info": {"user_id": "alice", "team_id": "tier-basic", "key_alias": "a"}})
            if auth == "Bearer " + MFA_KEY:
                return self._json(200, {"info": {"user_id": "bob", "team_id": "tier-premium"}})
            return self._json(401, {"error": "bad key"})
        if self.path.startswith("/user/info"):
            if auth != "Bearer " + MASTER:
                return self._json(403, {"error": "admin only"})
            if "user_id=bob" in self.path:
                return self._json(200, {"user_info": {"user_email": "bob@corp.com",
                                                      "metadata": {"mfa_enabled": True, "mfa_secret": MFA_SECRET}}})
            return self._json(200, {"user_info": {"metadata": {}}})
        self._json(404, {})


def _start(handler):
    srv = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


class AuthServiceTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.litellm = _start(FakeLiteLLM)
        os.environ.update({
            "LITELLM_HOST": "http://127.0.0.1:%d" % cls.litellm.server_port,
            "LITELLM_MASTER_KEY": MASTER,
            "SESSION_SECRET": "x" * 40,
            "COOKIE_DOMAIN": "sarrera.example",
            "LOGIN_MAX_FAILURES": "3",
        })
        sys.path.insert(0, os.path.dirname(__file__))
        cls.app = importlib.import_module("app")
        importlib.reload(cls.app)
        cls.auth = _start(cls.app.AuthHandler)
        cls.base = "http://127.0.0.1:%d" % cls.auth.server_port

    @classmethod
    def tearDownClass(cls):
        cls.auth.shutdown()
        cls.litellm.shutdown()

    def setUp(self):
        self.app._failures.clear()

    # -- helpers --
    def _req(self, method, path, body=None, cookie=None, ctype="application/json"):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.base + path, data=data, method=method)
        if data is not None:
            req.add_header("Content-Type", ctype)
        if cookie:
            req.add_header("Cookie", cookie)

        class NoRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, *a, **k):
                return None
        opener = urllib.request.build_opener(NoRedirect)
        try:
            resp = opener.open(req, timeout=5)
            return resp.status, resp.headers, resp.read()
        except urllib.error.HTTPError as e:
            return e.code, e.headers, e.read()

    def _login(self, key, otp=None):
        body = {"key": key}
        if otp:
            body["otp"] = otp
        return self._req("POST", "/auth/login", body)

    @staticmethod
    def _cookie(headers):
        return headers["Set-Cookie"].split(";")[0]

    # -- TOTP --
    def test_totp_rfc6238_vector(self):
        # RFC 6238 SHA1 test vector: secret "12345678901234567890", T=59 -> 94287082 (8 digits)
        import base64
        secret = base64.b32encode(b"12345678901234567890").decode()
        self.assertEqual(self.app.totp_code(secret, 59, digits=8), "94287082")

    def test_verify_totp_window(self):
        now = 1_700_000_000
        code = self.app.totp_code(MFA_SECRET, now)
        self.assertTrue(self.app.verify_totp(MFA_SECRET, code, now=now + 30))
        self.assertFalse(self.app.verify_totp(MFA_SECRET, code, now=now + 120))
        self.assertFalse(self.app.verify_totp(MFA_SECRET, "abcdef", now=now))

    # -- tokens --
    def test_token_tamper_and_expiry(self):
        tok = self.app.create_session_token({"sub": "a", "role": "user"})
        self.assertIsNotNone(self.app.parse_session_token(tok))
        payload, sig = tok.split(".")
        forged = self.app._b64e(json.dumps({"sub": "a", "role": "admin", "exp": 9e12}).encode())
        self.assertIsNone(self.app.parse_session_token(forged + "." + sig))
        self.assertIsNone(self.app.parse_session_token(tok, now=time.time() + 10 * 86400))

    # -- login flows --
    def test_admin_login_sets_secure_cookie(self):
        status, headers, body = self._login(MASTER)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body)["role"], "admin")
        cookie = headers["Set-Cookie"]
        for attr in ("HttpOnly", "Secure", "SameSite=Lax", "Domain=sarrera.example"):
            self.assertIn(attr, cookie)

    def test_invalid_key_rejected(self):
        status, _, _ = self._login("sk-nope")
        self.assertEqual(status, 401)

    def test_developer_login_without_mfa(self):
        status, headers, body = self._login(DEV_KEY)
        self.assertEqual(status, 200)
        data = json.loads(body)
        self.assertEqual((data["sub"], data["role"]), ("alice", "user"))

    def test_mfa_required_then_wrong_then_ok(self):
        status, _, body = self._login(MFA_KEY)
        self.assertEqual(status, 401)
        self.assertTrue(json.loads(body)["mfa_required"])
        status, _, _ = self._login(MFA_KEY, "000000")
        self.assertEqual(status, 401)
        status, headers, body = self._login(MFA_KEY, self.app.totp_code(MFA_SECRET, time.time()))
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body)["email"], "bob@corp.com")

    def test_rate_limit(self):
        for _ in range(3):
            self._login("sk-wrong")
        status, _, _ = self._login("sk-wrong")
        self.assertEqual(status, 429)

    def test_rejects_form_posts(self):
        status, _, _ = self._req("POST", "/auth/login", {"key": MASTER}, ctype="application/x-www-form-urlencoded")
        self.assertEqual(status, 415)

    # -- verify (forward_auth) --
    def test_verify_requires_session(self):
        self.assertEqual(self._req("GET", "/auth/verify")[0], 401)
        status, headers, _ = self._req("GET", "/auth/verify?redirect=1")
        self.assertEqual(status, 302)
        self.assertIn("login", headers["Location"])

    def test_verify_forged_cookie_rejected(self):
        status, _, _ = self._req("GET", "/auth/verify", cookie="sarrera_session=abc.def")
        self.assertEqual(status, 401)
        # The old client-side cookies must grant nothing
        status, _, _ = self._req("GET", "/auth/verify",
                                 cookie="sarrera_user_email=a@b; sarrera_user_role=admin")
        self.assertEqual(status, 401)

    def test_verify_returns_identity_headers_and_enforces_role(self):
        _, headers, _ = self._login(DEV_KEY)
        cookie = self._cookie(headers)
        status, h, _ = self._req("GET", "/auth/verify", cookie=cookie)
        self.assertEqual(status, 200)
        self.assertEqual(h["X-User-Role"], "user")
        self.assertEqual(h["X-User-Email"], "alice@sarrera.local")
        self.assertEqual(self._req("GET", "/auth/verify?role=admin", cookie=cookie)[0], 403)

        _, headers, _ = self._login(MASTER)
        status, h, _ = self._req("GET", "/auth/verify?role=admin", cookie=self._cookie(headers))
        self.assertEqual((status, h["X-User-Role"]), (200, "admin"))

    def test_me_and_logout(self):
        _, headers, _ = self._login(DEV_KEY)
        cookie = self._cookie(headers)
        status, _, body = self._req("GET", "/auth/me", cookie=cookie)
        self.assertEqual((status, json.loads(body)["sub"]), (200, "alice"))
        status, headers, _ = self._req("POST", "/auth/logout", {})
        self.assertIn("Max-Age=0", headers["Set-Cookie"])


if __name__ == "__main__":
    unittest.main()
