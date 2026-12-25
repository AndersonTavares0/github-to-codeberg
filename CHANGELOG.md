# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

### Fixed
- Corrected the documented Codeberg token scopes: creating a repository needs `write:user` and `write:repository`, not `read:user`.
- Matched creation error hints to the Codeberg API: `409` means the name already exists, `413` means a quota was exceeded, `422` means an invalid or reserved name, and `403` names the required scopes.
- Ran `bash -n` once per file in the contributor instructions; with several arguments it checks only the first.

## [2.0.0] - 2026-12-24

### Security
- Removed tokens from Git remote URLs and `.git/config`; Git now uses a host- and protocol-scoped credential helper (`https` only) and unsets trace/askpass variables.
- Passed `curl` authorization headers via stdin with `--proto '=https'` and a response size cap (`--max-filesize`).
- Restricted `.env` parsing to `GITHUB_TOKEN` and `CODEBERG_TOKEN`, rejected symlinks and control characters, and warned on overly permissive file modes on Unix-like systems.
- Filtered raw and Base64-encoded credentials from Git diagnostics without glob-related leaks.
- Strictly validated repository identity, ASCII names, duplicate JSON keys, and top-level boolean privacy in `lib/metadata.py` (treating GitHub `internal` repos as private).
- Refused pushing private sources to public targets, including after cloning.
- Switched logging from `echo -e` to `printf` to prevent escape-sequence injection.

### Reliability & Features
- Replaced `git push --mirror` with explicit `+refs/heads/*:refs/heads/*` and `+refs/tags/*:refs/tags/*` refspecs using `--prune --atomic` so GitHub hidden refs (`refs/pull/*`) do not abort pushes or delete Codeberg PR refs.
- Required `--allow-existing` before overwriting or pruning refs on existing destinations.
- Preserved `default_branch` on newly created destinations via `PATCH /api/v1/repos/{owner}/{repo}` and warned on mismatch for existing targets.
- Added empty-source safeguards (creates empty targets cleanly; refuses to prune existing targets).
- Added Git LFS attribute detection warning when `.gitattributes` uses `filter=lfs`.
- Added offline pre-validation for queue syntax and duplicate destinations before making API calls.
- Added actionable, body-free HTTP error hints (`301`, `401`, `403`, `404`, `422`, `429`, `5xx`).
- Added Git stall timeouts (`http.lowSpeedLimit`/`http.lowSpeedTime`) and `SCRIPT_DIR` resolution via `BASH_SOURCE[0]`.
- Added `NO_COLOR`/non-TTY-safe ANSI handling, clearer dry-run summaries, and minimum version checks in `init.sh`.
- Cached the Codeberg `/api/v1/user` lookup across batch entries.

### Governance, Tests & CI
- Added `tests/run.sh` (mocked APIs, local Git mirror with `refs/pull/*` and atomic rollback) and `tests/test_metadata.py`.
- Added GitHub Actions CI (`ci.yml`) with read-only permissions, SHA-pinned checkout, concurrency cancellation, syntax checks, ShellCheck, and offline tests.
- Added `CONTRIBUTING.md`, `GOVERNANCE.md`, `SECURITY.md`, issue/PR templates, `.github/ISSUE_TEMPLATE/config.yml`, `.github/dependabot.yml`, `.editorconfig`, and expanded `.gitattributes`.
- Added Python 3.6+ standard library as a runtime dependency for strict JSON handling.
