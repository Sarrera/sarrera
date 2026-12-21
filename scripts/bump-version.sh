#!/usr/bin/env bash
# ==============================================================================
# Sarrera Platform — Automated Semantic Version Synchronizer (bump-version.sh)
# ==============================================================================
# Synchronizes the platform version across all manifests, Dockerfiles, scripts,
# Docsify navigation, and frozen documentation snapshots.
#
# Usage:
#   ./scripts/bump-version.sh <MAJOR.MINOR.PATCH> [BUILD_NUMBER]
# Example:
#   ./scripts/bump-version.sh 1.5.0 1
# ==============================================================================

set -euo pipefail

if [ $# -lt 1 ]; then
  echo "Usage: $0 <MAJOR.MINOR.PATCH> [BUILD_NUMBER]"
  exit 1
fi

RAW_VER="${1#v}"
BUILD_NUM="${2:-1}"
TAG_VER="v${RAW_VER}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "🏷️  Synchronizing Sarrera Platform to ${TAG_VER} (build +${BUILD_NUM})..."

# 1. frontend/pubspec.yaml
sed -i.bak -E "s/^version: .*/version: ${RAW_VER}+${BUILD_NUM}/" frontend/pubspec.yaml
rm -f frontend/pubspec.yaml.bak

# 2. frontend/lib/core/constants/api_constants.dart
sed -i.bak -E "s/static const String appVersion = 'v[0-9]+\.[0-9]+\.[0-9]+';/static const String appVersion = '${TAG_VER}';/" frontend/lib/core/constants/api_constants.dart
rm -f frontend/lib/core/constants/api_constants.dart.bak

# 3. services/discovery/app.py & services/agents/{app.py,substrate_engine.py}
sed -i.bak -E "s/\"version\": \"[0-9]+\.[0-9]+\.[0-9]+\"/\"version\": \"${RAW_VER}\"/" services/discovery/app.py
rm -f services/discovery/app.py.bak
for ag in services/agents/app.py services/agents/substrate_engine.py services/mcp/server.py services/workloads/workloads_engine.py services/worker-agent/app.py cli/sarrera_cli.py; do
  if [ -f "$ag" ]; then
    sed -i.bak -E "s/\"version\": \"[0-9]+\.[0-9]+\.[0-9]+\"/\"version\": \"${RAW_VER}\"/" "$ag"
    sed -i.bak -E "s/^VERSION = \"[0-9]+\.[0-9]+\.[0-9]+\"/VERSION = \"${RAW_VER}\"/" "$ag"
    rm -f "${ag}.bak"
  fi
done

# 4. Dockerfiles & deploy-multipass.sh
for df in services/auth/Dockerfile services/discovery/Dockerfile services/agents/Dockerfile services/mcp/Dockerfile services/workloads/Dockerfile services/worker-agent/Dockerfile; do
  if [ -f "$df" ]; then
    sed -i.bak -E "s/org\.opencontainers\.image\.version=\"[0-9]+\.[0-9]+\.[0-9]+\"/org.opencontainers.image.version=\"${RAW_VER}\"/" "$df"
    rm -f "${df}.bak"
  fi
done

if [ -f docker-compose.yml ]; then
  sed -i.bak -E "s#(cloudresources/sarrera-(portal|auth|discovery|agents|mcp|workloads|worker-agent)):[0-9]+\.[0-9]+\.[0-9]+#\1:${RAW_VER}#g" docker-compose.yml
  rm -f docker-compose.yml.bak
fi

if [ -f scripts/deploy-multipass.sh ]; then
  sed -i.bak -E "s/^VERSION=\"\\\$\{VERSION:-[0-9]+\.[0-9]+\.[0-9]+\}\"/VERSION=\"\${VERSION:-${RAW_VER}}\"/" scripts/deploy-multipass.sh
  rm -f scripts/deploy-multipass.sh.bak
fi

# 5. Update docs/_navbar.md and docs/index.html via Python for clean multi-line replacement
python3 - "$RAW_VER" <<'PY'
import sys, pathlib, re

ver = sys.argv[1]
tag = f"v{ver}"

navbar_path = pathlib.Path("docs/_navbar.md")
if navbar_path.exists():
    txt = navbar_path.read_text(encoding="utf-8")
    # Update header Version: vX.Y.Z
    txt = re.sub(r"\* \*\*Version: v[0-9]+\.[0-9]+\.[0-9]+\*\*", f"* **Version: {tag}**", txt)
    # Replace Current Release line and ensure previous release is listed below
    lines = txt.splitlines()
    new_lines = []
    for line in lines:
        m = re.match(r"^(\s*\* \[)(v[0-9]+\.[0-9]+\.[0-9]+) \(Current Release\)\](\(/ #/\))", line)
        if m:
            old_tag = m.group(2)
            new_lines.append(f"  * [{tag} (Current Release)](/ #/)")
            if old_tag != tag and f"[{old_tag}]" not in txt:
                new_lines.append(f"  * [{old_tag}](/{old_tag}/ #/)")
        else:
            new_lines.append(line)
    navbar_path.write_text("\n".join(new_lines) + "\n", encoding="utf-8")

index_path = pathlib.Path("docs/index.html")
if index_path.exists():
    html = index_path.read_text(encoding="utf-8")
    html = re.sub(
        r"<option value=\"#/\" \$\{isLatest \? 'selected' : ''\}>v[0-9]+\.[0-9]+\.[0-9]+ \(Current Release\)</option>",
        f"<option value=\"#/\" ${{isLatest ? 'selected' : ''}}>{tag} (Current Release)</option>",
        html,
    )
    index_path.write_text(html, encoding="utf-8")
PY

# 6. Create/update frozen docs snapshot docs/vX.Y.Z/
SNAP_DIR="docs/${TAG_VER}"
mkdir -p "$SNAP_DIR"
rsync -a --exclude='v[0-9]*' docs/ "$SNAP_DIR/"

echo "✅ Version synchronized to ${TAG_VER} across all manifests and ${SNAP_DIR}/ snapshot."
