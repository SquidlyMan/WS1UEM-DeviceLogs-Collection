# API integrations

Every call `WS1UEM-DeviceLogs.ps1` makes, why it makes it, what it sends and how it reads the answer. All names, ids and values below are made up.

There are two integrations, on two different hosts, with two kinds of sign-in:

| | REST API | Console |
|---|---|---|
| Host | `https://asNNNN.awmdm.com/API` | `https://cnNNNN.awmdm.com/AirWatch` |
| Sign-in | Basic authentication plus the `aw-tenant-code` header, on every call | A session cookie from the console's login form |
| Published by Omnissa | Yes | **No. Undocumented, and a UEM upgrade can change it** |
| Used for | Finding the device, requesting the log, check-in, event log, `sources/…/logs` | Listing and downloading the Hub/System log ZIPs |

**Why both are needed.** The REST API can ask a device for its logs, but it does not hand back the Hub/System bundles. They arrive as ZIP files under *Device > Attachments > Documents* in the console. No endpoint in the REST collections of the six releases checked lists or downloads those attachments.

For the same calls as a short script, see [`examples/Minimal-ApiWalkthrough.ps1`](../examples/Minimal-ApiWalkthrough.ps1).

## Contents

- [REST API: common rules](#rest-api-common-rules)
- [REST API: endpoints](#rest-api-endpoints)
- [Console: endpoints](#console-endpoints)
- [API versions by release](#api-versions-by-release)
- [Behaviour worth knowing](#behaviour-worth-knowing)
- [Where it is in the code](#where-it-is-in-the-code)

## REST API: common rules

Headers on every call:

```http
Authorization: Basic <base64 of username:password>
aw-tenant-code: <REST API key>
Accept: application/json;version=1
```

- **The API version is in the `Accept` header**, and in `Content-Type` when there is a body. It is not in the path.
- **An empty POST needs `Content-Length: 0`.** Without it UEM answers `411`. In PowerShell, pass `-Body ''`.
- **Retries.** `429`, `500`, `502`, `503`, `504` and network errors are tried up to three times, waiting 2 and then 4 seconds.
- **`401` is never retried.** Each further call would be one more failed login on the admin account. The run stops with exit code `2` and prints UEM's own `errorCode`: `1005` is a rejected credential (wrong or expired password, locked account), `1003` is a missing or malformed `Authorization` header.

## REST API: endpoints

Paths are relative to `https://asNNNN.awmdm.com/API`.

### 1. Detect the UEM release

```http
GET /system/info
```

`ProductVersion` such as `26.4.0.3` becomes the release tag `2604`. An unknown release gives a warning and the run goes on. Skip the call with `-NoVersionCheck`, or set the release with `-UemVersion 2604`.

### 2. Look up one device

```http
GET /mdm/devices?searchby=Serialnumber&id=ABC1234
```

| Tool switch | `searchby` value |
|---|---|
| `-SerialNumber` | `Serialnumber` |
| `-Udid` | `Udid` |
| `-Imei` | `ImeiNumber` |
| `-MacAddress` | `Macaddress` |
| `-DeviceId` | `DeviceId` |
| `-DeviceUuid` | `Uuid` (not `DeviceUuid`, which gave a `500` on the lab tenant) |

```json
{
  "Id": { "Value": 101 },
  "Uuid": "00000000-0000-4000-8000-000000000101",
  "DeviceFriendlyName": "Test Mac 01",
  "SerialNumber": "ABC1234",
  "Platform": "AppleOsX"
}
```

Both ids are kept: some later calls take the numeric id, others the UUID. `404` means no such device (exit code `3`).

### 3. Search devices

```http
GET /mdm/devices/search?user=jsmith&page=0&page_size=500      (Accept version=3)
GET /mdm/devices/search?user=jsmith&page=0&pagesize=500       (Accept version=2 or 1)
```

Used by `-User`, `-DeviceName`, `-CommonName` and `-AssetNumber`. Version 3 is tried first, then 2, then 1. Names and asset numbers are matched on your machine, not by UEM: see [`friendly_name`](#behaviour-worth-knowing). **Only the first 500 devices are read**, so on a larger tenant use an exact identifier, or `-User`.

### 4. Request a device log

```http
POST /mdm/devices/commands/requestdevicelog?searchby=DeviceId&id=101
Content-Type: application/json;version=1

{ "DeviceLogSource": "AGENT", "DeviceLogLevel": "DEBUG", "DeviceLogDuration": 5 }
```

| Field | Values |
|---|---|
| `DeviceLogSource` | `AGENT` (Hub), `SYSTEM`, `NETWORK`, `SECURITY`, `ADDITIONAL`. One call per source |
| `DeviceLogLevel` | `VERBOSE`, `DEBUG`, `INFORMATION`, `WARNING`, `ERROR`. Not sent for `NETWORK` |
| `DeviceLogDuration` | **Required.** 1 to 720 minutes: how long the device captures before it uploads |

| Answer | Meaning |
|---|---|
| `202` | Accepted. The body is empty: no job id and no source id |
| `400` | Rejected; often a source the platform does not support |
| `404` | Device not found |
| `412` | An earlier request is still running. The tool carries on and looks for its result |

### 5. Ask the device to check in

```http
POST /mdm/devices/101/commands?command=SyncDevice
POST /mdm/devices/101/commands?command=DeviceQuery
```

`SyncDevice` works on Apple and Android devices. Windows devices answer `501` ("Functionality not supported for device type: WinRT"), and the tool then sends `DeviceQuery`. If neither is accepted the run goes on: the device still picks the job up at its next regular check-in.

### 6. Read the event log to find log sources

```http
GET /mdm/devices/101/eventlog?pagesize=250&dayrange=1
```

No endpoint lists a device's log sources. The `Uuid` of each event whose name contains "log" (`RequestLogRequested`, `RequestLogConfirmed`) is accepted by the next call as a source id, so those are the candidates.

### 7. Download logs from a source

```http
GET /mdm/devices/{deviceUuid}/sources/{sourceUuid}/logs
```

```json
{
  "total_results": 1,
  "logs": [ { "uuid": "…", "generated_at": "2026-01-02T03:04:05", "log_data": "UEsDB…" } ]
}
```

`log_data` is Base64. The first bytes give the extension: `50 4B` is `.zip`, `1F 8B` is `.gz`, anything else `.log`. A `200` with `total_results: 0` only means there is nothing there: any well-formed UUID gets that answer.

### 8. Stop a running capture

```http
POST /mdm/devices/commands/stopdevicelog?searchby=DeviceId&id=101
```

Used by `-StopDeviceLog`. Files already uploaded stay in the console.

## Console: endpoints

> **Undocumented.** These are the console's own internal pages, found by watching the console in a browser. Omnissa does not publish or support them.

Paths are relative to `https://cnNNNN.awmdm.com`. The tool gets this host by changing `as` to `cn` in the API host; set `-ConsoleUrl` if yours does not follow that pattern.

### 1. Sign in

The login form takes the user name first and the password second:

```http
GET  /AirWatch/Login
POST /AirWatch/Login/Login/Login-User     UserName, __RequestVerificationToken, Hash, IsPasswordFieldVisible=False
POST /AirWatch/Login/Login/Login-User     UserName, Password, __RequestVerificationToken, Hash, IsPasswordFieldVisible=True
```

Each page carries a new anti-forgery token and `Hash` in hidden fields, and the next post must send them back. The session cookies are kept in memory for the rest of the run and are never written to disk.

This works for a **Basic** administrator only. If SSO or MFA blocks it, sign in with a browser and pass that session's cookie with `-ConsoleCookie`. The cookie covers the console only: the REST calls still need a Basic account and the API key. OAuth client credentials cannot sign in to the console, which is why the tool does not offer OAuth.

### 2. List a device's attachments

```http
GET /AirWatch/DeviceAttachments/ViewAttachments/101
X-Requested-With: XMLHttpRequest
```

The answer is an HTML fragment. **Without the `X-Requested-With` header the console returns its whole application page instead**, with no attachments in it. The tool reads from it:

| Kind | Pattern | Switch |
|---|---|---|
| Documents (the log ZIPs) | `ShowDocumentAsync/{attachmentId}?entityId={deviceId}` | `-CollectAttachments` |
| Images | `ShowImageAsync/{attachmentId}?entityId={deviceId}` | `-IncludeImages` |
| Links | `href` values in the links section, saved to `links.json` | `-IncludeLinks` |

If the request ends on the login page, the sign-in was not accepted and the run stops with exit code `2`.

### 3. Download an attachment

```http
GET /AirWatch/DeviceAttachments/ShowDocumentAsync/9002?entityId=101
```

```http
200 OK
Content-Type: application/zip
Content-Disposition: attachment; filename=Hub_Complete_Report-2026-01-02_10-00-00.zip
```

The time in the file name groups the files of one upload, which is how "newest upload only" works.

## API versions by release

Checked by reading the official Workspace ONE UEM REST collections of each release. This is a comparison of published definitions, not a live test of each release; for that, see [Testing](Testing.md).

| Endpoint | Method | Used | 2410 | 2506 | 2508 | 2509 | 2602 | 2604 |
|---|---|---|:-:|:-:|:-:|:-:|:-:|:-:|
| `/system/info` | GET | v1 | v1 | v1 | v1 | v1 | v1 | v1 |
| `/mdm/devices` | GET | v1 | v1 | v1 | v1 | v1 | v1 | v1 |
| `/mdm/devices/search` | GET | v3, v2, v1 | v1–v3 | v1–v3 | v1–v3 | v1–v3 | v1–v3 | v1–v3 |
| `/mdm/devices/commands/requestdevicelog` | POST | v1 | v1 | v1 | v1 | v1 | v1 | v1 |
| `/mdm/devices/commands/stopdevicelog` | POST | v1 | v1 | v1 | v1 | v1 | v1 | v1 |
| `/mdm/devices/{id}/commands` | POST | v1 | v1 | v1 | v1 | v1 | v1 | v1 |
| `/mdm/devices/{id}/eventlog` | GET | v1 | v1 | v1 | v1 | v1 | v1 | v1 |
| `/mdm/devices/{uuid}/sources/{sourceUuid}/logs` | GET | v1 | v1 | v1 | v1 | v1 | v1 | v1 |

**Negotiation.** When an endpoint has more than one version, the preferred one is tried first. `406`, `415`, or a `400` that mentions the version moves on to the next. The version that worked is remembered for the rest of the run.

**Left out on purpose.** Device commands v2 and v3 exist but accept neither `SyncDevice` nor `DeviceQuery`. Device search v4 exists only in 2410.

## Behaviour worth knowing

Found while building this, on a live tenant:

- **`friendly_name` in search v3 did not work.** It is documented as a name filter, but returned no rows for part of a name and for the exact full name, while the same query without it returned every device. The tool never sends it.
- **Search v3 changes the shape of the answer.** `DeviceFriendlyName` becomes `device_friendly_name`, and the platform `AppleOsX` becomes `APPLE_OS_X`. The tool reads both.
- **One request can produce several ZIPs, minutes apart.** `Hub_Complete_Report-…` and `Other_Processes_Complete_Report-…` were seen from one request. That is why `-Pipeline` keeps watching until its timeout unless you add `-FinishOnFirstLog`.
- **`-Pipeline` lists the attachments before it requests a log.** Only files that were not there before are downloaded.

## Where it is in the code

| Task | Function in `WS1UEM-DeviceLogs.ps1` |
|---|---|
| One HTTP call: headers, retries, 401 handling | `Invoke-UemRaw`, `Stop-AuthFailure` |
| Version negotiation | `Invoke-Uem`, `Test-VersionRejected`, `$Script:ApiMatrix` |
| Release detection | `Resolve-UemRelease` |
| Device lookup and search | `Get-DeviceBySearchBy`, `Search-Devices`, `ConvertTo-NormalDevice` |
| Request, stop, check-in | `Request-DeviceLog`, `Stop-DeviceLog`, `Sync-Device` |
| REST log download | `Get-CandidateSources`, `Get-LogsFromSource`, `Save-LogEntries` |
| Console sign-in, list, download | `Connect-Console`, `Get-ConsoleAttachmentList`, `Save-ConsoleAttachment` |
| Newest upload; waiting | `Select-NewestBatch`, `Wait-AndCollect` |
