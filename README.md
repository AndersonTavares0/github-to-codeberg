# GitHub → Codeberg Migration Tool

![License](https://img.shields.io/badge/license-MIT-blue.svg)
![Shell](https://img.shields.io/badge/shell-bash-green.svg)
![Version](https://img.shields.io/badge/version-2.0.0-orange.svg)
![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20WSL%20%7C%20Git%20Bash-lightgrey.svg)
![Batch Support](https://img.shields.io/badge/batch-supported-brightgreen.svg)
![Privacy Sync](https://img.shields.io/badge/privacy-auto--sync-blueviolet.svg)

CLI tool to automate full repository migration from **GitHub** to **Codeberg**, preserving all history, branches, and tags via `git clone --mirror`. Supports batch migration and automatic privacy synchronization.

---

## Table of Contents

- [Features](#features)
- [Prerequisites](#prerequisites)
- [Installation](#installation)
- [Configuration](#configuration)
- [Usage](#usage)
- [Batch Mode](#batch-mode)
- [Project Structure](#project-structure)
- [Technical Documentation](#technical-documentation)
- [Compatibility](#compatibility)
- [Troubleshooting](#troubleshooting)
- [Credits](#credits)
- [License](#license)

---

## Features

- **Full mirror** — Preserves branches, tags, and refs.
- **Auto-create** — Creates the Codeberg repository via API if it doesn't exist.
- **Privacy synchronization** — Automatically detects if a GitHub repository is private and replicates the setting on Codeberg.
- **Batch mode** — Migrate multiple repositories at once via arguments or a list file.
- **Resilience** — Failures on a single repository do not interrupt the queue; the script continues to the next.
- **Progress feedback** — Colored logs indicating current status (e.g., "Processing 3 of 10...").
- **Dry-run mode** — Simulates migration without making changes.
- **Secure credentials** — Tokens loaded from `.env` or environment variables.
- **Auto-cleanup** — Temporary directories removed after each repository.
- **Colored logs** — Clear status indicators: `[OK]`, `[WARN]`, `[ERROR]`.

---

## Prerequisites

| Tool   | Min. Version | Purpose |
|--------|-------------|---------|
| `git`  | 2.x         | Clone and push repositories |
| `curl` | 7.x         | GitHub and Codeberg API communication |
| `bash` | 4.x         | Script execution |

**Required tokens:**

- **GitHub PAT** — `repo` scope → [generate here](https://github.com/settings/tokens)
- **Codeberg PAT** → [generate here](https://codeberg.org/user/settings/applications)

---

## Installation

```bash
git clone https://github.com/AndersonTavares0/github-to-codeberg.git
cd github-to-codeberg
./init.sh
```

---

## Configuration

```bash
cp .env.example .env
nano .env
```

Or run `./init.sh` to copy the template automatically:

```bash
./init.sh
```

```env
GITHUB_TOKEN="ghp_your_github_token_here"
CODEBERG_TOKEN="your_codeberg_token_here"
```

> **⚠️** The `.env` file is in `.gitignore` and must **never** be committed.

---

## Preview a migration

After configuring your credentials, run the script in dry-run mode to preview the intended migration.

```bash
bash migrate.sh --dry-run octocat/hello-world
```

## Usage

### Single Repository Migration

```bash
./migrate.sh <github_user/repo>

# Examples
./migrate.sh octocat/hello-world
./migrate.sh --dry-run octocat/hello-world
```

### Multiple Repositories (via arguments)

```bash
./migrate.sh octocat/hello-world octocat/Spoon-Knife octocat/git-consortium
```

### Windows Usage

⚠️ **Watch Out for Common Errors:**
- **Line Endings (CRLF vs LF):** Bash scripts strictly require **LF** line endings. If Git on Windows converted the script to **CRLF** (`core.autocrlf = true`), you will face syntax errors like `\r: command not found`. To fix this, open the `migrate.sh` file in your code editor (like VS Code) and change the line sequence from CRLF to LF, or run the command `dos2unix migrate.sh` in Git Bash.
- **Execution Permissions:** Ensure the script has execute permissions before running: `chmod +x migrate.sh`. Alternatively, you can run it directly with `bash migrate.sh`.

To run the script on Windows, you must use a Bash-compatible environment:

1.  **Git Bash (Recommended):**
    * Install Git for Windows.
    * Right-click in the project folder -> "Git Bash Here".
    * Run: `./migrate.sh <user/repo>`
2.  **WSL (Windows Subsystem for Linux):**
    * Works natively on distributions like Ubuntu.
    * **Tip:** Clone the project inside the native WSL filesystem (e.g., `~/`) instead of `/mnt/c/` to avoid permission issues.
3.  **PowerShell / CMD:** Bash syntax does not run natively here. However, if Git is in your PATH, you can use the PowerShell terminal by invoking the interpreter explicitly: `bash migrate.sh <user/repo>`.

| Flag             | Description                                  |
|------------------|----------------------------------------------|
| `-h, --help`     | Show help message                            |
| `-v, --version`  | Show version                                 |
| `--dry-run`      | Simulate without pushing                     |
| `--file <path>`  | Read repositories from a text file           |

---

## Batch Mode

Batch mode allows you to migrate dozens or hundreds of repositories at once by reading from a text file.

### File Format (`repos.txt`)

```text
# Repositories to migrate
# Format: user/repo (one per line)

octocat/hello-world
octocat/Spoon-Knife
octocat/git-consortium

# Custom destination is also supported (space-separated):
octocat/linguist myuser/linguist-fork
```

### Execution

```bash
# Batch migration
./migrate.sh --file repos.txt

# Batch dry-run
./migrate.sh --dry-run --file repos.txt
```

### Behavior

- Each repository is processed individually.
- If a repository **fails**, the error is logged and the script moves on to the next one (does not stop the queue).
- The privacy setting of each repository is queried **automatically** from the GitHub API before creating on Codeberg.
- At the end, a **summary** is displayed showing the count of successes and failures.

---

## Project Structure

```
github-to-codeberg/
├── migrate.sh          # Main migration script (v2.0.0)
├── init.sh             # Project setup script
├── .env.example        # Credentials template
├── .gitignore          # Git exclusion rules
├── README.md           # Project documentation
├── LICENSE             # MIT License
└── docs/
    └── docs.md         # Technical documentation
```

---

## Technical Documentation

- **English:** [docs/docs.md](docs/docs.md)

---

## Compatibility

| Platform              | Status        |
|-----------------------|---------------|
| Linux (Fedora/Ubuntu) | ✅ Tested     |
| Windows (WSL)         | ✅ Tested     |
| Windows (Git Bash)    | ✅ Tested     |
| macOS                 | ✅ Compatible |

---

## Troubleshooting

| Common Error | Possible Cause | How to Fix |
|--------------|----------------|------------|
| `\r: command not found` | CRLF line endings (Windows). | Run `dos2unix migrate.sh` or change to `LF` in VS Code. |
| `Permission denied` | Missing execution permissions. | Run `chmod +x migrate.sh` or execute via `bash migrate.sh`. |
| `HTTP 401 Unauthorized` | Invalid or missing tokens. | Check the `.env` file and verify tokens haven't expired. |
| Repository not found | Typo in the repo name. | Check the `<user>/<repo>` format. |
| Script won't run in PowerShell | PowerShell doesn't understand `.sh`. | Call the interpreter explicitly: `bash migrate.sh user/repo`. |
| Single repo failure doesn't stop batch | Expected behavior. | The script continues to the next; check the final summary for details. |

---

## Credits

This project was developed with the assistance of **Artificial Intelligence tools** for code optimization, best practice review, and technical documentation structuring.

All architecture decisions, features, and validations were planned and supervised by the project author.

---

## License

This project is licensed under the [MIT License](LICENSE).

---

<p align="center">Made with ☕ for the open source community.</p>
