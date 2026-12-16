; installer.iss - computa Windows installer (Inno Setup 6).
;
; Builds dist\computa-setup.exe: the standard elevated Windows installer.
; Installs binaries and tray scripts into %ProgramFiles%\computa (Admin-only
; write ACLs) while keeping mutable user state, backups, and config in
; %LOCALAPPDATA%\AdaptiveBattleStationOptimizer.
;
; Build via:  python build.py installer
; (assembles the payload dir and invokes ISCC with the defines below)
;
; Installing never applies a profile; it copies files, registers uninstall in
; Apps & Features, optionally adds {app} to PATH, and offers to launch the
; first-run setup window.

#ifndef AppVer
  #define AppVer "0.0.0"
#endif
#ifndef PayloadDir
  #define PayloadDir "..\build\installer-payload"
#endif

[Setup]
AppId={{7C2F19D4-52A8-4E0B-9B7E-C0A17E6D3F11}
AppName=computa
AppVersion={#AppVer}
AppPublisher=Computa contributors
AppPublisherURL=https://github.com/RJW34/computa
DefaultDirName={autopf}\computa
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ChangesEnvironment=yes
AppMutex=Global\ABSO_Tray_SingleInstance_v2
CloseApplications=yes
; computa targets Windows 11: handlers/auditor assume Win11 registry and
; driver surfaces. Refuse older Windows with a clear dialog instead of a
; half-working install.
MinVersion=10.0.22000
VersionInfoVersion={#AppVer}
VersionInfoDescription=computa installer
OutputBaseFilename=computa-setup
WizardStyle=modern
UninstallDisplayName=computa
UninstallDisplayIcon={app}\computa.exe
SolidCompression=yes
Compression=lzma2

[Tasks]
Name: "addpath"; Description: "Let me run 'computa' from the command line (adds the install folder to PATH)"; Flags: unchecked

[InstallDelete]
; Purge stale one-dir dependencies and legacy pre-rebrand binary before copy.
Type: filesandordirs; Name: "{app}\_internal"
Type: files; Name: "{app}\abso.exe"

[Files]
; computa.exe is a PyInstaller one-dir launcher: it will not start without the
; _internal tree beside it. Both entries are required.
Source: "{#PayloadDir}\computa.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#PayloadDir}\_internal\*"; DestDir: "{app}\_internal"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#PayloadDir}\abso\tray\*"; DestDir: "{app}\abso\tray"; Excludes: "profile-catalog-cache.json"; Flags: ignoreversion recursesubdirs createallsubdirs
; The tray builds its menu from this cache, which includes the user's own YAML
; profiles. Overwriting it on an update drops them from the menu until a second
; restart, so the shipped copy is only for a first install.
Source: "{#PayloadDir}\abso\tray\profile-catalog-cache.json"; DestDir: "{app}\abso\tray"; Flags: onlyifdoesntexist

[Icons]
Name: "{autoprograms}\computa\computa tray"; Filename: "{app}\abso\tray\computa-tray.exe"; WorkingDir: "{app}\abso\tray"; IconFilename: "{app}\computa.exe"
Name: "{autoprograms}\computa\computa setup"; Filename: "wscript.exe"; Parameters: """{app}\abso\tray\ABSO-FirstRun.vbs"""; WorkingDir: "{app}\abso\tray"; IconFilename: "{app}\computa.exe"

[Registry]
Root: HKLM; Subkey: "SYSTEM\CurrentControlSet\Control\Session Manager\Environment"; ValueType: expandsz; ValueName: "Path"; ValueData: "{code:GetUpdatedSystemPath}"; Tasks: addpath; Check: NeedsAddPath(ExpandConstant('{app}'))

[Run]
Filename: "wscript.exe"; Parameters: """{app}\abso\tray\ABSO-FirstRun.vbs"""; WorkingDir: "{app}\abso\tray"; Description: "Run first-time setup now (recommended)"; Flags: postinstall nowait skipifsilent
Filename: "{app}\abso\tray\computa-tray.exe"; WorkingDir: "{app}\abso\tray"; Flags: nowait; Check: ShouldRelaunchTray

[UninstallRun]
; The uninstaller is already elevated (PrivilegesRequired=admin). Invoke
; computa.exe directly (no PowerShell string interpolation) so it restores the
; setup baseline, stops the tray, and removes the startup task cleanly.
Filename: "{app}\computa.exe"; Parameters: "uninstall --yes"; Flags: runhidden waituntilterminated; RunOnceId: "ComputaRestoreBaseline"

[Code]
const
  SystemEnvSubkey = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment';

function NormalizeDir(const Dir: string): string;
begin
  Result := Trim(Dir);
  while (Length(Result) > 3) and (Result[Length(Result)] = '\') do
    Delete(Result, Length(Result), 1);
end;

function PathContainsDir(const PathValue, Dir: string): boolean;
var
  NormalizedTarget, Rest, Entry: string;
  SepPos: Integer;
begin
  Result := False;
  NormalizedTarget := Uppercase(NormalizeDir(Dir));
  if NormalizedTarget = '' then
    exit;
  Rest := PathValue;
  while Rest <> '' do
  begin
    SepPos := Pos(';', Rest);
    if SepPos > 0 then
    begin
      Entry := Copy(Rest, 1, SepPos - 1);
      Delete(Rest, 1, SepPos);
    end
    else
    begin
      Entry := Rest;
      Rest := '';
    end;
    if Uppercase(NormalizeDir(Entry)) = NormalizedTarget then
    begin
      Result := True;
      exit;
    end;
  end;
end;

function RemoveDirFromPathValue(const PathValue, Dir: string; out Changed: boolean): string;
var
  NormalizedTarget, Rest, Entry, Acc: string;
  SepPos: Integer;
begin
  Changed := False;
  NormalizedTarget := Uppercase(NormalizeDir(Dir));
  Rest := PathValue;
  Acc := '';
  while Rest <> '' do
  begin
    SepPos := Pos(';', Rest);
    if SepPos > 0 then
    begin
      Entry := Copy(Rest, 1, SepPos - 1);
      Delete(Rest, 1, SepPos);
    end
    else
    begin
      Entry := Rest;
      Rest := '';
    end;
    if Trim(Entry) = '' then
      continue;
    if Uppercase(NormalizeDir(Entry)) = NormalizedTarget then
    begin
      Changed := True;
      continue;
    end;
    if Acc = '' then
      Acc := Entry
    else
      Acc := Acc + ';' + Entry;
  end;
  Result := Acc;
end;

function NeedsAddPath(Param: string): boolean;
var
  OrigPath: string;
begin
  if not RegQueryStringValue(HKEY_LOCAL_MACHINE, SystemEnvSubkey, 'Path', OrigPath) then
  begin
    Result := True;
    exit;
  end;
  Result := not PathContainsDir(OrigPath, Param);
end;

function GetUpdatedSystemPath(Param: string): string;
var
  OrigPath, Target: string;
begin
  Target := NormalizeDir(ExpandConstant('{app}'));
  if (not RegQueryStringValue(HKEY_LOCAL_MACHINE, SystemEnvSubkey, 'Path', OrigPath)) or (Trim(OrigPath) = '') then
  begin
    Result := Target;
    exit;
  end;
  if OrigPath[Length(OrigPath)] = ';' then
    Result := OrigPath + Target
  else
    Result := OrigPath + ';' + Target;
end;

procedure RemoveFromSystemPath(const Dir: string);
var
  OrigPath, NewPath: string;
  Changed: boolean;
begin
  if not RegQueryStringValue(HKEY_LOCAL_MACHINE, SystemEnvSubkey, 'Path', OrigPath) then
    exit;
  NewPath := RemoveDirFromPathValue(OrigPath, Dir, Changed);
  if Changed then
    RegWriteExpandStringValue(HKEY_LOCAL_MACHINE, SystemEnvSubkey, 'Path', NewPath);
end;

procedure RemoveFromUserPath(const Dir: string);
var
  OrigPath, NewPath: string;
  Changed: boolean;
begin
  if not RegQueryStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', OrigPath) then
    exit;
  NewPath := RemoveDirFromPathValue(OrigPath, Dir, Changed);
  if Changed then
    RegWriteExpandStringValue(HKEY_CURRENT_USER, 'Environment', 'Path', NewPath);
end;

function ShouldRelaunchTray: boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
  begin
    if Uppercase(ParamStr(I)) = '/RELAUNCHTRAY' then
    begin
      Result := True;
      exit;
    end;
  end;
end;

procedure CleanupLegacyLocalAppDataBinaries;
var
  LegacyRoot: string;
begin
  { Upgrade migration: remove old user-writable executables/scripts under
    %LOCALAPPDATA%\AdaptiveBattleStationOptimizer while strictly preserving
    mutable user data (backups\, abso.yaml, .abso_state.json, reports\). }
  LegacyRoot := ExpandConstant('{localappdata}\AdaptiveBattleStationOptimizer');
  if not DirExists(LegacyRoot) then
    exit;
  if Uppercase(NormalizeDir(LegacyRoot)) = Uppercase(NormalizeDir(ExpandConstant('{app}'))) then
    exit;
  DeleteFile(LegacyRoot + '\computa.exe');
  DeleteFile(LegacyRoot + '\abso.exe');
  DelTree(LegacyRoot + '\_internal', True, True, True);
  DelTree(LegacyRoot + '\abso\tray', True, True, True);
  RemoveFromUserPath(LegacyRoot);
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    CleanupLegacyLocalAppDataBinaries;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then
  begin
    RemoveFromSystemPath(ExpandConstant('{app}'));
    RemoveFromUserPath(ExpandConstant('{app}'));
  end;
end;
