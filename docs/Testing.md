# Testing

What has been tested, how, and what has not. Read the last part before you rely on something it lists.

There are three kinds of evidence, and they are not worth the same:

1. **Live:** run against a real Workspace ONE UEM tenant and a real device.
2. **Offline:** automated tests against a mock server that comes with this repository.
3. **Definitions:** compared with the official REST collections of each release.

## 1. Live tests

| Tool | Workspace ONE UEM releases tested |
|---|---|
| 1.0.0 | **26.07** and **26.10** |
| 1.0.1 | **27.01-beta** (27.1.10150.0) |
| 1.0.4 | **27.01-beta** (27.1.10150.0): log downloaded from an Android device, none received from two Windows devices |
| 1.0.5 | **27.01-beta** (27.1.10150.0): full run with an Android device, on macOS and on Windows; full run with two Windows devices, on macOS |
| 1.0.6 | **27.01-beta** (27.1.10150.0): full run with a corporate-owned Windows device, and the warning for an Employee Owned one, on macOS |

### Dated runs

One cloud-hosted lab tenant, run from macOS unless the row says otherwise. Dates are 2026.

| Date | What was run | Tool | Result |
|---|---|---|---|
| Jul 31 | Sign-in; device lookup by device id, serial number and UUID; a user's devices; name match | 1.0.0 | Worked |
| Jul 31 | Log request (`202`), then check-in: `SyncDevice` on Apple; `501` and the `DeviceQuery` fallback on Windows | 1.0.0 | Worked |
| Aug 1 | Console attachment list and download calls, tried by hand in a signed-in browser | – | Worked: a real ZIP |
| Aug 1 | Wizard: request, download check, two devices in one run | 1.0.0 | Worked; the idle test VMs had uploaded nothing |
| Aug 4 | Release detection; device search v3 | 1.0.0 | Worked. The `friendly_name` filter returned nothing and was dropped |
| **Aug 7** | **Full pipeline with console collection, one Mac:** console sign-in, baseline of 8 attachments, request, check-in, wait, download, `-FinishOnFirstLog` | 1.0.0 | **Worked: a 438.8 KB `Hub_Complete_Report` ZIP, about 6 minutes after the request** |
| Aug 20 | Rejected credentials (`401`, `errorCode` 1005 and 1003) | 1.0.0 | Showed that the tool kept calling after a `401`; it now stops at the first |
| Aug 20 | Pipeline **without** `-CollectAttachments`, one Mac, 15 minutes | 1.0.0 | Timed out, as expected: the REST API never returned the Hub log |
| Dec 21 | Expired admin password on 27.01-beta (`401`, `errorCode` 1035) | 1.0.1 | Worked: stopped after one call and showed UEM's reason |
| **Dec 21** | **Full pipeline with console collection on UEM 27.01-beta, one Mac:** lookup by serial number, console sign-in, empty baseline, request, `SyncDevice`, wait, download, `-FinishOnFirstLog` | 1.0.1 | **Worked: a 962 KB `Hub_Complete_Report` ZIP, about 6 minutes after the request.** The REST API returned no log here either |
| Dec 22 | Full pipeline with console collection on UEM 27.01-beta, **two Windows devices**, one after the other: lookup by a serial number with spaces, console sign-in, request (`202`), `501` and the `DeviceQuery` fallback, 15 minutes' wait | 1.0.4 | **No log.** UEM accepted every step, but no attachment appeared for either device and the tool timed out. Both devices were Employee Owned; see [Windows devices](#windows-devices) |
| **Dec 22** | **Pipeline with console collection on UEM 27.01-beta, one Android 16 tablet with a work profile, run on Windows with PowerShell 7.6:** lookup by UDID (UEM had no serial number), console sign-in, empty baseline, request, `SyncDevice`, wait | 1.0.4 | The log was in the console at the second check, about 30 seconds after the first. **Saving it failed:** PowerShell had been started in another folder, and the tool used that one. Fixed in 1.0.5 |
| **Dec 22** | **`-DownloadOnly -CollectAttachments` for the same tablet, on Windows,** with a full path for `-OutputFolder` | 1.0.4 | **Worked: a 1,602.5 KB `com.airwatch.androidagent-multilog.zip`.** The REST API returned no log here either |
| **Dec 22** | **Both of those runs again with the same tablet, on macOS,** with the default output folder and PowerShell started in another folder, which is what broke 1.0.4. The pipeline had a baseline of 1 attachment | 1.0.5 | **Worked.** The download fetched the earlier ZIP. The pipeline ignored it and saved a new 470 KB ZIP at its second check, under a minute after the request |
| **Dec 22** | **The same pipeline on Windows with PowerShell 7.6,** with the default output folder, which had failed there with 1.0.4. The baseline was 2 attachments | 1.0.5 | **Worked: a new 453.6 KB ZIP,** saved at the second check. The two earlier ZIPs were ignored |
| Dec 23 | Full pipeline with console collection, default `Agent` source, **one of those Windows devices, still Employee Owned.** The tool ran on Windows | 1.0.5 | **No log.** The Hub's own log shows that the request arrived and could not be read |
| **Dec 23** | **The same Windows device, changed to Corporate - Dedicated:** a Hub log requested in the console, then `-DownloadOnly -CollectAttachments` | 1.0.5 | **Worked: a 44.8 MB `Hub` ZIP** |
| **Dec 23** | **Full pipeline with `-Source System`, two Windows devices,** both Corporate - Dedicated | 1.0.5 | **Worked on both:** ZIPs of 480 KB and 614 KB, about 1 and 2 minutes after the request |
| **Dec 23** | **Full pipeline with `-Source Additional`,** first Windows device | 1.0.5 | **Worked: a 37.5 KB ZIP,** about 3 minutes after the request |
| **Dec 23** | **Full pipeline with the default `Agent` source,** first Windows device: the request that had failed while it was Employee Owned | 1.0.5 | **Worked: a 10.4 MB `Hub` ZIP,** about 2.5 minutes after the request. A second run started 33 seconds later was told that a request was in progress, and saved the same ZIP |
| Dec 23 | Full pipeline with `-Source System`, **first Windows device, set back to Employee Owned** | 1.0.6 | **No log, as expected.** The tool showed its ownership warning and timed out after 5 minutes. The Hub reported the same failure as before |
| **Dec 23** | **Full pipeline with the default `Agent` source and `-FinishOnFirstLog`,** second Windows device, Corporate - Dedicated | 1.0.6 | **Worked: a 3.9 MB `Hub` ZIP,** about 2 minutes after the request, and no ownership warning |

