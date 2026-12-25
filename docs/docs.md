# Migration internals

The [quick start](../README.md) covers installation, credentials, and examples.

## Setup and configuration

Run `bash init.sh` from the checkout. It refuses symlinked `.env` files, copies `.env.example` only when `.env` is missing, tightens `.env` permissions (`chmod 600` when supported), sets the executable bit on `migrate.sh`, and checks minimum versions for Bash (4+), Git (2.28+), curl (7.55+, required for `-H @-`), and Python (3.6+).

`migrate.sh` reads `GITHUB_TOKEN` and `CODEBERG_TOKEN` from `.env` next to the script (resolved via `BASH_SOURCE[0]`). Lines may use comments (`#`), optional `export` prefixes, spaces around `=`, and matching outer quotes. Within `.env`, the last occurrence of a key wins; exported non-empty environment variables always take precedence. The parser executes no shell expressions and rejects empty values, placeholders (`*your_*_token_here`), whitespace, and control characters.

## Processing one entry

1. **Offline pre-validation.** Parse the entire queue before making API calls. Reject empty entries, extra tokens, duplicate normalized destinations, trailing `.git` suffixes, leading `-`, `..` substrings, `.`/`..` components, and non-ASCII/special characters.
2. **Source and account lookups.** Read GitHub repository metadata and cache the Codeberg `/api/v1/user` login for the batch. `lib/metadata.py` parses JSON with duplicate-key rejection and checks:
   - `login`: ASCII `[A-Za-z0-9._-]+`, not `.`/`..`, no leading `-`.
   - `full_name`: ASCII case-insensitive match against the requested `owner/repo`.
   - `private`: strict top-level JSON boolean.
   - `visibility` (source): must be `private`, `public`, or `internal`; anything other than `public` is treated as private.
   - `default_branch`: validated safe Git ref name (or empty if absent/invalid).
3. **Target preflight.** Query the [Codeberg API](https://codeberg.org/api/swagger) for the destination:
   - On `200`: validate identity and visibility, refuse private-to-public pushes, and require `--allow-existing`.
   - On `404`: confirm the target owner matches the authenticated login (case-insensitive ASCII).
   - Dry runs stop here and summarize would-create, would-update, and failed counts.
4. **Mirror clone and safety checks.** Clone into a temporary directory under `${TMPDIR:-/tmp}`. Count refs in `refs/heads` and `refs/tags`. If empty and the destination exists, refuse to prune it. Scan branch `.gitattributes` files for `filter=lfs` and log a warning if found.
5. **Create or recheck target.**
   - New target: build JSON via `lib/metadata.py create_payload`, call `POST /api/v1/user/repos` (the token needs `write:user` and `write:repository`), record creation immediately so push-failure messages warn about retrying with `--allow-existing`, and verify returned identity and privacy.
   - Existing target: re-fetch visibility and identity after cloning.
6. **Atomic explicit push.** For non-empty sources, run:
   ```bash
   git -C "$WORK_DIR/repo.git" push --prune --atomic "https://codeberg.org/$target.git" \
     '+refs/heads/*:refs/heads/*' '+refs/tags/*:refs/tags/*'
   ```
   Using explicit branch and tag refspecs avoids pushing GitHub hidden refs (such as `refs/pull/*`), which Forgejo/Codeberg reject and which would otherwise abort an `--atomic` push or delete Codeberg's own PR refs.
7. **Default branch alignment.** For newly created non-empty targets, best-effort `PATCH /api/v1/repos/$target` sets `default_branch` when that branch exists locally. For existing targets, log a warning if the default branch differs.
8. **Cleanup.** Restore writable bits (`chmod -R u+w`) and remove the temporary clone after each entry and via exit/signal traps.

## Credential and transport hardening

- `curl` runs with `-q` (first flag, ignoring `.curlrc`), `--proto '=https'`, `--connect-timeout 10`, `--max-time 60`, `--max-filesize 10485760`, and reads the `Authorization: token ...` header from stdin. Redirects are not followed, and untrusted response bodies are never printed.
- Git runs with `GIT_ALLOW_PROTOCOL=https` (by default), `GIT_TERMINAL_PROMPT=0`, `-c core.askPass=`, `-c http.followRedirects=false`, stall timeouts (`http.lowSpeedLimit=1000`, `http.lowSpeedTime=60`), and trace/askpass/config-injection env vars unset.
- The inline credential helper resets `protocol` and `host` on every invocation and only returns credentials for `https` matching the expected host.
- Output filtering redacts raw tokens and Base64-encoded Basic Auth strings. Do not enable shell tracing (`set -x`) or share raw debug logs.

## Failures and retries

Queue validation errors and missing configuration stop before any API calls (exit `1`). During migration, lookup errors, invalid metadata, clone failures, creation errors, or rejected pushes mark that entry failed, continue the queue, print a summary, and exit `1`.

Because API checks and Git pushes are separate operations, avoid changing repository visibility while a migration runs. If a push fails after creating a destination, the empty repository remains on Codeberg; inspect it first and pass `--allow-existing` when retrying.

## Offline checks

Run from the repository root:

```bash
bash -n init.sh
bash -n migrate.sh
bash -n tests/run.sh
python3 -I -m py_compile lib/metadata.py tests/test_metadata.py
shellcheck -x -S warning init.sh migrate.sh tests/run.sh
bash tests/run.sh
```

`tests/run.sh` isolates the CLI from real credentials, tests mocked API/Git flows (including HTTP status hints, `.env` parsing, LFS warnings, empty repos, `default_branch` updates, hidden `refs/pull/*` handling, atomic rollback, and credential-helper hardening), and runs `tests/test_metadata.py`. Live token scopes, server rules, and Codeberg `--atomic` support require separate verification with a disposable account/repository.
