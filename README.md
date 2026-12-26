# GitHub → Codeberg Migration Tool

[![CI](https://github.com/AndersonTavares0/github-to-codeberg/actions/workflows/ci.yml/badge.svg)](https://github.com/AndersonTavares0/github-to-codeberg/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Migrate Git branches and tags from GitHub to Codeberg. Preview the move, select repositories in a terminal, or run a batch.

The temporary bare clone downloads branch and tag refs. GitHub pull request refs stay out of the clone and the push. The tool warns when it detects Git LFS attributes and attempts to set the default branch of newly created destinations. Issues, pull requests, settings, release assets, wikis, and LFS objects require separate migration.

## Quick start

Requirements: Bash 4+, Git 2.28+, curl 7.55+, and Python 3.6+ (standard library only). On Windows use Git Bash or WSL. On macOS, the built-in Bash is 3.2 — install a current version with `brew install bash`.

```bash
git clone https://github.com/AndersonTavares0/github-to-codeberg.git
cd github-to-codeberg
bash init.sh
```

Edit the generated `.env` file and set `GITHUB_TOKEN` and `CODEBERG_TOKEN`. Exported non-empty environment variables take precedence.

- [GitHub token settings](https://github.com/settings/tokens) — fine-grained read-only **Contents** and **Metadata** (or classic `public_repo` / `repo`)
- [Codeberg token settings](https://codeberg.org/user/settings/applications) — use `write:user` and `write:repository` to create repositories and push. If every destination already exists, `read:user` is enough for account lookup. A push still needs `write:repository` and access to the target.

Keep tokens out of version control and terminal logs. Use a trusted machine and Git configuration.

### Guided migration

Open a terminal and run the following commands after configuring both tokens.

```bash
bash migrate.sh --check
bash migrate.sh --interactive
```

1. Paste a GitHub repository URL or enter `owner/repo`.
2. Press Enter to use the suggested Codeberg destination under your authenticated login, or enter another path or Codeberg URL. Type `q` at either repository prompt to quit.
3. Review the source, destination, visibility and action. Type the exact destination, such as `myuser/hello-world`, to proceed. Type `edit` to change the destination and see a new plan, or press Enter to cancel.

**Updating an existing destination can overwrite history and delete branches or tags.** In guided mode, typing the destination authorizes this update for one repository. Back it up first.

Use `bash migrate.sh -i --dry-run` to see the plan without a confirmation prompt or any writes. Guided mode requires a terminal and accepts only one repository per run.

### Choose several repositories

```bash
bash migrate.sh --pick --dry-run
bash migrate.sh --pick
```

The picker starts with an empty selection. Enter a number to select or clear a repository, `n` or `p` to change page, and `f TEXT` to filter the current page. Enter `r` to review and rename destinations, or `e` to export the selection as a new batch file. Press Enter at the review prompt to submit the selection. A real run starts only after you type `migrate` and the number of repositories, such as `migrate 3`.

**Existing destinations are always skipped in this mode.** Use `--tui` for arrow keys. The picker keeps your page and filter when you return from review or export. It falls back to the numbered list on terminals without support, including Git Bash with Python for Windows.

### Direct commands and scripts

Replace `myuser` with your Codeberg login. Keep source and destination together in one quoted argument:

```bash
bash migrate.sh --check
bash migrate.sh --dry-run "octocat/Hello-World myuser/hello-world"
bash migrate.sh "octocat/Hello-World myuser/hello-world"
```

You can also paste HTTPS repository URLs from GitHub and Codeberg, with an optional `.git` suffix. Run `--check` on its own to verify that both services accept your tokens. A preview with `--dry-run` uses both APIs to inspect the repositories without cloning, creating, or pushing. Write permissions and server push rules are verified only during migration.

## Choose a destination

- In direct commands and batch files, a single `owner/repo` uses the same path on both services.
- Missing repositories are created only in the authenticated Codeberg account. For an organization, create the repository first and verify its visibility.
- New destinations inherit source privacy (`internal` GitHub repos are treated as private) and receive the source `default_branch` when present.
- Existing destinations keep their visibility. Pushing a private source to a public destination is refused.
- An empty source repository creates an empty destination without pushing, and refuses to prune an existing target.

> [!WARNING]
> **Outside guided mode, updating an existing destination requires `--allow-existing`.** Pushing with `--prune --atomic` can overwrite history and delete branches or tags missing from the source. Back up the destination first. The flag applies to every entry in that invocation.

```bash
bash migrate.sh --dry-run --allow-existing "octocat/Hello-World myuser/hello-world"
# After reviewing and backing up the target
bash migrate.sh --allow-existing "octocat/Hello-World myuser/hello-world"
```

## Batch migration

Copy [repos.txt.example](repos.txt.example) to `repos.txt` (or pass multiple arguments). Use one source and an optional destination per line; optional `->` arrows and whitespace-prefixed inline `#` comments are supported:

```text
# Source and destination
octocat/Hello-World myuser/hello-world
octocat/Spoon-Knife -> myuser/spoon-knife  # optional arrow syntax
```

```bash
bash migrate.sh --dry-run --skip-existing --file repos.txt
bash migrate.sh --skip-existing --file repos.txt
```

Add `--retry-file failed.txt` to a real run to save failed entries. Choose a new path for each run. The CLI creates the file only when an entry fails. The file may contain private repository names.

The CLI checks batch syntax and duplicate destinations before reading either API. During migration, it continues after an entry fails and exits with status `1` if any entry failed.

Use `--skip-existing` when retrying a batch with a mix of new and existing destinations. This also skips repositories created by a previous run whose push failed. If the summary reports an empty or incomplete destination, inspect it on Codeberg before authorizing an update for that individual repository. Keep the rest of the batch under `--skip-existing`.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| HTTP 301 / 302 / 307 / 308 | Repository may have been renamed or transferred; redirects are not followed. |
| HTTP 401 or 403 | Token validity, expiry, scopes, SSO authorization, or API rate limits. A 403 on create usually means the Codeberg token lacks `write:user`. |
| HTTP 404 or wrong owner | Repository spelling, private read access, or destination login. |
| HTTP 409 on create | A repository with this name already exists. |
| HTTP 413 | Codeberg storage quota exceeded. |
| HTTP 422 on create | Invalid or reserved name. |
| HTTP 429 or 5xx | Rate limit or transient provider error; wait and retry later. |
| Push rejected | Write access, protected branches, unsupported refs, or atomic push support. Hidden `refs/pull/*` refs are excluded automatically. |
| Bash / line-ending errors | Bash 4+ and LF endings. Use Git Bash or WSL on Windows. |

Set `NO_COLOR=1` to disable ANSI colors, or `TMPDIR=/path/with/space` to store temporary clones outside `/tmp`. Run `bash migrate.sh --help` for all options.

See the [technical guide](docs/docs.md) for internals, the [interaction plan](docs/interaction-plan.md) for design decisions, and the [changelog](CHANGELOG.md) for release notes.

## Project

Read the [contribution guide](CONTRIBUTING.md), [governance policy](GOVERNANCE.md), and [security policy](SECURITY.md). Licensed under the [MIT license](LICENSE).

Development and documentation have used AI assistance under the project author's supervision.
