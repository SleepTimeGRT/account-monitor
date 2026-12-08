# Account Monitor

This repository owns the macOS app only. Read `README.md` before changing its behavior. Record verified behavior separately from proposed behavior.

## Cache access and authentication

- Read the cached account and usage snapshot from the local Orca desktop runtime.
- Cache reads must explicitly disable provider refresh, including stale-usage refresh. Preserve the original observation timestamp.
- Check the local runtime protocol and verify that the running runtime matches the installed build. Preserve socket peer and file safety checks. For Claude-specific refresh, keep both general refresh flags disabled so older runtimes fall back to their cache.
- On opening, read the existing snapshot first. When no hidden-account preferences are saved, request a Claude-specific provider refresh through Orca and refresh stale or missing observations with a cooldown.
- While any hidden-account preference is saved, automatic and manual actions must use passive cache reads only. The supported Orca interface refreshes all Claude accounts together, so do not issue a provider refresh that could include a hidden account.
- Support the explicit **Orca에서 새로 조회** action when no accounts are hidden and **캐시 다시 읽기** while hidden preferences exist. Display the returned snapshot and preserve its observation timestamps.
- Preserve the last observation and its original timestamp when refresh fails. Present the observation age and error.
- Automatic delegated refresh can trigger provider requests. Describe this behavior accurately and keep provider authorization separate from implementation claims.
- Missing, invalid or unsupported quota remains unknown. Label stale observations with their original timestamps. Never infer zero or full quota from a failed read.
- Claude sign-in is completed by the user through the official, unmodified Claude Code CLI. Keep authentication and account management in the CLI and Orca.
- Do not read, copy, store or modify Claude credentials, OAuth tokens or browser cookies.
- The explicit **CLI 열기** action may start the official, unmodified Claude executable in the in-app terminal using the verified Orca-managed configuration for the selected host account. For System Default, verify that the official CLI’s default configuration reports the same signed-in email as Orca before launching. Keep the process environment scoped and leave authentication and all input to the CLI and the user.
- Store hidden-account preferences locally. Exclude hidden accounts from the dashboard, menu bar and usage summaries. Settings must restore individual accounts and clear all saved hidden preferences, including accounts missing from the current Orca list.
- Resume Account Monitor provider refresh requests after all hidden preferences are cleared. Orca's independent polling remains under Orca's control.
- The explicit **Chrome에서 열기** action may create a private local data directory for the selected Orca account identity and launch external Google Chrome with that directory. Keep the identity-to-directory mapping stable across opens and separate across accounts. Chrome owns the profile contents.
- Let the user complete website sign-in in Chrome. Keep browser profile contents, imported profiles and login automation outside the app's access.
- Do not query Claude web or OAuth endpoints, automate login pages or run model prompts to refresh usage.
- Preserve simultaneous account use and existing worker processes. Do not switch Orca's global active account or stop or restart external tasks.
- Keep runtime data and machine-specific settings outside this repository.
- Tests must use isolated temporary directories and fixture data. Report real runtime checks separately from fixture tests.

## Trunk-based development

- `main` is the sole permanent branch and the source for final release builds.
- Create short-lived task branches from the latest `main` only while work is in progress.
- Finish each task by integrating its changes into `main`, running the required checks on the integrated result, and pushing `main` to GitHub.
- Verify that GitHub's `main` contains the completed work, then delete the task's local and remote branches. Branch cleanup is part of task completion.
- Preserve work that has not reached `main`. Resolve and integrate any remaining changes before deleting their branches.
