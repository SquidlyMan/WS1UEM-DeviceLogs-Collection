<#
    MockUemServer.ps1 - a small stand-in for a Workspace ONE UEM tenant.

    Serves, on one loopback port, the REST endpoints (/API/...) and the console
    pages (/AirWatch/...) that WS1UEM-DeviceLogs.ps1 calls, with made-up data.
    It exists so the tool can be tested end to end without a tenant. It copies
    the behaviour the tool depends on, not UEM as a whole.

    Control (used by the tests):
      POST /__set       JSON object merged into the scenario
      GET  /__reset     back to the default scenario, request list emptied
      GET  /__requests  every request received since the last reset
      GET  /__stop      end the server
#>
param([Parameter(Mandatory)][int]$Port)
$ErrorActionPreference = 'Stop'

$User = 'api_admin'; $Pass = 'Mock-Passw0rd!'; $Tenant = 'MOCK-TENANT-CODE'
$Basic = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${User}:$Pass"))
$DevUuid = '00000000-0000-4000-8000-000000000101'; $SrcUuid = '00000000-0000-4000-8000-0000000000aa'

$Devices = @(
    @{ Id = 101; Uuid = $DevUuid;                               Name = 'Test Mac 01';     Serial = 'ABC1234'; Platform = 'AppleOsX'; Udid = 'UDID-101'; User = 'jsmith'; Owner = 'E' }
    @{ Id = 102; Uuid = '00000000-0000-4000-8000-000000000102'; Name = 'Test Windows 01'; Serial = 'WIN5678'; Platform = 'WinRT';    Udid = 'UDID-102'; User = 'jsmith' }
)

function Get-DefaultState {
    @{
        Release = '26.4.0.3'; RejectSearchV3 = $false; Auth401 = $false; RestLogs = $false
        BounceLogin = $false; NewZipAfterLists = 1; SameNameDocs = $false; Requested = $false; ListsSinceRequest = 0; WindowsOwner = 'C'
    }
}
$State = Get-DefaultState
$Seen  = [System.Collections.Generic.List[object]]::new()

# a real, tiny ZIP
$ms = [IO.MemoryStream]::new()
$za = [IO.Compression.ZipArchive]::new($ms, [IO.Compression.ZipArchiveMode]::Create, $true)
$w  = [IO.StreamWriter]::new($za.CreateEntry('hub.log').Open()); $w.Write('mock hub log'); $w.Dispose(); $za.Dispose()
$Zip = $ms.ToArray()

$Listener = [Net.HttpListener]::new()
$Listener.Prefixes.Add("http://localhost:$Port/")
$Listener.Start()

function Send-Bytes($Ctx, [int]$Code, [byte[]]$Bytes, [string]$Type = 'application/json', [hashtable]$Headers = @{}) {
    $Ctx.Response.StatusCode = $Code; $Ctx.Response.ContentType = $Type
    foreach ($k in $Headers.Keys) { $Ctx.Response.AddHeader($k, $Headers[$k]) }
    $Ctx.Response.ContentLength64 = $Bytes.Length
    if ($Bytes.Length) { $Ctx.Response.OutputStream.Write($Bytes, 0, $Bytes.Length) }
    $Ctx.Response.Close()
}
function Send-Text($Ctx, [int]$Code, [string]$Text, [string]$Type = 'application/json', [hashtable]$Headers = @{}) {
    Send-Bytes $Ctx $Code ([Text.Encoding]::UTF8.GetBytes($Text)) $Type $Headers
}
function Send-Json($Ctx, [int]$Code, $Object) { Send-Text $Ctx $Code ($Object | ConvertTo-Json -Depth 8) }

function Get-Owner($d) { if ($d.Platform -eq 'WinRT') { $State.WindowsOwner } else { $d.Owner } }
function ConvertTo-PascalDevice($d) {
    @{ Id = @{ Value = $d.Id }; Uuid = $d.Uuid; DeviceFriendlyName = $d.Name; SerialNumber = $d.Serial; Platform = $d.Platform; UserName = $d.User; Udid = $d.Udid; Ownership = (Get-Owner $d) }
}
function ConvertTo-SnakeDevice($d) {
    @{ ownership = $(if ((Get-Owner $d) -eq 'E') { 'EMPLOYEE_OWNED' } else { 'CORPORATE_DEDICATED' }); id = $d.Id; uuid = $d.Uuid; device_friendly_name = $d.Name; serial_number = $d.Serial; platform = $(if ($d.Platform -eq 'AppleOsX') { 'APPLE_OS_X' } else { 'WIN_RT' }); user_name = $d.User }
}

$LoginPage = '<html><form action="/AirWatch/Login/Login/Login-User"><input name="UserName" value=""/><input name="__RequestVerificationToken" value="tok1"/><input name="Hash" value="h1"/></form></html>'

