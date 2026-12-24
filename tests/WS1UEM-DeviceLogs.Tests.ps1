# Offline tests of WS1UEM-DeviceLogs.ps1 (Pester 5 or later).
# Everything runs against tests/MockUemServer.ps1 on loopback. No tenant, no
# credential and no device is involved; every name and value below is made up.
#
#   Invoke-Pester ./tests -Output Detailed

BeforeDiscovery { $script:OnWindows = $IsWindows }

BeforeAll {
    $script:Root   = Split-Path $PSScriptRoot -Parent
    $script:Tool   = Join-Path $Root 'WS1UEM-DeviceLogs.ps1'
    $script:Work   = Join-Path ([IO.Path]::GetTempPath()) "ws1logs-$([guid]::NewGuid().ToString('n'))"
    $script:MockHome = Join-Path $Work 'home'
    New-Item -ItemType Directory -Path $MockHome -Force | Out-Null
    $script:Pass   = 'Mock-Passw0rd!'
    $script:Code   = 'MOCK-TENANT-CODE'

    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start()
    $script:Port = $probe.LocalEndpoint.Port; $probe.Stop()
    $script:Base = "http://localhost:$Port"
    $script:Pwsh = (Get-Process -Id $PID).Path
    $start = @{ FilePath = $Pwsh; PassThru = $true; ArgumentList = @('-NoProfile', '-File', "`"$PSScriptRoot/MockUemServer.ps1`"", '-Port', $Port)
                RedirectStandardError = (Join-Path $Work 'mock.err'); RedirectStandardOutput = (Join-Path $Work 'mock.out') }
    $script:Mock = Start-Process @start
    $up = $false
    foreach ($i in 1..100) { try { Invoke-RestMethod "$Base/__reset" -TimeoutSec 2 | Out-Null; $up = $true; break } catch { Start-Sleep -Milliseconds 200 } }
    if (-not $up) { throw "mock server did not start: $(Get-Content (Join-Path $Work 'mock.err') -Raw)" }

    function Set-Mock([hashtable]$Values) { Invoke-RestMethod "$Base/__set" -Method Post -Body ($Values | ConvertTo-Json) | Out-Null }
    function Get-Requests { @(Invoke-RestMethod "$Base/__requests" | ForEach-Object { $_ }) }
    function Get-Files([string]$Filter) { @(Get-ChildItem $script:Out -Recurse -File -Filter $Filter) }

    # Run the tool in a child pwsh, with HOME pointed at a scratch folder.
    function Invoke-Tool {
        param([string[]]$Arguments, [switch]$NoConnection, [string]$Password = $script:Pass, [string[]]$Answers)
        $script:Out = Join-Path $Work ([guid]::NewGuid().ToString('n'))
        $all = @('-NoProfile', '-File', $Tool) + $Arguments
        if (-not $NoConnection) {
            $all += @('-ApiUrl', $Base, '-ConsoleUrl', $Base, '-Username', 'api_admin', '-Password', $Password, '-TenantCode', $Code, '-OutputFolder', $script:Out)
        }
        $old = $env:HOME, $env:USERPROFILE
        try {
            $env:HOME = $MockHome; $env:USERPROFILE = $MockHome
            $text = if ($Answers) { ($Answers -join "`n") | & $Pwsh @all 2>&1 | Out-String } else { & $Pwsh @all 2>&1 | Out-String }
            [pscustomobject]@{ Code = $LASTEXITCODE; Text = $text }
        }
        finally { $env:HOME, $env:USERPROFILE = $old }
    }
}

