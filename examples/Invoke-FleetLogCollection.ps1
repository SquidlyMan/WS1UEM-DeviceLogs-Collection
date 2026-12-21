#Requires -Version 7.1
<#
.SYNOPSIS
    Request, and later collect, device logs for every serial number in a CSV file.
.DESCRIPTION
    An example of building on WS1UEM-DeviceLogs.ps1. It works in two phases so no
    device has to be waited for:

      -Phase Request   ask every device to capture and upload its logs
      -Phase Collect   some time later, download each device's newest log ZIPs

    It writes results_<phase>_<time>.csv with one line per device, and stops at
    the first authentication failure (exit code 2), because more attempts with a
    rejected password can lock the admin account.

    SPDX-License-Identifier: MIT
.EXAMPLE
    ./Invoke-FleetLogCollection.ps1 -CsvPath ./devices.csv -Environment lab -Phase Request
.EXAMPLE
    ./Invoke-FleetLogCollection.ps1 -CsvPath ./devices.csv -Environment lab -Phase Collect
#>
[CmdletBinding(DefaultParameterSetName = 'Profile')]
param(
    [Parameter(Mandatory)][string]$CsvPath,
    [Parameter(Mandatory)][ValidateSet('Request', 'Collect')][string]$Phase,
    [Parameter(Mandatory, ParameterSetName = 'Profile')][string]$Environment,
    [Parameter(Mandatory, ParameterSetName = 'File')][string]$ConfigFile,
    [string]$ConsoleUrl,
    [string]$OutputFolder = './FleetLogs',
    [string]$ToolPath = (Join-Path $PSScriptRoot '../WS1UEM-DeviceLogs.ps1')
)
$ErrorActionPreference = 'Stop'

$rows = @(Import-Csv -LiteralPath $CsvPath | Where-Object SerialNumber)
if (-not $rows.Count) { throw "No SerialNumber values in $CsvPath." }
New-Item -ItemType Directory -Path $OutputFolder -Force | Out-Null

$meaning = @{ 0 = 'OK'; 1 = 'Usage error'; 2 = 'Authentication failed'; 3 = 'Device not found'; 4 = 'Request rejected'; 5 = 'Nothing uploaded yet' }
$results = [System.Collections.Generic.List[object]]::new()

foreach ($row in $rows) {
    $serial = $row.SerialNumber.Trim()
    $folder = Join-Path $OutputFolder ($serial -replace '[^\w.-]', '_')
    $tool = @{ SerialNumber = $serial; OutputFolder = $folder; Quiet = $true }
    if ($ConfigFile) { $tool.ConfigFile = $ConfigFile } else { $tool.Environment = $Environment }
    if ($ConsoleUrl) { $tool.ConsoleUrl = $ConsoleUrl }
    if ($Phase -eq 'Request') { $tool.RequestOnly = $true; $tool.Sync = $true }
    else                      { $tool.DownloadOnly = $true; $tool.CollectAttachments = $true }

    # Called in this session, so no secret is ever on a command line. The tool sets
    # $LASTEXITCODE only when it ends with "exit", hence the reset first.
    $before = @(Get-ChildItem $folder -Recurse -File -Include *.zip, *.gz -ErrorAction SilentlyContinue).Count
    $global:LASTEXITCODE = 0
    & $ToolPath @tool
    $code  = $LASTEXITCODE
    $files = @(Get-ChildItem $folder -Recurse -File -Include *.zip, *.gz -ErrorAction SilentlyContinue).Count - $before
    $text  = if ($Phase -eq 'Collect' -and $code -eq 0 -and $files -eq 0) { 'Nothing uploaded yet' } else { $meaning[$code] ?? "Exit code $code" }

    $results.Add([pscustomobject]@{ SerialNumber = $serial; Phase = $Phase; Result = $text; ExitCode = $code; Files = $files; Folder = $folder })
    if ($code -eq 2) { Write-Warning 'Authentication failed. Stopping, so the admin account is not locked out.'; break }
}

$csv = Join-Path $OutputFolder ("results_{0}_{1:yyyyMMdd-HHmmss}.csv" -f $Phase.ToLower(), (Get-Date))
$results | Export-Csv -LiteralPath $csv -Encoding utf8
$results | Format-Table SerialNumber, Result, ExitCode, Files -AutoSize | Out-Host
Write-Host "Results: $csv"
$stop = @($results | Where-Object ExitCode -eq 2).Count
exit $(if ($stop) { 2 } elseif (@($results | Where-Object ExitCode -ne 0).Count) { 1 } else { 0 })
