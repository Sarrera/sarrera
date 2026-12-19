from __future__ import annotations

import os
import tempfile
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
import threading
import json

import ops_engine


class _WebhookCatcher(BaseHTTPRequestHandler):
    received = []

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length).decode("utf-8")
        self.__class__.received.append(json.loads(body))
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"ok":true}')

    def log_message(self, format, *args):
        return


class OpsEngineTests(unittest.TestCase):
    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.state_path = os.path.join(self.tmpdir.name, "ops_state.json")

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_service_account_lifecycle_and_one_time_secret(self):
        created = ops_engine.create_service_account(
            name="mcp-readonly-bot",
            description="CI & MCP bot",
            role="readonly",
            expires_in_days=30,
            state_path=self.state_path,
        )
        token = created["token"]
        sa_id = created["account"]["id"]
        self.assertTrue(token.startswith("sarrera_sa_"))
        self.assertNotIn("token_hash", created["account"])

        # Secret never returned on list
        items = ops_engine.list_service_accounts(state_path=self.state_path)
        self.assertEqual(len(items), 1)
        self.assertNotIn("token", items[0])
        self.assertNotIn("token_hash", items[0])

        # Disk stores hash, not raw secret
        with open(self.state_path, "r", encoding="utf-8") as f:
            raw_disk = f.read()
        self.assertNotIn(token, raw_disk)

        # Authenticate succeeds
        ident = ops_engine.authenticate_service_account_token(token, state_path=self.state_path)
        self.assertIsNotNone(ident)
        self.assertEqual(ident["auth_type"], "service_account")
        self.assertEqual(ident["sub"], sa_id)
        self.assertIn("mcp:read", ident["scopes"])

        # Disable blocks auth
        ops_engine.update_service_account(sa_id, {"enabled": False}, state_path=self.state_path)
        self.assertIsNone(ops_engine.authenticate_service_account_token(token, state_path=self.state_path))

        # Re-enable and rotate invalidates old token
        ops_engine.update_service_account(sa_id, {"enabled": True}, state_path=self.state_path)
        rotated = ops_engine.rotate_service_account(sa_id, state_path=self.state_path)
        new_token = rotated["token"]
        self.assertNotEqual(new_token, token)
        self.assertEqual(rotated["account"]["rotations_count"], 1)
        self.assertIsNone(ops_engine.authenticate_service_account_token(token, state_path=self.state_path))
        self.assertIsNotNone(ops_engine.authenticate_service_account_token(new_token, state_path=self.state_path))

        # Delete removes account
        ops_engine.delete_service_account(sa_id, state_path=self.state_path)
        self.assertEqual(ops_engine.list_service_accounts(state_path=self.state_path), [])

    def test_notifications_ssrf_and_banners(self):
        smtp = ops_engine.update_smtp_config(
            {"host": "smtp.example.local", "port": 587, "password": "secret-smtp-password", "enabled": True},
            state_path=self.state_path,
        )
        self.assertTrue(smtp["has_password"])
        self.assertNotIn("password", smtp)

        # Missing host verify fails gracefully
        v_fail = ops_engine.verify_smtp_config(override_cfg={"host": "169.254.169.254"}, state_path=self.state_path)
        self.assertFalse(v_fail["ok"])

        # SSRF guard rejects metadata IP and file:// scheme
        with self.assertRaises(ops_engine.OpsError):
            ops_engine.upsert_webhook({"name": "bad1", "url": "http://169.254.169.254/latest/meta-data"}, state_path=self.state_path)
        with self.assertRaises(ops_engine.OpsError):
            ops_engine.upsert_webhook({"name": "bad2", "url": "file:///etc/passwd"}, state_path=self.state_path)

        # Valid webhook dispatch to local test server
        _WebhookCatcher.received = []
        srv = HTTPServer(("127.0.0.1", 0), _WebhookCatcher)
        port = srv.server_address[1]
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        try:
            hook = ops_engine.upsert_webhook(
                {"name": "local-slack", "kind": "slack", "url": f"http://127.0.0.1:{port}/hook", "events": ["qos_saturated"]},
                state_path=self.state_path,
            )
            res = ops_engine.dispatch_notification(
                "qos_saturated",
                "Queue Full",
                "GPU pool reached 100%",
                severity="warning",
                sync=True,
                state_path=self.state_path,
            )
            self.assertEqual(res["queued"], 1)
            self.assertTrue(res["results"][0]["ok"])
            self.assertEqual(len(_WebhookCatcher.received), 1)
            self.assertIn("Queue Full", _WebhookCatcher.received[0]["text"])
            ops_engine.delete_webhook(hook["id"], state_path=self.state_path)
        finally:
            srv.shutdown()
            srv.server_close()

        # System banners active vs expired filtering
        b_active = ops_engine.upsert_banner(
            {"title": "Maintenance", "message": "GPU-02 tonight", "severity": "warning", "active": True},
            state_path=self.state_path,
        )
        ops_engine.upsert_banner(
            {"title": "Old", "message": "Expired", "severity": "info", "active": True, "expires_at": 1000},
            state_path=self.state_path,
        )
        active = ops_engine.list_banners(active_only=True, state_path=self.state_path)
        self.assertEqual(len(active), 1)
        self.assertEqual(active[0]["id"], b_active["id"])
        ops_engine.delete_banner(b_active["id"], state_path=self.state_path)

    def test_async_csv_reports_all_types_and_bulk_delete(self):
        fetchers = {
            "token_consumption": lambda: {
                "by_group": [{"team_id": "engineering", "input_tokens": 1200, "output_tokens": 300, "total_tokens": 1500, "requests": 10}],
            },
            "efficiency_utilization": lambda: {
                "idle_models": [{"node_name": "gpu-1", "model": "llama3:70b", "pool_id": "pool-gpu-premium", "vram_gb": 40.5, "idle_seconds": 900}],
                "org_unit_efficiency_ranking": [{"tier_id": "tier-premium", "utilization_avg_pct": 75.0, "utilization_p95_pct": 92.0, "classification": "WELL_UTILIZED"}],
            },
            "quota_fairness": lambda: {
                "pools": [{"pool_id": "pool-gpu-premium", "over_subscribed": False, "quotas": [{"tier_id": "tier-premium", "deserved_slots": 4, "allocated_slots": 2, "limit_slots": 6, "over_quota_used": 0, "deficit": 2, "pending_requests": 1, "status": "STARVED"}]}],
            },
            "compliance_siem": lambda: [
                {"seq": 1, "timestamp": "2026-12-19T00:00:00Z", "event_type": "DLP_BLOCK", "severity": 8, "actor": "dev1", "source_ip": "10.0.0.2", "target": "gateway", "outcome": "BLOCKED", "framework": "RGPD", "hash": "abc123"},
            ],
        }
        created_ids = []
        for rtype in ops_engine.REPORT_TYPES:
            rpt = ops_engine.create_report(
                {"name": f"Test {rtype}", "report_type": rtype, "segment_by": "group"},
                data_fetchers=fetchers,
                sync=True,
                state_path=self.state_path,
            )
            self.assertEqual(rpt["status"], "ready")
            self.assertGreater(rpt["row_count"], 0)
            fname, data = ops_engine.read_report_csv(rpt["id"], state_path=self.state_path)
            self.assertTrue(fname.endswith(".csv"))
            text = data.decode("utf-8")
            self.assertGreater(len(text.splitlines()), 1)
            created_ids.append(rpt["id"])

        res = ops_engine.delete_reports(created_ids, state_path=self.state_path)
        self.assertEqual(len(res["deleted"]), 4)
        self.assertEqual(len(res["failed"]), 0)
        self.assertEqual(ops_engine.list_reports(state_path=self.state_path), [])


if __name__ == "__main__":
    unittest.main()
