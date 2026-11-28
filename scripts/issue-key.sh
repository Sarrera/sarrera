#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Sarrera - Issue Virtual API Key by User and Tier
# ==============================================================================

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <user_id> [tier_or_group: tier-basic|tier-standard|tier-premium|group-<id>] [duration] [department]"
  echo "Example Solo:  $0 john_doe tier-standard 90d Backend"
  echo "Example Group: $0 carlos_acme group-acme-corp 90d \"Acme Engineering\""
  exit 1
fi

# Load .env if present
ENV_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/.env"
if [ -f "$ENV_FILE" ]; then
  set -a
  # shellcheck source=/dev/null
  source "$ENV_FILE"
  set +a
fi

USER_ID="$1"
TIER="${2:-tier-basic}"
DURATION="${3:-90d}"
DEPT="${4:-Engineering}"
LITELLM_URL="${LITELLM_URL:-http://localhost:4000}"
MASTER_KEY="${LITELLM_MASTER_KEY:-sk-master-platform-key-change-me}"
PUBLIC_URL="${PUBLIC_URL:-https://localhost/v1}"

echo "=========================================================="
echo " Generating API Key for User: ${USER_ID} in ${TIER}"
echo "=========================================================="

if [[ ! "$USER_ID" =~ ^[A-Za-z0-9._@+-]+$ ]]; then
  echo "Invalid user_id '${USER_ID}'"; exit 1
fi
if [[ ! "$TIER" =~ ^(tier-(basic|standard|premium)|group-[A-Za-z0-9_-]+)$ ]]; then
  echo "Invalid tier/group '${TIER}'"; exit 1
fi
if [[ ! "$DURATION" =~ ^[0-9]+[smhd]$ ]]; then
  echo "Invalid duration '${DURATION}' (e.g. 30d, 12h)"; exit 1
fi

# Build JSON safely (department may contain quotes/spaces)
PAYLOAD=$(USER_ID="$USER_ID" TIER="$TIER" DURATION="$DURATION" DEPT="$DEPT" python3 -c '
import json, os, datetime
e = os.environ
print(json.dumps({
    "team_id": e["TIER"],
    "user_id": e["USER_ID"],
    "key_alias": e["USER_ID"] + "-" + e["TIER"] + "-key",
    "duration": e["DURATION"],
    "metadata": {
        "department": e["DEPT"],
        "created_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    },
}))')

RESPONSE=$(curl -s -X POST "${LITELLM_URL}/key/generate" \
  -H "Authorization: Bearer ${MASTER_KEY}" \
  -H "Content-Type: application/json" \
  -d "${PAYLOAD}")

KEY=$(printf '%s' "$RESPONSE" | python3 -c 'import json,sys
try: print(json.load(sys.stdin).get("key") or "")
except Exception: print("")')

if [ -z "$KEY" ] || [ "$KEY" = "null" ]; then
  echo "Error generating virtual API key:"
  echo "$RESPONSE"
  exit 1
fi

# Determine default model to configure in IDE based on tier
case "$TIER" in
  tier-premium)
    DEFAULT_MODEL="premium-coder"
    ;;
  tier-standard)
    DEFAULT_MODEL="premium-coder"
    ;;
  *)
    DEFAULT_MODEL="basic-coder"
    ;;
esac

echo ""
echo " Virtual API Key generated successfully:"
echo " API Key: ${KEY}"
echo ""
echo "----------------------------------------------------------"
echo " Configuration for ~/.continue/config.json (VS Code):"
echo "----------------------------------------------------------"
cat << EOF
{
  "models": [
    {
      "title": "Sarrera (${TIER})",
      "provider": "openai",
      "model": "${DEFAULT_MODEL}",
      "apiKey": "${KEY}",
      "apiBase": "${PUBLIC_URL}"
    }
  ]
}
EOF
echo "----------------------------------------------------------"
