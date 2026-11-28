# Sarrera Platform — Agent Engineering & Versioning Standard Rules

## 1. Mandatory Version & Changelog Update Rule (Standard Practice)
Whenever you implement any feature, enhancement, bug fix, or configuration change in Sarrera, **updating the platform version and changelog is a mandatory part of the work** before finishing the task:

1. **Determine the Semantic Version increment (`MAJOR.MINOR.PATCH`)**:
   - **`PATCH`** (`vX.Y.Z+1`): Bug fixes, UI polish, security fixes, or configuration adjustments.
   - **`MINOR`** (`vX.Y+1.0`): New features, new endpoints, new portal tabs/dialogs, or new integrations.
   - **`MAJOR`** (`vX+1.0.0`): Breaking architectural or API changes.
2. **Update Documentation & Changelogs**:
   - Add the release entry to [`CHANGELOG.md`](file:///Users/mario/repositorios/sarrera/CHANGELOG.md) and [`docs/operations/changelog.md`](file:///Users/mario/repositorios/sarrera/docs/operations/changelog.md).
   - Update relevant feature documentation under `docs/` with `> [!NOTE] **Available since vX.Y.Z.**` markers.
3. **Synchronize All Version Manifests**:
   - Run `./scripts/bump-version.sh <MAJOR.MINOR.PATCH> [BUILD_NUMBER]` to synchronize:
     - `frontend/pubspec.yaml` (`version: X.Y.Z+N`)
     - `frontend/lib/core/constants/api_constants.dart` (`ApiConstants.appVersion = 'vX.Y.Z'`)
     - `services/discovery/app.py` (`version`)
     - `services/auth/Dockerfile` & `services/discovery/Dockerfile` (`org.opencontainers.image.version`)
     - `scripts/deploy-multipass.sh` (`VERSION`)
     - `docs/_navbar.md`, `docs/index.html`, and the `docs/vX.Y.Z/` snapshot.
4. **Rebuild & Deploy Portal**:
   - Run `./scripts/build-portal.sh` (and deploy to active Multipass node if running) so the new version string is immediately visible in the UI.
