# Run on an elevated, disposable Windows CI runner. No real platform credentials.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$bundle = Join-Path $root 'dist\TeleAgentCtyun'
$unicode = [string][char]0x4E2D + [char]0x6587
$install = Join-Path $env:ProgramFiles "TeleAgent CI $unicode space"
$storage = Join-Path $env:ProgramData "TeleAgent CI $unicode space"
$manager = Join-Path $bundle 'windows\manage.ps1'
$port = 18590
$base = "http://127.0.0.1:$port"

function Assert($Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Manage([string]$Action, [string[]]$Extra = @()) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $manager -Action $Action -InstallDir $install -NoElevate -NoBrowser @Extra
    Assert ($LASTEXITCODE -eq 0) "Management action failed: $Action"
}
function Wait-For([scriptblock]$Check, [string]$Message, [int]$Seconds = 45) {
    $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) {
        try { if (& $Check) { return } } catch { }
        Start-Sleep -Milliseconds 500
    }
    throw $Message
}
function Request([string]$Path, [string]$Body, $Session) {
    $requestArgs = @{ UseBasicParsing = $true; Uri = "$base$Path"; TimeoutSec = 5 }
    if ($Body) { $requestArgs.Method = 'POST'; $requestArgs.ContentType = 'application/json'; $requestArgs.Body = $Body }
    if ($Session) { $requestArgs.WebSession = $Session }
    return Invoke-WebRequest @requestArgs
}
function Server-Process {
    return Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object {
        $_.ExecutablePath -eq (Join-Path $install 'runtime\node.exe') -and $_.CommandLine -like '*server.js*'
    } | Select-Object -First 1
}

try {
    # The installer itself verifies every bundled file before installation.
    $packageServer = Join-Path $bundle 'server.js'
    $original = [IO.File]::ReadAllBytes($packageServer)
    Add-Content -LiteralPath $packageServer -Value '// tampered'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $manager -Action Install -InstallDir $install -DataRoot $storage -Port $port -NoElevate -NoBrowser -Offline
    Assert ($LASTEXITCODE -ne 0) 'Tampered package was accepted.'
    Assert (-not (Get-Service TeleAgentCtyun -ErrorAction SilentlyContinue)) 'Tampered package installed a service.'
    [IO.File]::WriteAllBytes($packageServer, $original)

    Manage 'Install' @('-DataRoot', $storage, '-Port', "$port", '-Offline')
    $svc = Get-CimInstance Win32_Service -Filter "Name='TeleAgentCtyun'"
    Assert ($svc.StartName -eq 'NT AUTHORITY\LocalService') 'Service must use LocalService.'
    Assert ($svc.StartMode -eq 'Auto') 'Service must start automatically.'
    $delayed = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\TeleAgentCtyun'
    Assert ($delayed.DelayedAutoStart -eq 1) 'Delayed automatic startup is missing.'
    $response = Invoke-WebRequest -UseBasicParsing -Uri "$base/api/panel/setup" -TimeoutSec 5
    Assert (($response.Content | ConvertFrom-Json).setupRequired) 'Fresh installation should need setup.'
    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Request '/api/panel/setup' '{"user":"ci-admin","password":"Windows-ci-pass-2026"}' $session | Out-Null
    Request '/api/accounts' '{"name":"CI offline account"}' $session | Out-Null
    $data = Join-Path $storage 'data\config.json'
    $savedConfig = Get-Content -LiteralPath $data -Raw
    $acl = (Get-Acl -LiteralPath $data).Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value }
    Assert ($acl -contains 'S-1-5-19') 'LocalService cannot access the data.'
    Assert ($acl -notcontains 'S-1-5-32-545') 'Users group can access credentials.'

    $server = Server-Process
    Assert ($null -ne $server) 'Server process not found.'
    $oldPid = $server.ProcessId
    Stop-Process -Id $oldPid -Force
    Wait-For { $next = Server-Process; $next -and $next.ProcessId -ne $oldPid } 'Server did not recover after termination.'
    Manage 'Status'
    Assert ((Get-Content -LiteralPath $data -Raw) -eq $savedConfig) 'Server recovery lost configuration.'

    # Kill the service's direct child (supervisor), then require SCM recovery.
    $wrapperPid = (Get-CimInstance Win32_Service -Filter "Name='TeleAgentCtyun'").ProcessId
    $supervisor = Get-CimInstance Win32_Process -Filter "ParentProcessId=$wrapperPid" | Where-Object { $_.Name -eq 'node.exe' } | Select-Object -First 1
    Assert ($null -ne $supervisor) 'Supervisor process not found.'
    $supervisorPid = $supervisor.ProcessId
    Stop-Process -Id $supervisorPid -Force
    Wait-For {
        $service = Get-CimInstance Win32_Service -Filter "Name='TeleAgentCtyun'"
        $next = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($service.ProcessId)" | Where-Object { $_.Name -eq 'node.exe' -and $_.ProcessId -ne $supervisorPid }
        $service.State -eq 'Running' -and $next
    } 'SCM did not recover the supervisor.' 75
    Manage 'Status'

    Manage 'Restart'
    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Request '/api/panel/login' '{"user":"ci-admin","password":"Windows-ci-pass-2026"}' $session | Out-Null
    $accounts = (Request '/api/accounts' '' $session).Content | ConvertFrom-Json
    Assert ($accounts.accounts.Count -eq 1) 'Account registry did not survive restart.'

    # Upgrade without specifying the port or data directory: saved settings win.
    Manage 'Install' @('-Offline')
    Manage 'Status'
    Assert ((Get-Content -LiteralPath $data -Raw) -eq $savedConfig) 'Upgrade lost configuration.'
    $installed = Get-Content (Join-Path $install 'windows-config.json') -Raw | ConvertFrom-Json
    Assert ($installed.port -eq $port -and $installed.dataRoot -eq $storage) 'Upgrade changed installation settings.'

    Manage 'Uninstall'
    Wait-For { -not (Get-Service TeleAgentCtyun -ErrorAction SilentlyContinue) } 'Service was not removed.'
    Assert (Test-Path -LiteralPath $data) 'Uninstall removed account data.'

    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $port)
    $listener.Start()
    try {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $manager -Action Install -InstallDir $install -DataRoot $storage -Port $port -NoElevate -NoBrowser -Offline
        Assert ($LASTEXITCODE -ne 0) 'Installer ignored an occupied port.'
        Assert (-not (Get-Service TeleAgentCtyun -ErrorAction SilentlyContinue)) 'Port conflict installed a broken service.'
    } finally { $listener.Stop() }
    Write-Host 'PASS: integrity, install, ACL, startup, recovery, restart, upgrade, uninstall, port conflict.'
} finally {
    if (Get-Service TeleAgentCtyun -ErrorAction SilentlyContinue) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $manager -Action Uninstall -InstallDir $install -NoElevate -NoBrowser
    }
    Get-ChildItem -LiteralPath (Join-Path $storage 'logs') -Filter '*.log' -ErrorAction SilentlyContinue | ForEach-Object {
        Write-Host $_.Name
        Get-Content -LiteralPath $_.FullName -Tail 35
    }
}
