% WS1UEM-DeviceLogs — Administrator Guide
% Requesting and downloading device logs from Omnissa Workspace ONE UEM
% Version 1.0.6 · Supports Workspace ONE UEM 2410 and newer

---

# Disclaimer — Unsupported — Use at Your Own Risk

> **This script is NOT provided, supported, endorsed, or warranted by Omnissa.**
> To download device logs it relies on **undocumented** Workspace ONE UEM
> *console* endpoints and on **Basic + API (`aw-tenant-code`)** authentication.
> These console paths are internal and undocumented — **a Workspace ONE UEM
> upgrade that changes them will break this tool.**
>
> **Copyright (c) 2026 Dean Flaming. Released under the MIT License** and provided
> "as is", without warranty of any kind: neither Omnissa nor the author is liable
> for any loss, damage, or other consequence of its use. Test it in a lab first,
> and do not run it if that risk is not acceptable to you.
>
> This notice is a warning, not an extra license condition. Every run prints a
> one-line version of it, and `-Help` shows it in full.

# Supportability, authentication, and upgrade fragility

**The device-log ZIPs are not available through any documented API.** Omnissa's
public REST API can *trigger* a device-log request and can return the logs
exposed at `…/sources/{sourceUuid}/logs`, but the Hub/System "Request Device Log"
bundles are stored as **console attachments** (Device > Attachments > Documents)
and are served only by the console web application. That creates two hard
constraints on the attachment (log-ZIP) features of this tool:

**1. Basic + API authentication only — no OAuth.** The console attachment
endpoints authenticate with an admin **session cookie**, obtained by logging into
the console with a username and password. OAuth 2.0 client credentials *cannot*
log into the console and therefore cannot obtain that cookie, so **OAuth is not
supported by this tool.** It uses the same Basic `-Username` / `-Password`
(already required for the `aw-tenant-code` REST calls) to log into the console.
If SSO or MFA blocks the console sign-in, a browser session cookie can be pasted
with `-ConsoleCookie` instead. It replaces only the console sign-in: the REST calls
still need the Basic account and the API key, so an administrator with only an SSO
account cannot use the tool.

**2. Undocumented, upgrade-fragile endpoints.** The list and download calls
(`/AirWatch/DeviceAttachments/ViewAttachments/{id}` and
`…/ShowDocumentAsync/{id}?entityId={id}`), the required
`X-Requested-With: XMLHttpRequest` header, and the two-step login form
(`/AirWatch/Login/Login/Login-User`) are all **internal console mechanics** — not
part of Omnissa's published API surface. A UEM **console upgrade can rename,
restructure, or remove any of them without notice**, at which point the
attachment (log-ZIP) features of this tool will stop working until the paths are
updated in the script. This is, by definition, unsupported and fragile.

The **documented REST features** (device lookup, request-device-log, sync, event
log, and `sources/logs`) are *not* affected by this fragility and continue to
work through normal UEM upgrades. If Omnissa ever publishes a supported API for
device-log attachments, the tool can switch to it — and OAuth would work again.

# Overview

`WS1UEM-DeviceLogs.ps1` is a single, cross-platform PowerShell 7 tool that
**requests device logs** from Omnissa Workspace ONE UEM, optionally **forces the
device to check in** so it uploads sooner, and **downloads** the returned log
bundles to a local folder.

It is designed around a few clear run modes so it fits both interactive
troubleshooting and fully-automated pipelines:

Started with **no arguments, the tool launches a guided wizard** (next section).
The five underlying modes it (and the command line) can run are:

| Mode | Switch | What it does | Waits? |
|------|--------|--------------|--------|
| **Request only** *(default action)* | `-RequestOnly` (implied) | Ask the device to upload its logs, then stop. | No |
| **Check & download** | `-DownloadOnly` | Download logs the device has already uploaded — a single pass over the REST API **and** the console log ZIPs. | No (single check) |
| **Download the log ZIPs** | `-CollectAttachments` | Pull the Hub/System log ZIPs straight from the console Attachments. | No |
| **Full pipeline** | `-Pipeline` | Request → sync → wait → download, unattended, in one run (REST + Attachments). | Yes |
| **Stop a capture** | `-StopDeviceLog` | Cancel an in-progress on-device log capture. Anything already uploaded stays downloadable. | No |

> **Why "Check & download" hits the console too.** The Hub/System *Request Device
> Log* bundles never appear in the documented REST API — they upload to the
> console's **Attachments → Documents**. So the wizard's *Check & download* (and
> the pipeline) log into the console and grab those ZIPs; a REST-only check would
> always come back empty. On the command line, add `-CollectAttachments` to
> `-DownloadOnly` for the same behavior.

Key properties:

* **No hard-coded tenants, hosts, or credentials.** Everything is supplied at
  runtime or stored in a per-environment answer file that is locked down on disk.
* **Every interaction is logged** to an activity log, with secrets masked.
* **Friendly, actionable errors** and strict validation of required / optional /
  conditionally-required settings.
* **Cross-platform:** runs on macOS, Windows, and Linux under PowerShell 7.1+.

---

# The guided wizard (the default)

Running the tool with **no arguments** (or `-Wizard`) starts an interactive
wizard that walks you through everything and **confirms before doing anything**:

1. **Mode** — Request logs; Check & download (REST **plus** the console log
   ZIPs); **Download the log ZIPs from the console** (Attachments); or
   **Pipeline** — the full request→wait flow that also grabs the console ZIPs
   (REST + Attachments); or **Stop an in-progress log capture**.
