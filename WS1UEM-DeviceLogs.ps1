#Requires -Version 7.1
<#
    WS1UEM-DeviceLogs.ps1
    ---------------------------------------------------------------------------
    Request and download device logs from Omnissa Workspace ONE UEM.

    Cross-platform (PowerShell 7.1+, macOS / Windows / Linux). No hard-coded
    tenants, hosts, or credentials -- everything is supplied at runtime or via
    a locked-down answer file.

    Supports Workspace ONE UEM 2410 and newer.

    Run  pwsh ./WS1UEM-DeviceLogs.ps1 -Help  for full, colorized usage.

    Copyright (c) 2026 Dean Flaming
    SPDX-License-Identifier: MIT
    MIT License:

    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

    Independent community tool. Not an Omnissa product; not provided, endorsed
    or supported by Omnissa. It uses undocumented console endpoints that a UEM
    upgrade can change.
    ---------------------------------------------------------------------------
#>

[CmdletBinding()]
param(
    # ---- Modes / actions (choose at most one action) -----------------------
    [switch] $Help,
    [switch] $Setup,
    [switch] $Wizard,           # guided interactive run (also the default with no args)
    [switch] $RequestOnly,      # ask the device to upload logs, then stop
    [switch] $DownloadOnly,     # check UEM for already-uploaded logs and download them
    [switch] $Pipeline,         # request -> sync -> wait -> download, fully automated

    # ---- Connection / profile ---------------------------------------------
    [string] $Environment,                       # named answer-file profile
    [string] $ConfigFile,                        # explicit answer-file path
    [string] $ApiUrl,                            # https://asNNNN.awmdm.com
    # Basic auth only. (OAuth was removed: the console log-ZIP download requires
    # an admin username/password to log in, which OAuth client creds can't do.)
    [string] $Username,
    [string] $Password,
    [string] $TenantCode,                        # aw-tenant-code
    [switch] $PromptPassword,                     # prompt (masked) for the admin password instead of passing it
    [switch] $SaveConfig,                         # persist provided settings (written only after the connection is proven)

    # ---- Console attachments (the log ZIPs live here, NOT the REST API) -----
    # These download from the console web app (cnNNNN.awmdm.com) using an admin
    # session cookie. The REST aw-tenant-code/OAuth keys do NOT work on them.
    [switch] $CollectAttachments,                 # download the device's console Attachments (the log ZIPs)
    [switch] $IncludeImages,                      # also download Image attachments
    [switch] $IncludeLinks,                       # also list Link attachments (URLs; nothing to download)
    [string] $UemVersion,                         # pin the UEM release (e.g. 2604) instead of detecting it
    [switch] $NoVersionCheck,                     # skip the /system/info release probe entirely
    [switch] $StopDeviceLog,                      # cancel an in-progress device-log capture
    [switch] $AllPreviousLogs,                    # DownloadOnly/CollectOnly: grab EVERY prior log ZIP (default: newest upload only)
    [switch] $FinishOnFirstLog,                   # Pipeline: stop once the first log downloads (default: wait the full time, catch stragglers)
    [switch] $DumpAttachmentHtml,                 # debug: save the raw console ViewAttachments HTML alongside the logs
    [string] $ConsoleUrl,                         # https://cnNNNN.awmdm.com (derived from -ApiUrl if omitted)
    [string] $ConsoleUser,                        # console admin (defaults to -Username)
    [string] $ConsolePassword,                    # console password (defaults to -Password)
    [string] $ConsoleCookie,                      # paste a session cookie instead of logging in (SSO/MFA)

    # ---- Device selection --------------------------------------------------
    [string] $DeviceName,
    [string] $CommonName,
    [string] $SerialNumber,
    [string] $Imei,
    [string] $Udid,
    [string] $MacAddress,
    [string] $AssetNumber,
    [string] $User,
    [string] $DeviceId,                          # numeric UEM device id
    [string] $DeviceUuid,                        # device uuid (skip lookup)

    # ---- Log request -------------------------------------------------------
    [ValidateSet('Agent', 'System', 'Network', 'Security', 'Additional')]
    [string[]] $Source,
    [switch]   $AllSources,
    [ValidateSet('Verbose', 'Debug', 'Information', 'Warning', 'Error')]
    [string]   $Level,
    [int]      $Duration,
    [string]   $SourceUuid,                       # explicit source override

    # ---- Behaviour ---------------------------------------------------------
    [switch] $Sync,                              # force a device check-in/sync
    [string] $OutputFolder,
    [string] $LogFile,

    # ---- Pipeline timing (recommended defaults) ----------------------------
    [int]    $WaitSeconds    = 30,               # poll interval  (recommended 30)
    [int]    $TimeoutSeconds = 900,              # max wait (recommended 900 = 15 min)

    # ---- Misc --------------------------------------------------------------
    [switch] $Force,                             # bypass confirmations
    [switch] $Quiet
)

$ErrorActionPreference = 'Stop'
# Version 1.0 (not Latest): this script probes many optional properties on
# dynamic JSON objects returned by the UEM API; Latest would throw on any
# absent property. Version 1 still guards against uninitialised variables.
Set-StrictMode -Version 1.0

# Capture the *script's* bound parameters now. Inside functions,
# $PSBoundParameters refers to that function's own args, so stash these.
$Script:Bound = $PSBoundParameters

# ===========================================================================
# REGION  Constants & module state
# ===========================================================================
$Script:AppName      = 'WS1UEM-DeviceLogs'
$Script:AppVersion   = '1.0.6'
$Script:Width        = 78
$Script:ConfigDir    = Join-Path $HOME '.ws1uemlogs'
$Script:SecretValues = [System.Collections.Generic.List[string]]::new()
$Script:LogPath      = $null
$Script:AuditPath    = $null          # audit trail (switches + selections, secrets masked)
$Script:AuditBuffer  = [System.Collections.Generic.List[string]]::new()
$Script:Ctx          = $null          # connection context (headers/base/auth)
$Script:ConsoleSession = $null        # reused console WebSession for attachment collection
$Script:IsInteractive = $false

# Colour output only to a real terminal (redirected output stays plain text).
$Script:UseColor = -not [Console]::IsOutputRedirected
# ConsoleColor name -> ANSI SGR code, so shaded bars can embed their own reset
# (avoids the background-colour-erase "bleed" onto the next line in some terminals).
$Script:FgAnsi = @{ White = '97'; Black = '30'; Gray = '37' }
$Script:BgAnsi = @{ DarkBlue = '44'; Gray = '47'; DarkCyan = '46'; DarkRed = '41'; DarkGreen = '42' }

# valid device 'searchby' values for the single-device get endpoint
$Script:SearchByMap = @{
    SerialNumber = 'Serialnumber'
    Udid         = 'Udid'
    MacAddress   = 'Macaddress'
    Imei         = 'ImeiNumber'
    DeviceId     = 'DeviceId'
}

# pipeline exit codes
$Script:Exit = @{
    Ok = 0; Usage = 1; Auth = 2; Device = 3; Request = 4; Timeout = 5; Io = 6
}

# ---------------------------------------------------------------------------
# SUPPORTED UEM RELEASES + API VERSION MATRIX
#   Derived from the official Bruno/REST collections for each release
#   (APIs/<release>/...). Every endpoint this tool calls was checked in all
#   six collections; the Versions list is ordered MOST-PREFERRED FIRST and the
#   client negotiates downward if a tenant rejects the version.
#
#   Verified per release -- 2410, 2506, 2508, 2509, 2602, 2604:
#     device lookup   GET  /mdm/devices                          v1  (all)
#     device search   GET  /mdm/devices/search                   v1,v2,v3 (all)
#     request log     POST /mdm/devices/commands/requestdevicelog v1  (all)
#     stop log        POST /mdm/devices/commands/stopdevicelog    v1  (all)
#     device command  POST /mdm/devices/{id}/commands            v1  (all)
#     event log       GET  /mdm/devices/{id}/eventlog            v1  (all)
#     source logs     GET  /mdm/devices/{uuid}/sources/{s}/logs  v1  (all)
#
#   Notes on deliberate exclusions:
#     * Commands v2/v3 (POST /mdm/devices/{deviceUuid}/commands/{commandName})
#       exist from 2410 on, but support only Lock/DeviceWipe/logout-user/
#       SyncSensors/SetRecoveryLock/CustomMdmCommand -- NOT SyncDevice or
#       DeviceQuery -- so device check-in must stay on commands v1 everywhere.
#     * Device search v4 (POST) exists ONLY in 2410 and was removed in 2506+,
#       so it is not used.
#     * No release adds an API that returns the Hub/System log ZIPs; the only
#       retrieval endpoint remains sources/{sourceUuid}/logs (v1). That is why
#       the console-attachment path is still required.
# ---------------------------------------------------------------------------
$Script:KnownReleases = @('2410', '2506', '2508', '2509', '2602', '2604')
# Releases with no shipped REST collection here, but which this tool has been
# tested on live (see docs/Testing.md). 2701 was tested as a beta.
$Script:FieldValidated = @('2607', '2610', '2701')
$Script:MinRelease     = '2410'

$Script:ApiMatrix = @{
    DeviceLookup  = @{ Label = 'device lookup';   Versions = @(1)       }
    DeviceSearch  = @{ Label = 'device search';   Versions = @(3, 2, 1) }
    RequestLog    = @{ Label = 'request log';     Versions = @(1)       }
    StopLog       = @{ Label = 'stop log';        Versions = @(1)       }
    DeviceCommand = @{ Label = 'device command';  Versions = @(1)       }
    EventLog      = @{ Label = 'event log';       Versions = @(1)       }
    SourceLogs    = @{ Label = 'source logs';     Versions = @(1)       }
}

# negotiated version per endpoint key (populated at runtime, once per run)
$Script:VerCache      = @{}
$Script:UemRelease    = $null   # e.g. '2604'
$Script:UemProductVer = $null   # e.g. '26.4.0.1'

# ===========================================================================
# REGION  Console / colour helpers  (help + status output)
# ===========================================================================
function Write-Rule {
    param([char]$Char = '-', [ConsoleColor]$Color = 'DarkGray')
    Write-Host ([string]$Char * $Script:Width) -ForegroundColor $Color
}

function Write-Bar {
    # a full-width "shaded" (background-filled) header bar. Built with explicit
    # ANSI so the reset (ESC[0m) is emitted *before* the trailing newline --
    # otherwise some terminals bleed the background onto the next line.
    param([string]$Text, [ConsoleColor]$Fg = 'White', [ConsoleColor]$Bg = 'DarkBlue')
    $line = " $Text"
    if ($line.Length -gt $Script:Width) { $line = $line.Substring(0, $Script:Width) }
    $line = $line.PadRight($Script:Width)
    if (-not $Script:UseColor) { Write-Host $line; return }
    # NB: local names must differ from the $Fg/$Bg params -- PowerShell variable
    # names are case-insensitive, so $fg IS $Fg (a [ConsoleColor]) and assigning
    # an ANSI code to it would throw "cannot convert 97 to ConsoleColor".
    $e  = [char]27
    $fgCode = $Script:FgAnsi[$Fg.ToString()]; if (-not $fgCode) { $fgCode = '97' }
    $bgCode = $Script:BgAnsi[$Bg.ToString()]; if (-not $bgCode) { $bgCode = '44' }
    Write-Host "$e[$fgCode;${bgCode}m$line$e[0m"
}

function Wrap-Text {
    # word-wrap a string to a width, returning an array of lines
    param([string]$Text, [int]$Width)
    if ([string]::IsNullOrWhiteSpace($Text)) { return @('') }
    $words = $Text -split '\s+'
    $lines = @(); $cur = ''
    foreach ($w in $words) {
        if (($cur.Length + $w.Length + 1) -gt $Width) {
            if ($cur) { $lines += $cur }
            $cur = $w
        }
        else { $cur = if ($cur) { "$cur $w" } else { $w } }
    }
    if ($cur) { $lines += $cur }
    return $lines
}

function Write-Opt {
    # render "  -Flag <arg>    description...." with wrapped continuation
    param([string]$Flag, [string]$Desc, [ConsoleColor]$FlagColor = 'Cyan')
    $indent = 4
    $flagCol = 26
    $descWidth = $Script:Width - $flagCol - $indent
    $flagText = (' ' * $indent) + $Flag
    if ($flagText.Length -ge ($indent + $flagCol)) {
        Write-Host $flagText -ForegroundColor $FlagColor
        $first = $true
        foreach ($l in (Wrap-Text $Desc $descWidth)) {
            Write-Host ((' ' * ($indent + $flagCol)) + $l) -ForegroundColor Gray
        }
    }
    else {
        $pad = $flagText.PadRight($indent + $flagCol)
        $lines = @(Wrap-Text $Desc $descWidth)
        Write-Host $pad -ForegroundColor $FlagColor -NoNewline
        Write-Host $lines[0] -ForegroundColor Gray
        for ($i = 1; $i -lt $lines.Count; $i++) {
            Write-Host ((' ' * ($indent + $flagCol)) + $lines[$i]) -ForegroundColor Gray
        }
    }
}

function Show-Disclaimer {
    # license and supportability notice, in red. A warning, not extra license
    # terms: the license is MIT and nothing here adds a condition to it.
    # -Short = one-liner shown on every run.
    param([switch]$Short)
    if ($Short) {
        $t = 'UNSUPPORTED: uses undocumented Workspace ONE UEM console APIs and Basic + API auth that a UEM upgrade can break at any time. Provided as is under the MIT License, without warranty -- use at your own risk (see -Help).'
        foreach ($l in (Wrap-Text $t ($Script:Width - 4))) { Write-Host "  $l" -ForegroundColor Red }
        return
    }
    Write-Host ''
    Write-Bar ' DISCLAIMER -- UNSUPPORTED SOFTWARE -- USE AT YOUR OWN RISK' -Fg White -Bg DarkRed
    $paras = @(
        'This script is NOT provided, supported, endorsed, or warranted by Omnissa. To download device logs it relies on UNDOCUMENTED Workspace ONE UEM *console* endpoints and on Basic + API (aw-tenant-code) authentication. These console paths are internal and undocumented -- a Workspace ONE UEM upgrade that changes them WILL break this tool.',
        'Copyright (c) 2026 Dean Flaming. Released under the MIT License and provided "as is", without warranty of any kind: neither Omnissa nor the author is liable for any loss, damage or other consequence of its use. Test it in a lab first, and do not run it if that risk is not acceptable to you.'
    )
    foreach ($p in $paras) {
        foreach ($l in (Wrap-Text $p ($Script:Width - 4))) { Write-Host "  $l" -ForegroundColor Red }
        Write-Host ''
    }
}

# ===========================================================================
# REGION  Logging  (console + file, secrets masked)
# ===========================================================================
function Register-Secret {
    param([string]$Value)
    if (-not [string]::IsNullOrWhiteSpace($Value) -and -not $Script:SecretValues.Contains($Value)) {
        $Script:SecretValues.Add($Value)
    }
}

function Protect-Text {
    # replace every registered secret in a string with a mask
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    foreach ($s in $Script:SecretValues) {
        if ($s) { $Text = $Text.Replace($s, '********') }
    }
    return $Text
}

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'STEP', 'OK', 'WARN', 'ERROR', 'DEBUG')]
        [string]$Level = 'INFO'
    )
    $safe  = Protect-Text $Message
    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $line  = "{0}  [{1,-5}] {2}" -f $stamp, $Level, $safe

    # file (always, if a log path is set)
    if ($Script:LogPath) {
        try { Add-Content -LiteralPath $Script:LogPath -Value $line -Encoding utf8 } catch { }
    }
    if ($Quiet -and $Level -in @('INFO', 'DEBUG', 'STEP')) { return }

    $color = switch ($Level) {
        'OK'    { 'Green' }
        'WARN'  { 'Yellow' }
        'ERROR' { 'Red' }
        'STEP'  { 'Cyan' }
        'DEBUG' { 'DarkGray' }
        default { 'Gray' }
    }
    $tag = switch ($Level) {
        'OK'    { '[ OK ]' }
        'WARN'  { '[WARN]' }
        'ERROR' { '[FAIL]' }
        'STEP'  { '[ -> ]' }
        'DEBUG' { '[dbg ]' }
        default { '[info]' }
    }
    Write-Host "$tag " -ForegroundColor $color -NoNewline
    Write-Host $safe
}