The author also checked the console attachment pages on **UEM 26.04**.

### Windows devices

**A Windows device has to be corporate-owned before it returns a log.** Seen on UEM 27.01-beta with Hub 27.1, on virtual machines:

- The console's privacy settings offer *Request Device Log* for Corporate - Dedicated and Corporate - Shared Windows devices, not for Employee Owned ones. The command is also missing from an Employee Owned device's *More Actions* menu.
- The REST API does not say so. It answers `202`, and the request reaches the device. The Hub then logs `Failed to parse request for diagnostic` and `Command result: Failure`, and uploads nothing.
- After the ownership was changed to Corporate - Dedicated, the same request worked with no change to the tool. Set back to Employee Owned, the device failed again, with a source that had just worked.
- Employee Owned iOS, Android and macOS devices return logs normally.

Since 1.0.6 the tool warns about this before it sends the request.

### Also tested live with 1.0.0

Reported by the author. Dates and a breakdown by UEM release are not recorded here.

- Log ZIPs from **iOS/iPadOS, Android and macOS** devices.
- The tool run on **Windows** with PowerShell 7.
- Stopping a log capture (`-StopDeviceLog`).
- Downloading all previous logs (`-AllPreviousLogs`).
- Image and link attachments (`-IncludeImages`, `-IncludeLinks`).
- Signing in with a browser cookie (`-ConsoleCookie`).

## 2. Offline tests

`tests/WS1UEM-DeviceLogs.Tests.ps1` runs the real script, as a user would, against `tests/MockUemServer.ps1`: a small web server on your own machine that answers like the UEM REST API and console, with made-up data. No tenant, credential or device is needed, and nothing leaves the machine.

