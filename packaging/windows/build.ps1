# Run in pwsh after actions/setup-python (3.12 x64) and Inno Setup 6.3+.
[CmdletBinding()]
param(
    [ValidatePattern('^\d+\.\d+\.\d+$')]
    [string]$Version = '1.2.3',
    [string]$OutputDirectory = 'dist'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'Build the Windows installer on Windows.' }
# Use the first match on PATH. WindowsApps may provide another python.exe alias.
$python = (Get-Command python.exe -CommandType Application | Select-Object -First 1).Source
$compiler = Get-Command ISCC.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
$iscc = if ($compiler) { $compiler.Source } else { Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe' }
if (-not (Test-Path -LiteralPath $iscc)) { throw 'Install Inno Setup 6.3 or newer.' }
$output = (New-Item -ItemType Directory -Force -Path $OutputDirectory).FullName
$temp = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))
try {
    $payload = Join-Path $temp.FullName 'app'
    & $python -I -B (Join-Path $PSScriptRoot 'stage.py') $payload
    if ($LASTEXITCODE -ne 0) { throw 'Failed to prepare the private Python runtime.' }

    # Small signed Evergreen bootstrapper; the installer runs it only if WebView2 is absent.
    $bootstrap = Join-Path $temp.FullName 'MicrosoftEdgeWebview2Setup.exe'
    Invoke-WebRequest -Uri 'https://go.microsoft.com/fwlink/p/?LinkId=2124703' -OutFile $bootstrap
    $signature = Get-AuthenticodeSignature -FilePath $bootstrap
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
        throw 'Microsoft WebView2 bootstrapper failed signature verification.'
    }

    & $iscc '/Qp' "/DBuildVersion=$Version" "/DPayloadDir=$payload" "/DWebViewSetup=$bootstrap" "/O$output" (Join-Path $PSScriptRoot 'installer.iss')
    if ($LASTEXITCODE -ne 0) { throw 'Inno Setup compilation failed.' }
    $installer = Get-Item -LiteralPath (Join-Path $output 'TimeBack-Windows.exe')
    if ($installer.Length -lt 1MB) { throw 'Truncated installer.' }
    Get-FileHash -Algorithm SHA256 -LiteralPath $installer.FullName
} finally {
    Remove-Item -LiteralPath $temp.FullName -Recurse -Force
}
