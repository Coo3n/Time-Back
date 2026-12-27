$ErrorActionPreference = 'Stop'
$source = Split-Path $PSScriptRoot -Parent
$target = Join-Path $env:LOCALAPPDATA 'TimeBack\app'
$python = & py -3 -c 'import sys; print(sys.executable)'
if ($LASTEXITCODE -ne 0 -or -not $python) { throw 'Установи Python 3.10+ с python.org (включая tkinter и py launcher).' }
$python = $python.Trim()
& $python -c 'import sys; assert sys.version_info >= (3,10)'
if ($LASTEXITCODE -ne 0) { throw 'Нужен Python 3.10+ .' }
& $python -m pip install --disable-pip-version-check Pillow pywebview
if ($LASTEXITCODE -ne 0) { throw 'Не удалось установить pywebview/Pillow.' }
$pythonw = Join-Path (Split-Path $python) 'pythonw.exe'
if (-not (Test-Path $pythonw)) { throw 'Не найден pythonw.exe.' }
New-Item -ItemType Directory -Force -Path $target | Out-Null
foreach ($folder in @('windows','mac','assets','shared','desktop','browser')) {
    New-Item -ItemType Directory -Force -Path (Join-Path $target $folder) | Out-Null
}
$files = @(
    'windows\*.py', 'windows\app.pyw', 'windows\*.cmd', 'windows\*.ps1',
    'mac\focus.py', 'assets\TimeBack.ico', 'shared\*.py',
    'browser\host.py', 'browser\install_browser.py', 'browser\extension-id.txt'
)
foreach ($file in $files) {
    Copy-Item -Path (Join-Path $source $file) -Destination (Join-Path $target (Split-Path $file -Parent)) -Force
}
Copy-Item -Path (Join-Path $source 'desktop\*') -Destination (Join-Path $target 'desktop') -Recurse -Force
Copy-Item -Path (Join-Path $source 'browser\extension') -Destination (Join-Path $target 'browser') -Recurse -Force
$shell = New-Object -ComObject WScript.Shell
$startup = [Environment]::GetFolderPath('Startup')
$programs = [Environment]::GetFolderPath('Programs')
foreach ($item in @(@($startup, 'Time Back Agent.lnk', 'agent.py'), @($programs, 'Time Back.lnk', 'app.pyw'))) {
    $shortcut = $shell.CreateShortcut((Join-Path $item[0] $item[1]))
    $shortcut.TargetPath = $pythonw
    $shortcut.Arguments = '"' + (Join-Path $target ('windows\' + $item[2])) + '"'
    $shortcut.WorkingDirectory = $target
    $shortcut.IconLocation = Join-Path $target 'assets\TimeBack.ico'
    $shortcut.Save()
}
Start-Process -FilePath $pythonw -ArgumentList ('"' + (Join-Path $target 'windows\app.pyw') + '"')
Write-Host 'Time Back установлен. Агент запускается при входе и работает после закрытия окна.'
