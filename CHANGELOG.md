# Changelog

Versions follow [Semantic Versioning](https://semver.org/). The number is that of `WS1UEM-DeviceLogs.ps1`, which `-Help` shows.

## 1.0.6 - 2026-12-23

### Added

- **A warning for Employee Owned Windows devices.** UEM accepts a log request for them, but no log arrives, so a pipeline waited for nothing. The tool now says so before it sends the request, and the wizard before it asks to proceed. The request is still sent.

### Changed

- **Log ZIPs from Windows devices are tested live** and work once the device is corporate-owned: the `Agent`, `System` and `Additional` sources, on UEM 27.01-beta. See [Windows devices](docs/Testing.md#windows-devices).
- The README and the guide list the ownership requirement and add it to troubleshooting.
- Corrected: `SyncDevice` works on Android as well as Apple devices.

## 1.0.5 - 2026-12-22

### Fixed

- **Saving a log could fail with "Could not find a part of the path".** With a relative output folder, which is the default, the tool saved to the folder PowerShell was started in and not to the current one. A PowerShell window opened as administrator on Windows starts in `C:\Windows\System32`, so the error was common there. It now saves to the current folder.

### Changed

- **Log ZIPs from Windows devices are no longer listed as tested.** Two Windows devices accepted the request, but no log arrived. See [To do](docs/Testing.md#to-do).
- Added a live test: a log ZIP from an Android tablet, with the tool running on Windows and on macOS.
- `-Help`, the README and the guide say what to use when UEM has no serial number for a device: `-Udid` or `-DeviceId`.
- The help, hints and guide now show `-CollectAttachments` wherever they tell you to collect logs later.

## 1.0.4 - 2026-12-22

### Fixed

- **The follow-up command shown after a log request did not download the log ZIPs.** It lacked `-CollectAttachments`, so it checked only the REST API. The command now includes it.

## 1.0.3 - 2026-12-22

### Changed

- The releases the tool was tested on live are now listed as UEM 26.07, 26.10 and 27.01-beta, in the script and in every document. On these it shows a note; on any other release newer than 26.04 it shows its usual warning and carries on.
- The README, the guide, the API document and `-Help` now say that `-ConsoleCookie` replaces only the console sign-in. The REST API still needs a Basic account and the API key.
- The PDF guide and the release ZIP carry the corrected [testing](docs/Testing.md) claims.

How logs are requested and collected has not changed.

## 1.0.2 - 2026-12-21

### Fixed

- **The commands shown by the script and the README failed in zsh and bash.** They began with `./WS1UEM-DeviceLogs.ps1`, which those shells tried to run as a shell script (`syntax error near unexpected token`). The script now shows `pwsh ./WS1UEM-DeviceLogs.ps1`, the README and the guide say to use a PowerShell 7 prompt, and the file is no longer marked executable.

### Changed

- UEM 27.01-beta (2701) is on the list of releases the tool has been run on, so it no longer warns there. 1.0.1 completed a full live run on it ([Testing](docs/Testing.md)).
- **Code > Download ZIP** on GitHub, and the source archives on the Releases page, now hold only the script and the PDF guide. `WS1UEM-DeviceLogs.zip` on the Releases page still has everything.
- The script's header carries the full MIT License text, so the script can be passed on by itself.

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