# --- Audit trail: records switches + console selections, secrets masked --------
function Write-Audit {
    # append a timestamped, secret-masked audit line (buffers until the path is set)
    param([string]$Message)
    $line = "{0}  {1}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), (Protect-Text $Message)
    if ($Script:AuditPath) {
        try { Add-Content -LiteralPath $Script:AuditPath -Value $line -Encoding utf8 } catch { }
    }
    else { $Script:AuditBuffer.Add($line) }
}

function Resolve-FullPath {
    # .NET file calls resolve a relative path against the folder the pwsh PROCESS
    # was started in (C:\Windows\System32 for an elevated window), not against the
    # current PowerShell location. Give them a full path.
    param([string]$Path)
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Set-AuditPath {
    # point the audit trail at <dir>/audit.log and flush any buffered lines
    param([string]$Dir)
    if ([string]::IsNullOrWhiteSpace($Dir)) { $Dir = '.' }
    if (-not (Test-Path -LiteralPath $Dir)) { New-Item -ItemType Directory -Path $Dir -Force | Out-Null }
    $Script:AuditPath = Join-Path $Dir 'audit.log'
    foreach ($l in $Script:AuditBuffer) { try { Add-Content -LiteralPath $Script:AuditPath -Value $l -Encoding utf8 } catch { } }
    $Script:AuditBuffer.Clear()
}

function Format-InvocationAudit {
    # render the bound switches for the audit log, masking secret parameters
    $secret = @('Password', 'TenantCode', 'ConsolePassword', 'ConsoleCookie')
    $parts = @()
    foreach ($k in ($Script:Bound.Keys | Sort-Object)) {
        $v = $Script:Bound[$k]
        if ($v -is [System.Management.Automation.SwitchParameter]) { if ($v.IsPresent) { $parts += "-$k" } }
        elseif ($k -in $secret) { $parts += "-$k ********" }
        elseif ($v -is [array]) { $parts += "-$k $($v -join ',')" }
        else { $parts += "-$k $v" }
    }
    return ($parts -join ' ')
}

function Stop-Friendly {
    # print a friendly, actionable error and end the script with an exit code
    param([string]$Message, [int]$Code = 1, [string]$Hint)
    Write-Host ''
    Write-Bar ' ERROR' -Fg White -Bg DarkRed
    # preserve explicit line breaks in the message, wrapping each line
    foreach ($src in ((Protect-Text $Message) -split "`n")) {
        foreach ($l in (Wrap-Text $src ($Script:Width - 2))) {
            Write-Host "  $l" -ForegroundColor Red
        }
    }
    if ($Hint) {
        Write-Host ''
        foreach ($l in (Wrap-Text $Hint ($Script:Width - 4))) {
            Write-Host "  > $l" -ForegroundColor Yellow
        }
    }
    Write-Host ''
    if ($Script:LogPath) { Write-Log $Message -Level ERROR }
    # Exit with the code in every mode, so a scheduler or CI job sees the failure.
    # In an interactive shell this ends the script and sets $LASTEXITCODE; it does
    # not close the window.
    exit $Code
}

# ===========================================================================
# REGION  Help
# ===========================================================================
function Show-Help {
    Write-Host ''
    Write-Bar (" {0}  v{1}   --  Workspace ONE UEM device-log collector" -f $Script:AppName, $Script:AppVersion) -Fg White -Bg DarkBlue
    Show-Disclaimer
    foreach ($l in (Wrap-Text "Look up a device, ask it to upload its logs, optionally force a sync to hurry it along, then download the returned log bundles to a local folder. Every interaction is written to an activity log with secrets masked. Supports Workspace ONE UEM 2410 and newer." ($Script:Width - 2))) {
        Write-Host "  $l" -ForegroundColor Gray
    }
    Write-Host ''

    Write-Bar ' USAGE' -Fg Black -Bg Gray
    Write-Host '  pwsh ./WS1UEM-DeviceLogs.ps1                     # guided wizard (default)' -ForegroundColor White
    Write-Host '  pwsh ./WS1UEM-DeviceLogs.ps1 -Setup [-Environment <name>]' -ForegroundColor White
    Write-Host '  pwsh ./WS1UEM-DeviceLogs.ps1 -SerialNumber <sn> [-DownloadOnly] [opts]' -ForegroundColor White
    Write-Host '  pwsh ./WS1UEM-DeviceLogs.ps1 -Pipeline -Environment <env> -Udid <udid>' -ForegroundColor White
    Write-Host ''

    Write-Bar ' MODES / ACTIONS  (choose at most one action)' -Fg White -Bg DarkCyan
    Write-Opt '-Help'         'Show this help and exit.'
    Write-Opt '-Wizard'       'Guided, interactive run: prompts for mode, connection, device(s) and options, then confirms before doing anything. This is also what runs when you start the tool with no arguments.'
    Write-Opt '-Setup'        'Interactively build (or update) a saved connection profile (answer file) only.'
    Write-Opt '-RequestOnly'  'Non-interactive: ask the device to upload its logs, then stop. Collect later with -DownloadOnly -CollectAttachments.'
    Write-Opt '-DownloadOnly' 'Non-interactive: check UEM for logs this device already uploaded and download any that are available (a single check). Add -CollectAttachments to pull the console ZIPs; that grabs the newest upload only unless you add -AllPreviousLogs.'
    Write-Opt '-Pipeline'     'Non-interactive end-to-end: request -> sync -> wait -> download. Honours -WaitSeconds/-TimeoutSeconds; non-zero exit code on failure. With -CollectAttachments it baselines the console first so it only downloads THIS run''s log ZIPs, and waits the full timeout to catch ZIPs that upload late (see -FinishOnFirstLog).'
    Write-Opt '-StopDeviceLog' 'Cancel an in-progress on-device log capture (POST commands/stopdevicelog). Anything already uploaded stays downloadable.'
    Write-Host ''

    Write-Bar ' SUPPORTED UEM RELEASES / API VERSIONS' -Fg White -Bg DarkCyan
    foreach ($l in (Wrap-Text 'Verified against the official REST collections for 2410, 2506, 2508, 2509, 2602 and 2604. Every endpoint this tool uses is version 1 in all of them, except device search which offers v1/v2/v3 everywhere -- the client prefers v3 and steps down to v2/v1 if a tenant rejects it. At connect the tool reads /system/info to detect the release, logs it, and warns but continues if it is outside that set (so newer tenants keep working). Also tested live on 2607, 2610 and 2701 (beta).' ($Script:Width - 4))) { Write-Host "  $l" -ForegroundColor Gray }
    Write-Host ''
    Write-Host '    endpoint                                      version(s)  releases' -ForegroundColor DarkGray
    Write-Host '    GET  /mdm/devices (searchby+id)               v1          2410-2604' -ForegroundColor Gray
    Write-Host '    GET  /mdm/devices/search                      v3>v2>v1    2410-2604' -ForegroundColor Gray
    Write-Host '    POST /mdm/devices/commands/requestdevicelog   v1          2410-2604' -ForegroundColor Gray
    Write-Host '    POST /mdm/devices/commands/stopdevicelog      v1          2410-2604' -ForegroundColor Gray
    Write-Host '    POST /mdm/devices/{id}/commands               v1          2410-2604' -ForegroundColor Gray
    Write-Host '    GET  /mdm/devices/{id}/eventlog               v1          2410-2604' -ForegroundColor Gray
    Write-Host '    GET  /mdm/devices/{uuid}/sources/{s}/logs     v1          2410-2604' -ForegroundColor Gray
    Write-Host ''
    foreach ($l in (Wrap-Text 'Note: commands v2/v3 exist but support only Lock/DeviceWipe/SyncSensors/etc -- NOT SyncDevice or DeviceQuery -- so device check-in stays on commands v1. Device-search v4 (POST) exists only in 2410 and was removed in 2506+, so it is not used. No release adds an API that returns the log ZIPs.' ($Script:Width - 4))) { Write-Host "  $l" -ForegroundColor DarkGray }
    Write-Opt '-UemVersion <rel>'  'Pin the release (e.g. 2604 or 26.04) instead of detecting it via /system/info.'
    Write-Opt '-NoVersionCheck'    'Skip the /system/info release probe entirely.'
    Write-Host ''

    Write-Bar ' CONNECTION' -Fg White -Bg DarkCyan
    Write-Opt '-Environment <name>' 'Named answer-file profile under ~/.ws1uemlogs/<name>.json.'
    Write-Opt '-ConfigFile <path>'  'Explicit answer-file path (overrides -Environment).'
    Write-Opt '-ApiUrl <url>'       'UEM REST host, e.g. https://asNNNN.awmdm.com (the /API suffix is added automatically). -Setup and the wizard instead ask for the CONSOLE tenant number (e.g. CN0000) and derive this URL by swapping CN->as.'
    Write-Host '    Basic auth (the only method -- also reused for the console login):' -ForegroundColor DarkYellow
    Write-Opt '-Username <user>'    'API admin account.'
    Write-Opt '-Password <pass>'    'Password for the API admin (prompted and masked in -Setup / wizard). NOTE: this takes a VALUE -- passing -Password bare is an error, use -PromptPassword to be asked instead.'
    Write-Opt '-PromptPassword'     'Ask for the admin password interactively (masked) instead of putting it on the command line or in shell history. Combine with -SaveConfig to store a rotated password.'
    Write-Opt '-TenantCode <code>'  'The aw-tenant-code (API key) from Groups & Settings > All Settings > System > Advanced > API > REST API. Masked on entry in -Setup / wizard.'
    Write-Opt '-SaveConfig'         'Persist the supplied connection settings to the answer file -- written only AFTER the connection and a device lookup succeed, so a wrong or expired password is never saved. Note it accompanies a real run; use -Setup to change stored settings without performing an action.'
    Write-Host ''

    Write-Bar ' DEVICE SELECTION  (choose one; first match wins)' -Fg White -Bg DarkCyan
    Write-Opt '-SerialNumber <sn>'  'Exact serial-number lookup. If the console shows "Not Reported" (usual for an Android work profile), use -Udid or -DeviceId.'
    Write-Opt '-Udid <udid>'        'Exact UDID lookup.'
    Write-Opt '-Imei <imei>'        'Exact IMEI lookup.'
    Write-Opt '-MacAddress <mac>'   'Exact wi-fi MAC lookup.'
    Write-Opt '-DeviceId <id>'      'Exact numeric UEM device id.'
    Write-Opt '-DeviceUuid <uuid>'  'Exact device-uuid lookup. If the lookup finds nothing the run continues on the uuid alone, which then needs -SourceUuid to download.'
    Write-Opt '-AssetNumber <a>'    'Asset-number match (client-side).'
    Write-Opt '-DeviceName <name>'  'Friendly-name contains-match (client-side).'
    Write-Opt '-CommonName <name>'  'Device-reported / host-name contains-match (client-side).'
    Write-Opt '-User <username>'    'List the devices enrolled to a user and pick one (interactive) or require a unique match (pipeline).'
    Write-Host ''

    Write-Bar ' LOG REQUEST' -Fg White -Bg DarkCyan
    Write-Opt '-Source <list>'      'One or more of Agent, System, Network, Security, Additional. Default: Agent.'
    Write-Opt '-AllSources'         'Request every source type. Mutually exclusive with -Source.'
    Write-Opt '-Level <level>'      'Verbose, Debug, Information, Warning, Error. Default: Debug. Ignored for the Network source.'
    Write-Opt '-Duration <minutes>' 'On-device log capture window, 1-720 minutes (required by the API). Default 5. Larger values capture more but delay the upload.'
    Write-Opt '-Sync'               'Force a device check-in right after requesting (SyncDevice on Apple, DeviceQuery elsewhere) so the device processes the job and uploads sooner. Automatic in -Pipeline.'
    Write-Opt '-SourceUuid <uuid>'  'Skip source discovery and pull logs directly from this source uuid.'
    Write-Host ''

    Write-Bar ' CONSOLE LOG ZIPS  (the "Request Device Log" bundles)' -Fg White -Bg DarkCyan
    foreach ($l in (Wrap-Text 'The Hub/System log ZIPs land in the console (Device > Attachments > Documents), NOT the REST API. They download via an UNDOCUMENTED console endpoint using an admin session, so they need a Basic username/password (OAuth client creds alone cannot log in). Console host is cnNNNN, derived from the asNNNN API host.' ($Script:Width - 4))) { Write-Host "  $l" -ForegroundColor Gray }
    Write-Opt '-CollectAttachments'  'Log into the console and download the device''s Documents (the log ZIPs). Combine with a device selector.'
    Write-Opt '-IncludeImages'       'Also download Image attachments.'
    Write-Opt '-IncludeLinks'        'Also record Link attachments (URLs) to links.json.'
    Write-Opt '-AllPreviousLogs'     'With -DownloadOnly / -CollectAttachments: download EVERY log ZIP the console holds. Default (off) grabs only the newest upload so old logs are not re-pulled.'
    Write-Opt '-FinishOnFirstLog'    'With -Pipeline: stop as soon as the first new log ZIP downloads. Default (off) waits the full timeout and keeps collecting any additional ZIPs that upload later.'
    Write-Opt '-DumpAttachmentHtml'  'Debug: save the raw console attachment-list HTML next to the logs (helps tune newest-upload detection).'
    Write-Opt '-ConsoleUrl <url>'    'Console host (https://cnNNNN.awmdm.com). Derived from -ApiUrl if omitted.'
    Write-Opt '-ConsoleUser <u>'     'Console admin username (defaults to the Basic -Username).'
    Write-Opt '-ConsolePassword <p>' 'Console admin password (defaults to the Basic -Password).'
    Write-Opt '-ConsoleCookie <c>'   'Paste a browser session cookie for the console sign-in, for example when SSO or MFA blocks it. The REST API still needs a Basic -Username/-Password and -TenantCode.'
    Write-Host ''

    Write-Bar ' OUTPUT / LOGGING' -Fg White -Bg DarkCyan
    Write-Opt '-OutputFolder <dir>' 'Where downloaded logs are written. Default: ./DeviceLogs. A per-device, per-run subfolder is created.'
    Write-Opt '-LogFile <path>'     'Activity-log path. Default: <OutputFolder>/activity_<timestamp>.log. Secrets are always masked.'
    Write-Opt '-Quiet'              'Suppress informational console output (file log is still written).'
    Write-Host '    Audit trail:' -ForegroundColor DarkYellow
    foreach ($l in (Wrap-Text 'An audit.log is appended in the output folder recording the invocation switches and every console selection. The password, aw-tenant-code (API key), and any session cookie are MASKED; the username is kept.' ($Script:Width - 4))) { Write-Host "  $l" -ForegroundColor Gray }
    Write-Host ''

    Write-Bar ' PIPELINE / TIMING  (only -Pipeline waits)' -Fg White -Bg DarkCyan
    Write-Opt '-WaitSeconds <n>'    'Seconds between poll attempts while -Pipeline waits for logs. Default 30 (recommended).'
    Write-Opt '-TimeoutSeconds <n>' 'Give up waiting after this many seconds. Default 900 (15 min, recommended). Increase for mobile or slow-to-check-in devices -- log capture plus upload can take a while.'
    Write-Opt '-Force'              'Skip confirmation prompts (implied by -Pipeline).'
    Write-Host ''

    Write-Bar ' EXAMPLES' -Fg Black -Bg Gray
    Write-Host '  # first-time setup of a reusable profile' -ForegroundColor DarkGray
    Write-Host '  pwsh ./WS1UEM-DeviceLogs.ps1 -Setup -Environment lab' -ForegroundColor White
    Write-Host ''
    Write-Host '  # DEFAULT: request logs from a device (collect later)' -ForegroundColor DarkGray
    Write-Host '  pwsh ./WS1UEM-DeviceLogs.ps1 -Environment lab -SerialNumber ABC1234' -ForegroundColor White
    Write-Host ''
    Write-Host '  # later: check UEM and download whatever has uploaded' -ForegroundColor DarkGray
    Write-Host '  pwsh ./WS1UEM-DeviceLogs.ps1 -Environment lab -Udid ABC123 -DownloadOnly -CollectAttachments' -ForegroundColor White
    Write-Host ''
    Write-Host '  # list a user''s devices and choose one to request from' -ForegroundColor DarkGray
    Write-Host '  pwsh ./WS1UEM-DeviceLogs.ps1 -Environment lab -User jsmith' -ForegroundColor White
    Write-Host ''
    Write-Host '  # unattended end-to-end: request, sync, wait, download' -ForegroundColor DarkGray
    Write-Host '  pwsh ./WS1UEM-DeviceLogs.ps1 -Pipeline -Environment lab -Udid ABC123 \' -ForegroundColor White
    Write-Host '      -AllSources -TimeoutSeconds 1200' -ForegroundColor White
    Write-Host ''

    Write-Bar ' REQUIRED ACCESS' -Fg White -Bg DarkCyan
    foreach ($l in (Wrap-Text "The Basic admin account needs read access to Device Management and permission to send the 'Request Device Log' and 'Sync Device' commands (role with Device Read, Device Commands, Device Log). The SAME admin is used to log into the console for the log-ZIP download, so it must be a Basic (non-SSO) console login." ($Script:Width - 4))) {
        Write-Host "  $l" -ForegroundColor Gray
    }
    Write-Host ''
    Write-Rule '='
    Write-Host ''
}

# ===========================================================================
# REGION  Answer file (config)
# ===========================================================================
function Get-ConfigPath {
    if ($ConfigFile)  { return $ConfigFile }
    $envName = if ($Environment) { $Environment } else { 'default' }
    return (Join-Path $Script:ConfigDir ("{0}.json" -f $envName))
}

function Import-AnswerFile {
    $path = Get-ConfigPath
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $cfg = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    }
    catch { Stop-Friendly "Answer file '$path' is not valid JSON." $Script:Exit.Usage "Re-run with -Setup to rebuild it." }
    # register secrets for masking
    foreach ($k in 'Password', 'TenantCode', 'ConsolePassword') {
        if ($cfg.PSObject.Properties.Name -contains $k) { Register-Secret ([string]$cfg.$k) }
    }
    return $cfg
}

