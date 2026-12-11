# ASCII source for Windows PowerShell 5.1 compatibility.
[CmdletBinding()]
param(
    [ValidateSet('Install', 'Uninstall', 'Status', 'Restart', 'Open')]
    [string]$Action = 'Install',
    [string]$InstallDir = (Join-Path $env:ProgramFiles 'TeleAgentCtyun'),
    [string]$DataRoot = (Join-Path $env:ProgramData 'TeleAgentCtyun'),
    [ValidateRange(1024, 65535)][int]$Port = 8590,
    [switch]$NoBrowser,
    [switch]$NoElevate,
    [switch]$Offline
)
$ErrorActionPreference = 'Stop'
$serviceName = 'TeleAgentCtyun'
$sourceRoot = Split-Path -Parent $PSScriptRoot
$InstallDir = [IO.Path]::GetFullPath($InstallDir).TrimEnd('\')
$configPath = Join-Path $InstallDir 'windows-config.json'
$serviceExe = Join-Path $InstallDir 'TeleAgentCtyun.exe'

function Invoke-Native([string]$File, [string[]]$Arguments) {
    & $File @Arguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$File failed (exit $LASTEXITCODE)." }
}

function Read-InstalledConfig {
    if (Test-Path -LiteralPath $configPath) {
        $saved = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
        if (-not $script:PSBoundParameters.ContainsKey('Port')) { $script:Port = [int]$saved.port }
        if (-not $script:PSBoundParameters.ContainsKey('DataRoot')) { $script:DataRoot = [string]$saved.dataRoot }
    }
}

function Assert-ServiceOwnership {
    $svc = Get-CimInstance Win32_Service -Filter "Name='$serviceName'"
    if ($svc -and $svc.PathName.Trim('"') -ne $serviceExe) {
        throw "Service $serviceName already belongs to $($svc.PathName). Use its original InstallDir."
    }
}

function Stop-InstalledService {
    $svc = Get-Service $serviceName -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne 'Stopped') {
        Stop-Service $serviceName
        $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
    }
}

function Wait-Panel {
    for ($i = 0; $i -lt 40; $i++) {
        try {
            $response = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/api/panel/setup" -TimeoutSec 2
            if (($response.Content | ConvertFrom-Json).ok) { return }
        } catch { }
        Start-Sleep -Milliseconds 500
    }
    throw "Panel did not become ready. Check $DataRoot\logs."
}

function Xml-Escape([string]$Value) { return [Security.SecurityElement]::Escape($Value) }

