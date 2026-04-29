# GitHub → Codeberg Migration Tool

![License](https://img.shields.io/badge/license-MIT-blue.svg)
![Shell](https://img.shields.io/badge/shell-bash-green.svg)
![Version](https://img.shields.io/badge/version-1.0.0-orange.svg)
![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20WSL%20%7C%20Git%20Bash-lightgrey.svg)

CLI tool to automate full repository migration from **GitHub** to **Codeberg**, preserving all history, branches, and tags via `git clone --mirror`.

---

## 📑 Table of Contents

- [Features](#-features)
- [Prerequisites](#-prerequisites)
- [Installation](#-installation)
- [Configuration](#-configuration)
- [Usage](#-usage)
- [Project Structure](#-project-structure)
- [Technical Documentation](#-technical-documentation)
- [Compatibility](#-compatibility)
- [License](#-license)

---

## ✨ Features

- **Full mirror** — Preserves branches, tags, and refs.
- **Auto-create** — Creates the Codeberg repository via API if it doesn't exist.
- **Dry-run mode** — Simulates migration without making changes.
- **Secure credentials** — Tokens loaded from `.env` or environment variables.
- **Auto-cleanup** — Temporary directories removed automatically on exit.
- **Colored logs** — Clear status indicators: `[OK]`, `[WARN]`, `[ERROR]`.

---

## 📋 Prerequisites

| Tool   | Min. Version | Purpose |
|--------|-------------|---------|
| `git`  | 2.x         | Clone and push repositories |
| `curl` | 7.x         | Codeberg API communication |
| `bash` | 4.x         | Script execution |

**Required tokens:**

- **GitHub PAT** — `repo` scope → [generate here](https://github.com/settings/tokens)
- **Codeberg PAT** → [generate here](https://codeberg.org/user/settings/applications)

---

## 📦 Installation

```bash
git clone https://github.com/your-username/github-to-codeberg.git
cd github-to-codeberg
chmod +x migrate.sh
```

---

## ⚙️ Configuration

```bash
cp .env.example .env
nano .env
```

```env
GITHUB_TOKEN="ghp_your_github_token_here"
CODEBERG_TOKEN="your_codeberg_token_here"
```

> **⚠️** The `.env` file is in `.gitignore` and must **never** be committed.

---

## 🚀 Usage

```bash
./migrate.sh <github_user/repo> [codeberg_user/repo]

# Examples
./migrate.sh octocat/hello-world
./migrate.sh octocat/hello-world myuser/hello-world
./migrate.sh --dry-run octocat/hello-world
```

### 🪟 Windows Usage

The script has been tested and is fully compatible with Windows through the following environments:

1.  **Git Bash:** (Recommended) Open Git Bash, navigate to the folder, and run `./migrate.sh`.
2.  **WSL (Windows Subsystem for Linux):** Works natively on distributions like Ubuntu, Debian, or Fedora within WSL.
3.  **PowerShell:** Not natively compatible. Use Git Bash or WSL.

| Flag             | Description                          |
|------------------|--------------------------------------|
| `-h, --help`     | Show help message                    |
| `-v, --version`  | Show version                         |
| `--dry-run`      | Simulate without pushing             |

---

## 📂 Project Structure

```
github-to-codeberg/
├── migrate.sh          # Main migration script
├── .env.example        # Credentials template
├── .gitignore          # Git exclusion rules
├── README.md           # Documentation (PT-BR)
├── README.en.md        # Documentation (EN)
├── LICENSE             # MIT License
└── docs/
    ├── docs.md         # Technical docs (PT-BR)
    └── docs.en.md      # Technical docs (EN)
```

---

## 📖 Technical Documentation

- **Português:** [docs/docs.md](docs/docs.md)
- **English:** [docs/docs.en.md](docs/docs.en.md)

---

## 🖥️ Compatibility

| Platform              | Status        |
|-----------------------|---------------|
| Linux (Fedora/Ubuntu) | ✅ Tested     |
| Windows (WSL)         | ✅ Tested     |
| Windows (Git Bash)    | ✅ Tested     |
| macOS                 | ✅ Compatible |


---

## 📄 License

This project is licensed under the [MIT License](LICENSE).

---

<p align="center">Made with ☕ for the open source community.</p>