function Save-AnswerFile {
    param([hashtable]$Data)
    if (-not (Test-Path -LiteralPath $Script:ConfigDir)) {
        New-Item -ItemType Directory -Path $Script:ConfigDir -Force | Out-Null
        if (-not $IsWindows) { try { & chmod 700 $Script:ConfigDir } catch { } }
    }
    $path = Get-ConfigPath
    if (-not $IsWindows) {
        # create it empty and restrict it BEFORE any secret is written, so the
        # password is never on disk with the default (often world-readable) mode
        if (-not (Test-Path -LiteralPath $path)) { New-Item -ItemType File -Path $path -Force | Out-Null }
        try { & chmod 600 $path } catch { }
    }
    ($Data | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $path -Encoding utf8
    # Windows: owner-only ACL
    if ($IsWindows) {
        try {
            $acl = Get-Acl $path
            $acl.SetAccessRuleProtection($true, $false)
            $me  = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($me, 'FullControl', 'Allow')
            $acl.AddAccessRule($rule)
            Set-Acl -Path $path -AclObject $acl
        } catch { Write-Log "Could not tighten ACL on $path : $_" -Level WARN }
    }
    Write-Log "Saved answer file: $path" -Level OK
}

function Invoke-Setup {
    Write-Host ''
    Write-Bar ' SETUP  --  build/update an answer file' -Fg White -Bg DarkBlue
    Write-Host ''
    $existing = Import-AnswerFile
    function Ask([string]$prompt, [string]$default) {
        if ($default) { $p = "$prompt [$default]" } else { $p = $prompt }
        $v = Read-Host $p
        if ([string]::IsNullOrWhiteSpace($v)) { return $default } else { return $v }
    }
    function AskSecret([string]$prompt, [string]$currentMasked) {
        $suffix = if ($currentMasked) { ' [press Enter to keep existing]' } else { '' }
        $v = Read-Host ($prompt + $suffix) -MaskInput
        return $v   # note: Read-Host -MaskInput returns a String
    }

    $envName = if ($Environment) { $Environment } else { Ask 'Environment name (profile)' 'default' }
    # make Get-ConfigPath resolve to this profile when writing the answer file
    Set-Variable -Name Environment -Scope Script -Value $envName

    # ask for the console tenant number (CN####) and derive the API URL (CN -> as)
    $existingCn = if ($existing.ApiUrl -match '(?i)as(\d+)') { "CN$($Matches[1])" } else { $null }
    $apiUrl = $null
    while (-not $apiUrl) {
        $cn = Ask 'Console tenant number (e.g. CN0000)' $existingCn
        $apiUrl = ConvertFrom-TenantNumber $cn
        if (-not $apiUrl) { Write-Host '  Enter a tenant like CN0000.' -ForegroundColor Yellow }
    }
    Write-Host "  -> API URL: $apiUrl" -ForegroundColor DarkGray

    $data = @{
        Environment   = $envName
        SchemaVersion = '1.0'
        ApiUrl        = $apiUrl
        AuthType      = 'Basic'
        OutputFolder  = Ask 'Default output folder' ($existing.OutputFolder ? $existing.OutputFolder : './DeviceLogs')
    }

    # Basic auth (the same admin credentials are reused to log into the console
    # for the device-log ZIP download). Password and API key are masked on entry.
    $data.Username   = Ask 'API admin username' ($existing.Username)
    $pw = AskSecret 'API admin password' ($existing.Password)
    $data.Password   = if ([string]::IsNullOrWhiteSpace($pw) -and $existing) { [string]$existing.Password } else { $pw }
    $tc = AskSecret 'aw-tenant-code (API key)' ($existing.TenantCode)
    $data.TenantCode = if ([string]::IsNullOrWhiteSpace($tc) -and $existing) { [string]$existing.TenantCode } else { $tc }

    Set-AuditPath $data.OutputFolder
    Write-Audit "SETUP profile='$envName' apiUrl=$apiUrl user=$($data.Username)"

    # default log request preferences
    $data.DefaultSource = Ask 'Default log source (Agent/System/Network/Security/Additional)' ($existing.DefaultSource ? $existing.DefaultSource : 'Agent')
    $data.DefaultLevel  = Ask 'Default log level (Verbose/Debug/Information/Warning/Error)' ($existing.DefaultLevel ? $existing.DefaultLevel : 'Debug')

    Save-AnswerFile -Data $data
    Write-Host ''
    Write-Log "Setup complete for environment '$envName'." -Level OK
    Write-Host ''
}

# ===========================================================================
# REGION  Settings resolution + validation
# ===========================================================================
function Resolve-Settings {
    # merge answer file + explicit switches into $Script:S, then validate
    $cfg = Import-AnswerFile

    $S = [ordered]@{}
    $S.ApiUrl       = if ($ApiUrl)       { $ApiUrl }       elseif ($cfg) { [string]$cfg.ApiUrl }       else { $null }
    $S.AuthType     = 'Basic'   # Basic-only (OAuth removed)
    $S.Username     = if ($Username)     { $Username }     elseif ($cfg) { [string]$cfg.Username }     else { $null }
    $S.Password     = if ($Password)     { $Password }     elseif ($cfg) { [string]$cfg.Password }     else { $null }
    $S.TenantCode   = if ($TenantCode)   { $TenantCode }   elseif ($cfg) { [string]$cfg.TenantCode }   else { $null }

    # -PromptPassword: ask for the password interactively (masked) rather than
    # putting it on the command line / in shell history. Done here so the console
    # login (which inherits $S.Password below) picks up the same value, and so the
    # secret is registered for masking with the rest of them.
    if ($PromptPassword) {
        # gate on a real terminal, NOT on -Pipeline: prompting is fine for a
        # manually-launched pipeline run, but impossible when stdin is redirected.
        if ([Console]::IsInputRedirected) {
            Stop-Friendly '-PromptPassword needs an interactive terminal (stdin is redirected).' $Script:Exit.Usage 'Pass -Password <value> instead, or run the command directly in a terminal.'
        }
        $pw = Read-Host '  API admin password' -MaskInput
        if ([string]::IsNullOrWhiteSpace($pw)) {
            Stop-Friendly 'No password entered.' $Script:Exit.Usage 'Re-run and type the password at the prompt, or pass -Password <value>.'
        }
        $S.Password = $pw
    }
    $S.OutputFolder = if ($OutputFolder) { $OutputFolder } elseif ($cfg -and $cfg.OutputFolder) { [string]$cfg.OutputFolder } else { './DeviceLogs' }

    # log request defaults (sensible defaults + override switches)
    if ($AllSources) {
        $S.Sources = @('Agent', 'System', 'Network', 'Security', 'Additional')
    }
    elseif ($Source) {
        $S.Sources = $Source
    }
    elseif ($cfg -and $cfg.DefaultSource) {
        $S.Sources = @([string]$cfg.DefaultSource)
    }
    else { $S.Sources = @('Agent') }

    $S.Level    = if ($Level) { $Level } elseif ($cfg -and $cfg.DefaultLevel) { [string]$cfg.DefaultLevel } else { 'Debug' }
    # DeviceLogDuration is REQUIRED by the API and must be 1-720 (minutes = the
    # on-device capture window). Keep the default small so the device uploads
    # quickly and -Pipeline finishes inside its timeout.
    $S.Duration = if ($Script:Bound.ContainsKey('Duration')) { $Duration } else { 5 }

    # behaviour / timing carried on the settings object so the wizard and the
    # switch-driven path share one executor.
    $S.Sync           = [bool]$Sync
    $S.WaitSeconds    = $WaitSeconds
    $S.TimeoutSeconds = $TimeoutSeconds
    $S.ProfileName    = $Environment

    # console-attachment settings (the Hub/System log ZIPs live in the console)
    $S.CollectAttachments = [bool]$CollectAttachments
    $S.IncludeImages      = [bool]$IncludeImages
    $S.IncludeLinks       = [bool]$IncludeLinks
    $S.AllPreviousLogs    = [bool]$AllPreviousLogs
    $S.FinishOnFirstLog   = [bool]$FinishOnFirstLog
    $S.DumpAttachmentHtml = [bool]$DumpAttachmentHtml
    $S.UemVersion         = $UemVersion
    $S.NoVersionCheck     = [bool]$NoVersionCheck
    $S.ConsoleBase        = Resolve-ConsoleBase -ApiUrl $S.ApiUrl -ConsoleUrl $ConsoleUrl
    $S.ConsoleUser        = if ($ConsoleUser) { $ConsoleUser } else { $S.Username }
    $S.ConsolePassword    = if ($ConsolePassword) { $ConsolePassword } else { $S.Password }
    $S.ConsoleCookie      = $ConsoleCookie

    foreach ($k in 'Password', 'TenantCode', 'ConsolePassword', 'ConsoleCookie') { Register-Secret ([string]$S.$k) }

    # ---- action resolution (default = RequestOnly) ---------------------
    $actionFlags = @(@('RequestOnly', 'DownloadOnly', 'Pipeline', 'StopDeviceLog') | Where-Object { $Script:Bound.ContainsKey($_) -and $Script:Bound[$_] })
    # -CollectAttachments alone (no request/download/pipeline) = just pull the
    # console log ZIPs, without also queuing a new device-log request.
    $S.Action =
        if     ($Pipeline)      { 'Pipeline' }
        elseif ($DownloadOnly)  { 'DownloadOnly' }
        elseif ($StopDeviceLog) { 'StopLog' }
        elseif ($RequestOnly)   { 'RequestOnly' }
        elseif ($CollectAttachments) { 'CollectOnly' }
        else   { 'RequestOnly' }

    # ---- validation ----------------------------------------------------
    $errs = [System.Collections.Generic.List[string]]::new()

    if ($actionFlags.Count -gt 1) {
        $errs.Add('Choose at most one action: -RequestOnly, -DownloadOnly, -Pipeline, or -StopDeviceLog.')
    }
    if ($UemVersion -and -not (ConvertTo-ReleaseTag $UemVersion)) {
        $errs.Add("-UemVersion '$UemVersion' is not a recognised release (use e.g. 2604 or 26.04).")
    }

    if (-not $S.ApiUrl)     { $errs.Add('-ApiUrl is required (or set it via -Setup).') }
    if (-not $S.Username)   { $errs.Add('-Username is required.') }
    if (-not $S.Password)   { $errs.Add('-Password is required.') }
    if (-not $S.TenantCode) { $errs.Add('-TenantCode (aw-tenant-code) is required.') }

    if ($AllSources -and $Source) { $errs.Add('-AllSources and -Source cannot be used together.') }
    if ($S.Duration -lt 1 -or $S.Duration -gt 720) { $errs.Add('-Duration must be between 1 and 720 minutes.') }

    if ($S.CollectAttachments) {
        if (-not $S.ConsoleBase) { $errs.Add('-CollectAttachments needs a console URL (set -ConsoleUrl, or -ApiUrl so it can derive cnNNNN).') }
        if (-not $S.ConsoleCookie -and (-not $S.ConsoleUser -or -not $S.ConsolePassword)) {
            $errs.Add('-CollectAttachments needs console credentials: reuse Basic -Username/-Password, set -ConsoleUser/-ConsolePassword, or paste -ConsoleCookie (for SSO/MFA).')
        }
    }

    # device selector present?
    $selectors = @('DeviceUuid','DeviceId','SerialNumber','Udid','Imei','MacAddress','AssetNumber','DeviceName','CommonName','User')
    $given = @($selectors | Where-Object { $Script:Bound.ContainsKey($_) -and $Script:Bound[$_] })
    if ($given.Count -eq 0) {
        $errs.Add('A device selector is required (e.g. -SerialNumber, -Udid, -User, -DeviceUuid).')
    }

    # pipeline-specific conditional requirements (it waits, so timing must be sane)
    if ($Pipeline) {
        if ($given -contains 'User' -and $given.Count -eq 1) {
            $errs.Add('In -Pipeline mode, -User alone is ambiguous. Add a unique selector (-SerialNumber/-Udid/-DeviceUuid) or use -DeviceId.')
        }
        if ($WaitSeconds -le 0)    { $errs.Add('-WaitSeconds must be a positive number of seconds (recommended 30).') }
        if ($TimeoutSeconds -le 0) { $errs.Add('-TimeoutSeconds must be a positive number of seconds (recommended 900).') }
        if ($TimeoutSeconds -lt $WaitSeconds) {
            $errs.Add('-TimeoutSeconds must be greater than or equal to -WaitSeconds.')
        }
    }

    if ($errs.Count -gt 0) {
        $msg = "Cannot continue -- the following settings are missing or invalid:`n" + (($errs | ForEach-Object { "  - $_" }) -join "`n")
        Stop-Friendly $msg $Script:Exit.Usage "Run pwsh ./WS1UEM-DeviceLogs.ps1 -Help for the full list, or -Setup to store settings."
    }

    # normalise ApiUrl -> base + /API
    $S.ApiBase = ($S.ApiUrl.TrimEnd('/'))
    if ($S.ApiBase -notmatch '/API$') { $S.ApiBase = "$($S.ApiBase)/API" }

    return $S
}

# ===========================================================================
# REGION  HTTP core
# ===========================================================================
function Connect-Uem {
    param([hashtable]$S)
    $headers = @{ 'Accept' = 'application/json' }
    $pair = "{0}:{1}" -f $S.Username, $S.Password
    $b64  = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pair))
    $headers['Authorization']  = "Basic $b64"
    $headers['aw-tenant-code'] = $S.TenantCode
    $Script:Ctx = @{ Headers = $headers; Base = $S.ApiBase }
    Write-Log "Connected to $($S.ApiBase) using Basic auth." -Level OK
    Resolve-UemRelease -S $S
}

function ConvertTo-ReleaseTag {
    # '24.10.0.7' / '2410' / '26.4' -> '2410' / '2604'  (YY.MM -> YYMM)
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $t = $Text.Trim()
    if ($t -match '^\s*(\d{2})\.(\d{1,2})\b') { return '{0}{1:d2}' -f $Matches[1], [int]$Matches[2] }
    if ($t -match '^\s*(\d{4})\s*$')          { return $Matches[1] }
    return $null
}

