# account-monitor

A native macOS menu bar app that displays Claude account usage through a locally running Orca desktop app and opens a separate Chrome session for each account.

## Requirements

- macOS 14 or later.
- A compatible [Orca desktop](https://github.com/stablyai/orca) installation running on the same Mac.
- Accounts configured in Orca. Complete Claude authentication through the official, unmodified Claude Code CLI.
- Google Chrome to use the account browser shortcut.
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

## Open an account in Chrome

Expand an account in the dashboard or menu bar, then choose **Chrome에서 열기**. The app opens the Claude website in external Google Chrome with a persistent data directory assigned to that account identity. Opening the same account again reuses that directory, while other account identities use separate directories.

Complete web sign-in in the Chrome window. Chrome retains its own cookies and website sessions so you can keep several accounts open together. A new account directory may need its first sign-in. This release uses its own directories, so sign-in may also be needed when moving from an earlier build's browser profiles.

Orca manages each Claude CLI account's config directory. The Chrome shortcut uses a separate website session, and changing the web login does not sign the CLI in or out. Check the signed-in identity in Chrome before using the website.

## Account details

Collapsed rows use shorter names when accounts share an email domain and the short names still distinguish them. Expand a row for the complete account name and its actions.

**CLI 열기** opens the official Claude CLI in an in-app terminal. Orca-managed accounts use their existing Orca configuration. For System Default, the app checks that the official CLI’s default configuration is signed in to the email Orca reports before opening it. Install the official Claude Code CLI first. The terminal starts in a dedicated local working directory. Use the CLI’s own interface to sign in if needed.

Choose **계정 숨기기** in the expanded row to remove that account from the dashboard, menu bar, and summaries on this Mac. Use **다시 표시** in Settings to restore it. This preference lives locally and does not change the Orca account.

## Local data

Preferences, local display state and dedicated Chrome data directories stay in the user's macOS application data directories. The app passes the selected directory to Chrome, which owns its contents and handles web authentication. CLI authentication and account management are handled by the official CLI and Orca. Automatic and manual provider refresh requests are performed by Orca. Keep credentials, browser profiles and machine-specific settings outside this checkout.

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
