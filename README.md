# account-monitor

A native macOS menu bar app that displays Claude, Codex and Antigravity subscription usage, including earned reset credits, through a locally running Orca desktop app and opens a separate Chrome session for each account.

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
4. Choose **사용량 다시 조회** when you want to request another refresh.

On opening, the app reads Orca's existing local snapshot, then requests provider-scoped refreshes. It repeats requests for stale, missing or failed observations subject to a cooldown. When Claude usage stays stale or unavailable, the app reads `/usage` from the official Claude Code CLI for each eligible visible account. It verifies the signed-in identity before and after the read. When the current workspace needs approval, the CLI can reuse an existing approval for the previous app workspace. If a Claude account still needs workspace setup, expand its row and use **사용량 조회 설정** to open the same workspace with the same CLI isolation settings. Complete the CLI prompt there, then refresh usage again.

Orca refreshes all accounts of a provider together. A hidden-account preference pauses that provider's Orca refresh. The app can still read individual visible Claude accounts through the CLI, including during a manual refresh. Codex and Antigravity usage continues to come from Orca. Orca can also refresh independently.

The app remembers previously observed Claude account identities in local preferences so the CLI can reuse their existing configuration directories when Orca is unavailable. A new installation still needs a successful Orca read to discover those accounts. CLI usage is marked **CLI 조회**. Reset credits continue to depend on Orca's observations.

Missing, unsupported or unparseable quota remains unknown. A failed refresh preserves the last observation with its original timestamp and age. Reading the cache again does not make an old observation recent.

Account Monitor checks the running Orca desktop app against its installed version and local RPC protocol 3 or later. Compatible updates work without a build allowlist. If an older runtime ignores the provider-specific refresh option, it returns its existing cache with the original observation timestamps. If Orca changes its local protocol or account response format, Account Monitor may need an update. Cache reads and Claude, Codex and Antigravity refresh were checked against Orca desktop 1.4.297.

## Providers and reset credits

- **Claude**: 5-hour, weekly and weekly Fable windows from Orca-managed accounts or the system default login. Plan IDs follow Anthropic's current names (`max_5x` → Max, `max_20x` → Ultra), as Orca does.
- **해당 없음**: when a complete, successful reading omits a window (for example, Ultra has no 5-hour window), the window is shown as not applicable rather than unknown. A failed, empty or untimed reading keeps missing windows as **확인 불가**.
- **Codex**: weekly (and 5-hour when reported) windows. A reading is assigned to the account slot Orca says it read (`readingAccount`); a null slot is the system default login.
- **Antigravity**: weekly window and model buckets for saved accounts, or the active login when no accounts are saved.
- **리셋권**: Codex `rateLimitResetCredits` and Claude `claudeResetGrants` (Orca reports Claude grants only while a window is exhausted). Counts and the next expiry are display-only; the app never redeems a credit. Unreported credits are shown as unknown, never zero.

## Open an account in Chrome

Expand an account in the dashboard or menu bar, then choose **Chrome에서 열기**. The app opens the Claude website (or the Codex website for Codex rows; Antigravity rows have no web shortcut) in external Google Chrome with a persistent data directory assigned to that account identity. Opening the same account again reuses that directory, while other account identities use separate directories.

Complete web sign-in in the Chrome window. Chrome retains its own cookies and website sessions so you can keep several accounts open together. A new account directory may need its first sign-in. This release uses its own directories, so sign-in may also be needed when moving from an earlier build's browser profiles.

Orca manages each Claude CLI account's config directory. The Chrome shortcut uses a separate website session, and changing the web login does not sign the CLI in or out. Check the signed-in identity in Chrome before using the website.

## Account details

Collapsed rows omit `@gmail.com` and shared email domains when the shorter names still distinguish visible accounts within the same provider. Expand a row for the complete account name and its actions.

**CLI 열기** opens the official Claude CLI in an in-app terminal. Orca-managed accounts use their existing Orca configuration. For System Default, the app checks that the official CLI’s default configuration is signed in to the email Orca reports before opening it. Install the official Claude Code CLI first. The terminal starts in a dedicated local working directory. Use the CLI’s own interface to sign in if needed.

Choose **계정 숨기기** in the expanded row to remove that account from the dashboard, menu bar, and summaries on this Mac. Use **다시 표시** in Settings to restore an account, or **숨긴 계정 모두 다시 표시** to clear all saved hidden-account preferences, including accounts absent from the current Orca list. Provider refresh requests resume after every hidden preference has been cleared. These preferences live locally and do not change the Orca account.

## Local data

Preferences, local display state and dedicated Chrome data directories stay in the user's macOS application data directories. The app passes the selected directory to Chrome, which owns its contents and handles web authentication. CLI authentication and account management are handled by the official CLI and Orca. Automatic and manual provider refresh requests are performed by Orca. Keep credentials, browser profiles and machine-specific settings outside this checkout.

When a provider has no hidden accounts, the app automatically asks Orca to query its usage, so opening it can trigger provider requests through Orca. These implementation boundaries do not establish provider permission. The providers' permission for this integration has not been confirmed.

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