while ($Listener.IsListening) {
    $ctx = $Listener.GetContext(); $rq = $ctx.Request
    try {
        $path = $rq.Url.AbsolutePath; $q = $rq.QueryString
        $body = [IO.StreamReader]::new($rq.InputStream).ReadToEnd()

        switch ($path) {
            '/__stop'     { Send-Text $ctx 200 '{}'; $Listener.Stop(); return }
            '/__reset'    { $State = Get-DefaultState; $Seen.Clear(); Send-Text $ctx 200 '{}' }
            '/__set'      { ($body | ConvertFrom-Json -AsHashtable).GetEnumerator() | ForEach-Object { $State[$_.Key] = $_.Value }; Send-Text $ctx 200 '{}' }
            '/__requests' { Send-Text $ctx 200 (ConvertTo-Json -InputObject @($Seen) -Depth 5) }
        }
        if ($path -like '/__*') { continue }

        $ver = if ("$($rq.Headers['Accept'])" -match 'version=(\d+)') { [int]$Matches[1] } else { 0 }
        $Seen.Add([ordered]@{ Method = $rq.HttpMethod; Path = $path; Query = $rq.Url.Query; Version = $ver; Body = $body; Xhr = $rq.Headers['X-Requested-With'] })

        # ------------------------------------------------------------ REST API
        if ($path -like '/API/*') {
            if (-not $rq.Headers['Authorization']) { Send-Json $ctx 401 @{ errorCode = 1003; message = 'The authorization header is empty' }; continue }
            if ($State.Auth401 -or $rq.Headers['Authorization'] -ne $Basic -or $rq.Headers['aw-tenant-code'] -ne $Tenant) {
                Send-Json $ctx 401 @{ errorCode = 1005; message = 'An error occurred while validating remote service client credentials' }; continue
            }
            $p = $path.Substring(4)
            if ($p -eq '/system/info') { Send-Json $ctx 200 @{ ProductName = 'Workspace ONE UEM'; ProductVersion = $State.Release }; continue }
            if ($p -eq '/mdm/devices/search') {
                if ($ver -eq 3 -and $State.RejectSearchV3) { Send-Json $ctx 406 @{ message = 'version not supported' }; continue }
                $set = @($Devices | Where-Object { -not $q['user'] -or $_.User -eq $q['user'] })
                if ($ver -eq 3) { Send-Json $ctx 200 @{ devices = @($set | ForEach-Object { ConvertTo-SnakeDevice $_ }) } }
                else            { Send-Json $ctx 200 @{ Devices = @($set | ForEach-Object { ConvertTo-PascalDevice $_ }) } }
                continue
            }
            if ($p -eq '/mdm/devices') {
                $key = @{ Serialnumber = 'Serial'; Udid = 'Udid'; DeviceId = 'Id'; Uuid = 'Uuid' }[$q['searchby']]
                $hit = if ($key) { $Devices | Where-Object { "$($_[$key])" -eq $q['id'] } | Select-Object -First 1 }
                if ($hit) { Send-Json $ctx 200 (ConvertTo-PascalDevice $hit) } else { Send-Json $ctx 404 @{ message = 'Device not found' } }
                continue
            }
            if ($p -eq '/mdm/devices/commands/requestdevicelog') {
                $b = $body | ConvertFrom-Json
                if (-not $b.DeviceLogDuration -or $b.DeviceLogDuration -lt 1 -or $b.DeviceLogDuration -gt 720) { Send-Json $ctx 422 @{ message = 'DeviceLogDuration' }; continue }
                $State.Requested = $true; $State.ListsSinceRequest = 0
                Send-Text $ctx 202 ''; continue
            }
            if ($p -eq '/mdm/devices/commands/stopdevicelog') { Send-Text $ctx 202 ''; continue }
            if ($p -match '^/mdm/devices/(\d+)/commands$') {
                $dev = $Devices | Where-Object { $_.Id -eq [int]$Matches[1] }
                if ($q['command'] -eq 'SyncDevice' -and $dev.Platform -eq 'WinRT') { Send-Json $ctx 501 @{ message = 'Functionality not supported for device type: WinRT' } }
                else { Send-Text $ctx 202 '' }
                continue
            }
            if ($p -match '^/mdm/devices/\d+/eventlog$') {
                Send-Json $ctx 200 @{ DeviceEventLogEntries = @(
                    @{ Event = 'RequestLogRequested'; Uuid = $SrcUuid }
                    @{ Event = 'CheckIn'; Uuid = '00000000-0000-4000-8000-0000000000bb' }) }
                continue
            }
            if ($p -match '/sources/([^/]+)/logs$') {
                if ($State.RestLogs -and $Matches[1] -eq $SrcUuid) {
                    Send-Json $ctx 200 @{ total_results = 1; logs = @(@{ uuid = '00000000-0000-4000-8000-0000000000cc'; generated_at = '2026-01-02T03:04:05'; log_data = [Convert]::ToBase64String($Zip) }) }
                }
                else { Send-Json $ctx 200 @{ total_results = 0; logs = @() } }
                continue
            }
            Send-Json $ctx 404 @{ message = "mock: no route $path" }; continue
        }

        # ------------------------------------------------------------- console
        $signedIn = "$($rq.Headers['Cookie'])" -match 'MOCKSESSION=ok'
        if ($path -eq '/AirWatch/Login') { Send-Text $ctx 200 $LoginPage 'text/html' @{ 'Set-Cookie' = 'MOCKPRE=1; path=/' }; continue }
        if ($path -eq '/AirWatch/Login/Login/Login-User') {
            $f = [Web.HttpUtility]::ParseQueryString($body)
            if (-not $f['Password']) { Send-Text $ctx 200 ($LoginPage -replace 'tok1', 'tok2' -replace 'h1', 'h2') 'text/html' }
            elseif (-not $State.BounceLogin -and $f['UserName'] -eq $User -and $f['Password'] -eq $Pass -and $f['__RequestVerificationToken'] -eq 'tok2' -and $f['Hash'] -eq 'h2') {
                Send-Text $ctx 200 '<html>console</html>' 'text/html' @{ 'Set-Cookie' = 'MOCKSESSION=ok; path=/' }
            }
            else { Send-Text $ctx 200 $LoginPage 'text/html' }
            continue
        }
        if (-not $signedIn) { Send-Text $ctx 302 '' 'text/html' @{ Location = '/AirWatch/Login' }; continue }
        if ($path -match '^/AirWatch/DeviceAttachments/ViewAttachments/(\d+)$') {
            if ($rq.Headers['X-Requested-With'] -ne 'XMLHttpRequest') { Send-Text $ctx 200 '<html>application shell, no attachments</html>' 'text/html'; continue }
            $id = $Matches[1]
            $docs = @(
                @{ Id = 9001; Name = 'Hub_Complete_Report-2026-01-01_10-00-00.zip' }
                @{ Id = 9002; Name = 'Hub_Complete_Report-2026-01-02_10-00-00.zip' }
                @{ Id = 9003; Name = 'Other_Processes_Complete_Report-2026-01-02_10-00-00.zip' })
            if ($State.SameNameDocs) { $docs = @(@{ Id = 9001; Name = 'report.zip' }, @{ Id = 9002; Name = 'report.zip' }) }
            if ($State.Requested) {
                $State.ListsSinceRequest++
                if ($State.ListsSinceRequest -ge $State.NewZipAfterLists) { $docs += @{ Id = 9100; Name = 'Hub_Complete_Report-2026-01-03_10-00-00.zip' } }
            }
            $rows = ($docs | ForEach-Object { "<tr><td><a href=`"/AirWatch/DeviceAttachments/ShowDocumentAsync/$($_.Id)?entityId=$id`">$($_.Name)</a></td><td>App Log</td></tr>" }) -join "`n"
            Send-Text $ctx 200 @"
<div id="attachment_images"><a href="/AirWatch/DeviceAttachments/ShowImageAsync/7001?entityId=$id">photo.png</a></div>
<div id="attachment_documents"><table>$rows</table></div>
<div id="attachment_links"><a href="https://example.com/one">One</a><a href="https://example.com/two">Two</a></div>
"@ 'text/html'
            continue
        }
        if ($path -match '^/AirWatch/DeviceAttachments/ShowDocumentAsync/(\d+)$') {
            $names = @{ '9001' = 'Hub_Complete_Report-2026-01-01_10-00-00.zip'; '9002' = 'Hub_Complete_Report-2026-01-02_10-00-00.zip'; '9003' = 'Other_Processes_Complete_Report-2026-01-02_10-00-00.zip'; '9100' = 'Hub_Complete_Report-2026-01-03_10-00-00.zip' }
            $n = if ($State.SameNameDocs) { 'report.zip' } else { $names[$Matches[1]] }
            Send-Bytes $ctx 200 $Zip 'application/zip' @{ 'Content-Disposition' = "attachment; filename=$n" }; continue
        }
        if ($path -match '^/AirWatch/DeviceAttachments/ShowImageAsync/') {
            Send-Bytes $ctx 200 ([byte[]](0x89, 0x50, 0x4E, 0x47)) 'image/png' @{ 'Content-Disposition' = 'attachment; filename=photo.png' }; continue
        }
        Send-Text $ctx 404 'mock: no route' 'text/plain'
    }
    catch {
        [Console]::Error.WriteLine("mock error on $($rq.Url): $_")
        try { $ctx.Response.StatusCode = 500; $ctx.Response.Close() } catch { }
    }
}
