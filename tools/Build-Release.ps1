#Requires -Version 7.1
# Build dist/WS1UEM-DeviceLogs.zip and its SHA-256 file from the committed files.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Push-Location $root
try {
    $version = [regex]::Match((Get-Content ./WS1UEM-DeviceLogs.ps1 -Raw), "AppVersion\s*=\s*'([\d.]+)'").Groups[1].Value
    $places = @{
        'CHANGELOG.md'                   = [regex]::Match((Get-Content ./CHANGELOG.md -Raw), '(?m)^## (\d+\.\d+\.\d+)').Groups[1].Value
        'README.md'                      = [regex]::Match((Get-Content ./README.md -Raw), 'current version is \*\*([\d.]+)\*\*').Groups[1].Value
        'docs/WS1UEM-DeviceLogs_Guide.md' = [regex]::Match((Get-Content ./docs/WS1UEM-DeviceLogs_Guide.md -Raw), '(?m)^% Version ([\d.]+)').Groups[1].Value
        'tools/guide/pdf-cover.html'     = [regex]::Match((Get-Content ./tools/guide/pdf-cover.html -Raw), 'Version</b> &nbsp; ([\d.]+)').Groups[1].Value
    }
    foreach ($p in $places.GetEnumerator()) { if ($p.Value -ne $version) { throw "$($p.Key) says '$($p.Value)', the script says '$version'." } }
    if (git status --porcelain) { throw 'Commit your changes first: the ZIP is built from the last commit.' }

    New-Item -ItemType Directory ./dist -Force | Out-Null
    $zip = './dist/WS1UEM-DeviceLogs.zip'
    git archive --format=zip --prefix="WS1UEM-DeviceLogs-$version/" -o $zip HEAD -- WS1UEM-DeviceLogs.ps1 README.md LICENSE CHANGELOG.md NOTICE.md SECURITY.md CONTRIBUTING.md docs examples tests tools
    if ($LASTEXITCODE) { throw 'git archive failed.' }
    "$((Get-FileHash $zip -Algorithm SHA256).Hash.ToLower())  WS1UEM-DeviceLogs.zip" | Set-Content "$zip.sha256" -Encoding ascii
    Write-Host "Built $zip for version $version"
}
finally { Pop-Location }
