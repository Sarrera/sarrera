# Node Pools, Fair-Share Borrowing & VRAM Sizing Calculator

> [!NOTE] **Available since v1.16.0.**

## 1. Node Pools & Elastic Tier Quotas

**Node Pools** (`/nodes?tab=pools`) group equivalent inference hosts (e.g., `pool-gpu-premium`, `pool-gpu-entry`, `pool-cpu`) and assign three quota controls per subscription tier:

| Field | Meaning |
|---|---|
| `deserved_slots` | Guaranteed concurrency slots reserved for this tier in the pool. |
| `limit_slots` | Maximum slots the tier can borrow when idle capacity exists (`over-quota borrowing`). |
| `over_quota_weight` | Relative priority weight when competing for borrowed capacity. |

### Fair-Share Reclaim
When `enable_over_quota_borrowing` is active in QoS settings (`/capacity`), if a tier is `STARVED` (`pending_requests > 0` and `allocated_slots < deserved_slots`) while another tier is `BORROWING` (`allocated_slots > deserved_slots`), Sarrera's priority scheduler sorts waiting requests from the starved tier ahead of borrowing tiers so slots are reclaimed as active calls finish.

```bash
# Create or update a Node Pool
curl -sk -X POST https://sarrera.local/admin/discovery/pools \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "pool_id": "pool-rtx4090",
    "name": "RTX 4090 Pool",
    "accelerator_type": "gpu",
    "vram_per_node_gb": 24,
    "hosts": ["192.168.252.47"],
    "enable_over_quota_borrowing": true,
    "tier_quotas": {
      "tier-premium": {"deserved_slots": 4, "limit_slots": 6, "over_quota_weight": 3.0},
      "tier-standard": {"deserved_slots": 2, "limit_slots": 4, "over_quota_weight": 2.0},
      "tier-basic": {"deserved_slots": 0, "limit_slots": 2, "over_quota_weight": 1.0}
    }
  }'

# Inspect live quota fairness & reclaimable slots
curl -sk -H "Authorization: Bearer $ADMIN_TOKEN" \
  https://sarrera.local/admin/discovery/analytics/quota-fairness
```

## 2. Model VRAM Sizing & Compatibility Calculator

Before running `ollama pull` or deploying a new model on a node, use **Compute Nodes → VRAM Sizing Calculator** (`/nodes?tab=sizing`) or `POST /admin/discovery/models/size-estimate` to estimate:

- **Weights VRAM** (supports `FP32`, `FP16`, `BF16`, `FP8`, `Q8_0`, `Q6_K`, `Q5_K_M`, `Q4_K_M`, `Q3_K_M`, `Q2_K`, and MoE syntax like `8x7b`).
- **KV Cache VRAM** (scaled by context length and `fp16` / `fp8` / `q4` KV cache dtype).
- **Runtime Overhead** (CUDA context & activations).
- **Compatibility Verdicts** per pool and discovered host: `FITS_PURE_VRAM`, `PARTIAL_CPU_OFFLOAD`, `INSUFFICIENT_VRAM`, or `CPU_ONLY`.

```bash
curl -sk -X POST https://sarrera.local/admin/discovery/models/size-estimate \
  -H "Authorization: Bearer $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"model_name":"llama3.3:70b","quantization":"Q4_K_M","context_length":8192,"kv_cache_dtype":"fp16"}'
```
