# Migration internals

The [quick start](../README.md) covers installation, credentials, and examples.

## Setup and configuration

Run `bash init.sh` from the checkout. It refuses symlinked `.env` or `migrate.sh` files, creates `.env` atomically with `noclobber` only when missing, tightens group/other bits on existing `.env` files without widening stricter modes (such as `0400`), sets the executable bit on `migrate.sh`, and checks minimum versions for Bash (4+), Git (2.28+), curl (7.55+, required for `-H @-`), and Python (3.6+).

`migrate.sh` reads `GITHUB_TOKEN` and `CODEBERG_TOKEN` from `.env` next to the script (resolved via `BASH_SOURCE[0]`). Lines may use comments (`#`), a UTF-8 BOM, optional `export` prefixes, spaces around `=`, trailing horizontal whitespace, and matching outer quotes (rejecting embedded/unmatched quotes). Within `.env`, the last occurrence of a key wins; exported non-empty environment variables always take precedence. The parser runs under `LC_ALL=C`, executes no shell expressions, and rejects empty values, placeholders (`*your_*_token_here`), whitespace, control characters, and non-ASCII bytes.

## Processing one entry

1. **Offline pre-validation.** Parse the entire queue (supporting anchored `https://github.com/` and `https://codeberg.org/` URLs with optional `.git` or trailing `/`, optional `->`, and whitespace-prefixed inline `#` comments) before making API calls, reporting batch file line numbers on errors. Reject empty entries, extra tokens, duplicate normalized destinations, trailing bare `.git` suffixes, leading `-`, `..` substrings, `.`/`..` components, foreign/non-HTTPS URLs, and non-ASCII/special characters.
2. **Source and account lookups.** Run `bash migrate.sh --check` anytime to confirm that both tokens are accepted without specifying a repo; it does not test their scopes. During migration, read GitHub repository metadata and cache the Codeberg `/api/v1/user` login for the batch. `lib/metadata.py` parses JSON with duplicate-key rejection and checks:
   - `login`: ASCII `[A-Za-z0-9._-]+`, not `.`/`..`, no leading `-`.
   - `full_name`: ASCII case-insensitive match against the requested `owner/repo`.
   - `private`: strict top-level JSON boolean.
   - `visibility` (source): must be `private`, `public`, or `internal`; anything other than `public` is treated as private.
   - `private` alone decides target privacy. Forgejo also reports `internal` for a non-private repository whose owner profile is private; such a target is still refused for a private source.
   - `default_branch`: validated safe Git ref name per path segment (no leading `.` or trailing `.lock`, or empty if absent/invalid).