function Resolve-UemRelease {
    # Detect the tenant's UEM release from /system/info (v1 in every supported
    # release) so we can report it, validate it against the version matrix and
    # keep the audit trail honest. Detection never blocks the run.
    param($S)
    if ($S -and $S.UemVersion) {
        $Script:UemRelease = ConvertTo-ReleaseTag $S.UemVersion
        $Script:UemProductVer = $S.UemVersion
        Write-Log "UEM release pinned by -UemVersion: $($Script:UemRelease)." -Level INFO
    }
    elseif ($S -and $S.NoVersionCheck) {
        Write-Log 'Skipping UEM version detection (-NoVersionCheck).' -Level DEBUG
        return
    }
    else {
        $r = Invoke-UemRaw -Path '/system/info' -Version 1
        if (-not $r -or $r.Code -ne 200) {
            # NB: a 401 never reaches here -- Invoke-UemRaw fails fast on it so a
            # rejected/locked credential cannot rack up more failed logins.
            Write-Log "Could not read /system/info (HTTP $($r.Code)); continuing with the default API versions." -Level WARN
            Write-Audit 'VERSION detect=failed'
            return
        }
        $d = ConvertFrom-UemJson $r
        # property name varies by release; probe the known spellings
        $raw = $null
        foreach ($p in 'ProductVersion', 'productVersion', 'Version', 'version', 'ProductName', 'productName') {
            if ($d -and $d.PSObject.Properties.Name -contains $p -and $d.$p) { $raw = [string]$d.$p; if ($raw -match '\d') { break } }
        }
        $Script:UemProductVer = $raw
        $Script:UemRelease = ConvertTo-ReleaseTag $raw
    }

    if (-not $Script:UemRelease) {
        Write-Log 'UEM release could not be determined; using default API versions.' -Level WARN
        Write-Audit 'VERSION detect=unknown'
        return
    }

    $rel = $Script:UemRelease
    Write-Log "UEM release detected: $rel$(if ($Script:UemProductVer) { " ($($Script:UemProductVer))" })." -Level OK
    Write-Audit "VERSION release=$rel product=$($Script:UemProductVer)"

    # warn-and-proceed outside the verified matrix
    if ($rel -in $Script:FieldValidated) {
        Write-Log "UEM $rel has no shipped REST collection here but is field-validated with this tool." -Level INFO
    }
    elseif ($rel -notin $Script:KnownReleases) {
        if ([int]$rel -lt [int]$Script:MinRelease) {
            Write-Log "UEM $rel is OLDER than the verified minimum ($($Script:MinRelease)). The API calls may not exist; proceeding anyway." -Level WARN
        }
        else {
            Write-Log "UEM $rel is newer than the verified matrix ($($Script:KnownReleases -join ', ')). Proceeding -- the endpoints used are stable v1/v3 APIs." -Level WARN
        }
    }
}

function Invoke-UemRaw {
    # one call at ONE specific Accept version (no negotiation)
    param(
        [string]$Method = 'GET',
        [Parameter(Mandatory)][string]$Path,   # begins with /
        [hashtable]$Query,
        $Body,
        [int]$Version = 1,
        [switch]$AllowEmpty
    )
    $uri = $Script:Ctx.Base + $Path
    if ($Query -and $Query.Count) {
        $qs = ($Query.GetEnumerator() | ForEach-Object {
            "{0}={1}" -f [uri]::EscapeDataString($_.Key), [uri]::EscapeDataString([string]$_.Value)
        }) -join '&'
        $uri = "$uri`?$qs"
    }
    $h = @{} + $Script:Ctx.Headers
    $h['Accept'] = "application/json;version=$Version"

    # NB: not $args -- that is an automatic variable in PowerShell.
    $iwrArgs = @{ Method = $Method; Uri = $uri; Headers = $h; SkipHttpErrorCheck = $true }
    if ($null -ne $Body) {
        $iwrArgs['Body'] = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 8 }
        $iwrArgs['ContentType'] = "application/json;version=$Version"
    }
    elseif ($Method -in 'POST', 'PUT') {
        # empty-body POST/PUT: pass an empty body so Content-Length: 0 is sent
        # (UEM returns 411 otherwise). Do not set Content-Length by hand -- it
        # is a restricted header on Invoke-WebRequest.
        $iwrArgs['Body'] = ''
    }

    Write-Log "$Method $Path$(if($Query){' '+(($Query.GetEnumerator()|ForEach-Object{"$($_.Key)=$($_.Value)"}) -join '&')})" -Level DEBUG

    $attempt = 0
    while ($true) {
        $attempt++
        try {
            $resp = Invoke-WebRequest @iwrArgs
        }
        catch {
            if ($attempt -lt 3) { Start-Sleep -Seconds (2 * $attempt); continue }
            Stop-Friendly "Network error calling $Path : $($_.Exception.Message)" $Script:Exit.Auth
        }
        $code = [int]$resp.StatusCode
        if ($code -in 429, 500, 502, 503, 504 -and $attempt -lt 3) {
            Write-Log "HTTP $code on $Path, retrying ($attempt)..." -Level WARN
            Start-Sleep -Seconds (2 * $attempt); continue
        }
        Write-Log "$Method $Path -> HTTP $code" -Level DEBUG
        # FAIL FAST on 401. Every extra authenticated call after a rejected
        # credential is another failed login against the admin account, which
        # can lock it out (or extend an existing lockout), so stop immediately
        # rather than carrying on to the next request.
        if ($code -eq 401) { Stop-AuthFailure -Path $Path -Content $resp.Content }
        return [pscustomobject]@{ Code = $code; Content = $resp.Content; Response = $resp; Version = $Version }
    }
}

function Stop-AuthFailure {
    # A 401 from UEM is authentication, not authorisation -- surface the tenant's
    # own errorCode/message and point at the usual causes (expired password,
    # locked account, rotated API key) instead of a bare "HTTP 401".
    param([string]$Path, $Content)
    $code = $null; $msg = $null
    if ($Content) {
        try {
            $j = $Content | ConvertFrom-Json
            if ($j.PSObject.Properties.Name -contains 'errorCode') { $code = $j.errorCode }
            if ($j.PSObject.Properties.Name -contains 'message')   { $msg  = [string]$j.message }
        } catch {}
    }
    $detail = if ($msg) { " UEM says: $msg" } else { '' }
    $hint =
        if ($code -eq 1003) {
            'The Authorization header was missing or malformed -- check -Username/-Password (or the saved profile).'
        }
        else {
            "Most likely the admin password EXPIRED or the account is LOCKED OUT, or the REST API key (aw-tenant-code) was regenerated. Check Accounts > Administrators in the console, then re-run: pwsh ./WS1UEM-DeviceLogs.ps1 -Setup -Environment <env>. Do NOT keep re-running while locked -- each attempt can extend the lockout."
        }
    Stop-Friendly ("Authentication rejected (HTTP 401$(if ($code) { ", errorCode $code" })) on $Path.$detail") $Script:Exit.Auth $hint
}

function Test-VersionRejected {
    # Did the tenant reject the Accept version (rather than the request itself)?
    # UEM answers 406 Not Acceptable, 415, or a 400 whose body names the version.
    param($Result)
    if (-not $Result) { return $false }
    if ($Result.Code -in 406, 415) { return $true }
    if ($Result.Code -eq 400 -and $Result.Content -match '(?i)version|accept header|not\s+supported') { return $true }
    return $false
}

function Invoke-Uem {
    # Version-negotiating wrapper. Pass -EndpointKey to use the release matrix:
    # the most-preferred version is tried first and the client steps down on a
    # version rejection. The winning version is cached for the rest of the run,
    # so negotiation costs at most one extra call per endpoint.
    param(
        [string]$Method = 'GET',
        [Parameter(Mandatory)][string]$Path,
        [hashtable]$Query,
        $Body,
        [int]$Version = 1,
        [string]$EndpointKey,                  # key into $Script:ApiMatrix
        [scriptblock]$QueryForVersion,         # optional: build query per version
        [switch]$AllowEmpty
    )
    # no matrix key -> single fixed version (previous behaviour)
    if (-not $EndpointKey -or -not $Script:ApiMatrix.ContainsKey($EndpointKey)) {
        return Invoke-UemRaw -Method $Method -Path $Path -Query $Query -Body $Body -Version $Version -AllowEmpty:$AllowEmpty
    }

    $entry = $Script:ApiMatrix[$EndpointKey]
    $candidates = if ($Script:VerCache.ContainsKey($EndpointKey)) { @($Script:VerCache[$EndpointKey]) } else { @($entry.Versions) }

    $last = $null
    foreach ($v in $candidates) {
        $q = if ($QueryForVersion) { & $QueryForVersion $v } else { $Query }
        $r = Invoke-UemRaw -Method $Method -Path $Path -Query $q -Body $Body -Version $v -AllowEmpty:$AllowEmpty
        $last = $r
        if (-not (Test-VersionRejected $r)) {
            if (-not $Script:VerCache.ContainsKey($EndpointKey)) {
                $Script:VerCache[$EndpointKey] = $v
                if ($v -ne $entry.Versions[0]) {
                    Write-Log "$($entry.Label): tenant rejected v$($entry.Versions[0]); using API v$v." -Level INFO
                }
            }
            return $r
        }
        Write-Log "$($entry.Label): API v$v not accepted (HTTP $($r.Code)); trying next." -Level DEBUG
    }
    # every version rejected -- pin the lowest so we stop probing, return last
    $Script:VerCache[$EndpointKey] = @($entry.Versions)[-1]
    Write-Log "$($entry.Label): no supported API version found (tried $($entry.Versions -join ', '))." -Level WARN
    return $last
}

function ConvertFrom-UemJson {
    param($Result)
    if (-not $Result.Content) { return $null }
    try { return $Result.Content | ConvertFrom-Json } catch { return $null }
}

# ===========================================================================
# REGION  Device resolution
# ===========================================================================
function Get-DeviceBySearchBy {
    param([string]$SearchBy, [string]$Id)
    $r = Invoke-Uem -Path '/mdm/devices' -Query @{ searchby = $SearchBy; id = $Id } -EndpointKey DeviceLookup
    if ($r.Code -eq 200) { return ConvertFrom-UemJson $r }
    if ($r.Code -eq 404) { return $null }
    Stop-Friendly "Device lookup ($SearchBy=$Id) failed with HTTP $($r.Code)." $Script:Exit.Device
}

function Get-Prop {
    # read the first property that exists -- device payloads are PascalCase on
    # search v1/v2 and snake_case on v3, so every reader probes both spellings.
    param($Obj, [string[]]$Names)
    if (-not $Obj) { return $null }
    $have = $Obj.PSObject.Properties.Name
    foreach ($n in $Names) {
        if ($have -contains $n) {
            $v = $Obj.$n
            if ($null -ne $v -and "$v" -ne '') { return $v }
        }
    }
    return $null
}

function Search-Devices {
    # Returns device summary objects. Negotiates search v3 -> v2 -> v1 (all
    # three exist in 2410-2604); v3 uses snake_case query params (page_size).
    #
    # NOTE on -FriendlyName: search v3 documents a server-side friendly_name
    # filter, but on a live tenant it returned ZERO rows for both a
    # substring AND the device's exact full name, while the same query without
    # it returned every device. Sending it would silently break name lookups,
    # so the name match is ALWAYS applied client-side by the caller (which also
    # keeps the documented "contains" semantics that friendly_name lacks).
    # The parameter is accepted and ignored so callers can pass it safely; if a
    # future release fixes the filter this is the one place to re-enable it.
    param([string]$UserName, [string]$FriendlyName)

    # per-version query shape: v3 is snake_case (page_size), v1/v2 are not
    $buildQuery = {
        param([int]$v)
        $q = @{ page = 0 }
        if ($v -ge 3) { $q['page_size'] = 500 } else { $q['pagesize'] = 500 }
        if ($UserName) { $q['user'] = $UserName }
        return $q
    }

    $r = Invoke-Uem -Path '/mdm/devices/search' -EndpointKey DeviceSearch -QueryForVersion $buildQuery
    if ($r.Code -ne 200) {
        if ($r.Code -in 204, 404) { return @() }
        Stop-Friendly "Device search failed with HTTP $($r.Code)." $Script:Exit.Device
    }
    $data = ConvertFrom-UemJson $r
    $list = Get-Prop $data @('Devices', 'devices')
    $out  = @($list)

    # Shape guard: if the negotiated version returned 200 but nothing we can
    # read, drop to v1 (known-good on every release) rather than reporting
    # "no devices" because of an unexpected payload shape.
    if ($out.Count -eq 0 -and ($Script:VerCache['DeviceSearch'] -gt 1)) {
        Write-Log "Device search v$($Script:VerCache['DeviceSearch']) returned no readable devices; retrying on v1." -Level DEBUG
        $Script:VerCache['DeviceSearch'] = 1
        $r1 = Invoke-UemRaw -Path '/mdm/devices/search' -Query (& $buildQuery 1) -Version 1
        if ($r1.Code -eq 200) {
            $d1 = ConvertFrom-UemJson $r1
            $out = @(Get-Prop $d1 @('Devices', 'devices'))
        }
    }
    return $out
}

function Get-DeviceName    { param($d) Get-Prop $d @('DeviceFriendlyName', 'device_friendly_name', 'FriendlyName', 'friendly_name') }
function Get-DeviceRepName { param($d) Get-Prop $d @('DeviceReportedName', 'device_reported_name', 'HostName', 'host_name', 'LocalHostName', 'local_host_name') }
function Get-DeviceSerial  { param($d) Get-Prop $d @('SerialNumber', 'serial_number') }

function Format-DeviceLine {
    param($d, [int]$Index = -1)
    $name = (Get-DeviceName $d) ?? (Get-DeviceRepName $d) ?? '(unnamed)'
    $plat = (Get-Prop $d @('Platform', 'platform', 'device_type')) ?? $d.PlatformId?.Value
    $sn   = Get-DeviceSerial $d
    $seen = Get-Prop $d @('LastSeen', 'last_seen')
    $prefix = if ($Index -ge 0) { "  [{0,2}] " -f $Index } else { '  ' }
    return "$prefix$name  |  $plat  |  SN:$sn  |  seen:$seen"
}

