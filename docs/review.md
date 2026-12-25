# Migration review · 2026-12-24

> Point-in-time audit snapshot covering baseline commit `0ba69d6` and the hardening pass that followed. Later changes are tracked in [CHANGELOG.md](../CHANGELOG.md).

## Findings and decisions

| Priority | Finding | Change and evidence |
| --- | --- | --- |
| High | Progress messages were mixed into the privacy value used for creation. Existing destinations bypassed privacy checks. | Validate API identity, ASCII names, duplicate JSON keys, and top-level boolean privacy in `lib/metadata.py`. Tests inspect payloads and block visibility changes during cloning. |
| High | `git push --mirror` could delete destination refs without opt-in and fails with `--atomic` when GitHub hidden refs (`refs/pull/*`) are present. | Require `--allow-existing` and push explicit `+refs/heads/*:refs/heads/*` and `+refs/tags/*:refs/tags/*` refspecs with `--prune --atomic`. Offline Git test verifies `refs/pull/*` are skipped, target PR refs survive, and hook rejections roll back atomically. |
| High | Git URLs and curl arguments carried credentials. `.env` parsing exported unrelated keys. Trace/askpass env vars and uninitialized helper state risked leaks. | Restrict `.env` keys (reject symlinks/control chars), pass HTTP headers via stdin with `--proto '=https'`, unset trace/askpass vars, initialize helper vars, and redact raw and Base64 credentials. |
| High | Default branch was not preserved and Git LFS pointer-only repos gave no runtime warning. | Extract/validate `default_branch`, PATCH newly created targets, warn on mismatch for existing targets, and warn when `.gitattributes` uses `filter=lfs`. |
| Medium | Failed entries could leave a batch exiting `0`; empty sources could prune existing targets; malformed entries failed mid-batch. | Pre-validate queue and duplicate targets offline, guard empty sources, continue on entry errors, return `1`, warn when push fails after create, and clean up temp dirs. |
| Medium | Missing automated tests, governance files, and repo health configs. | Added `tests/run.sh`, `tests/test_metadata.py`, read-only SHA-pinned CI with concurrency cancel, Dependabot, issue/PR templates, `CONTRIBUTING.md`, `GOVERNANCE.md`, `SECURITY.md`, `CHANGELOG.md`, and `.editorconfig`. |

## Efficiency and trade-offs

For three dry-run entries, the suite counts seven simulated API calls (shared `/api/v1/user` lookup instead of nine). Pre-validation rejects malformed or duplicate queues with zero API calls. Disallowed destinations skip mirror downloads. Existing destinations perform one post-clone visibility recheck to reduce TOCTOU risk.

Python 3.6+ (standard library only) is a runtime dependency for strict JSON validation, safe payload serialization, and portable Base64 computation. Single-pass `source_info` / `target_info` modes extract privacy and `default_branch` in one Python invocation per response.

## Status and follow-up

- **Completed on GitHub:** Private Vulnerability Reporting enabled and verified; `SECURITY.md` and `.github/ISSUE_TEMPLATE/config.yml` updated accordingly. Secret scanning and push protection are enabled. The `main` ruleset blocks deletions and force pushes, requires PRs, and requires the `offline` status check; administrators and some installed apps can bypass it.
- **Requires user credentials:** Before tagging/releasing, run an authenticated smoke test against a disposable private GitHub source and Codeberg destination. Confirm the token scopes, visibility preservation, branches/tags, `default_branch`, and `--atomic` push behavior on the live Codeberg server. Handle Git LFS objects separately.