2. **Connection** — pick a saved profile, or enter connection details. When you
   enter the **console tenant number** (e.g. `CN0000` — the API URL is derived
   from it), admin username/password, and `aw-tenant-code` (Basic only; the
   password and API key are masked). You can save the details as a profile.
3. **Device(s)** — choose how to find the device (serial, UDID, IMEI, MAC, id,
   uuid, name, or user), then select **one or several** from the results
   (`0`, `0,2,3`, or `all`).
4. **Log options** (Request / Pipeline) — source, level, and capture duration.
5. **Attachment options** (console modes) — whether to also grab Images and
   Links; and, for *Download the log ZIPs* mode, **"Download ALL
   previously-uploaded logs, not just the newest?"** (default **No** — newest
   upload only).
6. **Sync / wait** — Request mode asks whether to push a sync now; Pipeline asks
   how many **minutes** to wait, and whether to **"Finish as soon as the first
   log downloads?"** (default **No** — wait the full time and catch any ZIPs
   that upload late).
7. **Review & confirm** — a summary is shown and **nothing is sent** until you
   answer *Proceed?*.

After a **Request** run the wizard prints, per device, the exact command to pull
the logs later, for example:

    pwsh ./WS1UEM-DeviceLogs.ps1 -Environment lab -DeviceId 123 -DownloadOnly -CollectAttachments

The wizard supports **multiple devices** in one run; each is processed in turn,
and a batch keeps going even if one device has nothing to download yet. For
automation, skip the wizard by passing an action and a device selector directly
(see the modes below).

# Requirements

* **PowerShell 7.1 or later** (`pwsh`); a currently supported release is best. Check
  with `pwsh -Version`. Windows PowerShell 5.1 does not work.
* **Run every command in this guide at a PowerShell 7 prompt.** On macOS and Linux
  type `pwsh` first, or put `pwsh` in front of a one-line command. In zsh or bash,
  `./WS1UEM-DeviceLogs.ps1` alone fails with a *syntax error*. A list,
  such as `-Source Agent,System`, works only at the PowerShell prompt.
* Network access to your Workspace ONE UEM REST API host
  (for example `https://asNNNN.awmdm.com`).
* A **Basic** API admin account (username + password) **plus** the tenant's
  `aw-tenant-code` (REST API key). **OAuth is not supported** — the device-log
  ZIP download requires an admin console login, which OAuth client credentials
  cannot perform.
* The identity needs permission to **read devices** and to send the
  **Request Device Log** and **Sync/Query** device commands. In the console this
  is a role with *Device Read*, *Device Commands*, and *Device Log* privileges.
* **Windows devices must be corporate-owned.** UEM accepts a log request for an
  **Employee Owned** Windows device, but no log arrives. Set the device to
  **Corporate - Dedicated** first: *More Actions > Edit Device* in the console.
  This also changes its privacy settings, allows a full device wipe, and can
  change the apps and profiles assigned by ownership, so check your own policy.
  The tool warns about such a device before it sends the request. This does not
  apply to iOS, Android and macOS devices.
* **Workspace ONE UEM 2410 or newer.** Every REST call the tool makes was
  checked against the official collections for **2410, 2506, 2508, 2509, 2602
  and 2604** — see the next section for the full matrix. The tool was
  also tested live on 26.07 and 26.10 (version 1.0.0) and on 27.01-beta (version
  1.0.1).

---

# Supported UEM releases and API versions

Every endpoint this tool calls was verified against the official Workspace ONE
UEM REST collections for **2410, 2506, 2508, 2509, 2602 and 2604**. The result
is reassuringly boring: **all of them are version 1 in every release**, except
device search, which offers v1/v2/v3 everywhere.

Paths below are relative to **`/API/mdm/devices`** — so `/search` means
`/API/mdm/devices/search`. A dot (•) marks the endpoint as present at the listed
version in that release.

| Endpoint (under `/API/mdm/devices`) | Method | Version(s) | 2410 | 2506 | 2508 | 2509 | 2602 | 2604 |
|:---------------------------------|:-------|:----------|:---:|:---:|:---:|:---:|:---:|:---:|
| `?searchby=&id=` (device lookup) | GET | v1 | • | • | • | • | • | • |
| `/search` | GET | **v3→v2→v1** | • | • | • | • | • | • |
| `/commands/requestdevicelog` | POST | v1 | • | • | • | • | • | • |
| `/commands/stopdevicelog` | POST | v1 | • | • | • | • | • | • |
| `/{id}/commands` | POST | v1 | • | • | • | • | • | • |
| `/{id}/eventlog` | GET | v1 | • | • | • | • | • | • |
| `/{uuid}/sources/{sourceUuid}/logs` | GET | v1 | • | • | • | • | • | • |

## How the tool handles versions

* **Detection.** At connect it reads `GET /system/info` (v1, present in all
  releases), derives the release tag (`26.4.0.3` → `2604`), logs it, and records
  it in the audit trail.
* **Negotiation.** Endpoints with more than one version are tried
  **most-preferred first** and step down if the tenant rejects the version
  (HTTP 406/415, or a 400 naming the version). The winning version is cached, so
  negotiation costs at most one extra call per endpoint per run.
* **Unknown releases — warn and proceed.** A release outside the matrix is
  logged with a warning and the run continues on v1/v3. On 2607, 2610
  and 2701 (beta), where the tool was tested live, it logs a note instead. Newer tenants keep
  working; anything older than 2410 warns that the endpoints may not exist.