function Resolve-Device {
    # returns a normalised device object with .Uuid, .Id, .Name, .Platform
    Write-Log 'Resolving device...' -Level STEP

    # 1) uuid -- resolve the full record (searchby=Uuid) so id-based calls
    #    (sync, event-log source discovery) work; fall back to uuid-only.
    if ($DeviceUuid) {
        $dev = Get-DeviceBySearchBy -SearchBy 'Uuid' -Id $DeviceUuid
        if ($dev) { return (ConvertTo-NormalDevice $dev) }
        Write-Log 'Device uuid not found via lookup; proceeding with uuid only (needs -SourceUuid to download).' -Level WARN
        return [pscustomobject]@{ Uuid = $DeviceUuid; Id = $null; Name = "(uuid:$DeviceUuid)"; Platform = $null; Ownership = $null; Serial = $null; User = $null; Raw = $null }
    }

    # 2) exact single-identifier lookups
    $idPairs = @(
        @{ v = $SerialNumber; sb = 'Serialnumber' }
        @{ v = $Udid;         sb = 'Udid' }
        @{ v = $Imei;         sb = 'ImeiNumber' }
        @{ v = $MacAddress;   sb = 'Macaddress' }
        @{ v = $DeviceId;     sb = 'DeviceId' }
    )
    foreach ($p in $idPairs) {
        if ($p.v) {
            $dev = Get-DeviceBySearchBy -SearchBy $p.sb -Id $p.v
            if (-not $dev) { Stop-Friendly "No device found for $($p.sb)=$($p.v)." $Script:Exit.Device "Double-check the value, or try -DeviceName / -User." }
            return (ConvertTo-NormalDevice $dev)
        }
    }

    # 3) name / common-name / asset / user -> search then filter client-side
    # The name match is applied client-side below on every API version: the v3
    # friendly_name filter is not dependable (see Search-Devices).
    $pool = @()
    if ($User) {
        $pool = Search-Devices -UserName $User -FriendlyName $DeviceName
        if (-not $pool -or $pool.Count -eq 0) { Stop-Friendly "User '$User' has no enrolled devices (or none visible to this account)." $Script:Exit.Device }
    }
    else {
        $pool = Search-Devices -FriendlyName $DeviceName
    }

    $found = $pool
    if ($DeviceName) {
        $found = $found | Where-Object { "$(Get-DeviceName $_)" -like "*$DeviceName*" }
    }
    if ($CommonName) {
        $found = $found | Where-Object {
            "$(Get-Prop $_ @('DeviceReportedName','device_reported_name'))" -like "*$CommonName*" -or
            "$(Get-Prop $_ @('HostName','host_name'))"                      -like "*$CommonName*" -or
            "$(Get-Prop $_ @('LocalHostName','local_host_name'))"           -like "*$CommonName*"
        }
    }
    if ($AssetNumber) {
        $found = $found | Where-Object { "$(Get-Prop $_ @('AssetNumber','asset_number'))" -eq $AssetNumber }
    }
    $found = @($found)

    if ($found.Count -eq 0) { Stop-Friendly 'No devices matched the given criteria.' $Script:Exit.Device 'Loosen the filter or use an exact identifier like -SerialNumber.' }

    if ($found.Count -eq 1) { return (ConvertTo-NormalDevice $found[0]) }

    # multiple matches
    if ($User -and -not ($DeviceName -or $CommonName -or $AssetNumber)) {
        # -User listing: show the list
        Write-Host ''
        Write-Bar (" Devices enrolled to '$User'  ($($found.Count))") -Fg White -Bg DarkCyan
        for ($i = 0; $i -lt $found.Count; $i++) { Write-Host (Format-DeviceLine $found[$i] $i) -ForegroundColor Gray }
        Write-Host ''
    }
    if ($Pipeline -or $Force) {
        Stop-Friendly "Selector matched $($found.Count) devices; refusing to guess in automated mode." $Script:Exit.Device 'Narrow with -SerialNumber/-Udid/-DeviceUuid, or run interactively to choose.'
    }

    # interactive pick
    if (-not ($User -and -not ($DeviceName -or $CommonName -or $AssetNumber))) {
        Write-Host ''
        Write-Bar " $($found.Count) devices matched -- choose one" -Fg White -Bg DarkCyan
        for ($i = 0; $i -lt $found.Count; $i++) { Write-Host (Format-DeviceLine $found[$i] $i) -ForegroundColor Gray }
    }
    $sel = Read-Host 'Enter the number of the device (or blank to cancel)'
    if ([string]::IsNullOrWhiteSpace($sel)) { Stop-Friendly 'Cancelled.' $Script:Exit.Device }
    if ($sel -notmatch '^\d+$' -or [int]$sel -ge $found.Count) { Stop-Friendly "Invalid selection '$sel'." $Script:Exit.Device }
    return (ConvertTo-NormalDevice $found[[int]$sel])
}

function ConvertTo-NormalDevice {
    # Accepts either payload shape: PascalCase (device lookup, search v1/v2) or
    # snake_case (search v3). Id may be a scalar or an {Value=} wrapper.
    param($d)
    $id = Get-Prop $d @('Id', 'id', 'DeviceId', 'device_id')
    if ($id -is [pscustomobject]) { $id = Get-Prop $id @('Value', 'value') }
    $uuid = Get-Prop $d @('Uuid', 'uuid', 'DeviceUuid', 'device_uuid')
    [pscustomobject]@{
        Uuid     = $uuid
        Id       = $id
        Name     = (Get-DeviceName $d) ?? (Get-DeviceRepName $d) ?? "(id:$id)"
        Platform = (Get-Prop $d @('Platform', 'platform', 'device_type')) ?? $d.PlatformId?.Value
        Ownership = Get-Prop $d @('Ownership', 'ownership')
        Serial   = Get-DeviceSerial $d
        User     = Get-Prop $d @('UserName', 'user_name', 'EnrollmentUserName', 'enrollment_user_name')
        Raw      = $d
    }
}

# ===========================================================================
# REGION  Log request / sync / retrieve
# ===========================================================================
function Show-OwnershipWarning {
    # UEM accepts a log request for an Employee Owned Windows device (202), but
    # its privacy settings do not offer the command for that ownership type: the
    # Hub cannot read what it gets and no log is uploaded. Other platforms are
    # not affected. Ownership is E (v1/v2 payloads) or EMPLOYEE_OWNED (v3).
    param($Device)
    if ("$($Device.Platform)" -notmatch '^win_?rt$' -or "$($Device.Ownership)" -notmatch '^E(MPLOYEE.*)?$') { return }
    Write-Log "$($Device.Name) is an Employee Owned Windows device. UEM accepts the log request, but expect no log to arrive." -Level WARN
    Write-Log 'Change it to Corporate - Dedicated first (console: More Actions > Edit Device). That also changes its privacy settings and allows a full device wipe.' -Level WARN
}

function Request-DeviceLog {
    param($Device, [string]$SourceName, [string]$LevelName, [int]$DurationMin)
    $body = @{ DeviceLogSource = $SourceName.ToUpper(); DeviceLogDuration = $DurationMin }
    if ($SourceName -ne 'Network') { $body['DeviceLogLevel'] = $LevelName.ToUpper() }

    $idForCmd = if ($Device.Id) { $Device.Id } else { $Device.Uuid }
    $searchBy = if ($Device.Id) { 'DeviceId' } else { 'Uuid' }

    Write-Log "Requesting $SourceName log (level $LevelName, ${DurationMin}m) from $($Device.Name)..." -Level STEP
    $r = Invoke-Uem -Method POST -Path '/mdm/devices/commands/requestdevicelog' `
            -Query @{ searchby = $searchBy; id = $idForCmd } -Body $body -EndpointKey RequestLog
    switch ($r.Code) {
        202 { Write-Log "$SourceName log request accepted." -Level OK; return $true }
        412 { Write-Log "A previous $SourceName log request is still in progress; will look for its results." -Level WARN; return $true }
        400 { Stop-Friendly "Log request rejected (HTTP 400). The device may not support the '$SourceName' source, or is not enrolled." $Script:Exit.Request "Try a different -Source (e.g. Agent) or check the device platform." }
        404 { Stop-Friendly "Device not found when requesting logs (HTTP 404)." $Script:Exit.Request }
        default { Stop-Friendly "Log request failed with HTTP $($r.Code)." $Script:Exit.Request }
    }
}

function Stop-DeviceLog {
    # Cancel an in-progress on-device log capture.
    # POST /mdm/devices/commands/stopdevicelog -- v1 in 2410 through 2604.
    param($Device)
    $idForCmd = if ($Device.Id) { $Device.Id } else { $Device.Uuid }
    $searchBy = if ($Device.Id) { 'DeviceId' } else { 'Uuid' }

    Write-Log "Stopping any in-progress log capture on $($Device.Name)..." -Level STEP
    $r = Invoke-Uem -Method POST -Path '/mdm/devices/commands/stopdevicelog' `
            -Query @{ searchby = $searchBy; id = $idForCmd } -EndpointKey StopLog
    switch ($r.Code) {
        { $_ -in 200, 202, 204 } { Write-Log 'Stop-log command accepted.' -Level OK; return $true }
        404 { Write-Log 'No device (or no active capture) found for the stop-log command.' -Level WARN; return $false }
        default {
            Write-Log "Stop-log command returned HTTP $($r.Code)." -Level WARN
            return $false
        }
    }
}

function Sync-Device {
    param($Device)
    if (-not $Device.Id) { Write-Log 'Skipping sync: numeric device id unknown (used -DeviceUuid).' -Level WARN; return }
    Write-Log "Forcing device check-in on $($Device.Name)..." -Level STEP
    # SyncDevice works on Apple and Android (501 "not supported for device type:
    # WinRT" on Windows); DeviceQuery triggers an MDM check-in across platforms. Try Sync
    # first, fall back to DeviceQuery so the device picks up the pending log job.
    foreach ($cmd in 'SyncDevice', 'DeviceQuery') {
        $r = Invoke-Uem -Method POST -Path "/mdm/devices/$($Device.Id)/commands" -Query @{ command = $cmd } -EndpointKey DeviceCommand
        if ($r.Code -in 200, 202) { Write-Log "Check-in command '$cmd' sent." -Level OK; return }
        if ($r.Code -eq 501) { Write-Log "'$cmd' not supported for this device type; trying next." -Level DEBUG; continue }
        Write-Log "'$cmd' returned HTTP $($r.Code); trying next." -Level DEBUG
    }
    Write-Log 'Could not send a check-in/sync command (continuing anyway).' -Level WARN
}

function Get-CandidateSources {
    # discover candidate source uuids from the device event log. The UEM API has
    # no "list log sources" endpoint, but each log-related event-log entry
    # (RequestLogRequested / RequestLogConfirmed / ...) carries a Uuid that the
    # /sources/{sourceUuid}/logs endpoint accepts. We probe each of them.
    param($Device)
    if (-not $Device.Id) { return @() }
    $r = Invoke-Uem -Path "/mdm/devices/$($Device.Id)/eventlog" -Query @{ pagesize = 250; dayrange = 1 } -EndpointKey EventLog
    if ($r.Code -ne 200) { return @() }
    $data = ConvertFrom-UemJson $r
    if (-not $data -or -not ($data.PSObject.Properties.Name -contains 'DeviceEventLogEntries')) { return @() }
    $cands = [System.Collections.Generic.List[string]]::new()
    foreach ($e in $data.DeviceEventLogEntries) {
        if ("$($e.Event)" -match 'log' -and $e.Uuid) {
            if (-not $cands.Contains($e.Uuid)) { $cands.Add($e.Uuid) }
        }
    }
    return $cands
}

function Get-LogsFromSource {
    param($Device, [string]$SrcUuid)
    $r = Invoke-Uem -Path "/mdm/devices/$($Device.Uuid)/sources/$SrcUuid/logs" -EndpointKey SourceLogs
    if ($r.Code -ne 200) { return $null }
    return (ConvertFrom-UemJson $r)
}

function Save-LogEntries {
    param($Device, [string]$SrcUuid, $LogsResponse, [string]$OutDir)
    $written = @()
    $i = 0
    foreach ($entry in @($LogsResponse.logs)) {
        $i++
        if (-not $entry.log_data) { continue }
        try { $bytes = [Convert]::FromBase64String($entry.log_data) }
        catch { Write-Log "Log entry $i under $SrcUuid was not valid base64; skipping." -Level WARN; continue }

        # sniff a sensible extension
        $ext = '.log'
        if ($bytes.Length -ge 2 -and $bytes[0] -eq 0x50 -and $bytes[1] -eq 0x4B) { $ext = '.zip' }
        elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0x1F -and $bytes[1] -eq 0x8B) { $ext = '.gz' }

        $safeName = ($Device.Name -replace '[^\w\.-]', '_')
        $gen = if ($entry.generated_at) { ($entry.generated_at -replace '[^\w]', '') } else { 'log' }
        $short = if ($entry.uuid) { ($entry.uuid -split '-')[0] } else { $i }
        $file = Join-Path $OutDir ("{0}_{1}_{2}{3}" -f $safeName, $gen, $short, $ext)
        [System.IO.File]::WriteAllBytes((Resolve-FullPath $file), $bytes)
        Write-Log "Saved $([math]::Round($bytes.Length/1KB,1)) KB -> $([System.IO.Path]::GetFileName($file))" -Level OK
        $written += [pscustomobject]@{ File = $file; Bytes = $bytes.Length; SourceUuid = $SrcUuid; GeneratedAt = $entry.generated_at; LogUuid = $entry.uuid }
    }
    return $written
}

function Invoke-DownloadPass {
    # one discovery + download sweep; returns the files written (possibly empty)
    param($Device, [string]$OutDir)
    $written = @()
    $sources = if ($SourceUuid) { @($SourceUuid) } else { @(Get-CandidateSources -Device $Device) }
    foreach ($s in $sources) {
        $resp = Get-LogsFromSource -Device $Device -SrcUuid $s
        if ($resp -and [int]($resp.total_results) -gt 0) {
            Write-Log "Found $($resp.total_results) log entry(ies) under source $s." -Level OK
            $w = Save-LogEntries -Device $Device -SrcUuid $s -LogsResponse $resp -OutDir $OutDir
            if ($w) { $written += $w }
        }
    }
    return $written
}

function Wait-AndDownload {
    # poll until logs land or the timeout elapses; returns files (may be empty --
    # the caller decides how to report a timeout, so batches can continue).
    param($Device, [string]$OutDir, [int]$WaitSec, [int]$TimeoutSec)

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $all = @()

    Write-Log "Waiting up to $TimeoutSec s for logs from $($Device.Name) (poll every $WaitSec s)..." -Level STEP
    while ($true) {
        $all = @(Invoke-DownloadPass -Device $Device -OutDir $OutDir)
        if ($all.Count -gt 0) { break }
        $remaining = [int]($deadline - (Get-Date)).TotalSeconds
        if ($remaining -le 0) { break }
        Write-Log "No logs yet; $remaining s remaining..." -Level INFO
        Start-Sleep -Seconds ([math]::Min($WaitSec, $remaining))
    }
    return $all
}

# ===========================================================================
# REGION  Console attachments (device-log ZIPs)
#   The requested device logs (Hub/System "Request Device Log" results) land in
#   the console under Device > Attachments > Documents, NOT in the REST API.
#   They are only reachable via the console web app (cnNNNN.awmdm.com) with an
#   ADMIN SESSION COOKIE -- aw-tenant-code/OAuth are rejected ("session
#   expired"). Flow (discovered + verified live):
#     login  : two-step form POST to /AirWatch/Login/Login/Login-User
#     list   : GET /AirWatch/DeviceAttachments/ViewAttachments/{deviceId}
#              (header X-Requested-With: XMLHttpRequest) -> HTML w/ ShowDocumentAsync links
#     get    : GET /AirWatch/DeviceAttachments/ShowDocumentAsync/{attId}?entityId={deviceId}
#              -> application/zip (Content-Disposition filename)
# ===========================================================================
function Resolve-ConsoleBase {
    # derive the console host (cnNNNN) from the API host (asNNNN) unless -ConsoleUrl given
    param([string]$ApiUrl, [string]$ConsoleUrl)
    if ($ConsoleUrl) { return $ConsoleUrl.TrimEnd('/') }
    if (-not $ApiUrl) { return $null }
    $u = [uri]($ApiUrl -replace '/API/?$', '')
    $h = $u.Host
    if ($h -match '^as(\d.*)$') { $h = "cn$($Matches[1])" }   # asNNNN.awmdm.com -> cnNNNN.awmdm.com
    return "$($u.Scheme)://$h"
}

function ConvertFrom-TenantNumber {
    # accept a console tenant like CN0000 (or cn0000 / 0000) and derive the API URL
    # (CN -> as). A full https URL is passed through unchanged.
    param([string]$Tenant)
    if ([string]::IsNullOrWhiteSpace($Tenant)) { return $null }
    $Tenant = $Tenant.Trim()
    if ($Tenant -match '^https?://') { return $Tenant.TrimEnd('/') }
    $num = ($Tenant -replace '(?i)^cn', '') -replace '[^0-9]', ''
    if (-not $num) { return $null }
    return "https://as$num.awmdm.com"
}

function Get-HtmlHiddenFields {
    # pull <input> name/value pairs (anti-forgery token, Hash, etc.) from login HTML
    param([string]$Html)
    $fields = @{}
    if (-not $Html) { return $fields }
    foreach ($m in [regex]::Matches($Html, '(?is)<input\b[^>]*>')) {
        $tag = $m.Value
        $name = if ($tag -match 'name\s*=\s*"([^"]*)"') { $Matches[1] } else { $null }
        $val  = if ($tag -match 'value\s*=\s*"([^"]*)"') { $Matches[1] } else { '' }
        if ($name -and -not $fields.ContainsKey($name)) { $fields[$name] = [System.Net.WebUtility]::HtmlDecode($val) }
    }
    return $fields
}

