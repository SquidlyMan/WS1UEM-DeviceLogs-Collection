# Changelog

Versions follow [Semantic Versioning](https://semver.org/). The number is that of `WS1UEM-DeviceLogs.ps1`, which `-Help` shows.

## 1.0.1 - 2026-12-21

First public release. Tested offline on every change below; not yet run against a live tenant ([Testing](docs/Testing.md)).

### Fixed

- **Failures returned exit code 0 outside `-Pipeline`.** A scheduled `-DownloadOnly` or `-RequestOnly` looked successful even when sign-in failed. Every mode now returns the documented code. **If you call the tool from a job, check how it handles a non-zero code.**
- **A refused console sign-in looked like "nothing uploaded yet".** With `-CollectAttachments` a pipeline could wait its full timeout with a wrong password. It now stops with exit code `2`, before it requests a log.
- **`-IncludeLinks` kept only one link** when a device had several.
- **Two attachments with the same file name overwrote each other.** The second is now saved with `_2` in its name.
- **The minimum is PowerShell 7.1, not 7.0.** The script uses features 7.0 does not have.

### Security

- On macOS and Linux a new profile file is restricted to its owner **before** the password is written to it, not just after.

### Changed

- Released under the MIT License, named in the script's header. The disclaimer is worded as a warning and adds no condition to the license.
- The help text said UEM 2506 or newer; it is 2410. It also said that search v3 filters by name on the server, and that `-DeviceUuid` skips the lookup. Neither was right.
- Examples use placeholders only.

### Added

- Automated tests with a mock UEM server, two example scripts, and documents on the API integrations, testing and implementation.

## 1.0.0 - 2026-08-20

Not published. Built between 2026-07-31 and 2026-08-20.

- Wizard, request, download, pipeline and stop modes, with saved profiles.
- Collects the Hub and System log ZIPs from the console's attachments. OAuth support was removed, because OAuth clients cannot sign in to the console.
- `-Pipeline` downloads only what its own request produced; `-FinishOnFirstLog` and `-AllPreviousLogs`.
- Detects the UEM release and negotiates API versions for 2410 to 2604.
- Stops at the first `401`, so it does not lock the admin account.
- `-PromptPassword`; `-SaveConfig` saves only after the connection has worked.
