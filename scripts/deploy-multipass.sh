#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Sarrera - Multi-Node Cluster Deployment Script (Multipass + Docker Hub)
# Topology:
#   - sarrera-node-1 (192.168.252.46): Manager / Hub (Portal, Auth, LiteLLM,
#                                      Open WebUI, Langfuse, Postgres, MinIO,
#                                      Prometheus, Discovery)
#   - sarrera-node-2 (192.168.252.47): Worker Node 1 (Ollama + Telemetry)
#   - sarrera-node-3 (192.168.252.50): Worker Node 2 (Ollama + Telemetry)
# ==============================================================================

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ORG="cloudresources"
VERSION="${VERSION:-1.17.0}"

echo "=========================================================="
echo " Sarrera Multi-Node Cluster Deployment (${ORG} / v${VERSION})"
echo "=========================================================="

# 1. Build Flutter Web Portal
echo "📦 [1/4] Building Flutter Web Portal..."
"${REPO_DIR}/scripts/build-portal.sh"

# 2. Build & Push Multi-Arch Images to Docker Hub (cloudresources)
echo "🐳 [2/4] Building & pushing images to Docker Hub (${ORG})..."
docker buildx build --builder multiarch-builder --platform linux/amd64,linux/arm64 \
  -t "${ORG}/sarrera-auth:${VERSION}" -t "${ORG}/sarrera-auth:latest" --push "${REPO_DIR}/services/auth"

docker buildx build --builder multiarch-builder --platform linux/amd64,linux/arm64 \
  -t "${ORG}/sarrera-discovery:${VERSION}" -t "${ORG}/sarrera-discovery:latest" --push "${REPO_DIR}/services/discovery"

docker buildx build --builder multiarch-builder --platform linux/amd64,linux/arm64 \
  -t "${ORG}/sarrera-agents:${VERSION}" -t "${ORG}/sarrera-agents:latest" --push "${REPO_DIR}/services/agents"

docker buildx build --builder multiarch-builder --platform linux/amd64,linux/arm64 \
  -t "${ORG}/sarrera-mcp:${VERSION}" -t "${ORG}/sarrera-mcp:latest" --push "${REPO_DIR}/services/mcp"

docker buildx build --builder multiarch-builder --platform linux/amd64,linux/arm64 \
  -t "${ORG}/sarrera-workloads:${VERSION}" -t "${ORG}/sarrera-workloads:latest" --push "${REPO_DIR}/services/workloads"

docker buildx build --builder multiarch-builder --platform linux/amd64,linux/arm64 \
  -t "${ORG}/sarrera-worker-agent:${VERSION}" -t "${ORG}/sarrera-worker-agent:latest" --push "${REPO_DIR}/services/worker-agent"

docker buildx build --builder multiarch-builder --platform linux/amd64,linux/arm64 \
  -t "${ORG}/sarrera-portal:${VERSION}" -t "${ORG}/sarrera-portal:latest" --push "${REPO_DIR}"

# 3. Sync Manager Stack to sarrera-node-1
echo "🚀 [3/4] Deploying Manager Stack to sarrera-node-1..."
COPYFILE_DISABLE=1 tar -czf /tmp/sarrera-manager.tar.gz -C "${REPO_DIR}" \
  docker-compose.yml .env .env.example Dockerfile config scripts docs assets services skills cli
multipass transfer /tmp/sarrera-manager.tar.gz sarrera-node-1:/tmp/sarrera-manager.tar.gz
rm -f /tmp/sarrera-manager.tar.gz

multipass exec sarrera-node-1 -- bash -c "
  sudo mkdir -p /opt/sarrera &&
  sudo tar -xzf /tmp/sarrera-manager.tar.gz -C /opt/sarrera &&
  sudo chown -R ubuntu:ubuntu /opt/sarrera &&
  rm -f /tmp/sarrera-manager.tar.gz &&
  find /opt/sarrera -name '._*' -delete &&
  cd /opt/sarrera &&
  docker compose pull auth discovery agents mcp workloads caddy &&
  docker compose up -d --no-build
"

# 4. Sync Worker Stack (incl. worker-agent) to sarrera-node-2 and sarrera-node-3
echo "🤖 [4/4] Ensuring Worker Nodes (sarrera-node-2, sarrera-node-3) are active..."
COPYFILE_DISABLE=1 tar -czf /tmp/sarrera-worker-agent.tar.gz -C "${REPO_DIR}/services" worker-agent
for NODE in sarrera-node-2 sarrera-node-3; do
  multipass transfer "${REPO_DIR}/deploy/multipass/worker-docker-compose.yml" "${NODE}:/home/ubuntu/docker-compose.yml"
  multipass transfer /tmp/sarrera-worker-agent.tar.gz "${NODE}:/home/ubuntu/worker-agent.tar.gz"
  multipass exec "${NODE}" -- bash -c "
    tar -xzf /home/ubuntu/worker-agent.tar.gz -C /home/ubuntu &&
    rm -f /home/ubuntu/worker-agent.tar.gz &&
    NODE_NAME=${NODE} sudo -E docker compose -f /home/ubuntu/docker-compose.yml up -d --build
  "
done
rm -f /tmp/sarrera-worker-agent.tar.gz

echo "=========================================================="
echo "✅ Deployment Complete!"
echo "   Portal:     https://sarrera.local/"
echo "   Chat WebUI: https://chat.sarrera.local/"
echo "   Gateway:    https://gateway.sarrera.local/"
echo "   Prometheus: https://prometheus.sarrera.local/"
echo "   Audit:      https://audit.sarrera.local/"
echo "=========================================================="
