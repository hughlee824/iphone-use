# Repository maintenance

[CONTRIBUTING.md](../CONTRIBUTING.md) defines the contributor-facing Git, validation and version policy. This page describes the settings needed to enforce it. GitHub settings are external state: verify them after changing repository ownership, permissions or workflow names.

## Main branch and pull requests

The `Protect main: PR and CI required` ruleset targets `main` and the default branch. It blocks deletion and non-fast-forward updates, requires a pull request, resolved review conversations and up-to-date required checks, and has no bypass actors. Required approval count is zero for the single-maintainer workflow; this does not waive review when another maintainer is available.

Allow squash merging only and use the PR title as the squash commit title. The `quick` CI job validates titles on PR creation, title edits and source updates. Its input is read from the event JSON, never inserted into shell code. Development commit titles remain unrestricted.

Keep **Automatically delete head branches** enabled under **Settings → General → Pull Requests** (`delete_branch_on_merge: true`) so short-lived source branches are deleted after merge. Preserve `main` protection. Follow-up work starts on a new branch from the latest `main`, rather than reusing a merged branch. Branches in contributor forks are governed by the fork's settings and permissions.

When cleaning up older branches, verify that their current tips are covered by PRs merged into `main` and that no open PR depends on them. Check any commits added after merge and any PRs merged into another feature branch before deleting. Squash merging changes commit identities, so `git branch --merged` alone is not sufficient evidence. Save branch names and SHAs under `.local/` before bulk cleanup, then run `git fetch --prune origin` to remove stale local remote-tracking references.

Keep the required GitHub Actions status context **`test`**. This final gate always runs. It requires a successful `quick` job and a complete [path selection](testing.md#shared-engineering-checks). Each selected job must succeed. PRs and pushes to `main` may skip only explicitly excluded jobs. Missing outputs, unexpected skips, cancellations and failures block the gate. Manual runs require every group. Keep the workflow trigger unfiltered so every PR produces the required status. Coordinate any context rename with the repository ruleset.

The quick job runs on Linux and native checks run on the Xcode macOS image. The default local `python3 scripts/check.py` runs both groups. Draft releases use the full entry point. Publication requires [successful push CI and full coverage](testing.md#ci-before-publication) on the exact `main` commit. A local pass does not establish a cloud workflow run.

The separate [review pilot](../scripts/review/README.md) observes the configured AI reviewer. Keep `Review pilot (advisory)` outside required checks and outside the `test` dependency list. A green observation job means the collector ran, not that AI approved the change. Existing conversation-resolution rules still apply. Provider setup and review triggers are external settings; verify them for each new repository. Missing or outdated review evidence is visible without adding a pilot merge gate.

## Release and reporting settings

- Enable GitHub private vulnerability reporting, which provides the route linked from [SECURITY.md](../SECURITY.md).
- Protect `v*` tags against update and deletion while allowing new version tags. Release workflows may create a new tag but must never replace one. Repository administrators should treat published release assets as immutable; tag rules alone cannot prevent asset replacement.
- The `npm` environment limits publication to the intended branch. Preserve its existing branch policy and OIDC trusted-publisher configuration. Do not require an unavailable independent approver for a single-maintainer repository. Reassess approval requirements when maintainers are added.
- Do not automatically merge dependency-update PRs or publish packages from them. Monthly Dependabot updates cover GitHub Actions, the root Swift package and the isolated npm/Pillow brand dependencies; the other local package currently has no external Swift dependencies.

## Tool versions and generated content

Actionlint is pinned with platform-specific archive SHA-256 values in `scripts/tools/actionlint.json`. Install it with `python3 scripts/tools/install-actionlint.py`; the quick suite requires that checkout-local version. It checks the repository and Homebrew template workflows. Upgrade the version and official checksums together.

The SwiftLint pin includes an official portable-archive SHA-256 in [scripts/tools/swiftlint.json](../scripts/tools/swiftlint.json). Install with `python3 scripts/tools/install-swiftlint.py`; it downloads with macOS system `curl` over verified HTTPS, verifies the archive before running the binary and checks the reported version. CI and local checks reject another version. Installation is checkout-local; do not change a user's global Homebrew tool to match CI.

For a SwiftLint upgrade, inspect the official release, update both fields, then run strict lint and the full checks. Do not disable rules or mass-format unrelated files merely to make the upgrade pass. GitHub Actions are pinned by commit; review dependency PRs before updating those pins.

Use `python3 scripts/plugin/set-plugin-version.py X.Y.Z` to change the shared plugin/skill distribution version. It validates every source before writing, rejects drift and downgrades, and regenerates package/skill copies. It does not modify the CLI's independent release version or publish anything. If interrupted during writes, inspect the diff and restore a consistent version before rerunning. Publication preflight remains responsible for checking whether a version already exists in the registry.
