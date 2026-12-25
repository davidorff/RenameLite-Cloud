# CI Artifact Retention Policy

This policy applies to this repository and its GitHub Actions workflows.

## 1. Build environment

- Use standard GitHub-hosted runners only.
- Do not use self-hosted runners, paid larger runners, or local-PC builds.
- If a required free allowance or platform limit prevents a run, stop and diagnose the
  constraint. Do not switch to paid usage.

## 2. Actions artifact retention

- Test-only Actions artifacts: 1 day by default.
- An explicit exception may use 2 or 3 days when needed for a defined review.
- No Actions artifact may be configured for more than 3 days.
- Delete superseded test artifacts when they are no longer needed.
- The scheduled janitor deletes Actions artifacts older than 3 days.

## 3. Release distribution

- Use GitHub Releases for final distribution files.
- Keep candidate builds as Draft Releases while manual review or installation testing
  remains necessary.
- The janitor must never delete Releases or Release assets.

## 4. Upload minimization

Do not upload intermediate build directories, toolchains, dependency caches, temporary
source trees, duplicate archives, raw logs, debug dumps, or build intermediates.

Upload only the minimum files required for the intended handoff, validation, or release.
Keep compiler output, downloaded dependencies, temporary source, and diagnostic material
under the runner's temporary directory unless a specific artifact is explicitly required.

## 5. Cache and repository storage

- Do not introduce caches unless they materially reduce build cost and have a defined
  invalidation strategy.
- Avoid duplicated archives and unnecessary generated files in the repository.
- Artifact cleanup does not imply cache cleanup or source cleanup.

## 6. Janitor permissions and scope

- Grant `actions: write` only to the workflow that performs artifact cleanup.
- The janitor may delete only Actions artifacts that are older than the configured
  threshold.
- It must not modify source files, branches, tags, Releases, Release assets, caches,
  or user data.

## 7. Manual review

Before a candidate is considered validated, review the workflow result, downloaded
package, checksum, and installation/runtime behavior. A successful CI build alone does
not establish application-level validation.