* **Overrides.** `-UemVersion 2604` pins the release instead of detecting it;
  `-NoVersionCheck` skips the `/system/info` probe entirely.

## Deliberate exclusions (and why)

* **Device commands v2/v3** exist (`POST /mdm/devices/{deviceUuid}/commands/{commandName}`)
  but support only `Lock`, `DeviceWipe`, `logout-user`, `SyncSensors`,
  `SetRecoveryLock`, `CustomMdmCommand`… — **not `SyncDevice` or `DeviceQuery`**.
  Device check-in therefore stays on **commands v1** in every release.
* **Device search v4** (POST) exists **only in 2410** and was removed in 2506+,
  so it is not used.
* **`friendly_name` (search v3)** is documented as a server-side name filter,
  but on a live tenant it returned **zero rows** for both a substring and
  the device's exact full name, while the same query without it returned every
  device. Sending it would silently break name lookups, so the tool applies the
  name match **client-side** (which also preserves "contains" semantics that
  `friendly_name` does not offer). If a later release fixes it, one commented
  line in `Search-Devices` re-enables it.
* **No release adds an API that returns the log ZIPs.** A sweep of every
  `*log*` endpoint across all six collections found only
  `sources/{sourceUuid}/logs` — which does not carry the Hub/System bundles.
  That is why the console-attachment path remains necessary.

> **Console endpoints are not covered by this matrix.** The attachment
> download uses undocumented console routes found by watching the
> console in a browser. They are not in any REST collection and can change in any upgrade; they
> can only be corrected as breakage is found on other versions.

## Payload shape differences

Search v1/v2 return **PascalCase** properties (`DeviceFriendlyName`,
`SerialNumber`); search v3 returns **snake_case** (`device_friendly_name`) and a
different platform spelling (`APPLE_OS_X` vs `AppleOsX`). Every device field the
tool reads probes **both spellings**, and if the negotiated version returns a
payload it cannot read, it automatically retries on v1 rather than reporting
"no devices."

---

# First-time setup (answer file)

Run the interactive setup to build a reusable, per-environment answer file:

```
./WS1UEM-DeviceLogs.ps1 -Setup -Environment lab
```

You will be prompted for:

* **Environment name** — the profile name (here, `lab`).
* **Console tenant number** — e.g. `CN0000`. The REST **API URL** is derived
  from it by swapping `CN` → `as` (`CN0000` → `https://as0000.awmdm.com`); the
  console host stays `cn0000` for the log-ZIP download. (You can still pass a full
  `-ApiUrl` on the command line if you prefer.)
* **Credentials** (Basic) — API admin **username**, **password**, and the
  `aw-tenant-code` (API key). The **password and API key are masked on entry**;
  the username is shown. The same admin is reused to log into the console for the
  log-ZIP download, so it must be a Basic (non-SSO) console login.
* **Default output folder** and default log **source** / **level**.

The answer file is written to `~/.ws1uemlogs/<environment>.json` and locked to
your account (`chmod 600` on macOS/Linux; owner-only ACL on Windows).

> **Where secrets live.** Per design, secrets are stored **in the answer file in
> plain text**, with the file permissions locked down. They are **never** echoed
> to the console and are **always masked** in the activity log. Treat the answer
> file like any other credential file. If you prefer not to persist secrets, omit
> them from the file and pass them as parameters (or environment) at run time.

You can also skip `-Setup` entirely and pass connection settings as switches,
adding `-SaveConfig` to persist them:

```
./WS1UEM-DeviceLogs.ps1 -Environment lab -ApiUrl https://asNNNN.awmdm.com `
    -Username api_admin -Password '***' -TenantCode '***' `
    -SerialNumber ABC1234 -SaveConfig
```

---

# The run modes in detail

These are the non-interactive modes (the wizard drives the same ones). Choose
**at most one** action per run. If you pass a device selector but no action, the
tool defaults to **Request only**; with no arguments at all it launches the
wizard instead.

## Request only — the default

```
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234
```

The tool resolves the device, sends a **Request Device Log** command for each
requested source, and **stops**. It does **not** wait or download. This is the
right default because the device may take time to capture and upload its logs;
you don't want an interactive command to block.

Add `-Sync` to also force a check-in so the device processes the request sooner.

When it finishes it prints the exact command to collect the logs later, e.g.:

```
pwsh ./WS1UEM-DeviceLogs.ps1 -Environment lab -DeviceId 123 -DownloadOnly -CollectAttachments
```

## Check & download

```
./WS1UEM-DeviceLogs.ps1 -Environment lab -Udid ABC123 -DownloadOnly -CollectAttachments
```

The tool does **not** request anything. It checks UEM for logs this device has
**already uploaded** and downloads any that are available, in a **single pass**.
If nothing is available yet, it tells you so and suggests requesting first or
using `-Pipeline`. Run it again later if the device hasn't uploaded yet.

Add `-Sync` to nudge the device to check in before the download attempt.

**Pulling the console log ZIPs here, too.** Because the Hub/System bundles only
ever land in the console, the wizard's *Check & download* mode **automatically**
logs into the console and downloads those ZIPs (a REST-only check would find
nothing). On the command line this is opt-in: add `-CollectAttachments` to
`-DownloadOnly`.

