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

`bash tests/run.sh` runs the offline Bash integration tests and Python unit tests. Groups run in parallel in separate sandboxes. Run a single group with `bash tests/run.sh 3`. The tests use fake credentials, simulated API responses, and temporary local repositories. The terminal test for the arrow-key picker runs on Unix and skips on Windows.

For a change to migration safety, include a regression test that checks whether Git or either remote API receives a write. For interactive changes, cover the confirmation or cancellation path and the fallback when a terminal feature is unavailable.

## Pull requests

- Explain the problem and the change in plain language.
- Include relevant test or manual-check results.
- Call out behavior changes and any limitations.
- Update the README, technical guide, or changelog when the change affects usage or recovery.
- Keep credentials and private repository data out of the diff.
- Link a related issue when one exists.

The maintainer reviews proposed changes and may ask for revisions before accepting them.
