# Contributing

Thank you for considering a contribution to GitHub → Codeberg Migration Tool.

## Development setup

The project is a Bash CLI. You will need Bash 4+, Git 2.28+, curl 7.55+, and Python 3.6+. Install ShellCheck for linting. Clone the repository and work on a topic branch.

```bash
git clone https://github.com/AndersonTavares0/github-to-codeberg.git
cd github-to-codeberg
git switch -c your-change
```

Do not put real access tokens in source files, examples, issue reports, or pull requests. The local `.env` file is for credentials and is ignored by Git.

## Changes and checks

Keep changes focused and compatible with Bash 4 or later (and avoid Bash 4+ syntax outside runtime-guarded code so Bash 3.2 prints the version message cleanly). Preserve existing command-line behavior unless the change documents an intentional update. Run the same checks as CI before opening a pull request.

```bash
bash -n init.sh
bash -n migrate.sh
bash -n tests/run.sh
python3 -I -m py_compile lib/*.py tests/test_*.py
shellcheck -x -S warning init.sh migrate.sh tests/run.sh
bash tests/run.sh
```

`bash tests/run.sh` runs both the offline shell integration tests and the Python unit tests (`tests/test_*.py`). Groups run in parallel, each in its own sandbox. Run one with `bash tests/run.sh 3`. Tests use fake credentials, simulated API responses, and temporary local Git repositories.

## Pull requests

- Explain the problem and the change in plain language.
- Include relevant test or manual-check results.
- Call out behavior changes and any limitations.
- Keep credentials and private repository data out of the diff.
- Link a related issue when one exists.

The maintainer reviews proposed changes and may ask for revisions before accepting them.