By default it grabs only the **newest upload** — the most recent batch of ZIPs —
so you don't re-download the device's entire history every time. Pass
`-AllPreviousLogs` to download **every** log ZIP the console is holding. In the
wizard, *Check & download* and *Download the log ZIPs from the console* both ask
**"Download ALL previously-uploaded logs, not just the newest?"** (default
**No**).

```
# Newest upload only (default)
./WS1UEM-DeviceLogs.ps1 -Environment lab -Udid ABC123 `
    -DownloadOnly -CollectAttachments
# Everything the console still holds
./WS1UEM-DeviceLogs.ps1 -Environment lab -Udid ABC123 `
    -DownloadOnly -CollectAttachments -AllPreviousLogs
```

## Full pipeline — request, sync, wait, download

```
./WS1UEM-DeviceLogs.ps1 -Pipeline -Environment lab -Udid ABC123 `
    -AllSources -TimeoutSeconds 1200
```

`-Pipeline` runs the **entire flow unattended**:

1. **Request** a device log for each source.
2. **Sync** the device (automatic in pipeline mode) so it checks in.
3. **Wait**, polling every `-WaitSeconds`, until logs appear or `-TimeoutSeconds`
   elapses.
4. **Download** the logs and write a manifest.

**Pipeline is "REST + Attachments."** When you choose Pipeline in the wizard (or
add `-CollectAttachments` on the command line), a single run covers both the
documented REST path *and* the undocumented console path. The wizard turns on
`-CollectAttachments` for you; on the command line, Pipeline is REST-only unless
you add that switch (plus, optionally, `-IncludeImages` / `-IncludeLinks`):

```
./WS1UEM-DeviceLogs.ps1 -Pipeline -CollectAttachments -Environment lab `
    -Udid ABC123 -AllSources -TimeoutSeconds 1200
```

Two things make the pipeline's attachment collection reliable:

- **Only *this run's* logs.** Before requesting, the pipeline records the console
  attachments the device **already** had. During the wait it downloads only the
  **new** ZIPs that appear afterward, so previously-uploaded logs are never
  re-pulled.
