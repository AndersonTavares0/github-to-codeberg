# GitHub → Codeberg Migration Tool

[![CI](https://github.com/AndersonTavares0/github-to-codeberg/actions/workflows/ci.yml/badge.svg)](https://github.com/AndersonTavares0/github-to-codeberg/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Mirror Git branches and tags from GitHub to Codeberg with Bash. Migrate one repository or process a batch file while preserving privacy settings and keeping tokens out of Git URLs and command arguments.

The tool transfers `refs/heads/*` and `refs/tags/*`. It warns when Git LFS attributes are detected (including in tags), sets the default branch on newly created destinations, and skips GitHub hidden refs (such as `refs/pull/*`). Issues, pull requests, settings, release assets, wikis, and LFS objects require separate migration.

## Quick start

Requirements: Bash 4+, Git 2.28+, curl 7.55+, and Python 3.6+ (standard library only). On Windows use Git Bash or WSL. On macOS, the built-in Bash is 3.2 — install a current version with `brew install bash`.

```bash
git clone https://github.com/AndersonTavares0/github-to-codeberg.git
cd github-to-codeberg
bash init.sh
```

Edit the generated `.env` file and set `GITHUB_TOKEN` and `CODEBERG_TOKEN`. Exported non-empty environment variables take precedence.

- [GitHub token settings](https://github.com/settings/tokens) — fine-grained read-only **Contents** and **Metadata** (or classic `public_repo` / `repo`)
- [Codeberg token settings](https://codeberg.org/user/settings/applications) — `write:user` and `write:repository`. Codeberg requires both to create a repository; `read:user` is enough when every destination already exists

Keep tokens out of version control and terminal logs. Use a trusted machine and Git configuration.

### Guided migration

Open a terminal and run the following commands after configuring both tokens.

```bash
bash migrate.sh --check
bash migrate.sh --interactive
```

1. Paste a GitHub repository URL or enter `owner/repo`.
2. Press Enter to use the suggested Codeberg destination under your authenticated login, or enter another path or Codeberg URL. Type `q` at either repository prompt to quit.
3. Review the source, destination, visibility and action. To proceed, type the exact destination, such as `myuser/hello-world`. Press Enter to cancel.

**Updating an existing destination can overwrite history and delete branches or tags.** In guided mode, typing the destination authorizes this update for one repository. Back it up first.

Use `bash migrate.sh -i --dry-run` to see the plan without a confirmation prompt or any writes. Guided mode requires a terminal and accepts only one repository per run.

### Choose several repositories

```bash
bash migrate.sh --pick --dry-run
bash migrate.sh --pick
```

The picker lists the GitHub repositories your token can read, with nothing selected. Enter a number to select or clear a repository, `n` and `p` to change page, and `f TEXT` to filter the current page. Enter `r` to review and rename destinations, or `e` to export the selection as a batch file. The real run starts only after you type `migrate` and the number of repositories, such as `migrate 3`.

**Existing destinations are always skipped in this mode.** Use `--tui` instead of `--pick` for arrow keys. It falls back to the numbered list on terminals without support, including Git Bash with Python for Windows.

### Direct commands and scripts

Replace `myuser` with your Codeberg login. Keep source and destination together in one quoted argument:

```bash
bash migrate.sh --check
bash migrate.sh --dry-run "octocat/Hello-World myuser/hello-world"
bash migrate.sh "octocat/Hello-World myuser/hello-world"
```

You can also pass anchored HTTPS repository URLs (`https://github.com/owner/repo[.git]` for source and `https://codeberg.org/owner/repo[.git]` for target). `--check` confirms that both tokens are accepted, without needing a repository name; it does not test their scopes. `--dry-run` validates the queue and checks both APIs without cloning, creating, or pushing; it requires both tokens and cannot prove that a push will succeed.

## Choose a destination

- Outside guided mode, a single `owner/repo` uses the same path on both services.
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
bash migrate.sh --dry-run --file repos.txt
bash migrate.sh --skip-existing --file repos.txt
```

Add `--retry-file failed.txt` to save failed entries to a new file. An existing file is never overwritten.

Syntax and duplicate destinations (with batch line numbers) are checked before any API call. During migration, a failed entry does not stop the queue, warnings are summarized at the end, failed entries are printed to stderr in pasteable `source target` format, and the command exits with status `1` if any entry fails. Use `--skip-existing` when re-running a partially failed batch without risking updates to already-migrated targets. It also skips a repository that was created but never received its push, and warns when that target is empty. If creation succeeded before a push failure, inspect the remote first — retrying now targets an existing repository and requires `--allow-existing`.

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

See the [technical guide](docs/docs.md) for internals, the [project review](docs/review.md) for the audit snapshot, and the [changelog](CHANGELOG.md) for release notes.

## Project

Read the [contribution guide](CONTRIBUTING.md), [governance policy](GOVERNANCE.md), and [security policy](SECURITY.md). Licensed under the [MIT license](LICENSE).

Development and documentation have used AI assistance under the project author's supervision.