function Connect-Console {
    # returns a WebSession carrying the console admin session cookies
    param([string]$ConsoleBase, [string]$User, [string]$Pass, [string]$Cookie)
    $sess = [Microsoft.PowerShell.Commands.WebRequestSession]::new()

    # cookie-paste path (SSO/MFA): build the session from a pasted cookie string
    if ($Cookie) {
        $chost = ([uri]$ConsoleBase).Host
        foreach ($pair in ($Cookie -split ';')) {
            $kv = $pair.Trim() -split '=', 2
            if ($kv.Count -eq 2 -and $kv[0].Trim()) {
                try { $sess.Cookies.Add([System.Net.Cookie]::new($kv[0].Trim(), $kv[1].Trim(), '/', $chost)) } catch {}
            }
        }
        Write-Log 'Using pasted console session cookie.' -Level OK
        Write-Audit "CONSOLE auth=cookie base=$ConsoleBase"
        return $sess
    }

    if (-not $User -or -not $Pass) {
        Stop-Friendly 'Console login needs a username and password (or use -ConsoleCookie for SSO).' $Script:Exit.Auth 'Basic profiles reuse -Username/-Password automatically; otherwise set -ConsoleUser/-ConsolePassword or paste -ConsoleCookie.'
    }
    $iwr = @{ WebSession = $sess; MaximumRedirection = 5; ErrorAction = 'Stop' }
    Write-Log "Console login as '$User' at $ConsoleBase ..." -Level STEP
    # 1) GET login page -> anti-forgery token + hidden fields
    $r1 = Invoke-WebRequest -Uri "$ConsoleBase/AirWatch/Login" @iwr
    $f1 = Get-HtmlHiddenFields ([string]$r1.Content)
    # 2) POST username (username-first step)
    $b2 = @{ UserName = $User; '__RequestVerificationToken' = $f1['__RequestVerificationToken']; Hash = $f1['Hash']; IsPasswordFieldVisible = 'False'; ReturnUrl = ''; RememberUsername = 'false' }
    $r2 = Invoke-WebRequest -Uri "$ConsoleBase/AirWatch/Login/Login/Login-User" -Method Post -Body $b2 @iwr
    $f2 = Get-HtmlHiddenFields ([string]$r2.Content)
    # 3) POST password (carry the freshest token/Hash from the password page)
    $tok  = if ($f2['__RequestVerificationToken']) { $f2['__RequestVerificationToken'] } else { $f1['__RequestVerificationToken'] }
    $hash = if ($f2['Hash']) { $f2['Hash'] } else { $f1['Hash'] }
    $b3 = @{ UserName = $User; Password = $Pass; '__RequestVerificationToken' = $tok; Hash = $hash; IsPasswordFieldVisible = 'True'; ReturnUrl = '' }
    Invoke-WebRequest -Uri "$ConsoleBase/AirWatch/Login/Login/Login-User" -Method Post -Body $b3 @iwr | Out-Null
    Write-Log 'Console login submitted.' -Level OK
    Write-Audit "CONSOLE auth=login user=$User base=$ConsoleBase"
    return $sess
}

