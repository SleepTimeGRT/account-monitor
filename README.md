# account-monitor

A native macOS menu bar app that displays Claude account usage through a locally running Orca desktop app.

## Requirements

- macOS 14 or later.
- A compatible [Orca desktop](https://github.com/stablyai/orca) installation running on the same Mac.
- Accounts configured in Orca. Complete Claude authentication through the official, unmodified Claude Code CLI.
- Swift 6 and Xcode command-line tools to build from source.

## Build and run

```sh
swift test
scripts/build-app.sh
open dist/account-monitor.app
```

The build script produces an ad-hoc-signed app for the build Mac's architecture. Downloaded builds may require macOS approval when Apple notarization is unavailable.

## View usage

1. Start Orca and configure the accounts you want to monitor.
2. Open account-monitor and select the local Orca installation in Settings if detection needs adjustment.
3. Read usage, reset times and original observation timestamps in the dashboard or menu bar.
4. Choose **Orca에서 새로 조회** when you want to request another refresh.

On opening, the app first reads Orca's existing local snapshot, then asks Orca to refresh Claude usage. It periodically checks the snapshot and requests another refresh when observations are stale or missing, subject to a cooldown. **Orca에서 새로 조회** also requests a refresh manually. After a completed request, the app displays the snapshot returned by Orca.

Missing, unsupported or unparseable quota remains unknown. A failed refresh preserves the last observation with its original timestamp and age. Reading the cache again does not make an old observation recent.

Automatic and manual refresh are verified against Orca desktop 1.4.295. Orca 1.4.229 and 1.4.232 support cache reads only. Other builds may be rejected until their local interface has been verified. Cached usage also depends on what Orca has collected for each account.

## Local data

Preferences and local display state are stored in the user's macOS application data directories. Authentication and account management are handled by the official CLI and Orca. Automatic and manual provider refresh requests are performed by Orca. This app reads the resulting local snapshots. Keep credentials, browser profiles and machine-specific settings outside this checkout.

The app automatically asks Orca to query Claude usage, so opening it can trigger provider requests through Orca. These implementation boundaries do not establish provider permission. Anthropic's permission for this integration has not been confirmed.

## Development

`main` is the release source. Use a short-lived branch while making a change, integrate and verify the result on `main`, then remove the completed local and remote branches.

Enable the secret checks in each clone before committing or pushing.

```sh
brew install gitleaks
git config --local core.hooksPath .githooks
scripts/check-secrets.sh history
python3 scripts/test-secret-guards.py
```

The hooks scan staged changes and complete local Git history with redacted findings. GitHub Actions repeats the history scan. Pattern scanning is one check and does not establish that a repository is ready to publish.
