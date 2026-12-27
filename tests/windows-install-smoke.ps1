#Requires -Version 7.2
# Run from the repository root in an isolated windows-latest job, with a trusted artifact.
[CmdletBinding()]
param(
    [string]$Installer = '.\dist\TimeBack-Windows.exe',
    [string]$Verifier = '.\packaging\windows\verify.py',
    [ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$ExpectedSha256
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or $env:GITHUB_ACTIONS -ne 'true' -or
    $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_ARCH -ne 'X64') {
    throw 'Only run this smoke test on an ephemeral GitHub-hosted Windows x64 VM.'
}

$exe = (Get-Item -LiteralPath $Installer).FullName
$check = (Get-Item -LiteralPath $Verifier).FullName
$digest = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
if ($ExpectedSha256 -and $digest -ne $ExpectedSha256) { throw 'Incorrect installer SHA-256.' }
Write-Host "Testing $exe SHA-256 $digest"

$dataDir = Join-Path $env:LOCALAPPDATA 'TimeBack'
$appDir = Join-Path $dataDir 'app'
$pythonw = Join-Path $appDir 'runtime\pythonw.exe'
$icon = Join-Path $appDir 'assets\TimeBack.ico'
$menu = Join-Path ([Environment]::GetFolderPath('Programs', 'DoNotVerify')) 'Time Back.lnk'
$startup = Join-Path ([Environment]::GetFolderPath('Startup', 'DoNotVerify')) 'Time Back Agent.lnk'
$registration = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\TimeBackDesktop_is1'
$uninstaller = Join-Path $appDir 'unins000.exe'

function Assert-TimeBackInactive {
    [Threading.Mutex]$mutex = $null
    if ([Threading.Mutex]::TryOpenExisting('Local\TimeBack.Agent', [ref]$mutex)) {
        $mutex.Dispose()
        throw 'Time Back Agent is running.'
    }
    foreach ($name in 'rules.json', 'status.json', 'agent-error.log', 'system-proxy-backup.json') {
        if (Test-Path -LiteralPath (Join-Path $dataDir $name)) { throw "Unexpected state file: $name" }
    }
}

function Invoke-InnoStep([string]$Program, [string]$Step) {
    $log = Join-Path $env:RUNNER_TEMP "timeback-$Step.log"
    $options = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=""$log""")
    if ($Step -eq 'install') { $options += '/SP-', '/NOCLOSEAPPLICATIONS', '/RESTARTEXITCODE=3010' }
    Write-Host "Time Back $Step"
    try {
        $proc = Start-Process -FilePath $Program -ArgumentList $options -PassThru
        if (-not $proc.WaitForExit(300000)) { throw "$Step timed out." }
        if ($proc.ExitCode -ne 0) { throw "$Step failed with exit code $($proc.ExitCode)." }
    } catch {
        if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 30 | Write-Host }
        throw
    }
}

function Assert-TimeBackShortcut([string]$Link, [string]$ScriptName) {
    if (-not (Test-Path -LiteralPath $Link -PathType Leaf)) { throw "Missing $Link." }
    # Read the existing shortcut. Do not save or launch it.
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($Link)
    $scriptPath = Join-Path $appDir "windows\$ScriptName"
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf) -or
        $shortcut.TargetPath -ne $pythonw -or $shortcut.WorkingDirectory.TrimEnd('\') -ne $appDir -or
        $shortcut.Arguments -ne "-I -B ""$scriptPath""" -or
        [Environment]::ExpandEnvironmentVariables(($shortcut.IconLocation -replace ',\s*0$', '').Trim('"')) -ne $icon) {
        throw "Invalid shortcut $Link (target, working directory, arguments or icon)."
    }
    Write-Host "Verified $Link"
}

foreach ($path in $dataDir, $menu, $startup, $registration) {
    if (Test-Path -LiteralPath $path) { throw "Refusing to touch an existing installation: $path" }
}
Assert-TimeBackInactive
Invoke-InnoStep $exe 'install'
try {
    Assert-TimeBackInactive
    foreach ($path in $registration, $uninstaller, $pythonw, $icon) {
        if (-not (Test-Path -LiteralPath $path)) { throw "Missing installed item: $path" }
    }
    Assert-TimeBackShortcut $menu 'app.pyw'
    Assert-TimeBackShortcut $startup 'agent.py'

    foreach ($binary in 'python.exe', 'pythonw.exe') {
        $interpreter = Join-Path $appDir "runtime\$binary"
        $proc = Start-Process -FilePath $interpreter -WorkingDirectory $appDir -ArgumentList "-I -B ""$check""" -NoNewWindow -PassThru
        if (-not $proc.WaitForExit(90000)) { throw "$binary verification timed out." }
        if ($proc.ExitCode -ne 0) { throw "$binary verify.py failed with exit code $($proc.ExitCode)." }
        Write-Host "Verified installed $binary"
    }
    Assert-TimeBackInactive

    # Synthetic data outside {app} must survive uninstallation. Never create actual rules.
    $marker = Join-Path $dataDir 'smoke-test.txt'
    $value = [guid]::NewGuid().ToString()
    Set-Content -LiteralPath $marker -Value $value -NoNewline
} finally {
    # Never end a process or override a running agent. The VM is discarded on failure.
    if (Test-Path -LiteralPath $uninstaller -PathType Leaf) {
        Invoke-InnoStep $uninstaller 'uninstall'
    }
}

# Inno can finish deleting its own executable a moment after the parent exits.
$deadline = [DateTime]::UtcNow.AddSeconds(15)
while ((Test-Path -LiteralPath $uninstaller) -and [DateTime]::UtcNow -lt $deadline) {
    Start-Sleep -Milliseconds 250
}
foreach ($path in $menu, $startup, $registration, $uninstaller, $pythonw, $icon,
                   (Join-Path $appDir 'runtime\python.exe'), (Join-Path $appDir 'windows\agent.py'),
                   (Join-Path $appDir 'windows\app.pyw'), (Join-Path $appDir 'desktop\index.html')) {
    if (Test-Path -LiteralPath $path) { throw "Uninstall left behind: $path" }
}
if ((Get-Content -LiteralPath $marker -Raw) -ne $value) { throw 'User data was changed or removed.' }
Assert-TimeBackInactive
Write-Host 'PASS: silent install, shortcuts, bundled Python, silent uninstall and data preservation.'
