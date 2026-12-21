#Requires -Version 7.1
<#
.SYNOPSIS
    The bare API calls behind WS1UEM-DeviceLogs.ps1, in order, with nothing around them.
.DESCRIPTION
    For readers who want to put the same integration in their own code. It requests
    a Hub log from one device, asks the device to check in, waits for a new log ZIP
    among the device's console attachments, and downloads it.

    Left out on purpose: saved profiles, masking, logging, retries, version
    negotiation, validation. Use the main script for real work.

    Steps 1 and 4 use the documented REST API. Steps 2, 3, 5 and 6 use undocumented
    console pages, which a UEM upgrade can change.

    SPDX-License-Identifier: MIT
.EXAMPLE
    ./Minimal-ApiWalkthrough.ps1 -ApiHost https://asNNNN.awmdm.com `
        -ConsoleHost https://cnNNNN.awmdm.com -SerialNumber ABC1234 -Credential (Get-Credential)
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ApiHost,
    [Parameter(Mandatory)][string]$ConsoleHost,
    [Parameter(Mandatory)][string]$SerialNumber,
    [Parameter(Mandatory)][pscredential]$Credential,
    [securestring]$TenantCode = (Read-Host 'aw-tenant-code' -AsSecureString),
    [string]$OutputFolder = '.',
    [int]$PollSeconds = 30,
    [int]$TimeoutSeconds = 900
)
$ErrorActionPreference = 'Stop'
$user = $Credential.UserName
$pass = $Credential.GetNetworkCredential().Password

$headers = @{
    Authorization    = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${user}:$pass"))
    'aw-tenant-code' = ConvertFrom-SecureString $TenantCode -AsPlainText
    Accept           = 'application/json;version=1'      # the API version goes in Accept
}
$api = "$ApiHost/API/mdm/devices"

# 1. Find the device. Later calls need its numeric id.
$device = Invoke-RestMethod "${api}?searchby=Serialnumber&id=$([uri]::EscapeDataString($SerialNumber))" -Headers $headers
$id = $device.Id.Value
Write-Host "Device $id : $($device.DeviceFriendlyName)"

# 2. Sign in to the console: the page, then the user name, then the password. Each
#    answer carries the anti-forgery token (and Hash) the next post must send back.
function Get-Field([string]$Html, [string]$Name) {
    $tag = [regex]::Match($Html, "<input\b[^>]*name\s*=\s*`"$Name`"[^>]*>").Value
    [Net.WebUtility]::HtmlDecode([regex]::Match($tag, 'value\s*=\s*"([^"]*)"').Groups[1].Value)
}
$post = "$ConsoleHost/AirWatch/Login/Login/Login-User"
$page = Invoke-WebRequest "$ConsoleHost/AirWatch/Login" -SessionVariable session
$form = @{ UserName = $user; ReturnUrl = ''; IsPasswordFieldVisible = 'False'
           __RequestVerificationToken = Get-Field $page.Content '__RequestVerificationToken'; Hash = Get-Field $page.Content 'Hash' }
$page = Invoke-WebRequest $post -Method Post -Body $form -WebSession $session
$form.IsPasswordFieldVisible = 'True'; $form.Password = $pass
$form.__RequestVerificationToken = Get-Field $page.Content '__RequestVerificationToken'; $form.Hash = Get-Field $page.Content 'Hash'
Invoke-WebRequest $post -Method Post -Body $form -WebSession $session | Out-Null

# 3. List the attachments. Without the X-Requested-With header the console answers
#    with its application shell instead of the list.
function Get-AttachmentPath {
    $r = Invoke-WebRequest "$ConsoleHost/AirWatch/DeviceAttachments/ViewAttachments/$id" -WebSession $session -Headers @{ 'X-Requested-With' = 'XMLHttpRequest' }
    if ($r.BaseResponse.RequestMessage.RequestUri.AbsolutePath -match '/AirWatch/Login') { throw 'The console did not accept the login.' }
    [regex]::Matches($r.Content, 'ShowDocumentAsync/\d+\?entityId=\d+').Value | Select-Object -Unique
}
$before = @(Get-AttachmentPath)          # what is there already, so only new files are taken

# 4. Ask for the log (202 = accepted), then ask the device to check in.
$body = @{ DeviceLogSource = 'AGENT'; DeviceLogLevel = 'DEBUG'; DeviceLogDuration = 5 } | ConvertTo-Json
Invoke-RestMethod "$api/commands/requestdevicelog?searchby=DeviceId&id=$id" -Method Post -Headers $headers -Body $body -ContentType 'application/json;version=1' | Out-Null
foreach ($command in 'SyncDevice', 'DeviceQuery') {     # SyncDevice answers 501 on Windows devices
    # an empty body makes PowerShell send Content-Length: 0, without which UEM answers 411
    $r = Invoke-WebRequest "$api/$id/commands?command=$command" -Method Post -Headers $headers -Body '' -SkipHttpErrorCheck
    if ($r.StatusCode -in 200, 202) { break }
}

# 5. Wait for a new attachment.
$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
do {
    Start-Sleep -Seconds $PollSeconds
    $new = @(Get-AttachmentPath | Where-Object { $_ -notin $before })
} until ($new.Count -or (Get-Date) -gt $deadline)
if (-not $new.Count) { throw "No log arrived within $TimeoutSeconds seconds." }

# 6. Download it.
foreach ($path in $new) {
    $r = Invoke-WebRequest "$ConsoleHost/AirWatch/DeviceAttachments/$path" -WebSession $session
    $name = [regex]::Match("$($r.Headers['Content-Disposition'])", 'filename="?([^";]+)').Groups[1].Value -replace '[^\w.-]', '_'
    $file = Join-Path (Resolve-Path $OutputFolder) ($name ? $name : 'device-log.zip')
    [IO.File]::WriteAllBytes($file, $r.Content)
    Write-Host "Saved $file"
}
