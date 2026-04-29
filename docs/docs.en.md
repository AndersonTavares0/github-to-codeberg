# Technical Documentation — `migrate.sh` v2.0.0

Detailed documentation of every function and component in the GitHub → Codeberg migration script.

---

## 📑 Table of Contents

- [Overview](#overview)
- [Execution Flow](#execution-flow)
- [Constants and Configuration](#constants-and-configuration)
- [Logging Functions](#logging-functions)
- [Utility Functions](#utility-functions)
- [Validation Functions](#validation-functions)
- [Privacy Detection](#privacy-detection)
- [Migration Functions](#migration-functions)
- [Batch Mode and Resilience Loop](#batch-mode-and-resilience-loop)
- [Main Function](#main-function)
- [Error Handling](#error-handling)
- [Security](#security)
- [Environments and Compatibility](#environments-and-compatibility)

---

## Overview

`migrate.sh` is a Bash script that automates repository migration from GitHub to Codeberg using `git clone --mirror` + `git push --mirror`. In version 2.0.0, the script supports batch migration, automatic privacy synchronization, and resilience to individual failures.

**Shell options:**
```
set -euo pipefail
```
- `set -e` — Exit on first error.
- `set -u` — Treat unset variables as errors.
- `set -o pipefail` — Propagate errors through pipelines.

> **Note:** `set -e` is temporarily disabled (`set +e`) inside the migration loop so that individual failures do not interrupt the queue.

---

## Execution Flow

```
main()
  ├── Argument parsing (--file, --dry-run, positional repos)
  ├── Load repos from batch file (if --file)
  ├── validate_dependencies()
  │     ├── check_dependency("git")
  │     └── check_dependency("curl")
  ├── load_env()
  │     └── Read .env file or environment variables
  ├── Banner with queue count
  │
  ├── FOR each repo in queue:
  │     ├── log_progress(N, M, repo)
  │     ├── migrate_single_repo()
  │     │     ├── validate_repo_path()
  │     │     ├── check_github_privacy() → is_private
  │     │     ├── create_temp_dir() (per-repo)
  │     │     ├── clone_mirror()
  │     │     ├── ensure_codeberg_repo(is_private)
  │     │     ├── push_mirror()
  │     │     └── cleanup_repo()
  │     ├── On failure: log, increment counter, continue
  │     └── On success: increment counter
  │
  └── Final summary (total / success / failures)
```

---

## Constants and Configuration

| Constant          | Value                    | Description |
|-------------------|--------------------------|-------------|
| `SCRIPT_NAME`     | Script filename          | Extracted via `basename` |
| `SCRIPT_DIR`      | Script directory         | Absolute path |
| `VERSION`         | `2.0.0`                  | Current version |
| `ENV_FILE`        | `${SCRIPT_DIR}/.env`     | Credentials file path |
| `TMP_DIR_PREFIX`  | `gh2cb_migrate_`         | Temp directory prefix |

**Global counters:**

| Variable | Description |
|----------|-------------|
| `TOTAL_COUNT` | Total number of repositories in the queue |
| `SUCCESS_COUNT` | Repositories migrated successfully |
| `FAIL_COUNT` | Repositories that failed |
| `WORK_DIR` | Temporary directory for the current repository |

**ANSI codes:** `RED`, `GREEN`, `YELLOW`, `BLUE`, `CYAN`, `MAGENTA`, `BOLD`, `RESET` — used by logging functions for colored terminal output.

---

## Logging Functions

### `log_info()`
Displays an informational message with a blue `[INFO]` prefix.

### `log_success()`
Displays a success message with a green `[OK]` prefix.

### `log_warn()`
Displays a warning with a yellow `[WARN]` prefix.

### `log_error()`
Displays an error with a red `[ERROR]` prefix. Output is directed to `stderr`.

### `log_step()`
Displays a phase header with `▶` in cyan bold. Used to separate migration stages.

### `log_progress(current, total, repo)` *(new)*
Displays a visual progress bar with the current repository and the `N of M` counter. Used at the beginning of each batch loop iteration.

---

## Utility Functions

### `usage()`
Prints the full help message with syntax, arguments, options (including `--file`), batch file format, and examples. Triggered by `--help` or `-h`. Exits with `exit 0`.

### `version()`
Prints `name v2.0.0` and exits with `exit 0`.

---

## Validation Functions

### `check_dependency(cmd)`
- **Parameter:** Command name to verify.
- **Behavior:** Uses `command -v` to check if the command exists on `PATH`.
- **Failure:** Prints error and exits with `exit 1`.
- **Success:** Prints the path of the found executable.

### `validate_dependencies()`
Orchestrates dependency checks by calling `check_dependency()` for `git` and `curl`.

### `load_env()`
1. Checks if the `.env` file exists.
2. Reads line by line, skipping comments (`#`) and blank lines.
3. Strips single and double quotes from values.
4. Exports as environment variables.
5. Validates that `GITHUB_TOKEN` and `CODEBERG_TOKEN` are set.

> **Note:** If `.env` doesn't exist, the script falls back to already-exported shell variables.

### `validate_repo_path(repo_path, label)`
- **Regex:** `^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$`
- Validates the argument follows the `user/repository` format.
- **Return:** `return 1` on failure (no longer `exit 1`), allowing the loop to continue.

---

## Privacy Detection

### `check_github_privacy(github_repo)` *(new)*

Queries the GitHub API to determine whether the source repository is public or private.

**Logic:**
1. Makes a `GET` request to the GitHub REST API: `https://api.github.com/repos/<user>/<repo>`.
2. Extracts the value of the `"private"` field from the JSON response using `grep`.
3. If `"private": true` → returns `"true"` via stdout.
4. If `"private": false` → returns `"false"` via stdout.
5. If it cannot determine → displays a warning and returns `"false"` (default: public).

**Required token:** `GITHUB_TOKEN` with `repo` scope (to read private repositories).

**Usage:** The returned value is passed to `ensure_codeberg_repo()` to create the Codeberg repository with the same privacy setting.

---

## Migration Functions

### `create_temp_dir()`
- Creates a temporary directory via `mktemp -d` with the `gh2cb_migrate_` prefix.
- In batch mode, each repository gets its own temporary directory.
- The directory is stored in the global variable `WORK_DIR`.

### `cleanup_repo()` *(new)*
- Cleans up **only** the temporary directory for the current repository (`WORK_DIR`).
- Called after each migration (success or failure).
- Resets the `WORK_DIR` variable to empty after removal.
- **Difference from v1:** In v1.0.0, cleanup was global via the `EXIT` trap. In v2.0.0, it is called explicitly per-repository to allow the loop to continue.

### `clone_mirror(github_repo)`
- **URL:** `https://${GITHUB_TOKEN}@github.com/${github_repo}.git`
- **Command:** `git clone --mirror <url> ${WORK_DIR}/repo.git`
- `--mirror` creates a bare clone with all refs (branches, tags, notes).
- **Return:** `return 1` on failure (no longer `exit 1`).

### `ensure_codeberg_repo(codeberg_repo, is_private)` *(updated)*
1. **Check:** `GET /api/v1/repos/${codeberg_repo}` with auth token.
2. **HTTP 200:** Repository exists, proceed.
3. **HTTP 404:** Attempts creation via `POST /api/v1/user/repos` with `{"name": "<repo>", "private": <is_private>}`.
4. **HTTP 201:** Creation successful.
5. **Other codes:** Fails with `return 1`.

> **Change from v1:** The `"private"` field in the payload is now dynamic, based on the value returned by `check_github_privacy()`. In v1.0.0, it was always `false`.

### `push_mirror(codeberg_repo)`
- **URL:** `https://${CODEBERG_TOKEN}@codeberg.org/${codeberg_repo}.git`
- Changes the `origin` remote with `git remote set-url origin`.
- Executes `git push --mirror` to push all refs.
- **Return:** `return 1` on failure.

### `migrate_single_repo(github_repo, codeberg_repo, dry_run)` *(new)*

Orchestrates the complete migration of a single repository. Called once per loop iteration.

**Flow:**
1. Validates path formats (GitHub and Codeberg).
2. Queries privacy via `check_github_privacy()`.
3. If `dry_run` is active → displays message and returns `0`.
4. Creates per-repo temp directory via `create_temp_dir()`.
5. Runs `clone_mirror()` → on failure, runs `cleanup_repo()` and returns `1`.
6. Runs `ensure_codeberg_repo()` with the privacy flag → on failure, runs `cleanup_repo()` and returns `1`.
7. Runs `push_mirror()` → on failure, runs `cleanup_repo()` and returns `1`.
8. Runs `cleanup_repo()` and returns `0`.

---

## Batch Mode and Resilience Loop

### Queue Construction

The repository queue is built from two possible sources:

1. **Positional arguments:** `./migrate.sh repo1 repo2 repo3`
2. **Text file:** `./migrate.sh --file repos.txt`

Both sources can be combined. Both feed the `repo_queue` array.

### Batch File Format

```text
# Comments are ignored
user/repo

# Custom destination (space-separated)
user/repo other-user/repo
```

- Blank lines and lines starting with `#` are ignored.
- If the line has only one argument, the Codeberg destination is the same.
- If the line has two arguments (space-separated), the first is GitHub and the second is Codeberg.

### Resilience Loop

```bash
for repo_entry in "${repo_queue[@]}"; do
    set +e                          # Disable exit-on-error
    migrate_single_repo "$github_repo" "$codeberg_repo" "$dry_run"
    local result=$?
    set -e                          # Re-enable exit-on-error

    if [[ $result -eq 0 ]]; then
        SUCCESS_COUNT=$((SUCCESS_COUNT + 1))
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        failed_repos+=("$github_repo")
    fi
done
```

**Why `set +e`/`set -e`?**
The script uses `set -e` globally for safety. Inside the loop, it is temporarily disabled so that a `return 1` from `migrate_single_repo()` does not terminate the entire script. After capturing the return code, `set -e` is re-enabled.

**Per-repository cleanup:**
Each iteration runs `cleanup_repo()` regardless of the result. This ensures temporary directories never accumulate between repositories.

---

## Main Function

### `main()`

1. **Argument parsing:**
   - `-h|--help` → `usage()`
   - `-v|--version` → `version()`
   - `--dry-run` → Sets `dry_run=true`
   - `--file <path>` → Sets `batch_file`
   - Positional arguments: added to the `repo_queue` array

2. **Batch file loading:** If `--file` was provided, reads the file and adds each valid line to `repo_queue`.

3. **Validation:** Verifies at least one repository was provided.

4. **Banner:** Displays visual header with repository count.

5. **Pre-flight:**
   - `validate_dependencies()`
   - `load_env()`

6. **Migration loop:** Iterates over `repo_queue`, calling `migrate_single_repo()` for each entry.

7. **Final summary:** Displays completion banner with Total / Success / Failures count and a list of failed repositories.

---

## Error Handling

| Scenario | Behavior |
|----------|----------|
| `git` not installed | Error + `exit 1` |
| `curl` not installed | Error + `exit 1` |
| `.env` not found | Warning + fallback to env vars |
| Missing token | Error + `exit 1` |
| Batch file not found | Error + `exit 1` |
| No repositories provided | Error + `exit 1` |
| Invalid repo format | Log error + skip to next |
| Clone failure | Log error + cleanup + skip to next |
| Codeberg repo creation failure | Log error + cleanup + skip to next |
| Push failure | Log error + cleanup + skip to next |
| Privacy detection failure | Warning + assume public (safe fallback) |

---

## Security

- **Tokens never appear in source code.** They are loaded from `.env` or environment variables.
- **`.env` is in `.gitignore`** — protection against accidental commits.
- **Tokens are used inline in clone/push URLs** — this is standard Git HTTPS authentication. The URLs are not logged to the terminal.
- **`set -euo pipefail`** — prevents partial execution on failure.
- **Per-repository cleanup** — ensures removal of the temporary directory containing the authenticated bare clone, even on failure.
