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

On opening, the app reads Orca's existing local snapshot. When every account is visible, it then asks Orca to refresh Claude usage and repeats the request for stale or missing observations, subject to a cooldown. **Orca에서 새로 조회** requests a manual refresh under the same condition. After a completed request, the app displays the snapshot returned by Orca.

While any hidden-account preference is saved, automatic and manual actions read the existing cache only. The refresh button becomes **캐시 다시 읽기**. The supported Orca interface refreshes all Claude accounts together, so Account Monitor pauses provider refresh requests to keep hidden accounts out of its requests. Orca can still refresh accounts through its own polling or user actions.

Missing, unsupported or unparseable quota remains unknown. A failed refresh preserves the last observation with its original timestamp and age. Reading the cache again does not make an old observation recent.

Account Monitor checks the running Orca desktop app against its installed version and local RPC protocol 3. Compatible updates work without a build allowlist. If an older runtime ignores the Claude-specific refresh option, it returns its existing cache with the original observation timestamps. If Orca changes its local protocol or account response format, Account Monitor may need an update.

## Open an account in Chrome

Expand an account in the dashboard or menu bar, then choose **Chrome에서 열기**. The app opens the Claude website in external Google Chrome with a persistent data directory assigned to that account identity. Opening the same account again reuses that directory, while other account identities use separate directories.

Complete web sign-in in the Chrome window. Chrome retains its own cookies and website sessions so you can keep several accounts open together. A new account directory may need its first sign-in. This release uses its own directories, so sign-in may also be needed when moving from an earlier build's browser profiles.

Orca manages each Claude CLI account's config directory. The Chrome shortcut uses a separate website session, and changing the web login does not sign the CLI in or out. Check the signed-in identity in Chrome before using the website.

## Account details

Collapsed rows use shorter names when accounts share an email domain and the short names still distinguish them. Expand a row for the complete account name and its actions.

**CLI 열기** opens the official Claude CLI in an in-app terminal. Orca-managed accounts use their existing Orca configuration. For System Default, the app checks that the official CLI’s default configuration is signed in to the email Orca reports before opening it. Install the official Claude Code CLI first. The terminal starts in a dedicated local working directory. Use the CLI’s own interface to sign in if needed.

Choose **계정 숨기기** in the expanded row to remove that account from the dashboard, menu bar, and summaries on this Mac. Use **다시 표시** in Settings to restore an account, or **숨긴 계정 모두 다시 표시** to clear all saved hidden-account preferences, including accounts absent from the current Orca list. Provider refresh requests resume after every hidden preference has been cleared. These preferences live locally and do not change the Orca account.

## Local data

Preferences, local display state and dedicated Chrome data directories stay in the user's macOS application data directories. The app passes the selected directory to Chrome, which owns its contents and handles web authentication. CLI authentication and account management are handled by the official CLI and Orca. Automatic and manual provider refresh requests are performed by Orca. Keep credentials, browser profiles and machine-specific settings outside this checkout.

When every account is visible, the app automatically asks Orca to query Claude usage, so opening it can trigger provider requests through Orca. These implementation boundaries do not establish provider permission. Anthropic's permission for this integration has not been confirmed.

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
