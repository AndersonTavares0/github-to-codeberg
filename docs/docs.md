# Technical Documentation — `migrate.sh` v2.0.0

Detailed documentation of every function and component of the GitHub → Codeberg migration script.

---

## Table of Contents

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
- [Environment and Compatibility](#environment-and-compatibility)
- [Supporting Scripts](#supporting-scripts)

---

## Overview

`migrate.sh` is a Bash script that automates repository migration from GitHub to Codeberg using the `git clone --mirror` + `git push --mirror` workflow. In version 2.0.0, the script supports batch migration, automatic privacy synchronization, and resilience to individual failures.

The project also includes `init.sh` for automated setup, `.env.example` as a credentials template, and `.gitignore` to prevent sensitive files from being committed.

**Safe mode line:**
```
set -euo pipefail
```
- `set -e` — Exit on first error.
- `set -u` — Treat unset variables as errors.
- `set -o pipefail` — Propagate errors in pipelines.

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
  │     └── Read .env or environment variables
  ├── Banner with queue count
  │
  ├── FOR each repo in queue:
  │     ├── log_progress(N, M, repo)
  │     ├── migrate_single_repo()
  │     │     ├── validate_repo_path()
  │     │     ├── check_github_privacy() → is_private
  │     │     ├── create_temp_dir() (per repo)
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

| Constant         | Value                    | Description |
|------------------|--------------------------|-------------|
| `SCRIPT_NAME`    | Script filename          | Extracted via `basename` |
| `SCRIPT_DIR`     | Script directory         | Absolute path |
| `VERSION`        | `2.0.0`                  | Current version |
| `ENV_FILE`       | `${SCRIPT_DIR}/.env`     | Credentials file path |
| `TMP_DIR_PREFIX` | `gh2cb_migrate_`         | Temp directory prefix |

**Global counters:**

| Variable       | Description |
|----------------|-------------|
| `TOTAL_COUNT`  | Total repositories in queue |
| `SUCCESS_COUNT`| Successfully migrated repos |
| `FAIL_COUNT`   | Failed repositories |
| `WORK_DIR`     | Current repo temp directory |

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
Displays an error with a red `[ERROR]` prefix. Output is sent to `stderr`.

### `log_step()`
Displays a step header with `▶` in bold cyan. Used to separate migration phases.

### `log_progress(current, total, repo)` *(new)*
Displays a visual progress bar with the current repository and an `N of M` counter. Used at the start of each batch loop iteration.

---

## Utility Functions

### `usage()`
Displays the full help message with syntax, arguments, options (including `--file`), batch file format, and examples. Called with `--help` or `-h`. Exits with `exit 0`.

### `version()`
Displays `name v2.0.0` and exits with `exit 0`.

---

## Validation Functions

### `check_dependency(cmd)`
- **Parameter:** Command name to verify.
- **Behavior:** Uses `command -v` to check if the command exists in `PATH`.
- **Failure:** Displays error and exits with `exit 1`.
- **Success:** Displays the path of the found executable.

### `validate_dependencies()`
Orchestrates all dependency checks by calling `check_dependency()` for `git` and `curl`.

### `load_env()`
1. Checks if `.env` file exists.
2. Reads line by line, ignoring comments (`#`) and blank lines.
3. Strips single and double quotes from values.
4. Exports as environment variables.
5. Validates that `GITHUB_TOKEN` and `CODEBERG_TOKEN` are set.

> **Note:** If `.env` does not exist, the script falls back to already-exported shell variables.

### `validate_repo_path(repo_path, label)`
- **Regex:** `^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$`
- Validates that the argument follows `user/repository` format.
- **Return:** `return 1` on failure (not `exit 1`), allowing the loop to continue.

---

## Privacy Detection

### `check_github_privacy(github_repo)` *(new)*

Queries the GitHub API to determine whether the source repository is public or private.

**Logic:**
1. Performs a `GET` on the GitHub REST API: `https://api.github.com/repos/<user>/<repo>`.
2. Validates the HTTP status code — must be `200`. Non-200 responses (401, 403, 404) produce specific error messages and return 1.
3. Extracts the `"private"` field value from the JSON response using `grep`.
4. If `"private": true` → returns `"true"` via stdout.
5. If `"private": false` → returns `"false"` via stdout.
6. If unable to determine → returns 1 (abort). Never silently defaults to public.

**Required token:** `GITHUB_TOKEN` with `repo` scope (to read private repositories).

**Usage:** The returned value is passed to `ensure_codeberg_repo()` to create the Codeberg repository with the same privacy setting.

---

## Migration Functions

### `create_temp_dir()`
- Creates a temporary directory with `mktemp -d` using the `gh2cb_migrate_` prefix.
- In batch mode, each repository gets its own temporary directory.
- The directory is stored in the global `WORK_DIR` variable.
- Returns 1 if `mktemp` fails (disk full, permission denied).

### `cleanup_repo()` *(new)*
- Cleans up **only** the current repo's temporary directory (`WORK_DIR`).
- Called after each migration (success or failure).
- Resets `WORK_DIR` to empty after removal.
- **Difference from v1:** In v1.0.0, cleanup was global via `trap EXIT`. In v2.0.0, it's called explicitly per repo to allow the loop to continue.

### `clone_mirror(github_repo)`
- **URL:** `https://${GITHUB_TOKEN}@github.com/${github_repo}.git`
- **Command:** `git clone --mirror <url> ${WORK_DIR}/repo.git`
- `--mirror` creates a bare clone with all refs (branches, tags, notes).
- **Return:** `return 1` on failure (not `exit 1`).

### `ensure_codeberg_repo(codeberg_repo, is_private)` *(updated)*
1. **Check:** `GET /api/v1/repos/${codeberg_repo}` with auth token.
2. **If HTTP 200:** Repository exists, proceed.
3. **If HTTP 404:** Attempt to create with `POST /api/v1/user/repos` sending `{"name": "<repo>", "private": <is_private>}`.
4. **If HTTP 201:** Creation successful.
5. **Other codes:** Failure with `return 1`.

> **Change from v1:** The `"private"` payload field is now dynamic, based on the value returned by `check_github_privacy()`. In v1.0.0, it was always `false`.

### `push_mirror(codeberg_repo)`
- **URL:** `https://${CODEBERG_TOKEN}@codeberg.org/${codeberg_repo}.git`
- Uses `pushd`/`popd` to enter repo directory (avoids bare `cd` affecting caller).
- Changes the `origin` remote with `git remote set-url origin`.
- Runs `git push --mirror` to push all refs.
- Token is redacted from error output on failure.
- **Return:** `return 1` on failure.

### `migrate_single_repo(github_repo, codeberg_repo, dry_run)` *(new)*

Orchestrates the full migration of a single repository. Called once per loop iteration.

**Flow:**
1. Validates path format (GitHub and Codeberg).
2. Queries privacy via `check_github_privacy()` → on failure, returns `1`.
3. If `dry_run` is active → displays message and returns `0`.
4. Creates temporary directory via `create_temp_dir()` → on failure, returns `1`.
5. Runs `clone_mirror()` → on failure, calls `cleanup_repo()` and returns `1`.
6. Runs `ensure_codeberg_repo()` with privacy flag → on failure, calls `cleanup_repo()` and returns `1`.
7. Runs `push_mirror()` → on failure, calls `cleanup_repo()` and returns `1`.
8. Calls `cleanup_repo()` and returns `0`.

---

## Batch Mode and Resilience Loop

### Queue Construction

The repository queue is built from two possible sources:

1. **Positional arguments:** `./migrate.sh repo1 repo2 repo3`
2. **Text file:** `./migrate.sh --file repos.txt`

Both sources can be combined. Both feed into the `repo_queue` array.

### Batch File Format

```text
# Comments are ignored
user/repo

# Custom destination (space-separated)
user/repo other-user/repo
```

- Blank lines and lines starting with `#` are ignored.
- If a line has only one argument, the Codeberg destination is the same.
- If a line has two arguments (space-separated), the first is GitHub and the second is Codeberg.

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
The script uses `set -e` globally for safety. Inside the loop, we temporarily disable it so that a `return 1` from `migrate_single_repo()` does not terminate the entire script. After capturing the return code, we re-enable `set -e`.

**Per-repo cleanup:**
Each iteration calls `cleanup_repo()` regardless of the result. This ensures the temporary directory never accumulates between repositories.

---

## Main Function

### `main()`

1. **Argument parsing:**
   - `-h|--help` → `usage()`
   - `-v|--version` → `version()`
   - `--dry-run` → Sets `dry_run=true` flag
   - `--file <path>` → Sets `batch_file`
   - Positional arguments: added to the `repo_queue` array

2. **Batch file loading:** If `--file` was provided, reads the file and adds each valid line to `repo_queue`.

3. **Validation:** Checks that at least one repository was provided.

4. **Banner:** Displays a visual header with the repository count.

5. **Pre-flight:**
   - `validate_dependencies()`
   - `load_env()`

6. **Migration loop:** Iterates over `repo_queue`, calling `migrate_single_repo()` for each entry.

7. **Final summary:** Displays a conclusion banner with Total / Success / Failure counts and a list of failed repositories.

---

## Error Handling

| Scenario | Behavior |
|----------|----------|
| `git` not installed | Error + `exit 1` |
| `curl` not installed | Error + `exit 1` |
| `.env` not found | Warning + fallback to environment variables |
| Missing token | Error + `exit 1` |
| Batch file not found | Error + `exit 1` |
| No repository provided | Error + `exit 1` |
| Invalid repo format | Log error + skip to next |
| Clone failure | Log error + cleanup + skip to next |
| Failed to create Codeberg repo | Log error + cleanup + skip to next |
| Push failure | Log error + cleanup + skip to next |
| Failed to detect privacy | Error + skip to next (crash > corrupt) |

---

## Security

- **Tokens never appear in source code.** They are loaded from `.env` or environment variables.
- **`.env` is in `.gitignore`** — protection against accidental commits.
- **Tokens are used inline in clone/push URLs** — this is standard Git practice for HTTPS authentication. URLs are not logged to the terminal.
- **`set -euo pipefail`** — prevents partial execution in case of failure.
- **Per-repo cleanup** — ensures removal of the temporary directory containing the authenticated bare clone, even on failure.

---

## Environment and Compatibility

### Dependencies

| Tool   | Min. Version | Purpose |
|--------|-------------|---------|
| `git`  | 2.x         | Clone and push repositories |
| `curl` | 7.x         | API communication |
| `bash` | 4.x         | Script execution |

### Supported Platforms

| Platform              | Status        |
|-----------------------|---------------|
| Linux (Fedora/Ubuntu) | ✅ Tested     |
| Windows (WSL)         | ✅ Tested     |
| Windows (Git Bash)    | ✅ Tested     |
| macOS                 | ✅ Compatible |

### Windows Specifics

- Git Bash and WSL are fully supported.
- Bash scripts **require LF line endings**. If you cloned the repo with `core.autocrlf = true`, run `dos2unix migrate.sh` to fix CRLF → LF conversion issues.
- **PowerShell/CMD** users must call the Bash interpreter explicitly: `bash migrate.sh user/repo`.

---

## Supporting Scripts

### `init.sh` — Project Setup

`init.sh` automates the initial project configuration:

1. Creates `.env` from `.env.example` if it doesn't exist.
2. Sets execute permission on `migrate.sh`.
3. Verifies that `git` and `curl` are installed.

Usage:
```bash
./init.sh
```

### `.env.example` — Credentials Template

Template file for environment configuration. Copy to `.env` and fill in your tokens:

```bash
cp .env.example .env
```

### `.gitignore` — Exclusion Rules

Prevents the following from being committed to the repository:
- `.env` — Credentials file with sensitive tokens.
- `graphify-out/` — Generated project knowledge graph output.
- OS files (`.DS_Store`, `Thumbs.db`) and editor temp files (`*.swp`, `*.swo`).