```powershell
Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser   # once
Invoke-Pester ./tests -Output Detailed                           # about a minute
```

GitHub runs the same tests on Windows, macOS and Linux for every push and pull request.

| Area | What is checked |
|---|---|
| Script | Parses; `-Help` works and shows the version in the changelog; every parameter is in the guide; every documented command uses real parameters |
| Privacy | No tenant number, private address, e-mail address or home folder in any text file |
| Validation | All missing settings reported together; conflicting or out-of-range switches refused before any call |
| Exit codes | `1`, `2`, `3` and `5` in the modes that return them |
| REST API | Lookups; the request body; one request per source; no level for Network; search v3 and the step down to v2; the `DeviceQuery` fallback; the warning for Employee Owned Windows devices; finding a source and decoding its bundle; stop; unknown release; one call only after a `401` |
| Console | Two-step sign-in with tokens; newest upload or all; images; every link; two files of one name; refused sign-in; pasted cookie |
| Pipeline | Baseline before the request; only new files; no file twice; timeout; manifest |
| Secrets | No password, API key, cookie or `Authorization` value on screen, in the logs, the manifest or the page dump; settings saved only after they worked; owner-only file |
| Wizard | Nothing sent when you decline; several devices in one run |
| Examples | Both scripts in `examples/` |

**What a mock cannot show:** it answers the way UEM was seen to answer. It cannot tell you that UEM still does.

The changes in **1.0.1** were found by these tests and by reading the code. Run against 1.0.0, the same suite fails on each of them. The live run of 1.0.1 used none of the fixed cases, so the fixes themselves are proven offline only; see the [changelog](../CHANGELOG.md). **1.0.2** to **1.0.4** change messages, the release list, the license text in the header, documents and packaging, not how logs are requested or collected. **1.0.5** fixes where files are saved; its two tests fail against 1.0.4. **1.0.6** adds the ownership warning; four of its tests fail against 1.0.5, and the warning was also seen live.

## 3. API definitions

Every REST endpoint the tool calls was looked up in the official collections of **2410, 2506, 2508, 2509, 2602 and 2604**. The result is the table in [API integrations](API-Integrations.md#api-versions-by-release). The collections are Omnissa's and are not part of this repository.

## To do

[Windows devices](#windows-devices) return logs once they are corporate-owned. Still to find out:

- [ ] Do the `Network` and `Security` sources work on Windows?
- [ ] Does *Corporate - Shared* work as well as *Corporate - Dedicated*?
- [ ] Is the result the same on a physical Windows PC, and on UEM releases other than 27.01-beta?
- [ ] Can a large Hub log folder stop the upload? A log of about 385 MB, sent from the Hub itself and not by this tool, was rejected as too large.

## Not proven live

These are built, and most are tested offline, but no run against a real tenant is on record:

- The individual fixes in 1.0.1, such as the check for a refused console sign-in.
- Any UEM release not listed as tested [above](#1-live-tests). (On 26.04 only the console pages were checked.)
- A log ZIP from a Linux **device**, and the Windows cases under [To do](#to-do).
- A REST download that returned data: `sources/…/logs` was always empty on the lab tenant.
- Waiting for late files past the first one (the default without `-FinishOnFirstLog`).
- An on-premises UEM, or a console host that does not follow the `cnNNNN` pattern (`-ConsoleUrl`).
- Running the tool on Linux against a real tenant. The offline tests do run there.

If you try one of these, an issue saying what happened, with your UEM release and device platform, is very welcome.

## A safe first test of your own

1. Use a test device that is online, and an admin account you can unlock.
2. Look, without changing anything:
   ```powershell
   ./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234 -DownloadOnly -CollectAttachments
   ```
   This proves the API sign-in, the lookup and the console sign-in. Finding no attachments is fine.
3. Then the full run:
   ```powershell
   ./WS1UEM-DeviceLogs.ps1 -Pipeline -Environment lab -SerialNumber ABC1234 -CollectAttachments -FinishOnFirstLog
   ```
4. If it stops with exit code `2`, fix the account first. Do not run it again until you have.