try {
    if ($Action -in @('Install', 'Uninstall', 'Restart')) {
        $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            if ($NoElevate) { throw 'Administrator rights are required.' }
            # EncodedCommand preserves spaces, Unicode and literal path characters across UAC.
            function Ps-Literal([string]$Value) { return "'" + $Value.Replace("'", "''") + "'" }
            $command = '& ' + (Ps-Literal $PSCommandPath) + ' -Action ' + $Action + ' -NoElevate'
            foreach ($key in @('InstallDir', 'DataRoot', 'Port')) {
                if ($PSBoundParameters.ContainsKey($key)) { $command += ' -' + $key + ' ' + (Ps-Literal ([string]$PSBoundParameters[$key])) }
            }
            if ($NoBrowser) { $command += ' -NoBrowser' }
            if ($Offline) { $command += ' -Offline' }
            $command += '; exit $LASTEXITCODE'
            $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
            $process = Start-Process powershell.exe -Verb RunAs -Wait -PassThru -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded)
            exit $process.ExitCode
        }
    }

    Read-InstalledConfig
    $DataRoot = [IO.Path]::GetFullPath($DataRoot).TrimEnd('\')
    if ($Action -eq 'Open') {
        Start-Process "http://127.0.0.1:$Port"
        exit 0
    }
    if ($Action -eq 'Status') {
        Get-Service $serviceName | Format-Table Name, Status, StartType
        Write-Host "Panel: http://127.0.0.1:$Port"
        Write-Host "Data:  $DataRoot\data"
        Write-Host "Logs:  $DataRoot\logs"
        Wait-Panel
        Write-Host 'Local panel is responding. Platform keepalive status is shown inside the panel.'
        exit 0
    }

    Assert-ServiceOwnership
    if ($Action -eq 'Uninstall') {
        if (Get-Service $serviceName -ErrorAction SilentlyContinue) {
            Stop-InstalledService
            Invoke-Native $serviceExe @('uninstall')
        }
        $shortcut = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'TeleAgent Ctyun.lnk'
        Remove-Item -LiteralPath $shortcut -Force -ErrorAction SilentlyContinue
        # Keep program files too: never recursively delete a user-supplied directory.
        Write-Host "Service removed. Account data retained at $DataRoot\data."
        Write-Host "You can now delete the program directory: $InstallDir"
        exit 0
    }
    if ($Action -eq 'Restart') {
        Stop-InstalledService
        Start-Service $serviceName
        Wait-Panel
        Write-Host 'Service restarted.'
        exit 0
    }

    # Validate the complete, checksum-verified release BEFORE stopping an installed service.
    $manifestPath = Join-Path $sourceRoot 'bundle-manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw 'Download the Windows ZIP from Releases first; source archives do not contain the runtime.' }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    foreach ($entry in $manifest.files) {
        $file = [IO.Path]::GetFullPath((Join-Path $sourceRoot $entry.path))
        if (-not $file.StartsWith($sourceRoot + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid bundle manifest path.' }
        if (-not (Test-Path -LiteralPath $file) -or (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $entry.sha256) {
            throw "Bundle integrity check failed: $($entry.path). Download the release again."
        }
    }
    if (-not [Environment]::Is64BitOperatingSystem) { throw 'This package requires 64-bit Windows.' }
    if ([Environment]::OSVersion.Version.Major -lt 10) { throw 'Windows 10 / Windows Server 2016 or newer is required.' }
    $framework = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue
    if (-not $framework -or $framework.Release -lt 461808) { throw 'Install .NET Framework 4.7.2 or newer, then try again.' }
    if ($InstallDir -eq $DataRoot -or $InstallDir.StartsWith($DataRoot + '\', [StringComparison]::OrdinalIgnoreCase) -or $DataRoot.StartsWith($InstallDir + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'InstallDir and DataRoot must be separate directories.'
    }
    $existed = [bool](Get-Service $serviceName -ErrorAction SilentlyContinue)
    Stop-InstalledService
    if (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) {
        if ($existed) { Start-Service $serviceName }
        throw "Port $Port is in use. Stop the old launcher or install with -Port 8591."
    }

    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $DataRoot 'data'), (Join-Path $DataRoot 'logs') -Force | Out-Null
    # SID literals work on Chinese/English Windows. Only administrators, SYSTEM and
    # LocalService may access saved credentials. LocalService cannot change the app.
    Invoke-Native icacls.exe @($DataRoot, '/inheritance:r', '/grant:r', '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-19:(OI)(CI)M')
    Invoke-Native icacls.exe @($InstallDir, '/grant:r', '*S-1-5-19:(OI)(CI)RX')
    if ($sourceRoot -ne $InstallDir) {
        foreach ($entry in $manifest.files) {
            $target = Join-Path $InstallDir $entry.path
            New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $sourceRoot $entry.path) -Destination $target -Force
        }
        Copy-Item -LiteralPath $manifestPath -Destination $InstallDir -Force
    }
    # Existing files may carry explicit permissions from a previous manual copy.
    Invoke-Native icacls.exe @((Join-Path $DataRoot 'data'), '/reset', '/T', '/Q')
    Invoke-Native icacls.exe @((Join-Path $DataRoot 'logs'), '/reset', '/T', '/Q')
    $settings = @{ port = $Port; dataRoot = $DataRoot; windowsVersion = $manifest.windowsVersion }
    $settings | ConvertTo-Json | Set-Content -LiteralPath $configPath -Encoding UTF8
    $app = Xml-Escape $InstallDir
    $storage = Xml-Escape $DataRoot
    $offlineEnv = if ($Offline) { '<env name="TA_OFFLINE" value="1" />' } else { '' }
    $xml = @"
<service>
  <id>$serviceName</id>
  <name>TeleAgent Ctyun Keepalive</name>
  <description>Local TeleAgent dashboard and platform API keepalive.</description>
  <executable>$app\runtime\node.exe</executable>
  <arguments>"$app\lib\service-supervisor.js"</arguments>
  <workingdirectory>$app</workingdirectory>
  <startmode>Automatic</startmode>
  <delayedAutoStart>true</delayedAutoStart>
  <serviceaccount><domain>NT AUTHORITY</domain><user>LocalService</user></serviceaccount>
  <env name="TA_HOST" value="127.0.0.1" />
  <env name="PORT" value="$Port" />
  <env name="TA_DATA_DIR" value="$storage\data" />
  <env name="TZ" value="Asia/Shanghai" />
  $offlineEnv
  <onfailure action="restart" delay="10 sec" />
  <onfailure action="restart" delay="30 sec" />
  <onfailure action="restart" delay="60 sec" />
  <resetfailure>1 hour</resetfailure>
  <stoptimeout>15 sec</stoptimeout>
  <stopparentprocessfirst>true</stopparentprocessfirst>
  <logpath>$storage\logs</logpath>
  <log mode="roll-by-size"><sizeThreshold>10240</sizeThreshold><keepFiles>5</keepFiles></log>
</service>
"@
    $xml | Set-Content -LiteralPath (Join-Path $InstallDir 'TeleAgentCtyun.xml') -Encoding UTF8
    if ($existed) { Invoke-Native $serviceExe @('refresh') }
    else { Invoke-Native $serviceExe @('install') }
    Start-Service $serviceName
    Wait-Panel

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut((Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'TeleAgent Ctyun.lnk'))
    $shortcut.TargetPath = 'powershell.exe'
    $shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $InstallDir 'windows\manage.ps1') + '" -Action Open -InstallDir "' + $InstallDir + '"'
    $shortcut.Save()
    Write-Host "Installed Windows package $($manifest.windowsVersion). Service starts automatically before login."
    Write-Host "Panel: http://127.0.0.1:$Port"
    Write-Host "Data:  $DataRoot\data"
    Write-Host "Logs:  $DataRoot\logs"
    if (-not $NoBrowser) { Start-Process "http://127.0.0.1:$Port" }
    exit 0
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
