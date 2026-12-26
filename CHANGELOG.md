# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

- Limit the temporary clone to branches and tags, including tags outside branch history.
- Preserve the arrow-key picker's page and filter when leaving review. Cache empty pages, and handle invalid row numbers without exiting.
- Omit oversized Git output records so credential redaction cannot split a secret across output fragments.
- Keep redirected Git transfers compatible with Bash versions that treat empty arrays as unset.

- Added live Git transfer progress (`--progress` on interactive TTYs) routed through a streaming `\r`/`\n`-aware credential redaction filter in `lib/metadata.py` (`redact_stream`).

### Usability & DX
- Added `--interactive` (`-i`) for a guided single migration, with a suggested Codeberg destination, read-only preview and explicit destination confirmation.
- Added `--pick` and `--tui` to choose GitHub repositories from a list, rename destinations and export the selection. Existing destinations are skipped.
- Added `--retry-file PATH` to save failed entries to a new file.
- Plans now show both default branches before any write, and progress lines name the current stage. The summary separates created, updated, skipped and incomplete repositories.
- `--check` now rejects migration options instead of ignoring them.
- `tests/run.sh` runs its groups in parallel.
- Added `--check` to confirm that both API tokens are accepted (scopes are not tested) and print authenticated logins without needing a repository argument.
- Added `--skip-existing` (mutually exclusive with `--allow-existing`) to skip existing destinations safely when re-running partially failed batches, warning if a private source skips a public target or the skipped target is empty.
- Accepted anchored HTTPS repository URLs (`https://github.com/owner/repo[.git]` and `https://codeberg.org/owner/repo[.git]`), optional `->` arrow syntax, and whitespace-prefixed inline `#` comments in batch files, with line numbers in validation errors.
- Added `repos.txt.example`, end-of-run `Warnings:` roll-up, pasteable `source target` failed entries on stderr, exact retry commands on errors, token scopes/URLs in HTTP errors, and macOS `brew install bash` hints.

### Security & Bug Fixes
- Rechecked GitHub source privacy after cloning when a source started public to prevent `public` → `private`/`internal` TOCTOU exposure.
- Enforced `GIT_ALLOW_PROTOCOL=https` unconditionally in `authenticated_git`, replaced `env -u` with a portable subshell `unset`, and expanded unset list (`GIT_TRACE2*`, `GIT_SSL_NO_VERIFY`, `GIT_PROXY_COMMAND`, `GIT_DIR`, `BASH_ENV`, `ENV`, etc.).
- Fixed `git for-each-ref` failures being masked as empty repositories under disabled `errexit`.
- Fixed `load_env()` trailing whitespace trimming, UTF-8 BOM handling, embedded/malformed quote rejection, non-ASCII rejection, and specific error reasons.
- Preserved HTTP `201` warning when post-create response validation fails, failed loudly if `compute_basic_auth` fails, piped `API_BODY` instead of `<<<`, and added symlink guards in `cleanup_repo()` and noclobber creation in `init.sh`.
- Extended LFS `.gitattributes` detection to deduplicated tree OIDs across both `refs/heads` and `refs/tags`, and validated each branch path segment in `lib/metadata.py`.
- Fixed `init.sh` `version_ge` base-10/empty-minor arithmetic and avoided widening stricter existing `.env` permissions (e.g., `0400`).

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
