# RenameLite-Cloud

A clean public cloud-build repository for the RenameLite Windows application.

## Project status

This repository is being prepared as a separate public build environment. The original
`davidorff/RenameLite` repository remains private and is not modified by this migration.

The source transfer has **not** been performed yet. Before importing application source,
the migration will be reviewed to ensure that only RenameLite files are included and that
Live Stream Recorder (LSR), private branches, historical commits, credentials, personal
data, and unrelated build outputs are excluded.

## Build policy

- Build only on standard GitHub-hosted runners.
- Use manually dispatched builds for application releases.
- Do not use paid runners, self-hosted runners, or local-PC builds for this project.
- Keep test-only Actions artifacts for 1 day by default and never more than 3 days.
- Use GitHub Releases for reviewed distribution packages; keep candidate releases as drafts.
- Upload only the minimum files needed for review or distribution.

See [CI_ARTIFACT_RETENTION_POLICY.md](CI_ARTIFACT_RETENTION_POLICY.md).

## Migration status

- [x] Clean public repository created.
- [x] CI artifact retention policy added.
- [x] Scheduled artifact cleanup workflow added.
- [ ] Audit and import RenameLite-only source.
- [ ] Review public source and workflow contents for secrets and unrelated material.
- [ ] Configure and validate the manual Windows build workflow.
