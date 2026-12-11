[CmdletBinding()]
param([string]$OutputDir)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutputDir) { $OutputDir = Join-Path $root 'dist' }
$deps = Get-Content (Join-Path $PSScriptRoot 'dependencies.json') -Raw | ConvertFrom-Json
$cache = Join-Path $root '.windows-cache'
$bundle = Join-Path $OutputDir 'TeleAgentCtyun'
New-Item -ItemType Directory -Path $cache, $OutputDir -Force | Out-Null
if (Test-Path -LiteralPath $bundle) { Remove-Item -LiteralPath $bundle -Recurse -Force }
New-Item -ItemType Directory -Path $bundle -Force | Out-Null

function Download-Verified([string]$Url, [string]$File, [string]$Sha256) {
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        if ((Test-Path -LiteralPath $File) -and (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash -eq $Sha256) { return }
        Remove-Item -LiteralPath $File -Force -ErrorAction SilentlyContinue
        Write-Host "Downloading $Url"
        try { Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $File -TimeoutSec 180 }
        catch { if ($attempt -eq 2) { throw }; continue }
        if ((Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash -eq $Sha256) { return }
    }
    throw "SHA256 verification failed: $File"
}

$nodeArchive = Join-Path $cache "node-v$($deps.nodeVersion)-win-x64.zip"
Download-Verified "https://nodejs.org/dist/v$($deps.nodeVersion)/node-v$($deps.nodeVersion)-win-x64.zip" $nodeArchive $deps.nodeSha256
$nodeExtract = Join-Path $cache "node-v$($deps.nodeVersion)"
Expand-Archive -LiteralPath $nodeArchive -DestinationPath $nodeExtract -Force
$nodeRoot = Join-Path $nodeExtract "node-v$($deps.nodeVersion)-win-x64"
$wrapper = Join-Path $cache 'WinSW.NET461.exe'
Download-Verified "https://github.com/winsw/winsw/releases/download/v$($deps.winswVersion)/WinSW.NET461.exe" $wrapper $deps.winswSha256

foreach ($item in @('server.js', 'lib', 'public', 'package.json', 'README.md', 'CHANGELOG.md')) {
    Copy-Item -LiteralPath (Join-Path $root $item) -Destination $bundle -Recurse -Force
}
New-Item -ItemType Directory -Path (Join-Path $bundle 'windows'), (Join-Path $bundle 'runtime'), (Join-Path $bundle 'licenses') -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'manage.ps1') -Destination (Join-Path $bundle 'windows')
Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.cmd' | Copy-Item -Destination $bundle
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'README.md') -Destination (Join-Path $bundle 'README-WINDOWS.md')
Copy-Item -LiteralPath (Join-Path $nodeRoot 'node.exe') -Destination (Join-Path $bundle 'runtime')
Copy-Item -LiteralPath (Join-Path $nodeRoot 'LICENSE') -Destination (Join-Path $bundle 'licenses\NODE-LICENSE.txt')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'WINSW-LICENSE.txt') -Destination (Join-Path $bundle 'licenses')
Copy-Item -LiteralPath $wrapper -Destination (Join-Path $bundle 'TeleAgentCtyun.exe')
$revision = (& git -C $root rev-parse HEAD).Trim()
if ($LASTEXITCODE -ne 0) { throw 'Cannot determine source revision.' }
$buildInfo = @{ built_at = [DateTime]::UtcNow.ToString('o'); revision = $revision } | ConvertTo-Json
[IO.File]::WriteAllText((Join-Path $bundle 'build-info.json'), $buildInfo, (New-Object Text.UTF8Encoding($false)))
$files = @(Get-ChildItem -LiteralPath $bundle -Recurse -File | Sort-Object FullName | ForEach-Object {
    @{ path = $_.FullName.Substring($bundle.Length + 1).Replace('\', '/'); sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
})
@{ windowsVersion = $deps.windowsVersion; nodeVersion = $deps.nodeVersion; winswVersion = $deps.winswVersion; revision = $revision; files = $files } |
    ConvertTo-Json -Depth 5 | Set-Content (Join-Path $bundle 'bundle-manifest.json') -Encoding UTF8
$zip = Join-Path $OutputDir "teleagent-ctyun-windows-x64-v$($deps.windowsVersion).zip"
Compress-Archive -LiteralPath $bundle -DestinationPath $zip -Force
((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + [IO.Path]::GetFileName($zip)) |
    Set-Content -LiteralPath (Join-Path $OutputDir 'SHA256SUMS.txt') -Encoding ASCII
Write-Host "Built $zip"
