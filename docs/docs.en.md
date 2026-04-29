# Technical Documentation — `migrate.sh`

Detailed documentation of every function and component in the GitHub → Codeberg migration script.

---

## 📑 Table of Contents

- [Overview](#overview)
- [Execution Flow](#execution-flow)
- [Constants and Configuration](#constants-and-configuration)
- [Logging Functions](#logging-functions)
- [Utility Functions](#utility-functions)
- [Validation Functions](#validation-functions)
- [Migration Functions](#migration-functions)
- [Main Function](#main-function)
- [Error Handling](#error-handling)
- [Security](#security)

---

## Overview

`migrate.sh` is a Bash script that automates repository migration from GitHub to Codeberg using `git clone --mirror` + `git push --mirror`. The script is modular, with separate functions for each responsibility.

**Shell options:**
```
set -euo pipefail
```
- `set -e` — Exit on first error.
- `set -u` — Treat unset variables as errors.
- `set -o pipefail` — Propagate errors through pipelines.

---

## Execution Flow

```
main()
  ├── Argument parsing (flags and repositories)
  ├── validate_dependencies()
  │     ├── check_dependency("git")
  │     └── check_dependency("curl")
  ├── load_env()
  │     └── Read .env file or environment variables
  ├── create_temp_dir()
  │     └── Register trap cleanup()
  ├── clone_mirror()
  │     └── git clone --mirror (GitHub)
  ├── ensure_codeberg_repo()
  │     ├── Check existence via API
  │     └── Create repository if needed
  ├── push_mirror()
  │     ├── git remote set-url origin (Codeberg)
  │     └── git push --mirror
  └── Final summary
```

---

## Constants and Configuration

| Constant          | Value                    | Description |
|-------------------|--------------------------|-------------|
| `SCRIPT_NAME`     | Script filename          | Extracted via `basename` |
| `SCRIPT_DIR`      | Script directory         | Absolute path |
| `VERSION`         | `1.0.0`                  | Current version |
| `ENV_FILE`        | `${SCRIPT_DIR}/.env`     | Credentials file path |
| `TMP_DIR_PREFIX`  | `gh2cb_migrate_`         | Temp directory prefix |

**ANSI codes:** `RED`, `GREEN`, `YELLOW`, `BLUE`, `CYAN`, `BOLD`, `RESET` — used by logging functions for colored terminal output.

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

---

## Utility Functions

### `usage()`
Prints the full help message with syntax, arguments, options, and examples. Triggered by `--help` or `-h`. Exits with `exit 0`.

### `version()`
Prints `name v1.0.0` and exits with `exit 0`.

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
- Called for both GitHub and Codeberg repositories.

---

## Migration Functions

### `create_temp_dir()`
- Creates a temporary directory via `mktemp -d` with the `gh2cb_migrate_` prefix.
- Registers `cleanup()` as an `EXIT` trap.
- The trap ensures cleanup even on error.

### `cleanup()`
- Checks if `WORK_DIR` exists and is a directory.
- Removes recursively with `rm -rf`.
- Automatically executed by the `EXIT` trap.

### `clone_mirror(github_repo)`
- **URL:** `https://${GITHUB_TOKEN}@github.com/${github_repo}.git`
- **Command:** `git clone --mirror <url> ${WORK_DIR}/repo.git`
- `--mirror` creates a bare clone with all refs (branches, tags, notes).
- On failure, suggests checking repo existence and token permissions.

### `ensure_codeberg_repo(codeberg_repo)`
1. **Check:** `GET /api/v1/repos/${codeberg_repo}` with auth token.
2. **HTTP 200:** Repository exists, proceed.
3. **HTTP 404:** Attempts creation via `POST /api/v1/user/repos` with `{"name": "<repo>", "private": false}`.
4. **HTTP 201:** Creation successful.
5. **Other codes:** Fails with error message.

### `push_mirror(codeberg_repo)`
- **URL:** `https://${CODEBERG_TOKEN}@codeberg.org/${codeberg_repo}.git`
- Changes the `origin` remote with `git remote set-url origin`.
- Executes `git push --mirror` to push all refs.

---

## Main Function

### `main()`

1. **Argument parsing:**
   - `-h|--help` → `usage()`
   - `-v|--version` → `version()`
   - `--dry-run` → Sets `dry_run=true`
   - Positional arguments: `github_repo` and `codeberg_repo` (optional)

2. **Validation:**
   - Verifies `github_repo` was provided.
   - If `codeberg_repo` is omitted, defaults to `github_repo`.
   - Validates format of both via `validate_repo_path()`.

3. **Banner:** Displays visual header with migration info.

4. **Pre-flight:**
   - `validate_dependencies()`
   - `load_env()`

5. **Dry-run:** If active, exits after checks.

6. **Migration:**
   - `create_temp_dir()`
   - `clone_mirror()`
   - `ensure_codeberg_repo()`
   - `push_mirror()`

7. **Summary:** Displays completion banner with URLs.

---

## Error Handling

| Scenario | Behavior |
|----------|----------|
| `git` not installed | Error + `exit 1` |
| `curl` not installed | Error + `exit 1` |
| `.env` not found | Warning + fallback to env vars |
| Missing token | Error + `exit 1` |
| Invalid repo format | Error + `exit 1` |
| Clone failure | Error + suggestion + `exit 1` |
| Codeberg repo creation failure | Error + `exit 1` |
| Push failure | Error + `exit 1` |
| Unexpected error | `set -e` exits + trap cleans temp |

---

## Security

- **Tokens never appear in source code.** They are loaded from `.env` or environment variables.
- **`.env` is in `.gitignore`** — protection against accidental commits.
- **Tokens are used inline in clone/push URLs** — this is standard Git HTTPS authentication. The URLs are not logged to the terminal.
- **`set -euo pipefail`** — prevents partial execution on failure.
- **`EXIT` trap** — ensures cleanup of the temporary directory containing the authenticated bare clone.

---

## Environments and Compatibility

The script is designed to be highly portable across Unix-like systems and Windows environments that emulate or provide Bash support.

### Windows Execution

To run the script natively on Windows without errors, you must use a compatible environment and pay close attention to the file format.

⚠️ **Critical Warnings:**
1. **Line Endings (CRLF vs LF):** This is the most common error on Windows. Bash scripts must use the **LF** (`\n`) character exclusively. If Git is configured with `core.autocrlf = true`, it will convert the file to **CRLF** (`\r\n`), causing syntax errors (e.g., `\r: command not found`). Fix this by using the `dos2unix migrate.sh` tool (available in Git Bash) or by setting your code editor to save the file with `LF` line endings.
2. **Execution Permissions:** Ensure the file is executable by running `chmod +x migrate.sh` before the first execution, or simply run it with `bash migrate.sh`.

The script has been validated in the following scenarios:

1.  **Git Bash (Recommended):**
    - Install [Git for Windows](https://gitforwindows.org/).
    - Right-click in the project folder and select "Git Bash Here".
    - Check permissions and run: `./migrate.sh user/repo`.

2.  **WSL (Windows Subsystem for Linux):**
    - Ensure you have a distribution (e.g., Ubuntu) installed.
    - The script works completely natively.
    - **Performance Tip:** Clone the project inside the native WSL filesystem (e.g., `~/projects/`) and **not** on the mounted Windows drive (`/mnt/c/`). This prevents slow execution and permission issues.

3.  **Environments not natively supported:**
    - **PowerShell** and **Command Prompt (CMD)** cannot interpret Bash syntax directly. Running `./migrate.sh` inside them will fail.
    - **PowerShell Workaround:** You can still use the PowerShell terminal if you have Git installed, simply by invoking the Bash interpreter explicitly: `bash migrate.sh user/repo`.

| Environment | Details | Status |
|-------------|---------|--------|
| **Linux** | Tested on Fedora, Ubuntu, and Debian. Requires `bash >= 4.0`. | ✅ Tested |
| **Windows (Git Bash)** | Part of *Git for Windows*. Recommended environment for Windows. | ✅ Tested |
| **Windows (WSL)** | Windows Subsystem for Linux (v1 or v2). Native execution. | ✅ Tested |
| **macOS** | Requires updated `bash` via Homebrew (default is 3.x). | ✅ Compatible |
