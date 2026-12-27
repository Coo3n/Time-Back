$ErrorActionPreference = 'Stop'
$restore = Join-Path $env:LOCALAPPDATA 'TimeBack\app\windows\system_proxy.py'
if (Test-Path $restore) {
    & py -3 $restore
    if ($LASTEXITCODE -ne 0) { throw 'Не удалось восстановить сеть. Открой Time Back → Сайты → Отключить.' }
}
Remove-Item (Join-Path ([Environment]::GetFolderPath('Startup')) 'Time Back Agent.lnk') -ErrorAction SilentlyContinue
Remove-Item (Join-Path ([Environment]::GetFolderPath('Programs')) 'Time Back.lnk') -ErrorAction SilentlyContinue
Write-Host 'Автозапуск и ярлык удалены. Сетевые настройки восстановлены. Перезагрузи компьютер.'
Write-Host 'Правила и файлы сохранены в %LOCALAPPDATA%\TimeBack. Их можно удалить после перезагрузки.'
