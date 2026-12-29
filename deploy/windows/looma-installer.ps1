<#
looma-installer.ps1 (Windows) - installs and runs Looma on a Windows 10/11 PC,
amd64 (Intel/AMD) or arm64 (Snapdragon / Windows on ARM). The whole app runs in
Docker Desktop (WSL 2 backend), the same containers as on Linux and the Mac:
every image is built from multi-arch bases, so it builds natively on both CPUs.

    Double-click  deploy\windows\install-looma.cmd      (recommended)
    or:  powershell -ExecutionPolicy Bypass -File looma-installer.ps1 [-Command install|up|down|status|verify]

UNATTENDED: from the moment it runs it never asks anything (Windows itself shows
one UAC prompt to grant administrator rights). If enabling WSL 2 needs a restart,
the PC restarts on its own and the install CONTINUES by itself at the next logon.

The DISK is the installer, as on the ODROID and the Mac: the repo and the content
sit side by side and the script runs from there:
    <disk>\Looma\deploy\windows\install-looma.cmd
    <disk>\content\   <disk>\maps2018\
Final layout (install root, default C:\Looma):
    C:\Looma\Looma\      repo (docker-compose.yml, Dockerfiles, .env)
    C:\Looma\content\    books, pdfs, images, epaath ...
    C:\Looma\maps2018\
Looma starts at every logon (Docker Desktop autostart + a scheduled task) on
    http://localhost:48080/home

