# Implementation examples

Ways to put the tool to work in your own environment, and parts of it worth reusing. Names such as `lab`, `ABC1234` and `C:\Tools` are placeholders.

The two scripts in [`examples/`](../examples) are run by the automated tests. The short snippets on this page are starting points: try them in a lab first.

## Contents

- [Many devices: request now, collect later](#many-devices-request-now-collect-later)
- [Run it on a schedule](#run-it-on-a-schedule)
- [Keep the password in a secret store](#keep-the-password-in-a-secret-store)
- [A help desk routine](#a-help-desk-routine)
- [Call it from another script](#call-it-from-another-script)
- [Pass the result to another system](#pass-the-result-to-another-system)
- [Patterns to reuse in your own scripts](#patterns-to-reuse-in-your-own-scripts)
- [Before you go to production](#before-you-go-to-production)

## Many devices: request now, collect later

Waiting for devices one after another is slow. Ask them all first and collect later:

```powershell
cd examples
Copy-Item devices.example.csv devices.csv      # then put your serial numbers in it

./Invoke-FleetLogCollection.ps1 -CsvPath ./devices.csv -Environment lab -Phase Request
# …half an hour later
./Invoke-FleetLogCollection.ps1 -CsvPath ./devices.csv -Environment lab -Phase Collect
```

Each device gets its own folder, and each phase writes a results file:

| SerialNumber | Phase | Result | ExitCode | Files |
|---|---|---|---|---|
| ABC1234 | Collect | OK | 0 | 1 |
| WIN5678 | Collect | Nothing uploaded yet | 0 | 0 |

Run the collect phase again for the devices that were not ready. It downloads the newest upload each time, so a device that was already done is downloaded again.

The script stops at the first exit code `2`. Going on with a rejected password would be one failed login per device, which locks the account.

## Run it on a schedule

Create the profile first, **as the account the job runs under**, because profiles are per user:

```powershell
./WS1UEM-DeviceLogs.ps1 -Setup -Environment prod
```

**Windows Task Scheduler**

```powershell
$run = '-NoProfile -File C:\Tools\WS1UEM-DeviceLogs.ps1 -Pipeline -Environment prod -SerialNumber ABC1234 -CollectAttachments -FinishOnFirstLog -OutputFolder D:\DeviceLogs -Quiet'
$action  = New-ScheduledTaskAction -Execute 'pwsh.exe' -Argument $run
$trigger = New-ScheduledTaskTrigger -Daily -At 2am
Register-ScheduledTask -TaskName 'Collect device log' -Action $action -Trigger $trigger
```

The task's *Last Run Result* is the tool's exit code.

**cron (macOS or Linux)**

```bash
0 2 * * * /usr/bin/pwsh -NoProfile -File /opt/ws1/WS1UEM-DeviceLogs.ps1 -Pipeline -Environment prod -SerialNumber ABC1234 -CollectAttachments -FinishOnFirstLog -OutputFolder /srv/devicelogs -Quiet
```

**A CI job** (GitHub Actions shown; the runner must be able to reach your tenant)

```yaml
- name: Collect device log
  shell: pwsh
  env:
    UEM_PASSWORD: ${{ secrets.UEM_PASSWORD }}
    UEM_TENANT_CODE: ${{ secrets.UEM_TENANT_CODE }}
  run: |
    $settings = @{
      ApiUrl     = 'https://asNNNN.awmdm.com'
      Username   = 'svc-devicelogs'
      Password   = $env:UEM_PASSWORD
      TenantCode = $env:UEM_TENANT_CODE
    }
    ./WS1UEM-DeviceLogs.ps1 -Pipeline -SerialNumber ABC1234 -CollectAttachments -FinishOnFirstLog @settings
```

Device logs can hold personal data. Think twice before you keep them as build artifacts.

## Keep the password in a secret store

A saved profile holds the password in plain text, in a file only your account can read. To keep it out of files, read it at run time. With Microsoft's [SecretManagement](https://learn.microsoft.com/powershell/utility-modules/secretmanagement/overview) module and any vault it supports:

```powershell
$settings = @{
    ApiUrl     = 'https://asNNNN.awmdm.com'
    Username   = 'svc-devicelogs'
    Password   = Get-Secret -Name uem-password    -AsPlainText
    TenantCode = Get-Secret -Name uem-tenant-code -AsPlainText
}
./WS1UEM-DeviceLogs.ps1 -SerialNumber ABC1234 -DownloadOnly -CollectAttachments @settings
```

Call the script like this, inside the running PowerShell session. If you start a new process instead (`pwsh -File … -Password …`), the password is visible in the process list.

## A help desk routine

1. An administrator creates a profile once on the help desk machine, with an account that has only the roles in the [requirements](../README.md#requirements).
2. The technician runs `./WS1UEM-DeviceLogs.ps1`, picks **Pipeline**, the profile, and **User (list their devices)**.
3. The summary shows the device and what will happen. Nothing is sent before *Proceed?* is answered with `y`.
4. The ZIP is in `DeviceLogs/`, and `audit.log` records who ran what, and when.

Anyone who can run the profile can read its password. If that is a concern, run the tool from a job that technicians can start but not read.

## Call it from another script

```powershell
$global:LASTEXITCODE = 0
./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234 -DownloadOnly -CollectAttachments -OutputFolder ./out

switch ($LASTEXITCODE) {
    0       { 'Done' }
    2       { throw 'Sign-in failed. Fix the account before the next run.' }
    3       { 'No such device' }
    5       { 'Nothing uploaded yet, try later' }
    default { throw "Failed with exit code $LASTEXITCODE" }
}
```

Set `$LASTEXITCODE` to 0 first. PowerShell changes it only when a script ends with `exit`, so otherwise you may read the result of an earlier command.

## Pass the result to another system

Read `manifest.json` instead of guessing file names:

```powershell
$manifest = Get-ChildItem ./out -Recurse -Filter manifest.json | Sort-Object LastWriteTime | Select-Object -Last 1
$run = Get-Content $manifest.FullName -Raw | ConvertFrom-Json

foreach ($file in $run.Files) {
    $name = '{0}_{1}' -f $run.Device.Serial, (Split-Path $file.File -Leaf)
    Copy-Item $file.File (Join-Path '//fileserver/devicelogs' $name)
}
```

Swap `Copy-Item` for your ticket system's upload call.

| Field | Contents |
|---|---|
| `Tool`, `GeneratedAt`, `Action` | Version, time and mode |
| `Device` | `Name`, `Id`, `Uuid`, `Platform`, `Serial`, `User` |
| `Request` | `Sources`, `Level`, `DurationMinutes`, `Synced` |
| `Files` | For each file, `File` (path) and `Bytes`, and where it came from |

## Patterns to reuse in your own scripts

These apply to most Workspace ONE UEM automation. Function names are those in `WS1UEM-DeviceLogs.ps1`; the MIT License lets you copy them, with the copyright notice.

| Problem | Pattern | Where |
|---|---|---|
| Automation locks the admin account | Stop everything at the first `401`. Never put `401` in a retry list | `Invoke-UemRaw`, `Stop-AuthFailure` |
| API versions differ between tenants | Try the best version, step down on `406`, `415` or a version-related `400`, remember what worked | `Invoke-Uem` |
| Property names differ between versions | Read a field by a list of possible names | `Get-Prop` |
| A documented filter silently returns nothing | Check filters against a device you know, and filter on your side if in doubt | `Search-Devices` |
| A command is not supported on every platform | Try the specific one, fall back on `501` | `Sync-Device` |
| A job gives you no id to follow | List what exists **before** you start it, then look for what is new | `Wait-AndCollect` |
| Results arrive in pieces | Keep polling to a deadline, and remember what you already have | `Wait-AndCollect` |
| Secrets end up in logs | Register every secret once, and mask it in the one function that writes | `Register-Secret`, `Protect-Text` |
| A wrong password gets saved | Save settings only after a real call has succeeded | `-SaveConfig` in `Invoke-MainRun` |
| A secrets file is readable for a moment | Create it empty, restrict it, then write | `Save-AnswerFile` |
| Schedulers report success on failure | End every failure with its own exit code | `Stop-Friendly` |
| Tests need a tenant | Run the real script against a small mock server | [`tests/`](../tests) |

To see only the API calls, without any of this, read [`examples/Minimal-ApiWalkthrough.ps1`](../examples/Minimal-ApiWalkthrough.ps1).

## Before you go to production

- [ ] Ran it against a test tenant or test device on **your** UEM release ([a safe first test](Testing.md#a-safe-first-test-of-your-own))
- [ ] Dedicated Basic admin account, smallest role, password expiry known
- [ ] An alert on exit code `2`, and no automatic retry after it
- [ ] Output folder restricted, with a clean-up rule for old logs
- [ ] Privacy or works council rules checked for collecting device logs
- [ ] A re-test planned after every UEM upgrade, because the console part is undocumented
- [ ] Your organisation is comfortable automating undocumented console pages