- **It catches late uploads.** The Hub/System ZIPs can appear within seconds —
  or trickle in a minute or two later, sometimes one after another. By default
  the pipeline keeps polling the console until `-TimeoutSeconds`, downloading each
  ZIP the moment it lands (you'll see a `Saved …` line per file). If you'd rather
  stop as soon as the **first** ZIP downloads, add **`-FinishOnFirstLog`** (the
  wizard asks *"Finish as soon as the first log downloads?"*, default **No**).

Because the ZIPs land in the console rather than the REST API, the pipeline no
longer treats a quiet REST endpoint as a failure — it watches the console
directly and, if `-TimeoutSeconds` elapses with nothing new, reports a timeout
without aborting the run.

Pipeline mode never prompts and returns a **non-zero exit code on failure**, so
it is safe to call from schedulers and CI. Because it waits, it **requires sane
timing values** — see *Pipeline timing* below.

## Stop an in-progress capture

```
./WS1UEM-DeviceLogs.ps1 -StopDeviceLog -Environment lab -SerialNumber ABC1234
```

`-StopDeviceLog` sends `POST /mdm/devices/commands/stopdevicelog` (v1 in every
supported release) to **cancel a capture that is still running on the device**.
This is useful when a log was requested with a long `-Duration` (up to 720
minutes) but the logs you needed have already arrived — the device stops
capturing instead of running out the clock.

It does **not** delete anything: whatever the device already uploaded stays in
the console and can still be downloaded with
`-DownloadOnly -CollectAttachments`. In the wizard this
is mode **5 — Stop an in-progress log capture**, and it skips the log-option,
sync, and wait prompts because none of them apply.

---

# Changing stored settings (including a rotated password)

The saved profile lives at `~/.ws1uemlogs/<env>.json` (`chmod 600`). There are two
ways to change what is in it.

## Preferred: `-Setup` (no network calls, no action performed)

```
./WS1UEM-DeviceLogs.ps1 -Setup -Environment lab
```

Every prompt shows the current value as a default — **press Enter to keep it**
and retype only what changed. The password and `aw-tenant-code` are masked on
entry, and leaving either blank keeps the stored value:

| Prompt | Action |
|:---|:---|
| `Console tenant number [CN####]` | Enter to keep |
| `Default output folder [./DeviceLogs]` | Enter to keep |
| `API admin username [...]` | Enter to keep |
| `API admin password [press Enter to keep existing]` | type the new password |
| `aw-tenant-code (API key) [press Enter to keep existing]` | Enter to keep |
| `Default log source` / `Default log level` | Enter to keep |

Because `-Setup` makes **no API calls**, it cannot cost you a failed login — which
matters when an admin account is already locked out.

## Alternative: `-PromptPassword` with `-SaveConfig`

```
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234 `
    -DownloadOnly -PromptPassword -SaveConfig
```

`-PromptPassword` asks for the password interactively (masked), so it never
appears on the command line or in shell history. `-SaveConfig` then stores it —
but **only after the connection and a real device lookup have succeeded**, so a
wrong or expired password can never be persisted and replayed on the next run.

Two things to know about this route:

* **`-Password` takes a value.** Passing it bare (`-Password -SaveConfig`) is a
  PowerShell binding error — *"Missing an argument for parameter 'Password'"*.
  Use `-PromptPassword` when you want to be asked.
* **`-SaveConfig` always accompanies a real run.** With no action switch it
  defaults to *Request only* and will queue a device-log request as a side
  effect. Use `-Setup` when you only want to change settings.

`-PromptPassword` requires an interactive terminal and fails cleanly with a clear
message if stdin is redirected.

---

# Selecting the device

Provide exactly one selector. Exact-identifier lookups are a single, precise API
call; name-style lookups search and filter.

| Switch | Match type | Notes |
|--------|-----------|-------|
| `-SerialNumber <sn>` | exact | Single-device lookup by serial. If the console shows **Not Reported** (usual for an Android work profile), use `-Udid` or `-DeviceId`. |
| `-Udid <udid>` | exact | Single-device lookup by UDID. |
| `-Imei <imei>` | exact | Single-device lookup by IMEI. |
| `-MacAddress <mac>` | exact | Single-device lookup by Wi-Fi MAC. |
| `-DeviceId <id>` | exact | Numeric UEM device id. |
| `-DeviceUuid <uuid>` | exact | Lookup by device uuid. If the lookup finds nothing the run continues on the uuid alone, and then needs `-SourceUuid` to download. |
| `-AssetNumber <a>` | client-side | Matched against the device's asset number. |
| `-DeviceName <name>` | client-side | Contains-match on the device **friendly name**. |
| `-CommonName <name>` | client-side | Contains-match on the device **reported / host names**. |
| `-User <username>` | list | Lists the user's enrolled devices; pick one interactively, or narrow to a unique match for pipelines. |

**Ambiguity handling.** If a selector matches multiple devices:

* **Interactive** modes print a numbered list and let you choose.
* **Pipeline** mode refuses to guess and exits with a device error — narrow the
  selection with an exact identifier such as `-SerialNumber`, `-Udid`, or
  `-DeviceUuid`.

> **Note on `-User`.** Listing a user's devices is a list operation. To request
> or download in an unattended pipeline, combine it with a unique selector or use
> `-DeviceId` / `-DeviceUuid`.

---

# Log request options

| Switch | Values | Default | Notes |
|--------|--------|---------|-------|
| `-Source <list>` | `Agent`, `System`, `Network`, `Security`, `Additional` | `Agent` | One or more sources. `Agent` = Hub logs. |
| `-AllSources` | — | — | Request **every** source type. Mutually exclusive with `-Source`. |
| `-Level <level>` | `Verbose`, `Debug`, `Information`, `Warning`, `Error` | `Debug` | Ignored for the `Network` source. |
| `-Duration <minutes>` | `1`–`720` | `5` | **Required by the API.** The on-device capture window. Larger values capture more but delay the upload. |
| `-SourceUuid <uuid>` | — | — | Advanced: skip source discovery and pull logs directly from this source uuid. |

Sensible defaults mean a bare request (`-Source` omitted) collects **Agent (Hub)
logs at Debug level with a 5-minute capture window** — override any of these with
the switches above.

---

# Forcing a sync / check-in

`-Sync` makes the device check in so it processes the pending log job and uploads
sooner. The tool is platform-aware:

* It first tries **SyncDevice** (the Hub sync, supported on Apple and Android).
* If the platform doesn't support it (e.g. Windows returns *"not supported for
  device type"*), it automatically falls back to **DeviceQuery**, which triggers
  a check-in across platforms.

`-Sync` is **optional** in Request-only and Download modes, and **automatic** in
`-Pipeline`.

---

# Pipeline timing — waits and timeouts

Only `-Pipeline` waits for logs. Two switches control the wait, both with
**recommended defaults**:

| Switch | Default (recommended) | Meaning |
|--------|----------------------|---------|
| `-WaitSeconds <n>` | `30` | Seconds between poll attempts. |
| `-TimeoutSeconds <n>` | `900` (15 minutes) | Give up waiting after this many seconds. |

**Why uploads can be slow.** Requesting a device log does not return the log
immediately. The device must receive the command at its next check-in, **capture**
logs for the `-Duration` window, then **upload** the bundle. Depending on the
platform, check-in cadence, and network, this can take from under a minute to
many minutes.

Practical guidance:

* Keep `-Duration` small (the default `5`) so capture completes quickly.
* For mobile devices or fleets with long check-in intervals, **increase
  `-TimeoutSeconds`** (e.g. `1200`–`1800`).
* If a pipeline times out, the logs are usually still coming — re-run later with
  `-DownloadOnly -CollectAttachments` to collect them without re-requesting.

Validation enforces that `-WaitSeconds` and `-TimeoutSeconds` are positive and
that the timeout is greater than or equal to the poll interval.

---

# Output, manifest, and logging

## Output folder

`-OutputFolder <dir>` sets the base output directory (default `./DeviceLogs`, or
the value stored in the answer file). Each run creates a **per-device, per-run
subfolder**, for example:

```
DeviceLogs/
  Test_Mac_01_20260131-224501/
    Hub_Complete_Report-2026-01-31_22-50-12.zip   ← downloaded log bundle(s)
    manifest.json                                 ← what was requested / downloaded
  activity_20260131-224501.log                    ← activity log for the run
  audit.log                                       ← audit trail, appended every run
```

Downloaded bundles are decoded from the API's Base64 payload and given a sensible
extension based on their content (`.zip`, `.gz`, or `.log`).

## Manifest

Every run writes `manifest.json` recording the action, the target device, the
request parameters (sources, level, duration, whether a sync was sent), and the
list of files written (with sizes and source uuids).

Two attachments that share a file name are both kept: the second is saved with
`_2` before its extension.

## Activity log

`-LogFile <path>` sets the activity-log path (default
`<OutputFolder>/activity_<timestamp>.log`). Every API interaction and step is
recorded. **Secrets — the password, the `aw-tenant-code` (API key), and any
session cookie — are always masked** (`********`) in both the console and the
file. Use `-Quiet` to suppress informational console output; the file log is
still written.

## Audit trail

Alongside the activity log, an **`audit.log`** is appended in the output folder
(the user-defined `-OutputFolder`, or the default `./DeviceLogs`). It is a
security / compliance record of *what was run and chosen* — not the HTTP traffic:

* the **invocation switches** (e.g. `-CollectAttachments -SerialNumber … -DownloadOnly`);
* every **console / wizard selection** — mode, connection, device(s), attachment
  options, sync / wait, and the *Proceed?* decision;
* console operations — login (username + host), the attachment listing, and each
  download.

Security items are **masked**: the **password**, the **`aw-tenant-code` (API
key)**, and any **session cookie** are written as `********`. The **username is
kept** (so you can see *who* connected), and so are device names, ids and the
local account name. Remove those before you share a log publicly. Example:

```
2026-01-31 22:45:01  INVOKED by jsmith | cwd=/opt/ws1 | args: -DownloadOnly
  -Environment lab -Password ******** -SerialNumber ABC1234 -TenantCode ********
  -Username api_admin
```

---

# Full parameter reference

| Parameter | Type | Applies to | Default | Description |
|-----------|------|-----------|---------|-------------|
| `-Help` | switch | — | — | Show colorized help and exit. |
| `-Wizard` | switch | — | *(default)* | Guided interactive run; also what runs with no arguments. |
| `-Setup` | switch | — | — | Build/update an answer file interactively. |
| `-RequestOnly` | switch | action | *(default)* | Request logs, then stop. |
| `-DownloadOnly` | switch | action | — | Download already-uploaded logs (single check). |
| `-Pipeline` | switch | action | — | Request → sync → wait → download, unattended. |
| `-Environment <name>` | string | connection | `default` | Answer-file profile name. |
| `-ConfigFile <path>` | string | connection | — | Explicit answer-file path (overrides `-Environment`). |
| `-ApiUrl <url>` | string | connection | — | UEM REST host. Required unless in the answer file. |
| `-Username <user>` | string | Basic | — | **Required for Basic.** |
| `-Password <pass>` | string | Basic | — | **Required for Basic.** |
| `-TenantCode <code>` | string | Basic | — | **Required for Basic** (`aw-tenant-code`). |
| `-PromptPassword` | switch | connection | — | Ask for the admin password interactively (masked) instead of passing it on the command line. |
| `-SaveConfig` | switch | connection | — | Persist supplied settings to the answer file — written only **after** the connection and a device lookup succeed. |
| `-SerialNumber` / `-Udid` / `-Imei` / `-MacAddress` / `-DeviceId` / `-DeviceUuid` / `-AssetNumber` / `-DeviceName` / `-CommonName` / `-User` | string | selection | — | Device selectors (choose one). |
| `-Source <list>` | string[] | request | `Agent` | Log source(s). |
| `-AllSources` | switch | request | — | Request all sources. |
| `-Level <level>` | string | request | `Debug` | Log level. |
| `-Duration <min>` | int | request | `5` | Capture window, 1–720. |
| `-SourceUuid <uuid>` | string | download | — | Pull from a specific source uuid. |
| `-Sync` | switch | behaviour | — | Force a device check-in. |
| `-OutputFolder <dir>` | string | output | `./DeviceLogs` | Base output directory. |
| `-LogFile <path>` | string | output | auto | Activity-log path. |
| `-Quiet` | switch | output | — | Suppress informational console output. |
| `-WaitSeconds <n>` | int | pipeline | `30` | Poll interval. |
| `-TimeoutSeconds <n>` | int | pipeline | `900` | Max wait. |
| `-Force` | switch | behaviour | — | Skip confirmations (implied by `-Pipeline`). |
| `-CollectAttachments` | switch | action | — | Download the device's console Attachments — the log ZIPs. |
| `-IncludeImages` | switch | attachments | — | Also download image attachments. |
| `-IncludeLinks` | switch | attachments | — | Also record link attachments (URLs) to `links.json`. |
| `-AllPreviousLogs` | switch | attachments | — | With `-DownloadOnly`/`-CollectAttachments`: download **every** log ZIP the console holds. Default grabs only the newest upload. |
| `-FinishOnFirstLog` | switch | pipeline | — | With `-Pipeline`: stop once the first new ZIP downloads. Default waits the full timeout and keeps collecting late uploads. |
| `-DumpAttachmentHtml` | switch | debug | — | Save the raw console attachment-list HTML next to the logs (helps tune newest-upload detection). |
| `-StopDeviceLog` | switch | action | — | Cancel an in-progress on-device log capture. |
| `-UemVersion <rel>` | string | version | auto | Pin the UEM release (e.g. `2604`, `26.04`) instead of detecting it. |
| `-NoVersionCheck` | switch | version | — | Skip the `/system/info` release probe. |
| `-ConsoleUrl <url>` | string | attachments | derived | Console host (`cnNNNN`); derived from `-ApiUrl` if omitted. |
| `-ConsoleUser <u>` | string | attachments | =`-Username` | Console admin username. |
| `-ConsolePassword <p>` | string | attachments | =`-Password` | Console admin password. |
| `-ConsoleCookie <c>` | string | attachments | — | Session cookie for the console sign-in, for example when SSO/MFA blocks it. The REST API still needs the Basic account and API key. |

---

# Validation rules

The tool validates before doing any work and reports **all** problems at once
with a friendly message:

* `-ApiUrl`, `-Username`, `-Password`, and `-TenantCode` are always required
  (from switches or the answer file).
* `-CollectAttachments` needs a console URL (derived from `-ApiUrl`) and console
  credentials — the Basic `-Username`/`-Password`, or `-ConsoleUser`/`-ConsolePassword`,
  or a `-ConsoleCookie`.
* A **device selector** is required.
* `-AllSources` and `-Source` cannot be combined.
* `-Duration` must be **1–720**.
* At most one action (`-RequestOnly`, `-DownloadOnly`, `-Pipeline`, `-StopDeviceLog`).
* In `-Pipeline`: `-WaitSeconds`/`-TimeoutSeconds` must be positive and the
  timeout must be ≥ the poll interval; `-User` alone is rejected as ambiguous.

---

# Exit codes

Every mode ends with one of these codes (since 1.0.1; in 1.0.0 only `-Pipeline`
returned anything but 0).

| Code | Meaning |
|------|---------|
| `0` | Success. |
| `1` | Usage or validation error, or an unexpected error. |
| `2` | Authentication or connection failure, on the REST API or the console. |
| `3` | Device not found or ambiguous, or the selection was cancelled. |
| `4` | Log request rejected. |
| `5` | `-Pipeline` timed out, or `-DownloadOnly` found nothing uploaded yet. |
| `6` | Reserved; not returned by this version. |

`-DownloadOnly` and `-CollectAttachments` **with** console collection return `0`
when the console simply holds no attachments; the run warns, and `manifest.json`
lists no files. **Treat code `2` as "stop":** do not retry automatically, because
repeated failed logins can lock the admin account.

---

# Examples

```
# First-time setup of a reusable profile
./WS1UEM-DeviceLogs.ps1 -Setup -Environment lab

# DEFAULT — request logs from a device (collect later)
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234

# Request a longer System-log capture and force a sync
./WS1UEM-DeviceLogs.ps1 -Environment lab -Udid ABC123 `
    -Source System -Level Verbose -Duration 15 -Sync

# Later — check UEM and download whatever has uploaded
./WS1UEM-DeviceLogs.ps1 -Environment lab -Udid ABC123 -DownloadOnly -CollectAttachments

# List a user's devices and choose one to request from
./WS1UEM-DeviceLogs.ps1 -Environment lab -User jsmith

# Unattended end-to-end: request, sync, wait, download all sources
./WS1UEM-DeviceLogs.ps1 -Pipeline -Environment lab -DeviceUuid <uuid> `
    -AllSources -TimeoutSeconds 1200

# Download the actual Hub/System log ZIPs from the console (Attachments)
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234 `
    -CollectAttachments -IncludeImages

# Stop a capture that is still running on the device
./WS1UEM-DeviceLogs.ps1 -StopDeviceLog -Environment lab -SerialNumber ABC1234

# Rotate the stored password without putting it in shell history
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234 `
    -DownloadOnly -PromptPassword -SaveConfig

# Change stored settings only, with no API calls and no action performed
./WS1UEM-DeviceLogs.ps1 -Setup -Environment lab

# Pin the release instead of detecting it (skips /system/info)
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234 -UemVersion 2604
```

---

# How log retrieval works (under the hood)

Workspace ONE UEM does not expose a "list log sources" endpoint. Instead:

1. **Request** — `POST /API/mdm/devices/commands/requestdevicelog` queues the job
   (HTTP 202). The console records a `RequestLogRequested` event; when the device
   accepts it, a `RequestLogConfirmed` event follows.
2. **Discover** — the tool reads the device **event log**
   (`/API/mdm/devices/{id}/eventlog`) and collects the UUIDs of the log-related
   entries. These are the candidate **source** identifiers.
3. **Retrieve** — for each candidate,
   `GET /API/mdm/devices/{deviceUuid}/sources/{sourceUuid}/logs` returns the log
   entries. Each entry's `log_data` is the Base64-encoded bundle, which the tool
   decodes and writes to disk.

This is why the tool polls (in pipeline mode) and why `-DownloadOnly` can be run
repeatedly until the device's upload lands. **Note:** this documented path does
*not* return the Hub/System "Request Device Log" ZIPs — those use the console
(next section).

---

# Downloading the actual log ZIPs (console Attachments)

The documented REST API above (`sources/{sourceUuid}/logs`) does **not** contain
the Hub/System *Request Device Log* bundles. Those land in the console under
**Device > Attachments > Documents** as ZIP files (e.g. `Hub_Complete_Report-….zip`)
and are only reachable through the console web app. `-CollectAttachments` handles it:

1. **Log into the console** (`cnNNNN.awmdm.com`, derived from the `asNNNN` API
   host) with the Basic admin username/password — a two-step form login that
   yields a session cookie. *(OAuth can't do this, which is why the tool is
   Basic-only. If SSO or MFA blocks this step, paste a browser session
   cookie via `-ConsoleCookie`; the REST calls still need the Basic account.)*
2. **List** the device's attachments —
   `GET /AirWatch/DeviceAttachments/ViewAttachments/{deviceId}`
   (header `X-Requested-With: XMLHttpRequest`).
3. **Download** each —
   `GET /AirWatch/DeviceAttachments/ShowDocumentAsync/{attId}?entityId={deviceId}`
   → the ZIP, saved to the per-device output folder.

Switches: `-CollectAttachments` (Documents / the log ZIPs), `-IncludeImages`
(image attachments), `-IncludeLinks` (records link URLs to `links.json`).

**How much gets downloaded:**

- **`-DownloadOnly` / `-CollectAttachments`** grab the **newest upload only** by
  default. The tool reads each document's filename timestamp
  (`…-2026-01-31_22-50-12.zip`) from the attachment list and keeps just the most
  recent batch, so old logs aren't re-pulled. `-AllPreviousLogs` downloads every
  ZIP the console holds. *(If the console page doesn't expose readable
  timestamps, the tool falls back to the single most-recent document and warns;
  run once with `-DumpAttachmentHtml` to capture the raw list for tuning.)*
- **`-Pipeline`** ignores what was already there — it baselines the existing
  attachments **before** requesting and downloads only the **new** ZIPs from that
  run, polling until `-TimeoutSeconds` so late uploads are caught (or stopping at
  the first with `-FinishOnFirstLog`).

> **These are undocumented, internal console endpoints.** They work today but are
> not in Omnissa's public API reference and could change without notice. The only
> *documented* device-log API (`sources/logs`) does not return these ZIPs.

---

# Troubleshooting

| Symptom | Likely cause / fix |
|---------|--------------------|
| *"A device selector is required."* | Add `-SerialNumber`, `-Udid`, `-User`, `-DeviceUuid`, etc. |
| *"-Duration must be between 1 and 720 minutes."* | The API enforces this range; pick a value in `1`–`720`. |
| Sync logs *"not supported for device type: WinRT"* | Expected — the tool automatically falls back to `DeviceQuery`. No action needed. |
| Pipeline *"Timed out …"* / *"Wait found no new logs …"* | The device didn't upload within the window. Increase `-TimeoutSeconds`, ensure the device is online, or re-run later with `-DownloadOnly -CollectAttachments`. With `-CollectAttachments`, the pipeline keeps watching the console until the timeout — raise it if uploads are slow. |
| *"… is an Employee Owned Windows device"*, or a Windows device never returns a log | UEM accepts the request, but an Employee Owned Windows device uploads nothing. Change its ownership to **Corporate - Dedicated** (*More Actions > Edit Device*), then request the log again. See [Requirements](#requirements) for what else that changes. |
| `-DownloadOnly` *"No logs are available for this device yet."* | Add `-CollectAttachments`. If you did, request logs first (default mode), give the device time to check in, then retry. |
| HTTP 401 / *"Authentication rejected"* | The tenant rejected the credential. The tool now **stops on the first 401** and prints UEM's own `errorCode`/`message`. `errorCode 1005` = wrong password, **expired password**, or a **locked-out admin account**; `errorCode 1003` = the `Authorization` header was missing/malformed. Fix the account in **Accounts > Administrators**, then re-run `-Setup -Environment <env>` to store the new password. |
| Account keeps re-locking | Every authenticated call is a login attempt. Do **not** re-run the tool while the account is locked — unlock (or wait out the lockout window) first, then run once. |
| HTTP 403 | Authentication succeeded but the API role lacks Device / Device-Command / Device-Log privileges. |
| *"UEM … is newer than the verified matrix"* | Informational. The tenant is newer than 2604 and is not 2607, 2610 or 2701 (beta), where the tool was tested live; the endpoints used are stable v1/v3 APIs and the run continues. Pin with `-UemVersion` or silence the probe with `-NoVersionCheck`. |
| *"Could not read /system/info"* | The API role cannot read system info. Harmless — the tool falls back to its default API versions. |
| *"device search: tenant rejected v3; using API v1"* | Normal negotiation on a tenant that does not accept search v3. No action needed. |
| *"The console sent the request back to its login page"* / *"session expired"* | The console did not accept the login, or the admin uses SSO/MFA. Use a Basic (non-SSO) admin, or paste a fresh `-ConsoleCookie`. Exit code `2`. |
| Windows: *"cannot be loaded … not digitally signed"* | The downloaded file is still marked as coming from the internet. Run `Unblock-File` on the ZIP before you extract it, or on the script. |
| `-CollectAttachments` *"needs console credentials"* | No password available. Provide `-ConsoleUser`/`-ConsolePassword` or `-ConsoleCookie`. |

---

# Security notes

* **No credentials, tenant codes, or hostnames are hard-coded** in the script.
  All are supplied at runtime or via the answer file.
* The answer file stores secrets in plain text but is **locked to your account**
  on disk (on macOS and Linux before the secrets are written to it). Protect it accordingly, or supply secrets as parameters instead.
* Secrets are **never printed** and are **always masked** in the activity log.
* Downloaded device logs may themselves contain sensitive information — store the
  output folder securely and clean it up when finished.
* A password given as `-Password` can end up in shell history and, when the tool is
  started as a new `pwsh` process, in the process list. Prefer a saved profile or
  `-PromptPassword`.
* Use a dedicated admin account with the smallest role that works, not a personal
  or full administrator account.

---

# License and support

`WS1UEM-DeviceLogs.ps1` is released under the **MIT License**, Copyright (c) 2026
Dean Flaming. It is an independent community tool and not an Omnissa product. Do
not contact Omnissa support about it; use the project's GitHub issues page, and
never put a password, API key, cookie or real device log in an issue.

Omnissa and Workspace ONE are trademarks of Omnissa, LLC. They are used here only
to say which product the tool works with.