Kept to plain ASCII on purpose: Windows PowerShell 5.1 reads a BOM-less script
as ANSI, and any non-ASCII character would corrupt it.
#>
[CmdletBinding()]
param(
    [ValidateSet('install', 'up', 'down', 'status', 'verify')]
    [string]$Command = 'install',
    [string]$InstallRoot = 'C:\Looma',
    [switch]$Search,             # semantic search + AI Assistant + exams (heavy)
    [string]$RemoteObs = '',     # Looma data server for traces/logs; empty = none
    [string]$BoxName = '',
    [switch]$NoShortcut,
    [switch]$Kiosk,              # open Looma fullscreen (Edge kiosk) at logon
    [switch]$Resume              # internal: set by the post-restart task
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is 10x slower with the progress bar
# Windows PowerShell 5.1 may still default to TLS 1.0, which GitHub/Docker refuse.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$ScriptPath = $MyInvocation.MyCommand.Path
$ScriptDir  = Split-Path -Parent $ScriptPath                 # ...\deploy\windows
$SrcRepo    = (Resolve-Path (Join-Path $ScriptDir '..\..')).Path
$SrcRoot    = Split-Path -Parent $SrcRepo
$RepoDest   = Join-Path $InstallRoot 'Looma'
$AppPort    = 48080
$AppUrl     = "http://localhost:$AppPort/home"
$ResumeTask = 'LoomaInstallResume'
$UpTask     = 'Looma'
$DockerExe  = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'
$DockerBin  = Join-Path $env:ProgramFiles 'Docker\Docker\resources\bin'

function Log($m)  { Write-Host ''; Write-Host "[looma] $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "[warn] $m" -ForegroundColor Yellow }
function Die($m)  {
    Write-Host "[error] $m" -ForegroundColor Red
    Stop-Transcript -ErrorAction SilentlyContinue | Out-Null
    if ($Command -eq 'install') { Write-Host ''; Read-Host 'Press Enter to close' | Out-Null }
    exit 1
}

# Run a native program silently and return its exit code. In Windows PowerShell
# 5.1, redirecting a native program's stderr while ErrorActionPreference is Stop
# turns its first stderr line into a terminating error - so relax it here.
function Invoke-Quiet([string]$exe, [string[]]$exeArgs) {
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $exe @exeArgs *> $null; return $LASTEXITCODE } catch { return 1 } finally { $ErrorActionPreference = $old }
}

# ---------------------------------------------------------------------------
# Elevation: re-run as administrator (one UAC prompt), with the same arguments.
# ---------------------------------------------------------------------------
function Test-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ForwardedArgs {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$ScriptPath`"", '-Command', $Command, '-InstallRoot', "`"$InstallRoot`"")
    if ($Search)     { $a += '-Search' }
    if ($RemoteObs)  { $a += @('-RemoteObs', $RemoteObs) }
    if ($BoxName)    { $a += @('-BoxName', "`"$BoxName`"") }
    if ($NoShortcut) { $a += '-NoShortcut' }
    if ($Kiosk)      { $a += '-Kiosk' }
    return $a
}

# ---------------------------------------------------------------------------
# Machine facts
# ---------------------------------------------------------------------------
function Get-Arch {
    # PROCESSOR_ARCHITEW6432 is set when a 32-bit process runs on a 64-bit OS.
    $a = $env:PROCESSOR_ARCHITEW6432
    if (-not $a) { $a = $env:PROCESSOR_ARCHITECTURE }
    switch ($a) {
        'AMD64' { return 'amd64' }
        'ARM64' { return 'arm64' }
        default { Die "unsupported CPU: $a. Looma runs on 64-bit Intel/AMD (amd64) and ARM (arm64) PCs." }
    }
}

function Test-Network {
    foreach ($u in 'https://github.com/', 'https://desktop.docker.com/') {
        try { Invoke-WebRequest -UseBasicParsing -Uri $u -TimeoutSec 10 | Out-Null; return $true }
        catch { if ($_.Exception.Response) { return $true } }   # an HTTP error still means we are online
    }
    return $false
}

# ---------------------------------------------------------------------------
# Restart-and-continue
# ---------------------------------------------------------------------------
function Register-Resume {
    $user = "$env:USERDOMAIN\$env:USERNAME"
    $fwd = (Get-ForwardedArgs) + '-Resume'
    $action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ($fwd -join ' ')
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $princ   = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $ResumeTask -Action $action -Trigger $trigger -Principal $princ -Force | Out-Null
}

function Unregister-Resume {
    Unregister-ScheduledTask -TaskName $ResumeTask -Confirm:$false -ErrorAction SilentlyContinue
}

function Restart-AndContinue($why) {
    Register-Resume
    Log "$why - Windows restarts in 30 seconds and the install CONTINUES on its own after you log in."
    Stop-Transcript -ErrorAction SilentlyContinue | Out-Null
    shutdown.exe /r /t 30 /c "Looma install: restarting to finish enabling WSL 2. The install continues after logon."
    exit 0
}

# ---------------------------------------------------------------------------
# WSL 2 (Docker Desktop's backend)
# ---------------------------------------------------------------------------
function Ensure-Wsl {
    $needRestart = $false
    foreach ($f in 'Microsoft-Windows-Subsystem-Linux', 'VirtualMachinePlatform') {
        $s = Get-WindowsOptionalFeature -Online -FeatureName $f
        if ($s.State -ne 'Enabled') {
            Log "enabling Windows feature $f"
            $r = Enable-WindowsOptionalFeature -Online -FeatureName $f -NoRestart -All
            if ($r.RestartNeeded) { $needRestart = $true }
        }
    }
    if ($needRestart) { Restart-AndContinue 'WSL 2 was enabled' }
    # The WSL kernel/package itself (from the Store/GitHub; needs internet once).
    if ((Invoke-Quiet 'wsl.exe' @('--status')) -ne 0) {
        Log 'installing the WSL 2 package'
        Invoke-Quiet 'wsl.exe' @('--install', '--no-distribution') | Out-Null
        Invoke-Quiet 'wsl.exe' @('--update') | Out-Null
        if ((Invoke-Quiet 'wsl.exe' @('--status')) -ne 0) { Restart-AndContinue 'WSL 2 was installed' }
    } else {
        Invoke-Quiet 'wsl.exe' @('--update') | Out-Null
    }
    Invoke-Quiet 'wsl.exe' @('--set-default-version', '2') | Out-Null
}

# ---------------------------------------------------------------------------
# Docker Desktop
# ---------------------------------------------------------------------------
function Test-DockerUp {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { return $false }
    return ((Invoke-Quiet 'docker' @('info')) -eq 0)
}

function Add-DockerPath {
    if ((Test-Path $DockerBin) -and ($env:Path -notlike "*$DockerBin*")) { $env:Path = "$env:Path;$DockerBin" }
}

function Ensure-DockerDesktop($arch) {
    if (-not (Test-Path $DockerExe)) {
        $local = Join-Path $ScriptDir "offline\DockerDesktopInstaller-$arch.exe"
        $exe = Join-Path $env:TEMP 'DockerDesktopInstaller.exe'
        if (Test-Path $local) {
            Log "installing Docker Desktop from the disk ($local)"
            $exe = $local
        } else {
            Log "downloading Docker Desktop for $arch (about 600 MB)"
            $url = "https://desktop.docker.com/win/main/$arch/Docker%20Desktop%20Installer.exe"
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $exe
        }
        Log 'installing Docker Desktop (unattended, licence accepted, WSL 2 backend)'
        $p = Start-Process -FilePath $exe -ArgumentList @('install', '--quiet', '--accept-license', '--backend=wsl-2', '--always-run-service') -Wait -PassThru
        if ($p.ExitCode -ne 0) { Die "the Docker Desktop installer failed (exit $($p.ExitCode))" }
        if (-not (Test-Path $DockerExe)) { Die 'Docker Desktop did not install' }
    }
    # The desktop user may talk to the engine without admin rights (next logon).
    Invoke-Quiet 'net.exe' @('localgroup', 'docker-users', $env:USERNAME, '/add') | Out-Null
    # Start with Windows, no welcome screens.
    $settingsFiles = @((Join-Path $env:APPDATA 'Docker\settings-store.json'), (Join-Path $env:APPDATA 'Docker\settings.json'))
    foreach ($sf in $settingsFiles) {
        if (Test-Path $sf) {
            $t = Get-Content -Raw $sf
            $t = $t -replace '"AutoStart"\s*:\s*false', '"AutoStart": true'
            $t = $t -replace '"DisplayedOnboarding"\s*:\s*false', '"DisplayedOnboarding": true'
            Set-Content -Path $sf -Value $t -Encoding ASCII
        }
    }
    Add-DockerPath
    if (-not (Test-DockerUp)) {
        Log 'starting Docker Desktop (the first start takes a few minutes)'
        Start-Process -FilePath $DockerExe | Out-Null
        $ok = $false
        for ($i = 0; $i -lt 120; $i++) { if (Test-DockerUp) { $ok = $true; break }; Start-Sleep -Seconds 5 }
        if (-not $ok) {
            # A fresh Docker Desktop sometimes needs the logon that follows its install.
            Restart-AndContinue 'Docker Desktop needs a restart to finish its setup'
        }
    }
    if ((Invoke-Quiet 'docker' @('compose', 'version')) -ne 0) { Die 'docker compose v2 is missing from Docker Desktop' }
}

# ---------------------------------------------------------------------------
# Files
# ---------------------------------------------------------------------------
function Invoke-Robocopy($from, $to, $extra) {
    $a = @("`"$from`"", "`"$to`"") + $extra + @('/R:2', '/W:2', '/NFL', '/NDL', '/NP', '/NJH')
    $p = Start-Process -FilePath robocopy.exe -ArgumentList $a -Wait -PassThru -NoNewWindow
    if ($p.ExitCode -ge 8) { Die "copy failed: $from -> $to (robocopy exit $($p.ExitCode))" }
}

function Copy-Files {
    if ($SrcRepo -eq $RepoDest) { Die "this is the installed copy ($RepoDest) - run the installer from the disk/checkout" }
    New-Item -ItemType Directory -Force -Path $InstallRoot | Out-Null
    Log "copying the Looma code -> $RepoDest"
    Invoke-Robocopy $SrcRepo $RepoDest @('/MIR', '/XD', '.git', '.venv', '__pycache__', 'node_modules', 'offline', 'native-bundle', '/XF', '.env')
    foreach ($d in 'content', 'maps2018') {
        $src = Join-Path $SrcRoot $d
        $dst = Join-Path $InstallRoot $d
        New-Item -ItemType Directory -Force -Path $dst | Out-Null
        if (Test-Path $src) {
            Log "syncing $d -> $dst (only what changed - the first copy is large)"
            Invoke-Robocopy $src $dst @('/E', '/XO', '/MT:8')
        } else {
            Warn "no $d\ next to the repo ($src) - Looma installs without it (no books/media until it is copied to $dst)"
        }
    }
}

function Get-EpaathDir {
    $e1 = Join-Path $InstallRoot 'ePaath'
    if (Test-Path (Join-Path $e1 'index.html')) { return $e1 }
    $e2 = Join-Path $InstallRoot 'content\epaath'
    New-Item -ItemType Directory -Force -Path $e2 | Out-Null
    return $e2
}

# docker compose reads .env from the project directory on its own, so every start
# (here, at logon, or by hand) gets the same settings, profiles included.
function Write-EnvFile($arch) {
    $s = if ($Search) { '1' } else { '0' }
    $profiles = if ($Search) { 'search,ai' } else { '' }
    $obsOff = if ($RemoteObs) { '0' } else { '1' }
    $otel = if ($RemoteObs) { "http://${RemoteObs}:4318" } else { 'http://looma-otel-collector:4318' }
    $name = if ($BoxName) { $BoxName } else { $env:COMPUTERNAME }
    $fw = { param($p) ($p -replace '\\', '/') }   # compose accepts C:/... on Windows
    $lines = @(
        '# Written by deploy/windows/looma-installer.ps1 - read by docker compose.',
        'COMPOSE_PROJECT_NAME=looma',
        "COMPOSE_PROFILES=$profiles",
        "LOOMA_CONTENT_DIR=$(& $fw (Join-Path $InstallRoot 'content'))",
        "LOOMA_MAPS_DIR=$(& $fw (Join-Path $InstallRoot 'maps2018'))",
        "LOOMA_EPAATH_DIR=$(& $fw (Get-EpaathDir))",
        # Every Windows-on-ARM CPU is ARMv8.2+, so MongoDB 5.0 runs on both CPUs.
        'LOOMA_MONGO_IMAGE=mongo:5.0.27-focal',
        "LOOMA_SEMANTIC=$s", "LOOMA_ZVEC=$s", "LOOMA_AI=$s",
        "LOOMA_OTEL_DISABLED=$obsOff",
        "LOOMA_OTEL_ENDPOINT=$otel",
        "LOOMA_BOX_NAME=$name",
        "LOOMA_ARCH=$arch"
    )
    Set-Content -Path (Join-Path $RepoDest '.env') -Value $lines -Encoding ASCII
    Log "settings -> $(Join-Path $RepoDest '.env')"
}

# ---------------------------------------------------------------------------
# Start / logon
# ---------------------------------------------------------------------------
function Invoke-Compose([string[]]$composeArgs) {
    # Output straight to the console (Out-Host), so the only thing this function
    # RETURNS is the exit code. EAP relaxed: compose reports progress on stderr.
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    Push-Location $RepoDest
    try { & docker compose @composeArgs 2>&1 | Out-Host; return $LASTEXITCODE }
    finally { Pop-Location; $ErrorActionPreference = $old }
}

function Ensure-SharedObjects {  # external in docker-compose.yml: compose will not create them
    if ((Invoke-Quiet 'docker' @('network', 'inspect', 'loomanet')) -ne 0) { Invoke-Quiet 'docker' @('network', 'create', 'loomanet') | Out-Null }
    if ((Invoke-Quiet 'docker' @('volume', 'inspect', 'looma_apache_logs')) -ne 0) { Invoke-Quiet 'docker' @('volume', 'create', 'looma_apache_logs') | Out-Null }
}

function Register-UpTask {
    $user = "$env:USERDOMAIN\$env:USERNAME"
    $installed = Join-Path $RepoDest 'deploy\windows\looma-installer.ps1'
    $arg = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$installed`" -Command up -InstallRoot `"$InstallRoot`""
    $action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $princ   = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $UpTask -Action $action -Trigger $trigger -Principal $princ -Force | Out-Null
}

function Install-Shortcuts {
    if (-not $NoShortcut) {
        $desk = [Environment]::GetFolderPath('CommonDesktopDirectory')
        Set-Content -Path (Join-Path $desk 'Looma.url') -Value @('[InternetShortcut]', "URL=$AppUrl") -Encoding ASCII
    }
    if ($Kiosk) {
        $edge = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
        if (-not (Test-Path $edge)) { $edge = "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe" }
        if (Test-Path $edge) {
            $startup = [Environment]::GetFolderPath('Startup')
            $ws = New-Object -ComObject WScript.Shell
            $lnk = $ws.CreateShortcut((Join-Path $startup 'Looma kiosk.lnk'))
            $lnk.TargetPath = $edge
            $lnk.Arguments = "--kiosk $AppUrl --edge-kiosk-type=fullscreen --no-first-run"
            $lnk.Save()
        } else { Warn '-Kiosk: Microsoft Edge not found - kiosk autostart skipped' }
    }
}

# ---------------------------------------------------------------------------
# Verify
# ---------------------------------------------------------------------------
function Invoke-Verify {
    Log 'verifying'
    $fail = 0
    $code = 0
    for ($i = 0; $i -lt 90; $i++) {
        try {
            $r = Invoke-WebRequest -UseBasicParsing -Uri $AppUrl -Headers @{ Cookie = 'source=looma; theme=looma' } -TimeoutSec 10
            $code = $r.StatusCode; if ($code -eq 200) { break }
        } catch { $code = 0 }
        Start-Sleep -Seconds 4
    }
    if ($code -eq 200) { Write-Host "  [ ok ]  the app answers on $AppUrl" -ForegroundColor Green }
    else { Write-Host "  [FAIL]  the app does not answer on $AppUrl - docker logs looma-web" -ForegroundColor Red; $fail++ }
    $ErrorActionPreference = 'Continue'
    $running = @(& docker ps --format '{{.Names}}' 2>$null)
    foreach ($c in 'looma-web', 'looma-db') {
        if ($running -contains $c) { Write-Host "  [ ok ]  container $c is running" -ForegroundColor Green }
        else { Write-Host "  [FAIL]  container $c is not running - docker logs $c" -ForegroundColor Red; $fail++ }
    }
    $n = ''
    for ($i = 0; $i -lt 30; $i++) {
        $n = (& docker exec looma-db sh -c 'mongosh --quiet --eval "db.getSiblingDB(\"looma\").activities.countDocuments({})" 2>/dev/null || mongo --quiet --eval "db.getSiblingDB(\"looma\").activities.count()" 2>/dev/null') -join ''
        $n = ($n -replace '[^0-9]', '')
        if ($n -and [int64]$n -gt 0) { break }
        Start-Sleep -Seconds 5
    }
    if ($n -and [int64]$n -gt 0) { Write-Host "  [ ok ]  database restored ($n activities)" -ForegroundColor Green }
    else { Write-Host '  [FAIL]  the database is empty or unreachable - docker logs looma-db' -ForegroundColor Red; $fail++ }
    $ErrorActionPreference = 'Stop'
    return ($fail -eq 0)
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------
function Invoke-Up {
    Add-DockerPath
    if (-not (Test-DockerUp)) {
        if (Test-Path $DockerExe) { Start-Process -FilePath $DockerExe | Out-Null }
        for ($i = 0; $i -lt 120; $i++) { if (Test-DockerUp) { break }; Start-Sleep -Seconds 5 }
    }
    if (-not (Test-DockerUp)) { Die 'Docker Desktop is not running' }
    Ensure-SharedObjects
    $rc = Invoke-Compose @('up', '-d')
    if ($rc -ne 0) { Die 'the Looma stack failed to start' }
}

function Invoke-Install {
    $arch = Get-Arch
    $os = (Get-CimInstance Win32_OperatingSystem)
    if ([int]$os.BuildNumber -lt 19041) { Die "Windows build $($os.BuildNumber) is too old for WSL 2 - Windows 10 2004 (build 19041) or newer is needed" }
    if (-not (Test-Path (Join-Path $SrcRepo 'docker-compose.yml'))) { Die "no docker-compose.yml in $SrcRepo - is this the Looma repo?" }
    $bundle = Join-Path $ScriptDir "offline\looma-images-$arch.tar"
    $offline = Test-Path $bundle
    if (-not $offline -and -not (Test-Network)) { Die "no internet and no offline image bundle ($bundle) - nothing was changed." }
    Log "Looma install - $($os.Caption) build $($os.BuildNumber), $arch, root=$InstallRoot, search=$([bool]$Search), source=$(if ($offline) { 'disk bundle' } else { 'internet' })"

    Ensure-Wsl
    Ensure-DockerDesktop $arch
    Copy-Files
    Write-EnvFile $arch
    Ensure-SharedObjects
    Register-UpTask
    if ($offline) {
        Log "loading the container images from $bundle (large - be patient)"
        $ErrorActionPreference = 'Continue'
        & docker load -i $bundle 2>&1 | Out-Host
        $loaded = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'
        if ($loaded -ne 0) { Die 'docker load failed' }
        $rc = Invoke-Compose @('up', '-d', '--pull', 'never')
    } else {
        Log 'building and starting Looma (the first build downloads several GB - it takes a while)'
        $rc = Invoke-Compose @('up', '-d', '--build')
    }
    if ($rc -ne 0) { Die 'the Looma stack failed to build/start (see above)' }
    if ($Search) {
        for ($i = 0; $i -lt 60; $i++) { try { Invoke-WebRequest -UseBasicParsing 'http://127.0.0.1:46333/health' -TimeoutSec 5 | Out-Null; break } catch { Start-Sleep 5 } }
        try { Invoke-WebRequest -UseBasicParsing -Method Post 'http://127.0.0.1:46333/rebuild' -TimeoutSec 60 | Out-Null; Log 'first search-index build started (background)' } catch { Warn 'the search service did not accept the rebuild' }
    }
    Install-Shortcuts
    Unregister-Resume
    if (Invoke-Verify) { Log 'DONE - Looma is installed and starts on its own at every logon.' }
    else { Warn 'installed, but some checks failed (above).' }
    Write-Host ''
    Write-Host "  Open:    $AppUrl   (desktop shortcut 'Looma')"
    Write-Host "  Manage:  powershell -ExecutionPolicy Bypass -File `"$RepoDest\deploy\windows\looma-installer.ps1`" -Command up|down|status|verify"
    Write-Host "  Log:     $InstallRoot\install.log"
}

# ---------------------------------------------------------------------------
if (-not (Test-Admin)) {
    Start-Process -FilePath powershell.exe -Verb RunAs -ArgumentList (Get-ForwardedArgs)
    exit 0
}

New-Item -ItemType Directory -Force -Path $InstallRoot | Out-Null
if ($Command -eq 'install') { Start-Transcript -Path (Join-Path $InstallRoot 'install.log') -Append | Out-Null }

switch ($Command) {
    'install' { Invoke-Install }
    'up'      { Invoke-Up }
    'down'    { Add-DockerPath; Invoke-Compose @('down') | Out-Null }
    'status'  { Add-DockerPath; Invoke-Compose @('ps') | Out-Null }
    'verify'  { Add-DockerPath; if (-not (Invoke-Verify)) { exit 1 } }
}
if ($Command -eq 'install') {
    Stop-Transcript -ErrorAction SilentlyContinue | Out-Null
    # Only keeps the window open so the result can be read; nothing waits on it.
    Write-Host ''; Read-Host 'Press Enter to close' | Out-Null
}
