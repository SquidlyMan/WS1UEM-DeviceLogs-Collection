# WS1UEM-DeviceLogs

[![Tests](https://github.com/SquidlyMan/WS1UEM-DeviceLogs-Collection/actions/workflows/ci.yml/badge.svg)](https://github.com/SquidlyMan/WS1UEM-DeviceLogs-Collection/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/SquidlyMan/WS1UEM-DeviceLogs-Collection)](https://github.com/SquidlyMan/WS1UEM-DeviceLogs-Collection/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Request device logs from Omnissa Workspace ONE UEM and download them to your own machine, with one PowerShell script.

Getting a log by hand means finding the device in the console, sending *Request Device Log*, waiting, and then looking for the file under the device's attachments. This script does all of that: it finds the device, asks for the log, nudges the device to check in, waits for the upload and saves the ZIP. Use it with a guided wizard for one device, or unattended from a scheduled job.

It is also meant as a worked example. The [API integrations](docs/API-Integrations.md) are written out call by call, including the part Omnissa's REST API does not cover, and [`examples/`](examples) has smaller scripts to start your own from.

> [!WARNING]
> **Unsupported community tool. Not an Omnissa product.** Downloading the log ZIPs relies on undocumented console pages, because no published API returns them. A UEM upgrade can break that part at any time. Try it in a lab first.

## Contents

[Download](#download) · [Requirements](#requirements) · [Quick start](#quick-start) · [What it can do](#what-it-can-do) · [Choosing a device](#choosing-a-device) · [Options](#options) · [Recipes](#recipes) · [How it works](#how-it-works) · [Output and logs](#output-and-logs) · [Exit codes](#exit-codes) · [Security](#security) · [What has been tested](#what-has-been-tested) · [Limits](#limits) · [Troubleshooting](#troubleshooting) · [Use it in your own environment](#use-it-in-your-own-environment) · [Documentation](#documentation) · [License and support](#license-and-support)

## Download

**[Download the latest release as a ZIP](https://github.com/SquidlyMan/WS1UEM-DeviceLogs-Collection/releases/latest/download/WS1UEM-DeviceLogs.zip)**. It holds the script, the PDF guide, these documents and the examples. Every version, with checksums, is on the [Releases](https://github.com/SquidlyMan/WS1UEM-DeviceLogs-Collection/releases) page.

Want only the tool? **Code > Download ZIP** above holds just the script and, in `docs/`, the PDF guide.

To get the whole repository, tests included, clone it:

```powershell
git clone https://github.com/SquidlyMan/WS1UEM-DeviceLogs-Collection.git
```

On Windows, unblock the ZIP before you extract it, or PowerShell may refuse to run the script:

```powershell
Unblock-File ./WS1UEM-DeviceLogs.zip
```

There is nothing to install. The tool is one file, `WS1UEM-DeviceLogs.ps1`, and needs no modules.

## Requirements

| | |
|---|---|
| **PowerShell** | 7.1 or later (`pwsh`) on Windows, macOS or Linux. Windows PowerShell 5.1 does not work |
| **Workspace ONE UEM** | 2410 or newer |
| **Admin account** | A **Basic** UEM administrator (user name and password). OAuth is [not possible](#why-basic-sign-in-and-not-oauth) |
| **Role** | Read devices, and send the *Request Device Log* and *Sync/Query* commands (Device Read, Device Commands, Device Log) |
| **REST API key** | The `aw-tenant-code`, from *Groups & Settings > All Settings > System > Advanced > API > REST API* |
| **Windows devices** | Ownership must be corporate (tested with *Corporate - Dedicated*). An Employee Owned Windows device returns no log. This does not apply to iOS, Android and macOS devices |
| **Network** | HTTPS to your API host (`asNNNN.awmdm.com`) and console host (`cnNNNN.awmdm.com`) |

## Quick start

**Run these at a PowerShell 7 prompt.** On macOS and Linux, type `pwsh` first. Or put `pwsh` in front of a one-line command: `pwsh ./WS1UEM-DeviceLogs.ps1`. In zsh or bash, `./WS1UEM-DeviceLogs.ps1` alone does not work. A list, such as `-Source Agent,System`, works only at the PowerShell prompt.

```powershell
# 1. Save your connection once. It asks for the tenant number, account and API key.
./WS1UEM-DeviceLogs.ps1 -Setup -Environment lab

# 2. Run the wizard. Nothing is sent until you confirm.
./WS1UEM-DeviceLogs.ps1
```

Or go straight to a complete run for one device:

```powershell
./WS1UEM-DeviceLogs.ps1 -Pipeline -Environment lab -SerialNumber ABC1234 -CollectAttachments -FinishOnFirstLog
```

This requests the log, waits up to 15 minutes, and saves the ZIP under `./DeviceLogs`.

## What it can do

| Mode | Switch | What happens | Waits |
|---|---|---|:-:|
| **Wizard** | none, or `-Wizard` | Asks for everything, shows a summary, and runs after you confirm. Handles several devices | |
| **Request** | `-RequestOnly` (default with a device) | Asks the device to upload its logs, then stops | No |
| **Download** | `-DownloadOnly` | Downloads what the device has already uploaded. Add `-CollectAttachments` for the log ZIPs | No |
| **Collect ZIPs** | `-CollectAttachments` | Downloads the newest log ZIPs from the console | No |
| **Pipeline** | `-Pipeline` | Request, check-in, wait, download, without questions. Add `-CollectAttachments` for the log ZIPs | Yes |
| **Stop** | `-StopDeviceLog` | Cancels a capture still running on the device | No |
| **Setup** | `-Setup` | Creates or changes a saved profile. Makes no network call | No |

> [!IMPORTANT]
> On the command line, add **`-CollectAttachments`** to get the Hub and System log ZIPs. Without it, only the REST API is checked, and that did not return the Hub log in testing. The wizard adds it for you.

## Choosing a device

| Switch | Match |
|---|---|
| `-SerialNumber`, `-Udid`, `-Imei`, `-MacAddress`, `-DeviceId`, `-DeviceUuid` | Exact |
| `-DeviceName` | Part of the friendly name |
| `-CommonName` | Part of the name the device reports, or its host name |
| `-AssetNumber` | Exact asset number |
| `-User` | Lists that user's devices to choose from |

If the console shows **Not Reported** as the serial number, which is usual for an Android work profile, use `-Udid` or `-DeviceId`.

If several devices match, you get a numbered list. `-Pipeline` never guesses: it stops with exit code `3`.

## Options

The most used ones. `-Help` and the [guide](docs/WS1UEM-DeviceLogs_Guide.md#full-parameter-reference) list them all.

| Switch | Default | Meaning |
|---|---|---|
| **Log** | | |
| `-Source` | `Agent` | `Agent` (Hub), `System`, `Network`, `Security`, `Additional`; one or more |
| `-AllSources` | | Every source |
| `-Level` | `Debug` | `Verbose`, `Debug`, `Information`, `Warning`, `Error` |
| `-Duration` | `5` | Minutes the device captures before it uploads, 1 to 720. Longer means a later upload |
| `-Sync` | | Ask the device to check in now. Always on in `-Pipeline` |
| **Waiting** (`-Pipeline`) | | |
| `-WaitSeconds` | `30` | Time between checks |
| `-TimeoutSeconds` | `900` | When to give up |
| `-FinishOnFirstLog` | | Stop at the first ZIP instead of watching for more until the timeout |
| **Console ZIPs** | | |
| `-CollectAttachments` | | Collect the log ZIPs |
| `-AllPreviousLogs` | | Every ZIP the console holds, not only the newest upload |
| `-IncludeImages`, `-IncludeLinks` | | Also image attachments; also link attachments, to `links.json` |
| `-ConsoleCookie` | | Use a browser session's cookie for the console sign-in, for example when SSO or MFA blocks it. The REST API still needs the Basic account and API key |
| **Connection** | | |
| `-Environment` | `default` | Name of the saved profile |
| `-ApiUrl`, `-Username`, `-Password`, `-TenantCode` | from the profile | Connection settings without a profile |
| `-PromptPassword` | | Ask for the password, so it is not in your shell history |
| `-SaveConfig` | | Save the settings, only after they have worked |
| **Output** | | |
| `-OutputFolder` | `./DeviceLogs` | Where files go |
| `-Quiet` | | Less on screen. The log file is still complete |

## Recipes

```powershell
# Ask for a 15-minute verbose System log and have the device check in now
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234 -Source System -Level Verbose -Duration 15 -Sync

# Later: download the newest upload
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234 -DownloadOnly -CollectAttachments

# Everything the console still holds for that device
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234 -CollectAttachments -AllPreviousLogs

# Unattended, every source, up to 30 minutes
./WS1UEM-DeviceLogs.ps1 -Pipeline -Environment lab -SerialNumber ABC1234 -AllSources -CollectAttachments -TimeoutSeconds 1800

# Choose from one user's devices
./WS1UEM-DeviceLogs.ps1 -Environment lab -User jsmith

# Stop a long capture early
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234 -StopDeviceLog

# Your password changed: update the profile
./WS1UEM-DeviceLogs.ps1 -Setup -Environment lab
```

For a list of devices, use [`examples/Invoke-FleetLogCollection.ps1`](examples/Invoke-FleetLogCollection.ps1).

## How it works

```mermaid
sequenceDiagram
    participant T as Script
    participant A as REST API (asNNNN)
    participant C as Console (cnNNNN)
    participant D as Device
    T->>A: Find the device
    T->>C: Sign in, list current attachments
    T->>A: Request device log
    T->>A: Ask the device to check in
    A-->>D: Pending command
    D->>D: Capture for -Duration minutes
    D->>C: Upload log ZIP (appears under Attachments)
    loop Every -WaitSeconds, until -TimeoutSeconds
        T->>A: Anything in the REST log API?
        T->>C: Any new attachment?
    end
    T->>C: Download the new ZIP
```

The REST API can *request* a log but does not return the Hub and System bundles. UEM stores them as attachments of the device, and only the console serves those. So the script uses both: the REST API for everything it covers, and a console session for the ZIPs. In a pipeline it lists the attachments **before** it asks for a log, so it downloads only what your request produced.

Each call, with its headers, body and answers, is in [API integrations](docs/API-Integrations.md).

### Why Basic sign-in and not OAuth

The console hands out attachments only to a signed-in administrator session. OAuth client credentials work for the REST API but cannot sign in to the console. The same Basic account is therefore used for both.

`-ConsoleCookie` replaces only the console sign-in, for example when SSO or MFA blocks it. The REST API still needs a Basic account and the API key, so an administrator with only an SSO account cannot use the tool.

### Supported releases

The REST endpoints were compared with the official collections for UEM **2410, 2506, 2508, 2509, 2602 and 2604**, and the tool was tested live on **26.07** and **26.10** (version 1.0.0) and on **27.01-beta** (version 1.0.1). The script reads the release when it connects, picks the best API version the tenant accepts, and on an unknown release warns and carries on. Details: [API versions by release](docs/API-Integrations.md#api-versions-by-release).

## Output and logs

```text
DeviceLogs/
  Test_Mac_01_20260131-224501/
    Hub_Complete_Report-2026-01-31_22-50-12.zip    the log
    manifest.json                                  what was asked for, and what was saved
  activity_20260131-224501.log                     every step and API call of this run
  audit.log                                        who ran what, added to on every run
```

Passwords, the API key and cookies are masked in all of them. Device names, serial numbers and user names are not, so remove those before you share a file.

## Exit codes

| Code | Meaning |
|:-:|---|
| `0` | Success |
| `1` | Wrong or missing option, or an unexpected error |
| `2` | Sign-in or connection failed. **Do not retry automatically: it can lock the account** |
| `3` | Device not found, or more than one matched |
| `4` | UEM rejected the log request |
| `5` | Nothing was uploaded in time |

## Security

- **Nothing is built in.** No tenant, host or credential is in the script.
- **Saved profiles hold the password and API key as plain text**, in `~/.ws1uemlogs/<name>.json`, readable only by your account. If that is not acceptable, do not save one: pass the values at run time from a secret store ([how](docs/Implementation-Examples.md#keep-the-password-in-a-secret-store)).
- **Use a dedicated admin account** with the smallest role that works.
- **It stops at the first rejected sign-in**, so it does not lock the account by retrying.
- **It connects only to the two hosts you configure**, and sends no telemetry.
- **Device logs can hold personal data.** Protect the output folder and delete what you no longer need.

More, and how to report a vulnerability: [SECURITY.md](SECURITY.md).

## What has been tested

- **Live, version 1.0.0**, on UEM 26.07 and 26.10: log ZIPs from iOS/iPadOS, Android and macOS devices; the stop command; all previous logs; image and link attachments; sign-in with a browser cookie. The tool was run on macOS, and on Windows with PowerShell 7.
- **Live, version 1.0.1**, on UEM 27.01-beta: the full run, from request to downloaded ZIP, with a Mac. It took about 6 minutes.
- **Live, version 1.0.4**, on UEM 27.01-beta: a log ZIP from an Android tablet with a work profile, requested and downloaded with the tool running on Windows. The first save failed because of a bug that 1.0.5 fixes; the download worked with a full path for `-OutputFolder`.
- **Live, version 1.0.5**, on UEM 27.01-beta: the full run with the same Android tablet, from request to downloaded ZIP, with the tool running on macOS and then on Windows. Each run took about a minute or less.
- **Offline:** an automated suite runs the script against a mock UEM server on Windows, macOS and Linux for every change.
- **Live, version 1.0.5**, on UEM 27.01-beta: log ZIPs from two Windows virtual machines, with the tool running on macOS. Both had to be changed from Employee Owned to *Corporate - Dedicated* first; before that, no log arrived ([details](docs/Testing.md#windows-devices)).
- **Live, version 1.0.6**, on UEM 27.01-beta: the full run with a corporate-owned Windows device, and the new warning on an Employee Owned one. The tool ran on macOS.
- **Not proven live:** the `Network` and `Security` sources on Windows, log ZIPs from Linux devices, running the tool on Linux, and on-premises UEM, among others.

The [testing document](docs/Testing.md) has the dates, results, the full list of what is not proven, and how to run the tests.

## Limits

- `-DeviceName`, `-CommonName`, `-AssetNumber` and `-User` look at the first 500 devices UEM returns. On a larger tenant, use a serial number, UDID or device id.
- The wizard cannot use `-ConsoleCookie`; that needs the command line.
- An administrator with only an SSO account cannot use the tool: the REST API needs a Basic account.
- The device decides when it uploads. An offline device uploads after it is back.
- Names and dates of attachments are read from the console's HTML, which a UEM upgrade can change.

## Troubleshooting

| What you see | What to do |
|---|---|
| `Authentication rejected (HTTP 401 …)` | Wrong or expired password, locked account, or a changed API key. Check *Accounts > Administrators*, then run `-Setup` again. Do not keep retrying |
| `The console sent the request back to its login page` | The account is not a Basic administrator, or the password is wrong. If SSO or MFA blocks the console sign-in, use `-ConsoleCookie` |
| HTTP `403` | The account's role is missing a permission. See [Requirements](#requirements) |
| `No logs are available for this device yet` | Add `-CollectAttachments`. If you did, request a log first and give the device time |
| The pipeline times out | The device is offline or slow. Raise `-TimeoutSeconds`, keep `-Duration` short, or collect later with `-DownloadOnly -CollectAttachments` |
| `… is an Employee Owned Windows device`, or a Windows device never returns a log | Change its ownership to *Corporate - Dedicated* in the console (*More Actions > Edit Device*), then request the log again. This also changes its privacy settings, allows a full device wipe, and can change what is assigned by ownership |
| `not supported for device type: WinRT` | Normal for Windows. The script uses `DeviceQuery` instead |
| `newer than the verified matrix` | Information only. The run goes on |
| `Could not find a part of the path` when a log is saved | A bug in versions before 1.0.5. Update, or give `-OutputFolder` a full path |
| Windows says the script is not digitally signed | `Unblock-File ./WS1UEM-DeviceLogs.ps1` |
| `Missing an argument for parameter 'Password'` | `-Password` needs a value. To be asked for it, use `-PromptPassword` |

The [guide](docs/WS1UEM-DeviceLogs_Guide.md#troubleshooting) has more.

## Use it in your own environment

[Implementation examples](docs/Implementation-Examples.md) shows how to build on this:

- [Scheduled collection](docs/Implementation-Examples.md#run-it-on-a-schedule) with Task Scheduler, cron or a CI job
- [Many devices](docs/Implementation-Examples.md#many-devices-request-now-collect-later) from a CSV file
- [Passwords from a secret store](docs/Implementation-Examples.md#keep-the-password-in-a-secret-store)
- [A help desk routine](docs/Implementation-Examples.md#a-help-desk-routine), and [passing logs on](docs/Implementation-Examples.md#pass-the-result-to-another-system) to a ticket or share
- [Patterns to reuse](docs/Implementation-Examples.md#patterns-to-reuse-in-your-own-scripts) in other UEM scripts

## Documentation

| Document | For |
|---|---|
| [Administrator Guide (PDF)](docs/WS1UEM-DeviceLogs_Guide.pdf) · [Markdown](docs/WS1UEM-DeviceLogs_Guide.md) | Every mode, option and message |
| [API integrations](docs/API-Integrations.md) | Each REST and console call, with examples |
| [Implementation examples](docs/Implementation-Examples.md) | Putting it to work, and reusing its parts |
| [Testing](docs/Testing.md) | What is proven, what is not, and running the tests |
| [Changelog](CHANGELOG.md) | Versions |
| [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md) · [Notice](NOTICE.md) | Reporting a vulnerability, taking part, trademarks |

| Path | Contents |
|---|---|
| `WS1UEM-DeviceLogs.ps1` | The tool |
| `docs/` | The documents above |
| `examples/` | The fleet script with its CSV, and the bare API calls |
| `tests/` | Test suite and mock UEM server |
| `tools/` | Builds the PDF guide and the release ZIP |

## Versioning

Versions follow [Semantic Versioning](https://semver.org/). The number is in the script (`-Help` shows it), in every `manifest.json`, in the [changelog](CHANGELOG.md) and in the release tag. The current version is **1.0.6**.

## License and support

[MIT License](LICENSE), Copyright (c) 2026 Dean Flaming. Provided "as is", without warranty.

Questions and problems go to [Issues](https://github.com/SquidlyMan/WS1UEM-DeviceLogs-Collection/issues). Never put a password, API key, cookie or real device log in one. Please do not contact Omnissa support about this tool.

Independent of Omnissa, and not endorsed by it. Omnissa and Workspace ONE are trademarks of Omnissa, LLC ([Notice](NOTICE.md)). Built with AI assistance (Claude Code).