3. **Target preflight.** Query the [Codeberg API](https://codeberg.org/api/swagger) for the destination:
   - On `200`: with `--skip-existing`, skip without cloning (recording a warning if the source is private and the target is public, or if the target is empty). Otherwise validate identity and visibility, refuse private-to-public pushes, and require `--allow-existing` for direct commands. In `--interactive` mode, show the plan and require the exact destination path before cloning. A guided dry run stops at the plan.
   - On `404`: confirm the target owner matches the authenticated login (case-insensitive ASCII).
   - Dry runs stop here and summarize would-create, would-update, and failed counts.
4. **Mirror clone and safety checks.** Clone into a temporary directory under `${TMPDIR:-/tmp}`. Verify `git for-each-ref` exits cleanly when counting `refs/heads` and `refs/tags`. If empty and the destination exists, refuse to prune it. Deduplicate tree OIDs across branches and tags and scan `.gitattributes` for `filter=lfs` (recording a warning if found).
5. **Post-clone privacy rechecks and creation.**
   - When the source started public (`private=false`), recheck GitHub source privacy after cloning; abort if it became private/internal or cannot be rechecked.
   - New target: build JSON via `lib/metadata.py create_payload`, call `POST /api/v1/user/repos` (the token needs `write:user` and `write:repository`), record creation immediately so validation or push-failure messages clearly warn about HTTP `201` and retrying with `--allow-existing`, and verify returned identity and privacy.
   - Existing target: re-fetch visibility and identity after cloning.
6. **Atomic explicit push.** For non-empty sources, run:
   ```bash
   git -C "$WORK_DIR/repo.git" push --prune --atomic "https://codeberg.org/$target.git" \
     '+refs/heads/*:refs/heads/*' '+refs/tags/*:refs/tags/*'
   ```
   Using explicit branch and tag refspecs avoids pushing GitHub hidden refs (such as `refs/pull/*`), which Forgejo/Codeberg reject and which would otherwise abort an `--atomic` push or delete Codeberg's own PR refs.
7. **Default branch alignment.** For newly created non-empty targets, best-effort `PATCH /api/v1/repos/$target` sets `default_branch` when that branch exists locally. For existing targets, log a warning if the default branch differs.
8. **Cleanup.** Check that `WORK_DIR` is a real directory (not a symlink), restore writable bits (`chmod -R u+w`), and remove the temporary clone after each entry and via exit/signal traps.

## Repository picker

`--pick` and `--tui` run `lib/picker.py`, which only reads `GET /user/repos` from GitHub, one page of 30 at a time. It receives the GitHub token through its environment and never sees the Codeberg token. Prompts and terminal control bytes go to stderr. Stdout carries only `source target` rows, which `migrate.sh` validates like a batch file.

`--tui` uses Python's `curses`. It falls back to the numbered list when `curses` is missing (as in Python for Windows), `TERM` is `dumb`, or the terminal is smaller than 48x9. Both modes imply `--skip-existing`, so a selection cannot update an existing destination.

## Credential and transport hardening

- `curl` runs with `-q` (first flag, ignoring `.curlrc`), `--proto '=https'`, `--connect-timeout 10`, `--max-time 60`, `--max-filesize 10485760`, and reads the `Authorization: token ...` header from stdin. Redirects are not followed, and untrusted response bodies are never printed.
- Git runs inside a clean subshell with `GIT_ALLOW_PROTOCOL=https` enforced unconditionally, `GIT_TERMINAL_PROMPT=0`, `-c core.askPass=`, `-c http.followRedirects=false`, stall timeouts (`http.lowSpeedLimit=1000`, `http.lowSpeedTime=60`), and trace/trace2/askpass/proxy/SSL/config/repo-redirect/shell-env variables unset (`GIT_TRACE*`, `GIT_TRACE2*`, `GIT_SSL_NO_VERIFY`, `GIT_PROXY_COMMAND`, `GIT_DIR`, `BASH_ENV`, `ENV`, etc.).
- The inline credential helper resets `protocol` and `host` on every invocation and only returns credentials for `https` matching the expected host.
- Output filtering redacts raw tokens and Base64-encoded Basic Auth strings. Do not enable shell tracing (`set -x`) or share raw debug logs.

## Failures and retries

Queue validation errors and missing configuration stop before any API calls (exit `1`). During migration, lookup errors, invalid metadata, clone failures, creation errors, or rejected pushes mark that entry failed, continue the queue, print a summary, and exit `1`.

Because API checks and Git pushes are separate operations, avoid changing repository visibility while a migration runs. If a push fails after creating a destination, the empty repository remains on Codeberg; inspect it first and pass `--allow-existing` when retrying.

`--retry-file PATH` writes the failed pairs to a new file. It refuses an existing path before any API call.

## Offline checks

Run from the repository root:

```bash
bash -n init.sh
bash -n migrate.sh
bash -n tests/run.sh
python3 -I -m py_compile lib/*.py tests/test_*.py
shellcheck -x -S warning init.sh migrate.sh tests/run.sh
bash tests/run.sh
```

`tests/run.sh` isolates the CLI from real credentials, tests mocked API/Git flows (including HTTP status hints, `.env` parsing, LFS warnings, empty repos, `default_branch` updates, hidden `refs/pull/*` handling, atomic rollback, and credential-helper hardening), and runs the unit tests in `tests/test_*.py`. Groups run in parallel, each in its own sandbox. Live token scopes, server rules, and Codeberg `--atomic` support require separate verification with a disposable account/repository.
