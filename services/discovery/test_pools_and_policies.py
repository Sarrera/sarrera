from __future__ import annotations

import os
import tempfile
import unittest

import pools_analytics_engine as pae
import policy_engine as pe


class PoolsAnalyticsAndPolicyTests(unittest.TestCase):
    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.pools_path = os.path.join(self.tmpdir.name, "pools.json")
        self.policies_path = os.path.join(self.tmpdir.name, "policies.json")

    def tearDown(self):
        self.tmpdir.cleanup()

    def test_node_pools_crud_and_host_resolution(self):
        saved = pae.save_pool(
            {
                "pool_id": "pool-h100",
                "name": "H100 Cluster",
                "accelerator_type": "gpu",
                "vram_per_node_gb": 80,
                "hosts": ["10.0.1.10"],
                "tier_quotas": {
                    "tier-premium": {"deserved_slots": 4, "limit_slots": 8, "over_quota_weight": 3.0},
                    "tier-standard": {"deserved_slots": 2, "limit_slots": 4, "over_quota_weight": 2.0},
                    "tier-basic": {"deserved_slots": 0, "limit_slots": 2, "over_quota_weight": 1.0},
                },
            },
            config_path=self.pools_path,
        )
        self.assertEqual(saved["pool_id"], "pool-h100")
        cfg = pae.load_pools_config(self.pools_path)
        resolved = pae.resolve_host_pool("10.0.1.10", "worker", cfg)
        self.assertEqual(resolved["pool_id"], "pool-h100")
        self.assertTrue(pae.delete_pool("pool-h100", config_path=self.pools_path))
        self.assertFalse(pae.delete_pool("pool-h100", config_path=self.pools_path))

    def test_build_pools_with_hosts_and_control_plane_exclusion(self):
        inv = {
            "hosts": [
                {"host": "192.168.252.46", "node_name": "sarrera-node-1", "role": "control-plane", "engine": "ollama", "reachable": False, "models": []},
                {"host": "192.168.252.47", "node_name": "sarrera-node-2", "role": "gpu-worker", "engine": "ollama", "reachable": True, "latency_ms": 2, "models": ["a", "b"]},
                {"host": "192.168.252.50", "node_name": "sarrera-node-3", "role": "cpu-worker", "engine": "ollama", "reachable": True, "latency_ms": 3, "models": ["a"]},
            ]
        }
        enriched = pae.build_pools_with_hosts(inv, config_path=self.pools_path)
        self.assertEqual(len(enriched["available_hosts"]), 3)
        self.assertEqual([h["node_name"] for h in enriched["unassigned_hosts"]], ["sarrera-node-1"])
        by_id = {p["pool_id"]: p for p in enriched["pools"]}
        self.assertEqual([h["node_name"] for h in by_id["pool-gpu-premium"]["resolved_hosts"]], ["sarrera-node-2"])
        self.assertEqual([h["node_name"] for h in by_id["pool-cpu"]["resolved_hosts"]], ["sarrera-node-3"])

        qos_snap = {
            "nodes": [
                {"host": "192.168.252.46", "node_name": "sarrera-node-1", "role": "control-plane", "reachable": False, "max_slots": 2, "active_slots": 0},
                {"host": "192.168.252.47", "node_name": "sarrera-node-2", "role": "gpu-worker", "reachable": True, "max_slots": 2, "active_slots": 0},
                {"host": "192.168.252.50", "node_name": "sarrera-node-3", "role": "cpu-worker", "reachable": True, "max_slots": 2, "active_slots": 0},
            ],
            "active_requests": [],
            "queue": [],
        }
        health = pae.compute_cluster_health_summary(inv, qos_snap, pools_cfg=pae.load_pools_config(self.pools_path))
        self.assertEqual(health["verdict"], "HEALTHY")

    def test_quota_fairness_starved_borrowing_and_oversubscribed(self):
        pools_cfg = {
            "pools": [
                {
                    "pool_id": "pool-a",
                    "name": "Pool A",
                    "accelerator_type": "gpu",
                    "vram_per_node_gb": 24,
                    "hosts": ["10.0.0.1"],
                    "enable_over_quota_borrowing": True,
                    "tier_quotas": {
                        "tier-premium": {"deserved_slots": 3, "limit_slots": 4, "over_quota_weight": 2.0},
                        "tier-basic": {"deserved_slots": 1, "limit_slots": 3, "over_quota_weight": 1.0},
                    },
                }
            ]
        }
        qos_snap = {
            "nodes": [{"host": "10.0.0.1", "node_name": "gpu-1", "role": "gpu-node", "reachable": True, "max_slots": 4, "active_slots": 4}],
            "active_requests": [
                {"id": "r1", "tier": "tier-premium", "target_host": "10.0.0.1"},
                {"id": "r2", "tier": "tier-basic", "target_host": "10.0.0.1"},
                {"id": "r3", "tier": "tier-basic", "target_host": "10.0.0.1"},
                {"id": "r4", "tier": "tier-basic", "target_host": "10.0.0.1"},
            ],
            "queue": [{"id": "q1", "tier": "tier-premium", "wait_seconds": 12.0}],
        }
        rep = pae.compute_quota_fairness_snapshot(qos_snap, pools_cfg)
        p = rep["pools"][0]
        by_tier = {c["tier_id"]: c for c in p["quotas"]}
        self.assertEqual(by_tier["tier-premium"]["status"], "STARVED")
        self.assertEqual(by_tier["tier-premium"]["deficit"], 2)
        self.assertEqual(by_tier["tier-basic"]["status"], "BORROWING")
        self.assertEqual(by_tier["tier-basic"]["over_quota_used"], 2)
        self.assertEqual(p["reclaimable_slots"], 2)
        self.assertEqual(len(rep["fairness_alerts"]), 1)
        self.assertEqual(rep["fairness_alerts"][0]["cause"], "over_quota_borrowing")

        # Over-subscribed check
        pools_cfg["pools"][0]["tier_quotas"]["tier-premium"]["deserved_slots"] = 5
        rep_os = pae.compute_quota_fairness_snapshot(qos_snap, pools_cfg)
        self.assertTrue(rep_os["pools"][0]["over_subscribed"])

    def test_efficiency_idle_vram_percentiles_and_cluster_health(self):
        now = 10000.0
        inv = {
            "hosts": [
                {
                    "host": "10.0.0.1",
                    "node_name": "gpu-1",
                    "role": "gpu-premium",
                    "reachable": True,
                    "running_models": [
                        {"name": "qwen2.5:32b", "size_vram": 20 * (1024 ** 3)},
                    ],
                }
            ]
        }
        qos_snap = {
            "nodes": [{"host": "10.0.0.1", "node_name": "gpu-1", "role": "gpu-premium", "reachable": True, "max_slots": 4, "active_slots": 0}],
            "active_requests": [],
            "queue": [{"id": "q1", "tier": "tier-premium", "wait_seconds": 45.0}],
            "tiers": [
                {"tier_id": "tier-premium", "label": "Premium", "active_requests": 3, "max_concurrent": 4, "utilization_percent": 75.0, "queued_requests": 1},
                {"tier_id": "tier-standard", "label": "Standard", "active_requests": 1, "max_concurrent": 4, "utilization_percent": 25.0, "queued_requests": 0},
                {"tier_id": "tier-basic", "label": "Basic", "active_requests": 0, "max_concurrent": 2, "utilization_percent": 0.0, "queued_requests": 0},
            ],
        }
        eff = pae.compute_efficiency_snapshot(
            inventory=inv,
            qos_snapshot=qos_snap,
            model_last_used={("10.0.0.1", "qwen2.5:32b"): now - 1200},
            wait_samples_by_tier={"tier-premium": [500, 1200, 4500, 12000, 20000]},
            idle_threshold_sec=600,
            now=now,
        )
        self.assertEqual(eff["idle_models_count"], 1)
        self.assertAlmostEqual(eff["idle_vram_gb"], 20.0, places=1)
        self.assertEqual(eff["vram_waste_percent"], 100.0)
        self.assertEqual(eff["wait_time_distribution"]["global"]["count"], 5)
        self.assertEqual(eff["wait_time_distribution"]["global"]["p95_ms"], 20000)

        cls_by_tier = {r["tier_id"]: r["classification"] for r in eff["org_unit_efficiency_ranking"]}
        self.assertEqual(cls_by_tier["tier-premium"], "WELL_UTILIZED")
        self.assertEqual(cls_by_tier["tier-standard"], "UNDER_UTILIZED")
        self.assertEqual(cls_by_tier["tier-basic"], "IDLE")

        # Pending request + free slots + old wait => STUCK scheduler verdict
        health = pae.compute_cluster_health_summary(inv, qos_snap, efficiency_snapshot=eff)
        self.assertEqual(health["verdict"], "STUCK")
        self.assertEqual(health["dominant_blocker"], "scheduler_stuck")

        # Full pool (0 free slots) => DEGRADED (pool_saturated), NOT STUCK
        qos_snap_full = dict(qos_snap)
        qos_snap_full["nodes"] = [{"host": "10.0.0.1", "node_name": "gpu-1", "role": "gpu-premium", "reachable": True, "max_slots": 4, "active_slots": 4}]
        health_full = pae.compute_cluster_health_summary(inv, qos_snap_full, efficiency_snapshot=eff)
        self.assertNotEqual(health_full["dominant_blocker"], "scheduler_stuck")

    def test_vram_sizing_calculator(self):
        inv = {
            "hosts": [
                {"host": "10.0.0.1", "node_name": "gpu-24", "role": "gpu-premium", "reachable": True, "vram_total_gb": 24.0},
                {"host": "10.0.0.2", "node_name": "gpu-80", "role": "gpu-premium", "reachable": True, "vram_total_gb": 80.0},
            ]
        }
        est_70b = pae.estimate_model_vram(model_name="llama3.3:70b", quantization="Q4_K_M", context_length=8192, inventory=inv)
        self.assertEqual(est_70b["params_b"], 70.0)
        self.assertGreater(est_70b["breakdown_gb"]["total_vram_gb"], 40.0)
        compat = {h["node_name"]: h["verdict"] for h in est_70b["host_compatibility"]}
        self.assertEqual(compat["gpu-80"], "FITS_PURE_VRAM")
        self.assertEqual(compat["gpu-24"], "INSUFFICIENT_VRAM")

        est_moe = pae.estimate_model_vram(model_name="mixtral:8x7b-q8_0", quantization="AUTO", context_length=4096)
        self.assertAlmostEqual(est_moe["params_b"], 47.0, places=0)
        self.assertEqual(est_moe["quantization"], "Q8_0")

    def test_three_layer_governance_policies_precedence_and_enforcement(self):
        pe.upsert_policy(
            {
                "id": "p_global",
                "name": "Global",
                "scope": "global",
                "rules": {"max_tokens_cap": 4096, "max_temperature": 1.2, "forbidden_models": ["unsafe-model"], "max_agent_steps": 12},
                "defaults": {"default_model": "basic-coder", "default_temperature": 0.7, "default_max_tokens": 1024},
                "imposed_assets": {"imposed_system_prompt": "Always cite EU policy.", "imposed_mcp_connectors": ["mcp-audit"], "imposed_dlp_preset": "balanced"},
            },
            config_path=self.policies_path,
        )
        pe.upsert_policy(
            {
                "id": "p_grp",
                "name": "Finance Group",
                "scope": "group:finance",
                "rules": {"max_tokens_cap": 2048, "max_temperature": 0.5, "forbidden_models": ["llama3:70b"], "max_agent_steps": 6},
                "defaults": {"default_temperature": 0.2},
                "imposed_assets": {"imposed_system_prompt": "No financial advice.", "imposed_mcp_connectors": ["mcp-ledger"], "imposed_dlp_preset": "strict_eu"},
            },
            config_path=self.policies_path,
        )
        eff = pe.evaluate_effective_policy(user_id="alice", group_ids=["finance"], tier_id="tier-standard", config_path=self.policies_path)
        self.assertEqual(eff["rules"]["max_tokens_cap"], 2048)
        self.assertEqual(eff["rules"]["max_temperature"], 0.5)
        self.assertEqual(eff["rules"]["max_agent_steps"], 6)
        self.assertIn("llama3:70b", eff["rules"]["forbidden_models"])
        self.assertEqual(eff["defaults"]["default_temperature"], 0.2)
        self.assertEqual(eff["defaults"]["default_model"], "basic-coder")
        self.assertEqual(eff["imposed_assets"]["imposed_dlp_preset"], "strict_eu")
        self.assertEqual(set(eff["imposed_assets"]["imposed_mcp_connectors"]), {"mcp-audit", "mcp-ledger"})

        # Forbidden model blocked
        ok, err, _ = pe.apply_policy_to_inference_request(
            {"model": "ollama/llama3:70b", "messages": [{"role": "user", "content": "hi"}]},
            user_id="alice", group_ids=["finance"], config_path=self.policies_path,
        )
        self.assertFalse(ok)
        self.assertEqual(err["error"]["code"], "model_forbidden_by_policy")

        # Clamping + default model + imposed system prompt
        ok, mutated, actions = pe.apply_policy_to_inference_request(
            {"model": "auto", "max_tokens": 9000, "temperature": 1.8, "messages": [{"role": "user", "content": "hi"}]},
            user_id="alice", group_ids=["finance"], config_path=self.policies_path,
        )
        self.assertTrue(ok)
        self.assertEqual(mutated["model"], "basic-coder")
        self.assertEqual(mutated["max_tokens"], 2048)
        self.assertEqual(mutated["temperature"], 0.5)
        self.assertEqual(mutated["messages"][0]["role"], "system")
        self.assertIn("Always cite EU policy.", mutated["messages"][0]["content"])
        self.assertIn("No financial advice.", mutated["messages"][0]["content"])
        self.assertTrue(any("clamped_max_tokens=2048" in a for a in actions))

    def test_workload_governance_policy_merge(self):
        pe.upsert_policy(
            {
                "id": "p_wl_global",
                "name": "Workload Global",
                "scope": "global",
                "rules": {"max_gpus_per_workload": 2.0, "max_vram_gb_per_workload": 48.0, "allowed_workload_images": ["python:", "quay.io/jupyter/"], "workspace_idle_timeout_min": 60},
                "defaults": {"default_compute_profile": "comp-gpu-half", "default_project": "proj-ai-research"},
                "imposed_assets": {"imposed_workload_env": {"SARRERA_POLICY_GLOBAL": "1"}},
            },
            config_path=self.policies_path,
        )
        pe.upsert_policy(
            {
                "id": "p_wl_grp",
                "name": "Workload Team",
                "scope": "group:research",
                "rules": {"max_gpus_per_workload": 1.0, "allowed_workload_images": ["python:"], "workspace_idle_timeout_min": 30},
                "defaults": {"default_compute_profile": "comp-gpu-quarter"},
                "imposed_assets": {"imposed_workload_env": {"SARRERA_POLICY_TEAM": "research"}},
            },
            config_path=self.policies_path,
        )
        eff = pe.evaluate_effective_policy(user_id="bob", group_ids=["research"], config_path=self.policies_path)
        self.assertEqual(eff["rules"]["max_gpus_per_workload"], 1.0)
        self.assertEqual(eff["rules"]["max_vram_gb_per_workload"], 48.0)
        self.assertEqual(eff["rules"]["allowed_workload_images"], ["python:"])
        self.assertEqual(eff["rules"]["workspace_idle_timeout_min"], 30)
        self.assertEqual(eff["defaults"]["default_compute_profile"], "comp-gpu-quarter")
        self.assertEqual(eff["defaults"]["default_project"], "proj-ai-research")
        self.assertEqual(eff["imposed_assets"]["imposed_workload_env"], {"SARRERA_POLICY_GLOBAL": "1", "SARRERA_POLICY_TEAM": "research"})


if __name__ == "__main__":
    unittest.main()
