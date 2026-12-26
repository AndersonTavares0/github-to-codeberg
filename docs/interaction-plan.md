# CLI interaction plan

This is the design record behind guided mode, the repository picker and the retry file. The sections below keep the original analysis, written against an early guided version based on `92a4f1d`.

| Part | Status |
| --- | --- |
| Milestone 1, explicit decisions | Implemented |
| Milestone 2, stages and recovery | Implemented (including live `\r`/`\n` credential-filtered Git progress on TTYs) |
| Milestone 3, repository picker | Implemented as `--pick` and `--tui` |
| Comparison with first-time users | Not done |
| Authenticated migration against Codeberg | Not done |

## What the early guided version got wrong

These observations use the offline fixtures in `tests/run.sh`. The guided fixture replaces terminal detection and supplies scripted input. No remote repository was created or updated.

| Scenario | Observed behavior | User impact |
| --- | --- | --- |
| Preview `owner/develop` into `owner/existing` | The plan shows source branch `develop`. The existing target uses `main`, which appears in a warning only after the simulated push. | The operator misses a known difference at the decision point. |
| Preview the same existing target in both modes | Guided preview counts an update. Direct preview without `--allow-existing` counts a failure. | The status hides the difference between an eligible update, a missing authorization and an API error. |
| Run `--check --dry-run --allow-existing` | The account check succeeds and ignores both migration flags. | A successful token check can be mistaken for a migration preview. |
| Skip the only existing target | The heading reads “All Migrations Completed” with zero successes and one skip. | The headline implies work was performed. |
| Enter a different target at confirmation | The CLI cancels safely with exit status 0. Enter and EOF also cancel. | A typo discards the entire interaction. Keep the safe behavior and offer an explicit way to edit before confirming. |

## Milestone 1 — Make the decision explicit

Keep the existing Bash entry point and Python standard-library helper. Preserve the direct mode's refusal to update without authorization. The guided mode may authorize one reviewed destination. No flag, menu choice or retry may bypass privacy checks.

1. **Validate the command first.** Reject migration options combined with `--check` before loading tokens or calling an API. With no arguments, print a short choice of guided mode, credential check and batch preview. Keep noninteractive invocations free of prompts.
2. **Classify once.** Move the decision out of the output code in `migrate_single_repo`. Given source and target metadata and the requested policy, return the action, reason, authorization required, both visibility values and both default branches. Keep the distinction between missing, empty and populated destinations. Keep this classification independent of Git writes and terminal reads.
3. **Render the same facts everywhere.** Both previews should show an existing target and the authorization needed. A direct request lacking permission keeps its nonzero status and gets an exact preview command. A guided request shows the same warning and requires the exact target at execution. Never imply that a preview grants future permission.
4. **Match the result to the work.** Distinguish created, updated, skipped, failed and canceled. Make an all-skipped result explicit. Keep the existing process status for intentional cancellation and skips. A failed entry must still fail the batch.

### Proposed guided review

The most important choice is whether the destination may lose work. Keep the decision and the warning together even with color disabled.

```text
Review update
  GitHub     owner/develop     public    default develop
  Codeberg   owner/existing    public    default main

The default branches differ. Codeberg will keep its current setting.
This update can replace history and delete destination-only branches and tags.
The preview has not compared individual refs or checked write permission.

Type owner/existing to update, edit to change destination, or Enter to cancel.
```

In a dry run, replace the final prompt with a clear “Preview only” result. Editing the target invalidates the previous decision and fetches fresh metadata. Recheck visibility after cloning. If a material fact shown at confirmation changes, stop before writing and request a fresh review.

### Release checks for milestone 1

| Fixture | Required evidence |
| --- | --- |
| Same source and target in direct and guided previews | Same visibility, branch difference and proposed action. Authorization requirements are explicit. No clone, POST, PATCH or push. |
| Private source and public target | Both modes block the transfer. No confirmation can override the block. |
| Existing target with a different default branch | Warning appears before confirmation and in dry run. Show unknown metadata as unknown. |
| Target edited after preview | The old path cannot authorize the new target. Only the final path may receive writes. |
| Wrong confirmation, blank input, EOF or interrupt | No remote writes before authorization. Interruption cleans up temporary files. |
| Invalid flag pair, missing credentials, empty queue | Actionable error and no network request. |
| All skipped, mixed results, failed push after creation | Accurate totals. A created but unpopulated repository is reported separately from a completed transfer. |

## Milestone 2 — Show progress and recovery

- Show the current stage on stderr during lookup, clone, verification, push and default-branch update. Keep stdout suitable for capture. Use stable text lines in redirected output and avoid printing a percentage unless Git supplies one.
- Keep progress behind the same credential filter as errors. The current line reader expects newlines, while Git may emit carriage returns. Test both before enabling live progress.
- Give failures a specific next action. Distinguish an existing target that was never touched from one created before a failed push. Do not automatically retry a write or add global overwrite permission to a retry batch.
- Test narrow terminals, long repository names, paths with spaces and `NO_COLOR`. Check a genuine terminal on Git Bash and Linux in addition to scripted prompts. Verify that prompts remain visible when stdout is redirected.

## Milestone 3 — Choose repositories without granting a write

Prototype an optional read-only repository picker. Fetch pages on demand, show owner, visibility and archived status, and support filtering by keyboard. Start with nothing selected. Retain explicit selections across pages and detect duplicate destinations before execution. Present the final selection as an editable batch compatible with `--file`.

Keep private names in memory unless the user explicitly exports a file. Refuse to overwrite a previous export by default. Selecting a repository must never authorize replacement of an existing destination.

## Decision before a full-screen UI

Compare the guided prompts and a keyboard-driven prototype on three tasks. Ask a first-time user to migrate to a differently named account, identify an unsafe update, and resume a partially completed batch. Record wrong-target choices, restarts, requests for help and whether the user can describe what could be deleted. These are proposed measures, not results from a user study.

Prioritize a full-screen picker only if selection and navigation remain the main source of errors. Keep the direct CLI and a line-oriented fallback for scripts, screen readers and terminals without cursor control. Defer persistent history and parallel writes until privacy, recovery and API limits have explicit tests.
