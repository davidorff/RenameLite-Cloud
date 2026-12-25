# RenameLite source migration notes

## Imported source set

- Base archive: `source/RenameLite_0.1.5.tar.xz.b64.01` through `.05`.
- Combined Base64 length: 31,488 characters.
- Expected decoded archive SHA-256, enforced by the Windows build workflow: `2589FA1E9A16EE1F38038F40632B14A95557A91B817C72C782ED6D6F4FF83A51`.
- Cumulative patches: `scripts/Apply-Rename-0.1.6.ps1` and `scripts/Apply-RenameLite-0.1.7.ps1` through `Apply-RenameLite-0.1.20.ps1`.
- Build workflow: `.github/workflows/windows-build.yml`.

The source set comes from the latest supplied RenameLite 0.1.20 working baseline (HEAD `033ecf84c72ba226d65a54fdc190872fc124d4d2`). The original private repository and its history are not copied or modified.

## Explicit exclusions

- RenameLite 0.1.2 archive fragments.
- All LSR-specific workflows and LSR code/material.
- All unrelated branches and commit history.
- The old build step that attempted to download a confirmed 0.1.5 Actions artifact from the original repository. The new public repository builds independently.

## Public-content review status

The imported PowerShell patch scripts and build workflow were statically scanned for GitHub tokens, AWS access-key patterns, private-key headers, credential assignments, email addresses, and user-profile absolute paths. No matches were found. The workflow was checked to ensure it is manual-only, uses a standard GitHub-hosted Windows runner, and keeps the 0.1.20 candidate as a Draft Release.

The compressed 0.1.5 source archive is integrity-checked by SHA-256 and unpacked by the cloud workflow. Its expanded contents and the full Windows build/GUI smoke tests still require a successful manual cloud run before the migration can be considered fully validated. A successful compile alone is not equivalent to installation/runtime validation.
