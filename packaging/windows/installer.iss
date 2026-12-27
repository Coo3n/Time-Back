; Compiled by build.ps1. The directory above {app} contains the user's rules and usage.
[Setup]
AppId=TimeBackDesktop
AppName=Time Back
AppVersion={#BuildVersion}
VersionInfoVersion={#BuildVersion}.0
DefaultDirName={localappdata}\TimeBack\app
DisableDirPage=yes
UsePreviousAppDir=no
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
WizardStyle=modern
SetupMutex=Local\TimeBack.Setup
CloseApplications=yes
RestartApplications=no
OutputBaseFilename=TimeBack-Windows
SetupIconFile={#PayloadDir}\assets\TimeBack.ico
UninstallDisplayIcon={app}\assets\TimeBack.ico
Compression=lzma2
SolidCompression=yes

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Files]
Source: "{#WebViewSetup}"; Flags: dontcopy
Source: "{#PayloadDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs

[Icons]
Name: "{userprograms}\Time Back"; Filename: "{app}\runtime\pythonw.exe"; Parameters: "-I -B ""{app}\windows\app.pyw"""; WorkingDir: "{app}"; IconFilename: "{app}\assets\TimeBack.ico"
Name: "{userstartup}\Time Back Agent"; Filename: "{app}\runtime\pythonw.exe"; Parameters: "-I -B ""{app}\windows\agent.py"""; WorkingDir: "{app}"; IconFilename: "{app}\assets\TimeBack.ico"

[Run]
Filename: "{app}\runtime\pythonw.exe"; Parameters: "-I -B ""{app}\windows\app.pyw"""; WorkingDir: "{app}"; Description: "Открыть Time Back"; Flags: postinstall nowait skipifsilent

[Code]
const
  WebViewKey = 'Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';
  Bootstrapper = 'MicrosoftEdgeWebview2Setup.exe';

function HasWebView: Boolean;
var
  MachineVersion, UserVersion: String;
begin
  Result :=
    (RegQueryStringValue(HKLM32, WebViewKey, 'pv', MachineVersion) and
      (MachineVersion <> '') and (MachineVersion <> '0.0.0.0')) or
    (RegQueryStringValue(HKCU, WebViewKey, 'pv', UserVersion) and
      (UserVersion <> '') and (UserVersion <> '0.0.0.0'));
end;

function CanReplaceFiles: String;
begin
  Result := '';
  if FileExists(ExpandConstant('{localappdata}\TimeBack\system-proxy-backup.json')) then
    Result := 'Перед обновлением или удалением отключите фильтр в Time Back. Откройте «Настройки» → «Блокировка сайтов» → «Дополнительно».'
  else if CheckForMutexes('Local\TimeBack.Agent') then
    Result := 'Фоновый агент Time Back ещё работает. Закройте приложение, временно отключите Time Back Agent в автозагрузке и перезагрузите компьютер. Затем повторите попытку.';
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ExitCode: Integer;
begin
  Result := CanReplaceFiles;
  if Result <> '' then Exit;
  if HasWebView then Exit;

  ExtractTemporaryFile(Bootstrapper);
  if not Exec(ExpandConstant('{tmp}\') + Bootstrapper, '/silent /install', '',
              SW_HIDE, ewWaitUntilTerminated, ExitCode) or
     not HasWebView then
    Result := 'Не удалось установить Microsoft Edge WebView2 Runtime. Проверьте подключение к интернету и повторите установку.';
end;

function InitializeUninstall: Boolean;
var
  Reason: String;
begin
  Reason := CanReplaceFiles;
  Result := Reason = '';
  if not Result then
    SuppressibleMsgBox(Reason, mbError, MB_OK, IDOK);
end;

procedure RemoveBrowserRegistration(const Browser, Manifest: String);
var
  Key, Existing: String;
begin
  Key := 'Software\' + Browser + '\NativeMessagingHosts\local.timeback.browser';
  if RegQueryStringValue(HKCU, Key, '', Existing) and
     (CompareText(Existing, Manifest) = 0) then
  begin
    RegDeleteValue(HKCU, Key, '');
    RegDeleteKeyIfEmpty(HKCU, Key);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Manifest: String;
begin
  if CurUninstallStep = usPostUninstall then
  begin
    Manifest := ExpandConstant('{localappdata}\TimeBack\local.timeback.browser.json');
    RemoveBrowserRegistration('Google\Chrome', Manifest);
    RemoveBrowserRegistration('Microsoft\Edge', Manifest);
    DeleteFile(Manifest);
    DeleteFile(ExpandConstant('{localappdata}\TimeBack\browser-host.cmd'));
  end;
end;