function Get-ConsoleAttachmentList {
    # GET ViewAttachments; return attachment items (Document/Image/Link)
    param([string]$ConsoleBase, $Session, [string]$DeviceId, [switch]$WithImages, [switch]$WithLinks, [string]$DumpDir)
    $r = Invoke-WebRequest -Uri "$ConsoleBase/AirWatch/DeviceAttachments/ViewAttachments/$DeviceId" `
            -WebSession $Session -Headers @{ 'X-Requested-With' = 'XMLHttpRequest' } -MaximumRedirection 5 -ErrorAction Stop
    $html = [string]$r.Content
    # A rejected login is answered with a redirect to the login page (HTTP 200
    # after the redirect), which contains no attachments. Without this check a
    # wrong password would read as "nothing uploaded yet".
    $landed = [string]$r.BaseResponse.RequestMessage.RequestUri.AbsolutePath
    if ($landed -match '(?i)/AirWatch/Login') {
        Stop-Friendly 'The console sent the request back to its login page, so the console login was not accepted.' $Script:Exit.Auth 'Check the console username and password (it must be a Basic, non-SSO admin). For SSO/MFA admins, paste a fresh session cookie via -ConsoleCookie. Do not keep re-running with a wrong password: that can lock the account.'
    }
    if ($html -match '"IsSessionExpired"\s*:\s*true' -or $html -match 'Your Session Has Expired') {
        Stop-Friendly 'Console session is not authenticated (session expired). Check the console credentials, or the pasted -ConsoleCookie.' $Script:Exit.Auth 'For SSO/MFA logins, paste a fresh session cookie via -ConsoleCookie.'
    }
    if ($DumpDir) {
        try {
            $dumpFile = Join-Path $DumpDir ("attachments_{0}.html" -f $DeviceId)
            Set-Content -LiteralPath $dumpFile -Value $html -Encoding utf8
            Write-Log "Dumped raw attachment HTML -> $([System.IO.Path]::GetFileName($dumpFile))" -Level INFO
        } catch {}
    }
    $items = @()

    # DOCUMENTS -- the Hub/System log ZIPs (verified live: ShowDocumentAsync).
    #   We also read each row's filename + date so the "newest upload only"
    #   default can isolate a single upload batch. Log ZIP names embed a
    #   timestamp (e.g. Hub_Complete_Report-2026-08-02_00-15-03.zip) which sorts
    #   chronologically; we prefer that, then an M/D/YYYY date, else the id.
    foreach ($m in [regex]::Matches($html, 'ShowDocumentAsync/(\d+)\?entityId=(\d+)')) {
        $id = $m.Groups[1].Value; $did = $m.Groups[2].Value
        $lo = [math]::Max(0, $m.Index - 400); $hi = [math]::Min($html.Length, $m.Index + 1200)
        $win = $html.Substring($lo, $hi - $lo)
        $name = $null
        $am = [regex]::Match($win, ('ShowDocumentAsync/{0}\?entityId={1}"[^>]*>\s*([^<]+?)\s*<' -f $id, $did))
        if ($am.Success -and $am.Groups[1].Value.Trim()) { $name = [System.Net.WebUtility]::HtmlDecode($am.Groups[1].Value.Trim()) }
        if (-not $name) { $fm = [regex]::Match($win, '([\w\-. ]+?\.(?:zip|log|gz))'); if ($fm.Success) { $name = $fm.Groups[1].Value.Trim() } }
        $stamp = ''
        $sm = if ($name) { [regex]::Match($name, '(\d{4}-\d{2}-\d{2}[_-]\d{2}-\d{2}-\d{2})') } else { $null }
        if ($sm -and $sm.Success) { $stamp = $sm.Groups[1].Value }
        else {
            $dm = [regex]::Match($win, '(\d{1,2}/\d{1,2}/\d{4}\s+\d{1,2}:\d{2}(?::\d{2})?\s*[AP]M)')
            if ($dm.Success) { $stamp = $dm.Groups[1].Value }
        }
        $items += [pscustomobject]@{ Type = 'Document'; Id = $id; DeviceId = $did; DownloadPath = "/AirWatch/DeviceAttachments/$($m.Value)"; Name = $name; Stamp = $stamp }
    }

    # IMAGES -- ShowImageAsync mirrors ShowDocumentAsync on the same controller.
    # (Best-effort: the lab had no image attachments to verify the exact route;
    #  ImageId-style links are also captured as a fallback.)
    if ($WithImages) {
        foreach ($m in [regex]::Matches($html, 'ShowImageAsync/(\d+)\?entityId=(\d+)')) {
            $items += [pscustomobject]@{ Type = 'Image'; Id = $m.Groups[1].Value; DeviceId = $m.Groups[2].Value; DownloadPath = "/AirWatch/DeviceAttachments/$($m.Value)" }
        }
        foreach ($m in [regex]::Matches($html, 'href="(/AirWatch/DeviceAttachments/[^"]*\?ImageId=(\d+)[^"]*)"')) {
            $items += [pscustomobject]@{ Type = 'Image'; Id = $m.Groups[2].Value; DeviceId = $DeviceId; DownloadPath = $m.Groups[1].Value }
        }
    }

    # LINKS -- URL attachments (nothing to download; we record URL + title).
    if ($WithLinks) {
        $lsec = [regex]::Match($html, '(?is)id="attachment_links".*?(?=id="attachment_|$)').Value
        foreach ($h in [regex]::Matches($lsec, 'href="(https?://[^"#][^"]*)"[^>]*>\s*([^<]*?)\s*</a>')) {
            $items += [pscustomobject]@{ Type = 'Link'; Url = $h.Groups[1].Value; Title = $h.Groups[2].Value.Trim(); DeviceId = $DeviceId }
        }
    }
    Write-Audit "CONSOLE list device=$DeviceId -> $(@($items).Count) attachment item(s) (images=$([bool]$WithImages) links=$([bool]$WithLinks))"
    # links carry a Url instead of an Id, so both are part of the unique key
    return @($items | Sort-Object Type, Id, Url -Unique)
}

function Save-ConsoleAttachment {
    # download one attachment to disk; returns file info or $null
    param([string]$ConsoleBase, $Session, [string]$DownloadPath, [string]$OutDir, [string]$FallbackName)
    $r = Invoke-WebRequest -Uri "$ConsoleBase$DownloadPath" -WebSession $Session `
            -Headers @{ 'X-Requested-With' = 'XMLHttpRequest' } -MaximumRedirection 5 -ErrorAction Stop
    $ct = (($r.Headers['Content-Type']) -join ';')
    if ($ct -match 'application/json') { Write-Log "Attachment $DownloadPath returned JSON (likely session expired); skipping." -Level WARN; return $null }
    $cd = (($r.Headers['Content-Disposition']) -join ';')
    $fn = if ($cd -match 'filename\*?=(?:UTF-8'''')?"?([^";]+)"?') { [System.Net.WebUtility]::UrlDecode($Matches[1].Trim().Trim('"')) } elseif ($FallbackName) { $FallbackName } else { 'attachment.bin' }
    $fn = ($fn -replace '[^\w\.\-]', '_')
    $out = Join-Path $OutDir $fn
    for ($n = 2; Test-Path -LiteralPath $out; $n++) {
        # two attachments can share a file name; keep both
        $out = Join-Path $OutDir ('{0}_{1}{2}' -f [IO.Path]::GetFileNameWithoutExtension($fn), $n, [IO.Path]::GetExtension($fn))
    }
    $stream = $r.RawContentStream
    if ($stream.CanSeek) { $stream.Position = 0 }
    $fs = [System.IO.File]::Create((Resolve-FullPath $out))
    try { $stream.CopyTo($fs) } finally { $fs.Dispose() }
    Write-Audit "CONSOLE download $DownloadPath -> $([IO.Path]::GetFileName($out))"
    return [pscustomobject]@{ File = $out; Bytes = (Get-Item -LiteralPath $out).Length; SourcePath = $DownloadPath }
}

function Select-NewestBatch {
    # from a set of Document items, keep only the newest UPLOAD batch: the docs
    # sharing the max filename-timestamp (Hub_..._2026-08-02_00-15-03.zip). Falls
    # back to the single highest id when no timestamps could be read.
    param($Docs)
    $docs = @($Docs)
    if ($docs.Count -le 1) { return $docs }
    $stamped = @($docs | Where-Object { $_.Stamp -match '^\d{4}-\d{2}-\d{2}' })
    if ($stamped.Count) {
        $newest = ($stamped | Sort-Object Stamp -Descending | Select-Object -First 1).Stamp
        return @($docs | Where-Object { $_.Stamp -eq $newest })
    }
    Write-Log 'Could not read upload timestamps from the console; taking only the highest-id document. Use -AllPreviousLogs for everything, or -DumpAttachmentHtml to help tune this.' -Level WARN
    return @($docs | Sort-Object { [int64]$_.Id } -Descending | Select-Object -First 1)
}

function Invoke-ConsoleCollect {
    # orchestrate: (re)use a console session, list + download the device's attachments.
    # Default = newest upload batch only; -AllPreviousLogs = every ZIP the console holds.
    param($Device, $S, [string]$OutDir)
    if (-not $Device.Id) { Stop-Friendly 'Console attachment collection needs the numeric device id (use -DeviceId/-SerialNumber, not just -DeviceUuid).' $Script:Exit.Device }
    if (-not $Script:ConsoleSession) {
        $Script:ConsoleSession = Connect-Console -ConsoleBase $S.ConsoleBase -User $S.ConsoleUser -Pass $S.ConsolePassword -Cookie $S.ConsoleCookie
    }
    Write-Log "Listing console attachments for $($Device.Name) (device $($Device.Id))..." -Level STEP
    $items = @(Get-ConsoleAttachmentList -ConsoleBase $S.ConsoleBase -Session $Script:ConsoleSession -DeviceId $Device.Id -WithImages:$S.IncludeImages -WithLinks:$S.IncludeLinks -DumpDir $(if ($S.DumpAttachmentHtml) { $OutDir } else { $null }))

    $docs = @($items | Where-Object { $_.Type -eq 'Document' })
    if (-not $S.AllPreviousLogs -and $docs.Count -gt 1) {
        $keep = @(Select-NewestBatch -Docs $docs)
        Write-Log "Newest upload only: $($keep.Count) of $($docs.Count) document(s) (use -AllPreviousLogs for all prior logs)." -Level INFO
        $docs = $keep
    }
    $toGet = @($docs) + @($items | Where-Object { $_.Type -eq 'Image' })

    $written = @()
    foreach ($it in $toGet) {
        $w = Save-ConsoleAttachment -ConsoleBase $S.ConsoleBase -Session $Script:ConsoleSession -DownloadPath $it.DownloadPath -OutDir $OutDir -FallbackName "$($it.Type)_$($it.Id).bin"
        if ($w) { Write-Log "Saved $([math]::Round($w.Bytes/1KB,1)) KB -> $([System.IO.Path]::GetFileName($w.File))" -Level OK; $written += $w }
    }
    $links = @($items | Where-Object { $_.Type -eq 'Link' })
    if ($links.Count) {
        ($links | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $OutDir 'links.json') -Encoding utf8
        Write-Log "$($links.Count) link attachment(s) written to links.json" -Level OK
    }
    if ($written.Count -eq 0 -and $links.Count -eq 0) { Write-Log "No console attachments found for $($Device.Name)." -Level WARN }
    return $written
}

function Wait-AndCollect {
    # Pipeline + attachments: poll BOTH the REST sources/logs AND the console
    # attachments, downloading each NEW ZIP the moment it appears (they upload
    # within seconds, whereas the REST endpoint never returns them, so the old
    # REST-only wait sat idle for the whole timeout). $Baseline.Ids holds the
    # Document/Image ids that existed BEFORE the request, so previously-uploaded
    # logs are never re-pulled.
    #   -FinishOnFirst : stop after the first ZIP downloads.
    #   default        : keep polling until the timeout so additional ZIPs that
    #                    trickle in later are also captured.
    param($Device, $S, [string]$OutDir, [int]$WaitSec, [int]$TimeoutSec, [hashtable]$Baseline, [switch]$FinishOnFirst)

    $deadline     = (Get-Date).AddSeconds($TimeoutSec)
    $written      = @()
    $linksWritten = $false
    $mode = if ($FinishOnFirst) { 'finish on first log' } else { 'full wait -- catch stragglers' }
    Write-Log "Waiting up to $TimeoutSec s for logs from $($Device.Name) -- REST + console attachments, $mode (poll every $WaitSec s)..." -Level STEP

    while ($true) {
        $foundThisPass = 0

        # 1) REST sources/logs -- for log types the documented API does return
        $rest = @(Invoke-DownloadPass -Device $Device -OutDir $OutDir)
        if ($rest.Count) { $written += $rest; $foundThisPass += $rest.Count }

        # 2) console attachments -- download only the NEW documents/images
        $items = @(Get-ConsoleAttachmentList -ConsoleBase $S.ConsoleBase -Session $Script:ConsoleSession -DeviceId $Device.Id -WithImages:$S.IncludeImages -WithLinks:$S.IncludeLinks -DumpDir $(if ($S.DumpAttachmentHtml) { $OutDir } else { $null }))
        foreach ($it in @($items | Where-Object { $_.Type -in 'Document', 'Image' })) {
            $key = "$($it.Type):$($it.Id)"
            if ($Baseline.Ids.Contains($key)) { continue }
            $w = Save-ConsoleAttachment -ConsoleBase $S.ConsoleBase -Session $Script:ConsoleSession -DownloadPath $it.DownloadPath -OutDir $OutDir -FallbackName "$($it.Type)_$($it.Id).bin"
            if ($w) { Write-Log "Saved $([math]::Round($w.Bytes/1KB,1)) KB -> $([System.IO.Path]::GetFileName($w.File))" -Level OK; $written += $w; $foundThisPass++; [void]$Baseline.Ids.Add($key) }
        }
        $links = @($items | Where-Object { $_.Type -eq 'Link' })
        if ($links.Count -and -not $linksWritten) {
            ($links | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $OutDir 'links.json') -Encoding utf8
            Write-Log "$($links.Count) link attachment(s) written to links.json" -Level OK
            $linksWritten = $true
        }

        # stop early only when the user asked to finish on the first log
        if ($FinishOnFirst -and $written.Count) { Write-Log 'First log captured; finishing (-FinishOnFirstLog).' -Level OK; break }

        $remaining = [int]($deadline - (Get-Date)).TotalSeconds
        if ($remaining -le 0) { break }
        if ($foundThisPass -gt 0)     { Write-Log "$($written.Count) log(s) captured; still watching for more ($remaining s remaining)..." -Level INFO }
        elseif ($written.Count -gt 0) { Write-Log "$($written.Count) log(s) captured; watching for stragglers ($remaining s remaining)..." -Level INFO }
        else                          { Write-Log "No logs yet; $remaining s remaining..." -Level INFO }
        Start-Sleep -Seconds ([math]::Min($WaitSec, $remaining))
    }
    return $written
}

# ===========================================================================
# REGION  Per-device executor + profile helper
# ===========================================================================
function ConvertTo-ProfileData {
    param($S, [string]$Name)
    $envName = if ($Name) { $Name } elseif ($S.ProfileName) { $S.ProfileName } else { 'default' }
    @{
        Environment  = $envName; SchemaVersion = '1.0'
        ApiUrl = $S.ApiUrl; AuthType = 'Basic'; OutputFolder = $S.OutputFolder
        Username = $S.Username; Password = $S.Password; TenantCode = $S.TenantCode
        DefaultSource = $(if ($S.Sources) { $S.Sources[0] } else { 'Agent' })
        DefaultLevel  = $(if ($S.Level) { $S.Level } else { 'Debug' })
    }
}

function Invoke-DeviceAction {
    # execute the chosen action against ONE device; returns a result object.
    # -Batch: don't abort the whole run when one device has no logs / times out.
    param($Device, $S, [string]$OutBase, [string]$Stamp, [switch]$Batch)

    $devFolder = Join-Path $OutBase (("{0}_{1}" -f ($Device.Name -replace '[^\w\.-]', '_'), $Stamp))
    New-Item -ItemType Directory -Path $devFolder -Force | Out-Null

    $written  = @()
    $synced   = $false
    $timedOut = $false
    $pipelineCollected = $false

    # the wizard (-Batch) has already warned, before its confirmation prompt
    if ($S.Action -in 'RequestOnly', 'Pipeline' -and -not $Batch) { Show-OwnershipWarning -Device $Device }

    switch ($S.Action) {
        'RequestOnly' {
            foreach ($src in $S.Sources) {
                Request-DeviceLog -Device $Device -SourceName $src -LevelName $S.Level -DurationMin $S.Duration | Out-Null
            }
            if ($S.Sync) { Sync-Device -Device $Device; $synced = $true }
        }
        'StopLog' {
            Stop-DeviceLog -Device $Device | Out-Null
        }
        'DownloadOnly' {
            if ($S.Sync) { Sync-Device -Device $Device; $synced = $true }
            Write-Log "Checking UEM for already-uploaded logs on $($Device.Name)..." -Level STEP
            $written = @(Invoke-DownloadPass -Device $Device -OutDir $devFolder)
            if ($written.Count -eq 0) {
                # the Hub/System log ZIPs live in the console, not the REST API -- so
                # an empty REST result is expected when we're also collecting them.
                if ($S.CollectAttachments) { Write-Log "Nothing in the REST log API for $($Device.Name); checking the console attachments next." -Level INFO }
                elseif ($Batch) { Write-Log "No logs available yet for $($Device.Name)." -Level WARN }
                else { Stop-Friendly 'No logs are available for this device yet.' $Script:Exit.Timeout "Request logs first (default mode / -RequestOnly), give the device time to check in, then re-run -DownloadOnly; or use -Pipeline to request and wait in one step." }
            }
        }
        'Pipeline' {
            # When also collecting console attachments, snapshot the console's
            # EXISTING documents BEFORE requesting so the wait only downloads THIS
            # run's ZIPs -- previously-uploaded logs are never re-pulled.
            $baseline = $null
            if ($S.CollectAttachments) {
                if (-not $Device.Id) { Stop-Friendly 'Console attachment collection needs the numeric device id (use -DeviceId/-SerialNumber, not just -DeviceUuid).' $Script:Exit.Device }
                if (-not $Script:ConsoleSession) {
                    $Script:ConsoleSession = Connect-Console -ConsoleBase $S.ConsoleBase -User $S.ConsoleUser -Pass $S.ConsolePassword -Cookie $S.ConsoleCookie
                }
                $baseItems = @(Get-ConsoleAttachmentList -ConsoleBase $S.ConsoleBase -Session $Script:ConsoleSession -DeviceId $Device.Id -WithImages:$S.IncludeImages -DumpDir $(if ($S.DumpAttachmentHtml) { $devFolder } else { $null }))
                $baseline = @{ Ids = [System.Collections.Generic.HashSet[string]]::new() }
                foreach ($b in @($baseItems | Where-Object { $_.Type -in 'Document', 'Image' })) { [void]$baseline.Ids.Add("$($b.Type):$($b.Id)") }
                Write-Log "Console baseline: $($baseline.Ids.Count) existing document/image attachment(s) before request." -Level INFO
            }

            foreach ($src in $S.Sources) {
                Request-DeviceLog -Device $Device -SourceName $src -LevelName $S.Level -DurationMin $S.Duration | Out-Null
            }
            Sync-Device -Device $Device; $synced = $true

            if ($S.CollectAttachments) {
                $written = @(Wait-AndCollect -Device $Device -S $S -OutDir $devFolder -WaitSec $S.WaitSeconds -TimeoutSec $S.TimeoutSeconds -Baseline $baseline -FinishOnFirst:$S.FinishOnFirstLog)
                $pipelineCollected = $true
            }
            else {
                $written = @(Wait-AndDownload -Device $Device -OutDir $devFolder -WaitSec $S.WaitSeconds -TimeoutSec $S.TimeoutSeconds)
            }

            if ($written.Count -eq 0) {
                $timedOut = $true
                if ($Batch -or $S.CollectAttachments) { Write-Log "Wait found no new logs for $($Device.Name) after $($S.TimeoutSeconds)s." -Level WARN }
                else { Stop-Friendly "Timed out after $($S.TimeoutSeconds)s with no logs uploaded." $Script:Exit.Timeout 'The device may be offline or slow to check in. Increase the wait time, ensure the device is online, or re-run later with -DownloadOnly -CollectAttachments.' }
            }
        }
    }

    # console attachments -- the actual Hub/System log ZIPs (from the console web
    # app). Pipeline already collected them inline (baseline-scoped), so only run
    # this one-shot pass for the download/collect modes.
    if ($S.CollectAttachments -and -not $pipelineCollected) {
        $cw = @(Invoke-ConsoleCollect -Device $Device -S $S -OutDir $devFolder)
        if ($cw) { $written += $cw }
    }

    # manifest (always written; documents the run)
    $manifest = [pscustomobject]@{
        Tool = "$Script:AppName v$Script:AppVersion"; GeneratedAt = (Get-Date).ToString('o'); Action = $S.Action
        Device  = @{ Name = $Device.Name; Id = $Device.Id; Uuid = $Device.Uuid; Platform = $Device.Platform; Serial = $Device.Serial; User = $Device.User }
        Request = @{ Sources = $S.Sources; Level = $S.Level; DurationMinutes = $S.Duration; Synced = $synced }
        Files   = $written
    }
    ($manifest | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath (Join-Path $devFolder 'manifest.json') -Encoding utf8

    Write-Host ''
    if ($S.Action -eq 'RequestOnly') {
        Write-Bar (" LOGS REQUESTED -- $($Device.Name)") -Fg White -Bg DarkGreen
        Write-Host "  Requested : $($S.Sources -join ', ')  (level $($S.Level), $($S.Duration) min)" -ForegroundColor Gray
        Write-Host '  The device uploads its logs the next time it checks in. Collect with:' -ForegroundColor Gray
        $envArg = if ($S.ProfileName) { "-Environment $($S.ProfileName) " } else { '' }
        $idArg  = if ($Device.Id) { "-DeviceId $($Device.Id)" } else { "-DeviceUuid $($Device.Uuid)" }
        # the log ZIPs come from the console, which needs the numeric device id
        $zipArg = if ($Device.Id) { ' -CollectAttachments' } else { '' }
        Write-Host "    pwsh ./WS1UEM-DeviceLogs.ps1 $envArg$idArg -DownloadOnly$zipArg" -ForegroundColor White
    }
    elseif ($S.Action -eq 'StopLog') {
        Write-Bar (" LOG CAPTURE STOPPED -- $($Device.Name)") -Fg White -Bg DarkGreen
        Write-Host '  Any in-progress on-device log capture was asked to stop.' -ForegroundColor Gray
        Write-Host '  Anything already uploaded stays available to download.' -ForegroundColor Gray
    }
    else {
        $bg = if ($written.Count) { 'DarkGreen' } else { 'DarkRed' }
        Write-Bar (" {0} file(s) -- {1}" -f $written.Count, $Device.Name) -Fg White -Bg $bg
        if ($written.Count) { Write-Host "  Output : $devFolder" -ForegroundColor Gray }
        elseif ($timedOut)  { Write-Host '  No logs uploaded within the wait window.' -ForegroundColor Yellow }
    }

    Write-Audit "RESULT device=$($Device.Name)($($Device.Id)) action=$($S.Action) files=$($written.Count)$(if ($S.CollectAttachments) { ' +console' })$(if ($timedOut) { ' timedOut' })"
    return [pscustomobject]@{ Device = $Device; Folder = $devFolder; Files = $written; Synced = $synced; TimedOut = $timedOut }
}

# ===========================================================================
# REGION  Interactive wizard
# ===========================================================================
function Read-Choice {
    param([string]$Prompt, [string[]]$Options, [int]$Default = 1)
    Write-Host "  ${Prompt}:" -ForegroundColor White
    for ($i = 0; $i -lt $Options.Count; $i++) { Write-Host ("    {0}) {1}" -f ($i + 1), $Options[$i]) -ForegroundColor Gray }
    while ($true) {
        $r = Read-Host "  Choose [1-$($Options.Count)] (default $Default)"
        if ([string]::IsNullOrWhiteSpace($r)) { return $Default }
        if ($r -match '^\d+$' -and [int]$r -ge 1 -and [int]$r -le $Options.Count) { return [int]$r }
        Write-Host "  Please enter a number 1-$($Options.Count)." -ForegroundColor Yellow
    }
}

function Select-FromPool {
    param([array]$Pool, [string]$Label)
    $Pool = @($Pool)
    if ($Pool.Count -eq 0) { Stop-Friendly "No devices matched $Label." $Script:Exit.Device }
    if ($Pool.Count -eq 1) { return @(ConvertTo-NormalDevice $Pool[0]) }
    Write-Host ''
    Write-Host "  $($Pool.Count) devices matched $Label" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Pool.Count; $i++) { Write-Host (Format-DeviceLine $Pool[$i] $i) -ForegroundColor Gray }
    Write-Host ''
    while ($true) {
        $sel = Read-Host '  Select device number(s) -- e.g. 0  or  0,2,3  or  all'
        if ([string]::IsNullOrWhiteSpace($sel)) { continue }
        if ($sel -match '^(all|\*)$') { return @($Pool | ForEach-Object { ConvertTo-NormalDevice $_ }) }
        $idx = @(); $ok = $true
        foreach ($p in @($sel -split '[,\s]+' | Where-Object { $_ })) {
            if ($p -match '^\d+$' -and [int]$p -lt $Pool.Count) { $idx += [int]$p } else { $ok = $false; break }
        }
        if ($ok -and $idx.Count) { return @($idx | ForEach-Object { ConvertTo-NormalDevice $Pool[$_] }) }
        Write-Host '  Enter valid index(es) from the list, or "all".' -ForegroundColor Yellow
    }
}

function Select-DevicesInteractive {
    Write-Host ''
    Write-Bar ' DEVICE SELECTION' -Fg White -Bg DarkCyan
    $crit = Read-Choice -Prompt 'Find device(s) by' -Options @(
        'Serial number', 'UDID', 'IMEI', 'MAC address', 'UEM device id', 'Device UUID',
        'Device name (search)', 'User (list their devices)') -Default 1
    switch ($crit) {
        1 { $v = Read-Host '  Serial number'; $d = Get-DeviceBySearchBy 'Serialnumber' $v; if (-not $d) { Stop-Friendly "No device with serial '$v'." $Script:Exit.Device }; return @(ConvertTo-NormalDevice $d) }
        2 { $v = Read-Host '  UDID';          $d = Get-DeviceBySearchBy 'Udid' $v;         if (-not $d) { Stop-Friendly "No device with UDID '$v'." $Script:Exit.Device }; return @(ConvertTo-NormalDevice $d) }
        3 { $v = Read-Host '  IMEI';          $d = Get-DeviceBySearchBy 'ImeiNumber' $v;   if (-not $d) { Stop-Friendly "No device with IMEI '$v'." $Script:Exit.Device }; return @(ConvertTo-NormalDevice $d) }
        4 { $v = Read-Host '  MAC address';   $d = Get-DeviceBySearchBy 'Macaddress' $v;   if (-not $d) { Stop-Friendly "No device with MAC '$v'." $Script:Exit.Device }; return @(ConvertTo-NormalDevice $d) }
        5 { $v = Read-Host '  UEM device id'; $d = Get-DeviceBySearchBy 'DeviceId' $v;      if (-not $d) { Stop-Friendly "No device id '$v'." $Script:Exit.Device }; return @(ConvertTo-NormalDevice $d) }
        6 { $v = Read-Host '  Device UUID';   $d = Get-DeviceBySearchBy 'Uuid' $v;          if (-not $d) { Stop-Friendly "No device uuid '$v'." $Script:Exit.Device }; return @(ConvertTo-NormalDevice $d) }
        7 {
            $v = Read-Host '  Name contains'
            # client-side match against BOTH payload shapes (v1/v2 and v3); the
            # v3 friendly_name filter is not dependable (see Search-Devices).
            $pool = @(Search-Devices -FriendlyName $v) | Where-Object {
                "$(Get-DeviceName $_)" -like "*$v*" -or "$(Get-DeviceRepName $_)" -like "*$v*"
            }
            return (Select-FromPool @($pool) "name '*$v*'")
        }
        8 { $v = Read-Host '  Username';      $pool = @(Search-Devices -UserName $v); return (Select-FromPool @($pool) "user '$v'") }
    }
}

function Read-WizardConnection {
    # returns a connected settings hashtable (connection fields + ApiBase + ProfileName)
    Write-Host ''
    Write-Bar ' CONNECTION' -Fg White -Bg DarkCyan
    $profiles = @()
    if (Test-Path -LiteralPath $Script:ConfigDir) {
        $profiles = @(Get-ChildItem -LiteralPath $Script:ConfigDir -Filter *.json -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName })
    }
    $S = [ordered]@{}
    $useProfile = $null
    if ($profiles.Count) {
        $c = Read-Choice -Prompt 'Connection' -Options @($profiles + 'Enter connection manually') -Default 1
        if ($c -le $profiles.Count) { $useProfile = $profiles[$c - 1] }
    }
    if ($useProfile) {
        $cfg = Get-Content -LiteralPath (Join-Path $Script:ConfigDir "$useProfile.json") -Raw | ConvertFrom-Json
        foreach ($k in 'ApiUrl', 'Username', 'Password', 'TenantCode', 'OutputFolder') {
            $S.$k = if ($cfg.PSObject.Properties.Name -contains $k) { [string]$cfg.$k } else { $null }
        }
        $S.ProfileName = $useProfile
        Write-Host "  Using profile '$useProfile'." -ForegroundColor Green
    }
    else {
        $S.ApiUrl = $null
        while (-not $S.ApiUrl) {
            $cn = Read-Host '  Console tenant number (e.g. CN0000)'
            $S.ApiUrl = ConvertFrom-TenantNumber $cn
            if (-not $S.ApiUrl) { Write-Host '  Enter a tenant like CN0000.' -ForegroundColor Yellow }
        }
        Write-Host "  -> API URL: $($S.ApiUrl)" -ForegroundColor DarkGray
        $S.Username   = Read-Host '  API admin username'
        $S.Password   = Read-Host '  Password' -MaskInput
        $S.TenantCode = Read-Host '  aw-tenant-code (API key)' -MaskInput
        $of = Read-Host '  Output folder (blank = ./DeviceLogs)'
        $S.OutputFolder = if ([string]::IsNullOrWhiteSpace($of)) { './DeviceLogs' } else { $of }
        $save = Read-Host '  Save as a profile for next time? (enter a name, or blank to skip)'
        if (-not [string]::IsNullOrWhiteSpace($save)) {
            $S.ProfileName = $save
            Set-Variable -Name Environment -Scope Script -Value $save
            Save-AnswerFile -Data (ConvertTo-ProfileData $S -Name $save)
        }
    }
    $S.AuthType = 'Basic'
    foreach ($k in 'Password', 'TenantCode') { if ($S.$k) { Register-Secret ([string]$S.$k) } }
    if (-not $S.ApiUrl) { Stop-Friendly 'No API URL provided.' $Script:Exit.Usage }
    $S.ApiBase = ($S.ApiUrl.TrimEnd('/')); if ($S.ApiBase -notmatch '/API$') { $S.ApiBase = "$($S.ApiBase)/API" }
    Connect-Uem -S $S
    return $S
}

function Invoke-Wizard {
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    Write-Host ''
    Write-Bar (" {0} v{1}  --  guided run" -f $Script:AppName, $Script:AppVersion) -Fg White -Bg DarkBlue
    Write-Host '  Prompts you through each step. Press Ctrl+C to cancel; run -Help for reference.' -ForegroundColor DarkGray

    # 1) MODE
    Write-Host ''
    Write-Bar ' MODE' -Fg White -Bg DarkCyan
    $m = Read-Choice -Prompt 'What do you want to do' -Options @(
        'Request logs from device(s) -- ask them to upload, then stop',
        'Check & download logs already uploaded (REST + Attachments)',
        'Download the device-log ZIPs from the console (Attachments)',
        'Pipeline -- request, sync, wait, then download (REST + Attachments)',
        'Stop an in-progress log capture on device(s)') -Default 1
    $collectMode = ($m -eq 3)
    $action = @('RequestOnly', 'DownloadOnly', 'CollectOnly', 'Pipeline', 'StopLog')[$m - 1]

    # 2) CONNECTION (connects)
    $S = Read-WizardConnection
    $S.Action = $action
    # The Hub/System log ZIPs live in the console, NOT the REST API -- so every
    # "download" flow (check & download, the dedicated collect mode, and pipeline)
    # pulls the console attachments, otherwise it would find nothing.
    $needsConsole = $collectMode -or ($action -in 'DownloadOnly', 'Pipeline')
    $S.CollectAttachments = $needsConsole
    if ($needsConsole) {
        $S.ConsoleBase     = Resolve-ConsoleBase -ApiUrl $S.ApiUrl -ConsoleUrl $null
        $S.ConsoleUser     = $S.Username
        $S.ConsolePassword = $S.Password
        $S.ConsoleCookie   = $null
        if (-not $S.ConsolePassword) {
            Write-Host '  This profile has no stored password; the console login needs one.' -ForegroundColor Yellow
            $S.ConsoleUser     = Read-Host '  Console admin username'
            $S.ConsolePassword = Read-Host '  Console admin password' -MaskInput
        }
    }

    $baseOut = if ($S.OutputFolder) { $S.OutputFolder } else { './DeviceLogs' }
    if (-not (Test-Path -LiteralPath $baseOut)) { New-Item -ItemType Directory -Path $baseOut -Force | Out-Null }
    $Script:LogPath = if ($LogFile) { $LogFile } else { Join-Path $baseOut ("activity_$stamp.log") }
    Set-AuditPath $baseOut
    Write-Audit "WIZARD mode=$action connection=$(if ($S.ProfileName) { "profile:$($S.ProfileName)" } else { "manual:$($S.ApiBase)" }) user=$($S.Username)$(if ($needsConsole) { " console=$($S.ConsoleBase)" })"
    Write-Log "$Script:AppName v$Script:AppVersion wizard: mode $action." -Level INFO

    # 3) DEVICE(S)
    $devices = @(Select-DevicesInteractive)
    Write-Host ''
    Write-Host ("  Selected {0} device(s): {1}" -f $devices.Count, (($devices | ForEach-Object { $_.Name }) -join '; ')) -ForegroundColor Green
    Write-Audit "WIZARD devices=$(($devices | ForEach-Object { "$($_.Name)($($_.Id))" }) -join '; ')"

    # 4) OPTIONS
    $S.IncludeImages = $false; $S.IncludeLinks = $false
    $S.AllPreviousLogs = $false; $S.FinishOnFirstLog = $false
    $S.Sources = @('Agent'); $S.Level = 'Debug'; $S.Duration = 5
    $S.Sync = $false; $S.WaitSeconds = 30; $S.TimeoutSeconds = 900
    if ($action -in 'RequestOnly', 'Pipeline') {
        Write-Host ''
        Write-Bar ' LOG OPTIONS' -Fg White -Bg DarkCyan
        $all = @('Agent', 'System', 'Network', 'Security', 'Additional')
        $sc = Read-Choice -Prompt 'Log source' -Options @('Agent (Hub)', 'System', 'Network', 'Security', 'Additional', 'All sources') -Default 1
        $S.Sources = if ($sc -eq 6) { $all } else { @($all[$sc - 1]) }
        $lvls = @('Verbose', 'Debug', 'Information', 'Warning', 'Error')
        $lv = Read-Choice -Prompt 'Log level' -Options $lvls -Default 2
        $S.Level = $lvls[$lv - 1]
        $dur = Read-Host '  Capture duration in minutes, 1-720 (default 5)'
        $S.Duration = if ($dur -match '^\d+$' -and [int]$dur -ge 1 -and [int]$dur -le 720) { [int]$dur } else { 5 }
    }
    if ($needsConsole) {
        Write-Host ''
        Write-Bar ' ATTACHMENT OPTIONS' -Fg White -Bg DarkCyan
        $S.IncludeImages = ((Read-Host '  Also download Image attachments? (y/N)') -match '^(y|yes)$')
        $S.IncludeLinks  = ((Read-Host '  Also record Link attachments (URLs)? (y/N)') -match '^(y|yes)$')
        if ($action -ne 'Pipeline') {
            # Pipeline scopes itself to this run's uploads via a pre-request baseline;
            # the collect modes grab the newest upload unless the user wants them all.
            $S.AllPreviousLogs = ((Read-Host '  Download ALL previously-uploaded logs, not just the newest? (y/N)') -match '^(y|yes)$')
        }
    }

    # 5) SYNC / WAIT (not applicable to console collect or a stop-log command)
    if (-not $collectMode -and $action -ne 'StopLog') {
        if ($action -eq 'Pipeline') {
            $S.Sync = $true
            $wm = Read-Host '  Wait how many minutes for logs to appear? (default 15)'
            $mins = if ($wm -match '^\d+$' -and [int]$wm -ge 1) { [int]$wm } else { 15 }
            $S.TimeoutSeconds = $mins * 60
            $S.FinishOnFirstLog = ((Read-Host '  Finish as soon as the first log downloads? (y/N -- N keeps waiting for stragglers)') -match '^(y|yes)$')
        }
        else {
            $q = if ($action -eq 'RequestOnly') { '  Also push a device sync now so it uploads sooner? (y/N)' } else { '  Push a device sync before checking? (y/N)' }
            $S.Sync = ((Read-Host $q) -match '^(y|yes)$')
        }
    }

    # 6) SUMMARY + VALIDATE + CONFIRM
    Write-Host ''
    Write-Bar ' READY TO TEST -- REVIEW' -Fg Black -Bg Gray
    Write-Host "  Mode        : $($S.Action)" -ForegroundColor Gray
    Write-Host "  Connection  : $($S.ApiBase)  (Basic)" -ForegroundColor Gray
    Write-Host "  Device(s)   : $(($devices | ForEach-Object { $_.Name }) -join '; ')" -ForegroundColor Gray
    if ($needsConsole) {
        $scope = if ($action -eq 'Pipeline') { 'this run only' } elseif ($S.AllPreviousLogs) { 'ALL previous logs' } else { 'newest upload only' }
        Write-Host "  Attachments : Documents$(if ($S.IncludeImages) { ' + Images' })$(if ($S.IncludeLinks) { ' + Links' })  [$scope]  via $($S.ConsoleBase)" -ForegroundColor Gray
    }
    if ($action -in 'RequestOnly', 'Pipeline') { Write-Host "  Log request : $($S.Sources -join ', '), level $($S.Level), duration $($S.Duration)m" -ForegroundColor Gray }
    if ($action -eq 'Pipeline') { Write-Host "  Wait        : up to $([int]($S.TimeoutSeconds/60)) min (poll every $($S.WaitSeconds)s; $(if ($S.FinishOnFirstLog) { 'stop on first log' } else { 'full wait, catch stragglers' }))" -ForegroundColor Gray }
    if ($action -eq 'StopLog') { Write-Host '  Action      : cancel any in-progress on-device log capture' -ForegroundColor Gray }
    if (-not $collectMode -and $action -ne 'StopLog') { Write-Host "  Sync        : $(if ($S.Sync) { 'yes' } else { 'no' })" -ForegroundColor Gray }
    if ($Script:UemRelease) {
        $relNote = if ($Script:UemRelease -in $Script:KnownReleases) { '' }
                   elseif ($Script:UemRelease -in $Script:FieldValidated) { '  (field-validated)' }
                   else { '  (outside verified matrix)' }
        Write-Host "  UEM release : $($Script:UemRelease)$relNote" -ForegroundColor Gray
    }
    Write-Host "  Output      : $baseOut" -ForegroundColor Gray
    Write-Host ''
    if ($action -in 'RequestOnly', 'Pipeline') { foreach ($dev in $devices) { Show-OwnershipWarning -Device $dev } }
    Write-Audit "WIZARD options:$(if ($action -in 'RequestOnly','Pipeline') { " source=$($S.Sources -join ',') level=$($S.Level) duration=$($S.Duration)m sync=$($S.Sync) waitMin=$([int]($S.TimeoutSeconds/60))" })$(if ($action -eq 'Pipeline') { " finishOnFirst=$($S.FinishOnFirstLog)" })$(if ($needsConsole) { " attachments Documents images=$($S.IncludeImages) links=$($S.IncludeLinks)$(if ($action -ne 'Pipeline') { " allPrevious=$($S.AllPreviousLogs)" })" })"
    if ((Read-Host '  Proceed? (y/N)') -notmatch '^(y|yes)$') {
        Write-Host '  Cancelled -- nothing was sent.' -ForegroundColor Yellow
        Write-Audit 'WIZARD proceed=NO (cancelled)'
        return
    }
    Write-Audit 'WIZARD proceed=YES'

    # 7) EXECUTE (loop devices)
    $results = @()
    foreach ($dev in $devices) {
        Write-Log "=== Device: $($dev.Name) (id=$($dev.Id)) ===" -Level STEP
        $results += Invoke-DeviceAction -Device $dev -S $S -OutBase $baseOut -Stamp $stamp -Batch
    }

    # 8) BATCH SUMMARY
    $totalFiles = (@($results | ForEach-Object { $_.Files.Count }) | Measure-Object -Sum).Sum
    if (-not $totalFiles) { $totalFiles = 0 }
    Write-Host ''
    Write-Bar (" WIZARD COMPLETE -- {0} device(s), {1} file(s)" -f $results.Count, $totalFiles) -Fg White -Bg DarkGreen
    Write-Host "  Activity log : $Script:LogPath" -ForegroundColor Gray
    Write-Host ''
}

# ===========================================================================
# REGION  Main run (switch-driven, non-interactive)
# ===========================================================================
function Invoke-MainRun {
    $S = Resolve-Settings

    $stamp   = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $baseOut = $S.OutputFolder
    if (-not (Test-Path -LiteralPath $baseOut)) { New-Item -ItemType Directory -Path $baseOut -Force | Out-Null }
    $Script:LogPath = if ($LogFile) { $LogFile } else { Join-Path $baseOut ("activity_$stamp.log") }
    Set-AuditPath $baseOut
    Write-Audit "RUN action=$($S.Action) apiBase=$($S.ApiBase) user=$($S.Username)$(if ($S.Action -eq 'Pipeline') { " finishOnFirst=$($S.FinishOnFirstLog)" })$(if ($S.CollectAttachments) { " console=$($S.ConsoleBase) images=$($S.IncludeImages) links=$($S.IncludeLinks)$(if ($S.Action -ne 'Pipeline') { " allPrevious=$($S.AllPreviousLogs)" })" })"
    Write-Log "$Script:AppName v$Script:AppVersion starting (mode: $($S.Action)$(if ($Pipeline) { ' / pipeline' } else { '' }))." -Level INFO

    Connect-Uem -S $S
    $device = Resolve-Device
    Write-Log "Target device: $($device.Name)  (id=$($device.Id), uuid=$($device.Uuid), platform=$($device.Platform))" -Level OK

    # -SaveConfig is deliberately written HERE, not before connecting: the
    # connection and a real authenticated lookup have now succeeded, so a wrong
    # or expired password can never be persisted (which would otherwise be
    # replayed on the next run and help lock the admin account out).
    if ($SaveConfig) {
        Save-AnswerFile -Data (ConvertTo-ProfileData $S)
        Write-Log "Connection verified -- settings saved to the '$(if ($S.ProfileName) { $S.ProfileName } else { 'default' })' profile." -Level OK
    }

    $res = Invoke-DeviceAction -Device $device -S $S -OutBase $baseOut -Stamp $stamp

    Write-Host "  Activity log : $Script:LogPath" -ForegroundColor Gray
    Write-Host ''
    Write-Log "Completed ($($S.Action)): $($res.Files.Count) file(s)." -Level OK
    if ($Pipeline) { exit $(if ($res.TimedOut) { $Script:Exit.Timeout } else { $Script:Exit.Ok }) }
}

# ===========================================================================
# REGION  Entry point
# ===========================================================================
$Script:IsInteractive = -not $Pipeline
$selectorNames = @('DeviceUuid', 'DeviceId', 'SerialNumber', 'Udid', 'Imei', 'MacAddress', 'AssetNumber', 'DeviceName', 'CommonName', 'User')
$selectorGiven = @($selectorNames | Where-Object { $Script:Bound.ContainsKey($_) }).Count -gt 0
$actionGiven   = $RequestOnly -or $DownloadOnly -or $Pipeline -or $CollectAttachments -or $StopDeviceLog
try {
    if ($Help)  { Show-Help;    return }
    # short unsupported/at-own-risk notice at the top of every run
    Show-Disclaimer -Short
    Write-Host ''
    # audit trail: record the invocation (switches masked). Flushed to disk once
    # the output folder is known (Set-AuditPath in Setup / wizard / main run).
    Write-Audit "INVOKED by $([Environment]::UserName) | cwd=$((Get-Location).Path) | args: $(Format-InvocationAudit)"
    if ($Setup) { Invoke-Setup; return }
    # default (bare or under-specified interactive) -> guided wizard
    if ($Wizard -or $Script:Bound.Count -eq 0 -or (-not $selectorGiven -and -not $actionGiven)) { Invoke-Wizard; return }
    Invoke-MainRun
}
catch {
    Stop-Friendly "Unexpected error: $($_.Exception.Message)" $Script:Exit.Usage 'Check the activity log for the last step that ran.'
}
