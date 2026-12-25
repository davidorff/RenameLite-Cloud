# RenameLite-Cloud

RenameLite Windows x64 source and GitHub-hosted cloud build environment.

## Current source baseline

This repository contains only the RenameLite source inputs required to reconstruct version **0.1.20**:

- Base source archive: RenameLite 0.1.5, split into five Base64 text fragments.
- Cumulative source patches: 0.1.6 through 0.1.20.
- A manual Windows x64 build workflow that applies the patches in sequence, validates the reconstructed source, builds the installer, and runs automated Windows smoke tests.

No LSR source, LSR workflows, old 0.1.2 archive, or original private-repository commit history is included.

## Cloud build

1. Open **Actions**.
2. Select **RenameLite Windows x64 Setup Build**.
3. Choose **Run workflow** on the `main` branch.

The workflow runs only on a standard GitHub-hosted `windows-2022` runner. It is deliberately manual so normal commits do not consume Actions minutes. The workflow creates a **Draft Release** candidate; review the installer and its checksums before publishing it.

## Storage and release policy

- No paid runner, self-hosted runner, or local-PC build is used.
- Test Actions artifacts default to 1-day retention and may never exceed 3 days.
- Release candidates remain Draft Releases until manually reviewed.
- The artifact janitor does not delete Releases or Release assets.

See [CI_ARTIFACT_RETENTION_POLICY.md](CI_ARTIFACT_RETENTION_POLICY.md) and [SOURCE_MIGRATION_NOTES.md](SOURCE_MIGRATION_NOTES.md).