AfterAll {
    try { Invoke-RestMethod "$Base/__stop" -TimeoutSec 3 | Out-Null } catch { }
    if ($Mock -and -not $Mock.HasExited) { Stop-Process -Id $Mock.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item $Work -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'The script itself' {
    It 'parses without errors' {
        $e = $null; [void][Management.Automation.Language.Parser]::ParseFile($Tool, [ref]$null, [ref]$e); $e.Count | Should -Be 0
    }
    It 'names its license' {
        $head = (Get-Content $Tool -TotalCount 45) -join ' ' -replace '\s+', ' '
        $head | Should -Match 'SPDX-License-Identifier: MIT'
        $full = (Get-Content (Join-Path $Root 'LICENSE') | Select-Object -Skip 4) -join ' ' -replace '\s+', ' '
        $head.Contains($full.Trim()) | Should -BeTrue -Because 'the script is also handed out without the LICENSE file'
        Get-Content (Join-Path $Root 'LICENSE') -TotalCount 1 | Should -Be 'MIT License'
    }
    It 'shows help, with the version the changelog lists first' {
        $r = Invoke-Tool -NoConnection '-Help'
        $r.Code | Should -Be 0
        $top = (Select-String -Path (Join-Path $Root 'CHANGELOG.md') -Pattern '^## (\d+\.\d+\.\d+)' | Select-Object -First 1).Matches.Groups[1].Value
        $r.Text | Should -Match ([regex]::Escape("v$top"))
    }
    It 'documents every parameter in the guide' {
        $guide = Get-Content (Join-Path $Root 'docs/WS1UEM-DeviceLogs_Guide.md') -Raw
        $ast = [Management.Automation.Language.Parser]::ParseFile($Tool, [ref]$null, [ref]$null)
        foreach ($p in $ast.ParamBlock.Parameters) { $n = $p.Name.VariablePath.UserPath; $guide | Should -Match "-$n\b" -Because "$n is a parameter" }
    }
    It 'uses only real parameters in documented commands' {
        $ast = [Management.Automation.Language.Parser]::ParseFile($Tool, [ref]$null, [ref]$null)
        $known = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        foreach ($f in Get-ChildItem $Root -Recurse -Filter *.md) {
            $text = (Get-Content $f.FullName -Raw) -replace '(`|\\)\r?\n\s*', ' '
            foreach ($m in [regex]::Matches($text, '(?m)^\s*(?:pwsh )?\./WS1UEM-DeviceLogs\.ps1 (.*)$')) {
                foreach ($a in [regex]::Matches(($m.Groups[1].Value -replace '#.*$', ''), '(?<=^|\s)-([A-Za-z]+)')) { $known | Should -Contain $a.Groups[1].Value -Because "$($f.Name): $($m.Value.Trim())" }
            }
        }
    }
}

Describe 'Repository hygiene' {
    It 'keeps the GitHub ZIP to the script and the PDF guide' {
        if (-not (Test-Path (Join-Path $Root '.git'))) { Set-ItResult -Skipped -Because 'this is not a git clone'; return }
        $tar = Join-Path $Work 'github.zip'
        git -C $Root archive --worktree-attributes --format=zip -o $tar HEAD
        $z = [IO.Compression.ZipFile]::OpenRead($tar)
        try { @($z.Entries | Where-Object Name).FullName | Sort-Object | Should -Be @('docs/WS1UEM-DeviceLogs_Guide.pdf', 'WS1UEM-DeviceLogs.ps1') } finally { $z.Dispose() }
    }
    It 'tells people to start the script with pwsh' {
        [regex]::Matches((Get-Content $Tool -Raw), '(?<!pwsh )\./WS1UEM-DeviceLogs\.ps1').Count | Should -Be 0
    }
    It 'holds no tenant host, private address, e-mail address or home folder' {
        $bad = @(
            '(?i)\b(?:as|cn)(?!0000)\d{3,}\b'                                     # tenant number other than the 0000 placeholder
            '\b(?:10\.\d+|192\.168|172\.(?:1[6-9]|2\d|3[01]))\.\d+\.\d+\b'        # private IPv4
            '(?i)[a-z0-9._%+-]+@(?!example\.)[a-z0-9-]+\.[a-z]{2,}'               # e-mail
            '(?i)/Users/(?!you\b)[a-z]|C:\\Users\\(?!you\b)[a-z]'                 # home folder
        )
        $files = Get-ChildItem $Root -Recurse -File -Force -Include *.ps1, *.md, *.html, *.yml, *.csv, *.txt | Where-Object FullName -NotMatch '[\\/]\.git[\\/]'
        $files.Count | Should -BeGreaterThan 8
        foreach ($f in $files) {
            $text = (Get-Content $f.FullName -Raw) -replace 'noreply@anthropic\.com', ''
            if ($f.Name -eq 'WS1UEM-DeviceLogs.Tests.ps1') { $text = $text -replace '(?s)\$bad = @\(.*?\r?\n        \)', '' }
            foreach ($p in $bad) { [regex]::Matches($text, $p).Value | Should -BeNullOrEmpty -Because "$($f.Name) must not match $p" }
        }
    }
}

Describe 'Validation and exit codes' {
    BeforeEach { Invoke-RestMethod "$Base/__reset" | Out-Null }
    It 'reports every missing setting at once and exits 1' {
        $r = Invoke-Tool -NoConnection @('-RequestOnly', '-SerialNumber', 'ABC1234', '-ConfigFile', (Join-Path $Work 'none.json'))
        $r.Code | Should -Be 1
        foreach ($n in '-ApiUrl', '-Username', '-Password', '-TenantCode') { $r.Text | Should -Match "$n .*is required|$n is required" }
    }
    It 'rejects <why>' -ForEach @(
        @{ why = 'two actions together';        extra = @('-RequestOnly', '-DownloadOnly'); match = 'at most one action' }
        @{ why = 'a duration over 720';         extra = @('-Duration', '721');              match = 'between 1 and 720' }
        @{ why = '-Source with -AllSources';    extra = @('-Source', 'Agent', '-AllSources'); match = 'cannot be used together' }
        @{ why = 'a timeout below the interval'; extra = @('-Pipeline', '-WaitSeconds', '30', '-TimeoutSeconds', '10'); match = 'greater than or equal' }
        @{ why = 'an unknown release';          extra = @('-UemVersion', 'latest');         match = 'not a recognised release' }
    ) {
        $r = Invoke-Tool (@('-SerialNumber', 'ABC1234') + $extra)
        $r.Code | Should -Be 1; $r.Text | Should -Match $match; (Get-Requests).Count | Should -Be 0
    }
    It 'exits 3 when the device does not exist' { (Invoke-Tool '-SerialNumber', 'NOPE').Code | Should -Be 3 }
    It 'exits 5 from -DownloadOnly when nothing has been uploaded' { (Invoke-Tool '-SerialNumber', 'ABC1234', '-DownloadOnly').Code | Should -Be 5 }
    It 'exits 5 when -Pipeline times out' { (Invoke-Tool '-Pipeline', '-SerialNumber', 'ABC1234', '-WaitSeconds', '1', '-TimeoutSeconds', '2').Code | Should -Be 5 }
}

Describe 'REST API' {
    BeforeEach { Invoke-RestMethod "$Base/__reset" | Out-Null }
    It 'finds a device by <sel>' -ForEach @(
        @{ sel = '-SerialNumber'; val = 'ABC1234' }, @{ sel = '-Udid'; val = 'UDID-101' }, @{ sel = '-DeviceId'; val = '101' }
        @{ sel = '-DeviceUuid'; val = '00000000-0000-4000-8000-000000000101' }, @{ sel = '-DeviceName'; val = 'Mac' }
    ) {
        $r = Invoke-Tool $sel, $val; $r.Code | Should -Be 0; $r.Text | Should -Match 'LOGS REQUESTED -- Test Mac 01'
    }
    It 'sends source, level and duration in the log request' {
        (Invoke-Tool '-SerialNumber', 'ABC1234', '-Source', 'System', '-Level', 'Verbose', '-Duration', '15').Code | Should -Be 0
        $q = Get-Requests | Where-Object Path -like '*requestdevicelog'; $b = $q.Body | ConvertFrom-Json
        $b.DeviceLogSource | Should -Be 'SYSTEM'; $b.DeviceLogLevel | Should -Be 'VERBOSE'; $b.DeviceLogDuration | Should -Be 15; $q.Version | Should -Be 1
    }
    It 'asks once per source with -AllSources, and sends no level for Network' {
        (Invoke-Tool '-SerialNumber', 'ABC1234', '-AllSources').Code | Should -Be 0
        $b = @(Get-Requests | Where-Object Path -like '*requestdevicelog' | ForEach-Object { $_.Body | ConvertFrom-Json })
        $b.Count | Should -Be 5; ($b | Where-Object DeviceLogSource -eq 'NETWORK').PSObject.Properties.Name | Should -Not -Contain 'DeviceLogLevel'
    }
    It 'searches with v3, and steps down when the tenant rejects it' {
        (Invoke-Tool '-DeviceName', 'Mac').Code | Should -Be 0
        @(Get-Requests | Where-Object Path -like '*search').Version | Should -Be 3
        Invoke-RestMethod "$Base/__reset" | Out-Null; Set-Mock @{ RejectSearchV3 = $true }
        (Invoke-Tool '-DeviceName', 'Mac').Code | Should -Be 0
        @(Get-Requests | Where-Object Path -like '*search').Version | Should -Be @(3, 2)
    }
    It 'never sends the undependable friendly_name filter' {
        Invoke-Tool '-DeviceName', 'Mac' | Out-Null
        (Get-Requests | Where-Object Path -like '*search').Query | Should -Not -Match 'friendly_name'
    }
    It 'falls back from SyncDevice to DeviceQuery on Windows devices' {
        (Invoke-Tool '-SerialNumber', 'WIN5678', '-Sync').Code | Should -Be 0
        @(Get-Requests | Where-Object Path -like '*/102/commands').Query | Should -Be @('?command=SyncDevice', '?command=DeviceQuery')
    }
    It 'warns before it asks an Employee Owned Windows device for a log (<Kind>)' -ForEach @(
        @{ Kind = 'device lookup'; Select = @('-SerialNumber', 'WIN5678') }
        @{ Kind = 'search v3'; Select = @('-DeviceName', 'Test Windows') }
    ) {
        Set-Mock @{ WindowsOwner = 'E' }
        $r = Invoke-Tool $Select; $r.Code | Should -Be 0
        $r.Text | Should -Match '(?s)Employee Owned Windows device.*Requesting Agent log'
        @(Get-Requests | Where-Object Path -like '*requestdevicelog').Count | Should -Be 1 -Because 'it is a warning, not a refusal'
    }
    It 'warns about ownership in -Pipeline too' {
        Set-Mock @{ WindowsOwner = 'E' }
        (Invoke-Tool '-Pipeline', '-SerialNumber', 'WIN5678', '-WaitSeconds', '1', '-TimeoutSeconds', '2').Text | Should -Match '(?s)Employee Owned Windows device.*Waiting up to'
    }
    It 'does not warn about ownership for <Kind>' -ForEach @(
        @{ Kind = 'a corporate Windows device'; Owner = 'C'; Arguments = @('-SerialNumber', 'WIN5678') }
        @{ Kind = 'an Employee Owned Mac'; Owner = 'C'; Arguments = @('-SerialNumber', 'ABC1234') }
        @{ Kind = 'a download'; Owner = 'E'; Arguments = @('-SerialNumber', 'WIN5678', '-DownloadOnly') }
    ) {
        Set-Mock @{ WindowsOwner = $Owner }
        $r = Invoke-Tool $Arguments; $r.Text | Should -Match 'Target device'; $r.Text | Should -Not -Match 'Employee Owned'
    }
    It 'finds the log source through the event log and decodes the bundle' {
        Set-Mock @{ RestLogs = $true }
        (Invoke-Tool '-SerialNumber', 'ABC1234', '-DownloadOnly').Code | Should -Be 0
        $z = Get-Files '*.zip'; $z.Count | Should -Be 1; ([IO.File]::ReadAllBytes($z[0].FullName))[0..1] | Should -Be @(0x50, 0x4B)
    }
    It 'sends the stop command' {
        (Invoke-Tool '-SerialNumber', 'ABC1234', '-StopDeviceLog').Code | Should -Be 0
        @(Get-Requests | Where-Object Path -like '*stopdevicelog').Count | Should -Be 1
    }
    It 'warns about, and continues on, a release outside the matrix' {
        Set-Mock @{ Release = '28.1.0.0' }
        $r = Invoke-Tool '-SerialNumber', 'ABC1234'; $r.Code | Should -Be 0; $r.Text | Should -Match 'newer than the verified matrix'
    }
    It 'does not warn on <_>, a release it was tested on live' -ForEach '26.7.0.0', '26.10.0.0', '27.1.0.0' {
        Set-Mock @{ Release = $_ }
        $r = Invoke-Tool '-SerialNumber', 'ABC1234'; $r.Code | Should -Be 0; $r.Text | Should -Match 'field-validated'; $r.Text | Should -Not -Match 'newer than the verified matrix'
    }
    It 'stops after the first 401 with exit code 2' {
        Set-Mock @{ Auth401 = $true }
        $r = Invoke-Tool '-SerialNumber', 'ABC1234'; $r.Code | Should -Be 2; $r.Text | Should -Match 'errorCode 1005'; (Get-Requests).Count | Should -Be 1
    }
}

Describe 'Console attachments' {
    BeforeEach { Invoke-RestMethod "$Base/__reset" | Out-Null }
    It 'shows a follow-up command after a request that downloads the ZIPs' {
        $r = Invoke-Tool '-SerialNumber', 'ABC1234'; $r.Code | Should -Be 0
        $m = [regex]::Match($r.Text, '(?m)^\s*pwsh \./WS1UEM-DeviceLogs\.ps1 (.+?)\s*$'); $m.Success | Should -BeTrue
        (Invoke-Tool ($m.Groups[1].Value -split ' ')).Code | Should -Be 0; (Get-Files '*.zip').Count | Should -BeGreaterThan 0
    }
    It 'signs in, asks as XHR, and takes only the newest upload' {
        (Invoke-Tool '-SerialNumber', 'ABC1234', '-CollectAttachments').Code | Should -Be 0
        (Get-Files '*.zip').Name | Sort-Object | Should -Be @('Hub_Complete_Report-2026-01-02_10-00-00.zip', 'Other_Processes_Complete_Report-2026-01-02_10-00-00.zip')
        (Get-Requests | Where-Object Path -like '*ViewAttachments*').Xhr | Should -Be 'XMLHttpRequest'
    }
    It 'takes everything with -AllPreviousLogs' {
        (Invoke-Tool '-SerialNumber', 'ABC1234', '-DownloadOnly', '-CollectAttachments', '-AllPreviousLogs').Code | Should -Be 0; (Get-Files '*.zip').Count | Should -Be 3
    }
    It 'saves images and records every link' {
        (Invoke-Tool '-SerialNumber', 'ABC1234', '-CollectAttachments', '-IncludeImages', '-IncludeLinks').Code | Should -Be 0
        (Get-Files 'photo.png').Count | Should -Be 1
        @(Get-Content (Get-Files 'links.json')[0].FullName -Raw | ConvertFrom-Json).Url | Sort-Object | Should -Be @('https://example.com/one', 'https://example.com/two')
    }
    It 'saves to the current folder when pwsh was started in another one (<Kind>)' -ForEach @(
        @{ Kind = 'console ZIP'; Extra = '-CollectAttachments' }
        @{ Kind = 'REST bundle'; Extra = '' }
    ) {
        if (-not $Extra) { Set-Mock @{ RestLogs = $true } }
        $start = New-Item -ItemType Directory (Join-Path $Work ([guid]::NewGuid().ToString('n')))
        $script:Out = (New-Item -ItemType Directory (Join-Path $Work ([guid]::NewGuid().ToString('n')))).FullName
        $cmd = "Set-Location -LiteralPath '$($script:Out)'; & '$Tool' -SerialNumber ABC1234 -DownloadOnly $Extra -ApiUrl $Base -ConsoleUrl $Base -Username api_admin -Password '$Pass' -TenantCode $Code; exit `$LASTEXITCODE"
        Push-Location $start.FullName
        try { [Environment]::CurrentDirectory = $start.FullName; $text = & $Pwsh -NoProfile -Command $cmd 2>&1 | Out-String } finally { Pop-Location; [Environment]::CurrentDirectory = $PWD.Path }
        $text | Should -Not -Match 'Unexpected error'
        (Get-Files '*.zip').Count | Should -BeGreaterThan 0 -Because $text
        @(Get-ChildItem $start.FullName -Recurse).Count | Should -Be 0
    }
    It 'keeps both of two attachments that share a name' {
        Set-Mock @{ SameNameDocs = $true }
        (Invoke-Tool '-SerialNumber', 'ABC1234', '-CollectAttachments', '-AllPreviousLogs').Code | Should -Be 0
        (Get-Files '*.zip').Name | Sort-Object | Should -Be @('report_2.zip', 'report.zip' | Sort-Object)
    }
    It 'reports a refused console login, with exit code 2, instead of "no attachments"' {
        Set-Mock @{ BounceLogin = $true }
        $r = Invoke-Tool '-Pipeline', '-SerialNumber', 'ABC1234', '-CollectAttachments', '-WaitSeconds', '1', '-TimeoutSeconds', '20'
        $r.Code | Should -Be 2; $r.Text | Should -Match 'login was not accepted'
        @(Get-Requests | Where-Object Path -like '*requestdevicelog').Count | Should -Be 0
    }
    It 'accepts a pasted session cookie and does not sign in' {
        (Invoke-Tool '-SerialNumber', 'ABC1234', '-CollectAttachments', '-ConsoleCookie', 'MOCKSESSION=ok').Code | Should -Be 0
        @(Get-Requests | Where-Object Path -like '/AirWatch/Login*').Count | Should -Be 0; (Get-Files '*.zip').Count | Should -Be 2
    }
}

Describe 'Pipeline' {
    BeforeEach { Invoke-RestMethod "$Base/__reset" | Out-Null }
    It 'downloads only what this run produced, and stops on the first log when asked' {
        Set-Mock @{ NewZipAfterLists = 2 }
        $r = Invoke-Tool '-Pipeline', '-SerialNumber', 'ABC1234', '-CollectAttachments', '-FinishOnFirstLog', '-WaitSeconds', '1', '-TimeoutSeconds', '30'
        $r.Code | Should -Be 0; (Get-Files '*.zip').Name | Should -Be 'Hub_Complete_Report-2026-01-03_10-00-00.zip'
        $seq = @(Get-Requests).Path
        $seq.IndexOf('/AirWatch/DeviceAttachments/ViewAttachments/101') | Should -BeLessThan $seq.IndexOf('/API/mdm/devices/commands/requestdevicelog') -Because 'the baseline comes before the request'
    }
    It 'waits the full time by default, without fetching a log twice' {
        $r = Invoke-Tool '-Pipeline', '-SerialNumber', 'ABC1234', '-CollectAttachments', '-WaitSeconds', '1', '-TimeoutSeconds', '4'
        $r.Code | Should -Be 0; (Get-Files '*.zip').Count | Should -Be 1; $r.Text | Should -Match 'watching for'
    }
    It 'writes a manifest of the run' {
        Set-Mock @{ RestLogs = $true }
        (Invoke-Tool '-Pipeline', '-SerialNumber', 'ABC1234', '-WaitSeconds', '1', '-TimeoutSeconds', '5').Code | Should -Be 0
        $m = Get-Content (Get-Files 'manifest.json')[0].FullName -Raw | ConvertFrom-Json
        $m.Action | Should -Be 'Pipeline'; $m.Device.Serial | Should -Be 'ABC1234'; @($m.Files).Count | Should -Be 1; $m.Request.Synced | Should -BeTrue
    }
}

Describe 'Secrets and saved settings' {
    BeforeEach { Invoke-RestMethod "$Base/__reset" | Out-Null }
    It 'writes no secret to the screen, the logs or the manifest' {
        $r = Invoke-Tool '-SerialNumber', 'ABC1234', '-DownloadOnly', '-CollectAttachments', '-DumpAttachmentHtml'
        $all = $r.Text + ((Get-ChildItem $script:Out -Recurse -File -Include *.log, *.json, *.html | ForEach-Object { Get-Content $_.FullName -Raw }) -join "`n")
        foreach ($s in $Pass, $Code, 'MOCKSESSION=ok', [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("api_admin:$Pass"))) { $all | Should -Not -Match ([regex]::Escape($s)) }
        $all | Should -Match '-Password \*{8}'
    }
    It 'saves settings only after they worked' {
        $f = Join-Path $Work 'save.json'
        (Invoke-Tool -Password 'wrong' '-SerialNumber', 'ABC1234', '-ConfigFile', $f, '-SaveConfig').Code | Should -Be 2
        Test-Path $f | Should -BeFalse
        (Invoke-Tool '-SerialNumber', 'ABC1234', '-ConfigFile', $f, '-SaveConfig').Code | Should -Be 0
        (Get-Content $f -Raw | ConvertFrom-Json).Username | Should -Be 'api_admin'
    }
    It 'makes the saved file readable by its owner only' -Skip:$OnWindows {
        $f = Join-Path $Work 'mode.json'; Invoke-Tool '-SerialNumber', 'ABC1234', '-ConfigFile', $f, '-SaveConfig' | Out-Null
        [int](Get-Item $f).UnixFileMode | Should -Be ([Convert]::ToInt32('600', 8))
    }
    It 'gives the saved file an owner-only ACL' -Skip:(-not $OnWindows) {
        $f = Join-Path $Work 'acl.json'; Invoke-Tool '-SerialNumber', 'ABC1234', '-ConfigFile', $f, '-SaveConfig' | Out-Null
        $acl = Get-Acl $f; $acl.AreAccessRulesProtected | Should -BeTrue; @($acl.Access).Count | Should -Be 1
    }
    It 'runs from a saved profile' {
        $f = Join-Path $Work 'run.json'
        @{ ApiUrl = $Base; Username = 'api_admin'; Password = $Pass; TenantCode = $Code; OutputFolder = (Join-Path $Work 'fromprofile') } | ConvertTo-Json | Set-Content $f
        (Invoke-Tool -NoConnection '-SerialNumber', 'ABC1234', '-ConfigFile', $f).Code | Should -Be 0
    }
}

Describe 'Wizard' {
    BeforeEach { Invoke-RestMethod "$Base/__reset" | Out-Null }
    BeforeAll {
        New-Item -ItemType Directory (Join-Path $MockHome '.ws1uemlogs') -Force | Out-Null
        @{ ApiUrl = $Base; Username = 'api_admin'; Password = $Pass; TenantCode = $Code; OutputFolder = (Join-Path $Work 'wizard') } | ConvertTo-Json | Set-Content (Join-Path $MockHome '.ws1uemlogs/lab.json')
    }
    It 'sends nothing when the review is declined' {
        $r = Invoke-Tool -NoConnection -Arguments '-Wizard' -Answers '1', '1', '1', 'ABC1234', '1', '2', '5', 'n', 'n'
        $r.Text | Should -Match 'Cancelled -- nothing was sent'; @(Get-Requests | Where-Object Method -eq 'POST').Count | Should -Be 0
    }
    It 'warns about an Employee Owned Windows device once, before it asks to proceed' {
        Set-Mock @{ WindowsOwner = 'E' }
        $r = Invoke-Tool -NoConnection -Arguments '-Wizard' -Answers '1', '1', '1', 'WIN5678', '1', '2', '5', 'n', 'n'
        [regex]::Matches($r.Text, 'Employee Owned Windows device').Count | Should -Be 1; $r.Text | Should -Match '(?s)Employee Owned.*Cancelled -- nothing was sent'
        $r = Invoke-Tool -NoConnection -Arguments '-Wizard' -Answers '1', '1', '1', 'WIN5678', '1', '2', '5', 'n', 'y'
        [regex]::Matches($r.Text, 'Employee Owned Windows device').Count | Should -Be 1; $r.Text | Should -Match 'WIZARD COMPLETE'
    }
    It 'requests logs from several devices of one user' {
        $r = Invoke-Tool -NoConnection -Arguments '-Wizard' -Answers '1', '1', '8', 'jsmith', 'all', '1', '2', '5', 'n', 'y'
        $r.Text | Should -Match 'WIZARD COMPLETE -- 2 device'; @(Get-Requests | Where-Object Path -like '*requestdevicelog').Count | Should -Be 2
    }
}

Describe 'Fleet example' {
    BeforeAll {
        $script:Fleet = Join-Path $Root 'examples/Invoke-FleetLogCollection.ps1'
        $script:Cfg = Join-Path $Work 'fleet.json'
        @{ ApiUrl = $Base; Username = 'api_admin'; Password = $Pass; TenantCode = $Code } | ConvertTo-Json | Set-Content $Cfg
        $script:Csv = Join-Path $Root 'examples/devices.example.csv'
        function Invoke-Fleet([string]$Phase, [string]$To) { & $Pwsh -NoProfile -File $Fleet -CsvPath $Csv -Phase $Phase -ConfigFile $Cfg -ConsoleUrl $Base -OutputFolder $To 2>&1 | Out-String }
    }
    BeforeEach { Invoke-RestMethod "$Base/__reset" | Out-Null }
    It 'requests logs for every row, then collects them' {
        $to = Join-Path $Work 'fleet'
        Invoke-Fleet Request $to | Out-Null; $LASTEXITCODE | Should -Be 0
        @(Get-Requests | Where-Object Path -like '*requestdevicelog').Count | Should -Be 2
        Invoke-Fleet Collect $to | Out-Null; $LASTEXITCODE | Should -Be 0
        $r = Import-Csv (Get-ChildItem $to -Filter 'results_collect_*.csv').FullName
        $r.Result | Should -Be @('OK', 'OK'); [int]$r[0].Files | Should -BeGreaterThan 0
    }
    It 'stops at the first authentication failure' {
        Set-Mock @{ Auth401 = $true }; $to = Join-Path $Work 'fleet401'
        Invoke-Fleet Request $to | Out-Null; $LASTEXITCODE | Should -Be 2
        (Get-Requests).Count | Should -Be 1
    }
}

Describe 'Minimal walkthrough example' {
    BeforeEach { Invoke-RestMethod "$Base/__reset" | Out-Null }
    It 'requests a log and downloads only the new ZIP' {
        Set-Mock @{ NewZipAfterLists = 1 }
        $to = Join-Path $Work 'walk'; New-Item -ItemType Directory $to | Out-Null
        $cred = [pscredential]::new('api_admin', (ConvertTo-SecureString $Pass -AsPlainText -Force))
        & (Join-Path $Root 'examples/Minimal-ApiWalkthrough.ps1') -ApiHost $Base -ConsoleHost $Base -SerialNumber ABC1234 -Credential $cred -TenantCode (ConvertTo-SecureString $Code -AsPlainText -Force) -OutputFolder $to -PollSeconds 1 -TimeoutSeconds 10 6>$null
        (Get-ChildItem $to).Name | Should -Be 'Hub_Complete_Report-2026-01-03_10-00-00.zip'
    }
}
