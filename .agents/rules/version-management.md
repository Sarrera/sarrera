---
trigger: always_on
description: Mandatory Semantic Versioning (SemVer) and Changelog update rule for every code change in Sarrera
---

# Mandatory Version & Changelog Standard Rule

Whenever you modify code, add features, or fix bugs in the Sarrera repository, you **MUST** update the platform version and changelog as a standard step before completing your task:

1. **Classify the SemVer bump**:
   - `PATCH` (`X.Y.Z+1`) for bug fixes, UI adjustments, or minor refinements.
   - `MINOR` (`X.Y+1.0`) for new features, new endpoints, or new UI views/tabs.
   - `MAJOR` (`X+1.0.0`) for breaking architectural or API changes.
2. **Document in Changelogs**:
   - Update `CHANGELOG.md` and `docs/operations/changelog.md` with the new version section and date.
3. **Run `./scripts/bump-version.sh <X.Y.Z>`**:
   - Synchronizes `frontend/pubspec.yaml`, `frontend/lib/core/constants/api_constants.dart`, `services/discovery/app.py`, `services/*/Dockerfile`, `scripts/deploy-multipass.sh`, `docs/_navbar.md`, `docs/index.html`, and `docs/vX.Y.Z/`.
4. **Rebuild the Web Portal**:
   - Run `./scripts/build-portal.sh` so the updated version badge is compiled into `config/portal`.
