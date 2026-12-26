# Governance

The maintainer sets the project direction, reviews contributions, and publishes releases.

## Decisions

Open issues and pull requests are the place to discuss proposed changes. The maintainer considers project scope, user impact, maintainability, and security when deciding whether a change is accepted. The maintainer makes the final decision.

Record decisions that affect compatibility, privacy, or data loss in the relevant issue or pull request. Include the expected user impact and the reason for the decision.

## Contributions and conduct

Contributions are reviewed through pull requests. Contributors should follow [CONTRIBUTING.md](CONTRIBUTING.md) and communicate respectfully. The maintainer can request changes or close contributions that are out of scope, unsafe, or not ready to merge.

Review the offline CI result and use the pull request to document any manual verification. For changes to existing-destination updates, review which branches and tags the command can overwrite or delete.

## Releases

Before tagging a release, the maintainer reviews the CI result on the release commit, checks changes to authentication and visibility, and updates the CLI version and [changelog](CHANGELOG.md) together.

Use a disposable private repository for release verification when the change affects provider access, visibility, or writes. Record whether the check covered authentication, repository creation, privacy, and the push. If live verification is unavailable, record that limitation in the release notes.

Call out new dependencies, changes to defaults, and any steps users must take before retrying an incomplete migration.

## Security

Security reports should follow [SECURITY.md](SECURITY.md). Do not disclose a suspected vulnerability in a public issue before coordinating a fix.
