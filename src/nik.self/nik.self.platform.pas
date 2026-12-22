unit nik.self.platform;

{ What `nik self` changes outside the nikrun home: the user PATH, the entry under Windows Installed Apps, and
  processes that run the installed binary. One class per kind of system; tests put a class of their own in
  its place, so they never touch the user's environment. }

interface

uses
  SysUtils;

const
  { When set, the registry keys of `nik self` lie below HKCU\<value> instead of the real ones, and no other
    program is told about a changed PATH. For end-to-end tests that start nik itself. }
  EnvSelfTestWinRegRoot = 'NIKRUN_SELF_TEST_WIN_REG_ROOT';

type
  { Where nik is installed. }
  TSelfLocation = record
    NikrunHome: string;
    BinDir: string;
    BinaryPath: string;
  end;

  TSelfPathChange = record
    Changed: Boolean;
    { AddToUserPath had nothing to do. }
    AlreadyOnPath: Boolean;
    { The shell profiles that were written (Unix). }
    Profiles: TStringArray;
  end;

  { A running binary that could only be moved away: it is deleted after this process ends. }
  TSelfDeferredRemoval = record
    BinaryPath: string;
    { A directory to remove with it once it is empty; '' for none. }
    EmptyDir: string;
  end;

  TSelfPlatform = class
  public
    { Ends the processes that run BinaryPath, except this one and CallerPid. Returns how many. }
    function StopProcesses(const BinaryPath: string; CallerPid: SizeUInt): Integer; virtual;

    function AddToUserPath(const BinDir: string): TSelfPathChange; virtual; abstract;
    function RemoveFromUserPath(const BinDir: string): TSelfPathChange; virtual; abstract;

    { Lists nik among the installed programs; False on systems without such a list. }
    function RegisterApp(const Location: TSelfLocation; const CleanVersion: string): Boolean; virtual;
    { Takes nik off that list, unless the entry belongs to another nikrun home. }
    function UnregisterApp(const Location: TSelfLocation): Boolean; virtual;

    { Removes the installed binary. IsRunning: this process runs it. }
    function RemoveBinary(const Location: TSelfLocation; IsRunning: Boolean): TSelfDeferredRemoval; virtual;
    { Deletes what RemoveBinary left, after this process ends. }
    procedure FinishRemoval(const Removal: TSelfDeferredRemoval); virtual;
  end;

  { PATH through a block in the shell profiles of the user. Works on files only and compiles everywhere. }
  TUnixSelfPlatform = class(TSelfPlatform)
  private
    function PathExpression(const BinDir: string): string;
    function DefaultProfiles: TStringArray;
  protected
    { The directory of the shell profiles. }
    function UserHomeDir: string; virtual;
  public
    function AddToUserPath(const BinDir: string): TSelfPathChange; override;
    function RemoveFromUserPath(const BinDir: string): TSelfPathChange; override;
  end;

  {$IFDEF WINDOWS}
  { PATH and Installed Apps through the registry of the current user. }
  TWindowsSelfPlatform = class(TSelfPlatform)
  private
    FEnvironmentKey: string;
    FUninstallKey: string;
    FBroadcast: Boolean;
    procedure WriteUserPath(const Value: string; ValueType: LongWord);
  protected
    { Where a running binary is moved to first. }
    function TempDir: string; virtual;
  public
    { The keys lie below HKEY_CURRENT_USER. Broadcast tells running programs about a changed PATH. }
    constructor Create(const EnvironmentKey, UninstallKey: string; Broadcast: Boolean);
    function AddToUserPath(const BinDir: string): TSelfPathChange; override;
    function RemoveFromUserPath(const BinDir: string): TSelfPathChange; override;
    function RegisterApp(const Location: TSelfLocation; const CleanVersion: string): Boolean; override;
    function UnregisterApp(const Location: TSelfLocation): Boolean; override;
    function RemoveBinary(const Location: TSelfLocation; IsRunning: Boolean): TSelfDeferredRemoval; override;
    procedure FinishRemoval(const Removal: TSelfDeferredRemoval); override;
  end;
  {$ENDIF}

{ The platform nik runs on, for the current user. The caller frees it. }
function NewSelfPlatform: TSelfPlatform;

implementation

uses
  Classes,
  nik.types, nik.paths, nik.fs, nik.log, nik.self.shellpath, nik.self.process
  {$IFDEF WINDOWS}
  , Windows
  {$ENDIF};

{ TSelfPlatform }

function TSelfPlatform.StopProcesses(const BinaryPath: string; CallerPid: SizeUInt): Integer;
begin
  Result := StopProcessesAtExecutable(BinaryPath, CallerPid);
end;

function TSelfPlatform.RegisterApp(const Location: TSelfLocation; const CleanVersion: string): Boolean;
begin
  Result := False;
end;

function TSelfPlatform.UnregisterApp(const Location: TSelfLocation): Boolean;
begin
  Result := False;
end;

function TSelfPlatform.RemoveBinary(const Location: TSelfLocation; IsRunning: Boolean): TSelfDeferredRemoval;
begin
  Result := Default(TSelfDeferredRemoval);
  if not SysUtils.DeleteFile(Location.BinaryPath) then
    raise ENikError.CreateFmt('Failed to delete `%s`. Ensure no process is locking it.', [Location.BinaryPath]);
end;

procedure TSelfPlatform.FinishRemoval(const Removal: TSelfDeferredRemoval);
begin
  // Nothing is left: RemoveBinary deleted the binary
end;

{ TUnixSelfPlatform }

function TUnixSelfPlatform.UserHomeDir: string;
begin
  Result := GetUserHomeDir;
end;

{ BinDir as the profiles name it: the default directory through $HOME. }
function TUnixSelfPlatform.PathExpression(const BinDir: string): string;
begin
  if SamePath(BinDir, JoinPath(JoinPath(UserHomeDir, '.nikrun'), 'bin')) then
    Result := '$HOME/.nikrun/bin'
  else
    Result := BinDir;
end;

function TUnixSelfPlatform.DefaultProfiles: TStringArray;
begin
  Result := nil;
  AppendString(Result, JoinPath(UserHomeDir, '.zshrc'));
  AppendString(Result, JoinPath(UserHomeDir, '.bashrc'));
  AppendString(Result, JoinPath(UserHomeDir, '.profile'));
end;

{ Writes Text to Profile; when that is not possible, warns and returns False. A profile may be managed by
  another program and lead to a file that cannot be changed. }
function TryWriteProfile(const Profile, Text: string): Boolean;
begin
  Result := False;
  try
    WriteFileTextUtf8(Profile, Text);
    Result := True;
  except
    on E: EStreamError do
      LogWarn('Cannot change `%s`: %s', [Profile, E.Message]);
  end;
end;

function TUnixSelfPlatform.AddToUserPath(const BinDir: string): TSelfPathChange;
var
  Defaults, Profiles: TStringArray;
  Candidate, Existing, Updated: string;
begin
  Result := Default(TSelfPathChange);
  Result.AlreadyOnPath := IsDirInCurrentPathEnv(BinDir);
  if Result.AlreadyOnPath then
    Exit;

  Profiles := nil;
  Defaults := DefaultProfiles;
  for Candidate in Defaults do
    if FileExists(Candidate) then
      AppendString(Profiles, Candidate);
  // A user without any profile gets the one every login shell reads
  if Length(Profiles) = 0 then
    AppendString(Profiles, JoinPath(UserHomeDir, '.profile'));

  for Candidate in Profiles do
  begin
    Existing := '';
    if FileExists(Candidate) then
      Existing := ReadFileTextUtf8(Candidate);
    if UpsertUnixProfilePathBlock(Existing, PathExpression(BinDir), Updated) and
       TryWriteProfile(Candidate, Updated) then
      AppendString(Result.Profiles, Candidate);
  end;
  Result.Changed := Length(Result.Profiles) > 0;
end;

function TUnixSelfPlatform.RemoveFromUserPath(const BinDir: string): TSelfPathChange;
var
  Profiles: TStringArray;
  Candidate, Updated: string;
begin
  Result := Default(TSelfPathChange);
  Profiles := DefaultProfiles;
  AppendString(Profiles, JoinPath(UserHomeDir, '.bash_profile'));
  for Candidate in Profiles do
    if FileExists(Candidate) and
       RemoveUnixProfilePathBlock(ReadFileTextUtf8(Candidate), Updated, PathExpression(BinDir)) and
       TryWriteProfile(Candidate, Updated) then
      AppendString(Result.Profiles, Candidate);
  Result.Changed := Length(Result.Profiles) > 0;
end;

{$IFDEF WINDOWS}
{ TWindowsSelfPlatform }

const
  SMTO_ABORTIFHUNG = UINT($0002);

function RegReadCurrentUserString(const SubKeyPath, ValueName: string; out Value: string;
  out ValueType: DWORD): Boolean;
var
  KeyHandle: HKEY;
  WideSubKey, WideName, WideRes: UnicodeString;
  DataSize, RegType: DWORD;
  Buf: array of WideChar;
  CharCount: Integer;
begin
  Result := False;
  Value := '';
  ValueType := REG_SZ;
  WideSubKey := UnicodeString(SubKeyPath);
  WideName := UnicodeString(ValueName);
  if RegOpenKeyExW(HKEY_CURRENT_USER, PWideChar(WideSubKey), 0, KEY_QUERY_VALUE, KeyHandle) <> ERROR_SUCCESS then
    Exit;
  try
    DataSize := 0;
    RegType := 0;
    if RegQueryValueExW(KeyHandle, PWideChar(WideName), nil, @RegType, nil, @DataSize) <> ERROR_SUCCESS then
      Exit;
    if (RegType <> REG_SZ) and (RegType <> REG_EXPAND_SZ) then
      Exit;
    ValueType := RegType;
    if DataSize = 0 then
      Exit(True);
    SetLength(Buf, (DataSize div SizeOf(WideChar)) + 2);
    FillChar(Buf[0], Length(Buf) * SizeOf(WideChar), 0);
    if RegQueryValueExW(KeyHandle, PWideChar(WideName), nil, @RegType, PByte(@Buf[0]), @DataSize) <> ERROR_SUCCESS then
      Exit;
    CharCount := DataSize div SizeOf(WideChar);
    while (CharCount > 0) and (Buf[CharCount - 1] = #0) do
      Dec(CharCount);
    if CharCount > 0 then
    begin
      SetString(WideRes, PWideChar(@Buf[0]), CharCount);
      Value := string(WideRes);
    end;
    Result := True;
  finally
    RegCloseKey(KeyHandle);
  end;
end;

procedure RegWriteCurrentUserString(KeyHandle: HKEY; const ValueName, Value: string; ValueType: DWORD = REG_SZ);
var
  WideName, WideVal: UnicodeString;
  ByteLen: DWORD;
  Status: LongInt;
begin
  WideName := UnicodeString(ValueName);
  WideVal := UnicodeString(Value);
  ByteLen := (Length(WideVal) + 1) * SizeOf(WideChar);
  Status := RegSetValueExW(KeyHandle, PWideChar(WideName), 0, ValueType, PByte(PWideChar(WideVal)), ByteLen);
  if Status <> ERROR_SUCCESS then
    raise ENikError.CreateFmt('Failed to write registry value `%s` (Win32 error %d).', [ValueName, Status]);
end;

procedure RegWriteCurrentUserDword(KeyHandle: HKEY; const ValueName: string; Value: DWORD);
var
  WideName: UnicodeString;
  Status: LongInt;
begin
  WideName := UnicodeString(ValueName);
  Status := RegSetValueExW(KeyHandle, PWideChar(WideName), 0, REG_DWORD, @Value, SizeOf(DWORD));
  if Status <> ERROR_SUCCESS then
    raise ENikError.CreateFmt('Failed to write registry DWORD `%s` (Win32 error %d).', [ValueName, Status]);
end;

procedure BroadcastWindowsEnvironmentChange;
var
  EnvTopic: UnicodeString;
  SendRes: DWORD_PTR;
begin
  EnvTopic := 'Environment';
  SendRes := 0;
  SendMessageTimeoutW(HWND_BROADCAST, WM_SETTINGCHANGE, 0, LPARAM(PWideChar(EnvTopic)),
    SMTO_ABORTIFHUNG, 1000, @SendRes);
end;

constructor TWindowsSelfPlatform.Create(const EnvironmentKey, UninstallKey: string; Broadcast: Boolean);
begin
  inherited Create;
  FEnvironmentKey := EnvironmentKey;
  FUninstallKey := UninstallKey;
  FBroadcast := Broadcast;
end;

function TWindowsSelfPlatform.TempDir: string;
begin
  Result := ExcludeTrailingPathDelimiter(GetTempDir(False));
end;

procedure TWindowsSelfPlatform.WriteUserPath(const Value: string; ValueType: LongWord);
var
  KeyHandle: HKEY;
  Status: LongInt;
begin
  Status := RegCreateKeyExW(HKEY_CURRENT_USER, PWideChar(UnicodeString(FEnvironmentKey)), 0, nil,
    REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nil, KeyHandle, nil);
  if Status <> ERROR_SUCCESS then
    raise ENikError.CreateFmt('Failed to open `HKCU\%s` (Win32 error %d).', [FEnvironmentKey, Status]);
  try
    RegWriteCurrentUserString(KeyHandle, 'Path', Value, ValueType);
  finally
    RegCloseKey(KeyHandle);
  end;
  if FBroadcast then
    BroadcastWindowsEnvironmentChange;
end;

function TWindowsSelfPlatform.AddToUserPath(const BinDir: string): TSelfPathChange;
var
  CurrentPath, UpdatedPath: string;
  ValueType: DWORD;
begin
  Result := Default(TSelfPathChange);
  if not RegReadCurrentUserString(FEnvironmentKey, 'Path', CurrentPath, ValueType) then
    ValueType := REG_EXPAND_SZ;
  Result.Changed := AddEntryToWindowsPathList(CurrentPath, BinDir, UpdatedPath);
  Result.AlreadyOnPath := not Result.Changed;
  if Result.Changed then
    WriteUserPath(UpdatedPath, ValueType);
end;

function TWindowsSelfPlatform.RemoveFromUserPath(const BinDir: string): TSelfPathChange;
var
  CurrentPath, UpdatedPath: string;
  ValueType: DWORD;
begin
  Result := Default(TSelfPathChange);
  Result.Changed := RegReadCurrentUserString(FEnvironmentKey, 'Path', CurrentPath, ValueType) and
    RemoveEntryFromWindowsPathList(CurrentPath, BinDir, UpdatedPath);
  if Result.Changed then
    WriteUserPath(UpdatedPath, ValueType);
end;

function TWindowsSelfPlatform.RegisterApp(const Location: TSelfLocation; const CleanVersion: string): Boolean;
var
  KeyHandle: HKEY;
  Disposition: DWORD;
  WideSubKey: UnicodeString;
  QuotedExe: string;
  Status: LongInt;
begin
  WideSubKey := UnicodeString(FUninstallKey);
  Disposition := 0;
  Status := RegCreateKeyExW(HKEY_CURRENT_USER, PWideChar(WideSubKey), 0, nil,
    REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nil, KeyHandle, @Disposition);
  if Status <> ERROR_SUCCESS then
    raise ENikError.CreateFmt('Failed to register Windows Installed Apps entry `HKCU\%s` (Win32 error %d).',
      [FUninstallKey, Status]);
  try
    QuotedExe := '"' + Location.BinaryPath + '"';
    RegWriteCurrentUserString(KeyHandle, 'DisplayName', 'Nikrun CLI');
    RegWriteCurrentUserString(KeyHandle, 'DisplayVersion', CleanVersion);
    RegWriteCurrentUserString(KeyHandle, 'Publisher', 'Nikrun');
    RegWriteCurrentUserString(KeyHandle, 'URLInfoAbout', 'https://nikrun.dev');
    RegWriteCurrentUserString(KeyHandle, 'DisplayIcon', Location.BinaryPath + ',0');
    RegWriteCurrentUserString(KeyHandle, 'InstallLocation', Location.NikrunHome);
    RegWriteCurrentUserString(KeyHandle, 'UninstallString', QuotedExe + ' self uninstall');
    RegWriteCurrentUserString(KeyHandle, 'QuietUninstallString', QuotedExe + ' self uninstall --quiet');
    RegWriteCurrentUserDword(KeyHandle, 'NoModify', 1);
    RegWriteCurrentUserDword(KeyHandle, 'NoRepair', 1);
  finally
    RegCloseKey(KeyHandle);
  end;
  Result := True;
end;

function TWindowsSelfPlatform.UnregisterApp(const Location: TSelfLocation): Boolean;
var
  RecordedLocation: string;
  ValType: DWORD;
  WideSubKey: UnicodeString;
  KeyHandle: HKEY;
begin
  WideSubKey := UnicodeString(FUninstallKey);
  if RegOpenKeyExW(HKEY_CURRENT_USER, PWideChar(WideSubKey), 0, KEY_QUERY_VALUE, KeyHandle) <> ERROR_SUCCESS then
    Exit(False);
  RegCloseKey(KeyHandle);

  // Only remove the Installed Apps entry if it belongs to this NikrunHome (or lacks an InstallLocation),
  // so uninstalling an isolated --nikrun-home sandbox never deletes the user's primary registration.
  if RegReadCurrentUserString(FUninstallKey, 'InstallLocation', RecordedLocation, ValType) and
     (Trim(RecordedLocation) <> '') and (not SamePath(Trim(RecordedLocation), Location.NikrunHome)) then
    Exit(False);

  Result := RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(WideSubKey)) = ERROR_SUCCESS;
end;

function MoveRunningBinaryAside(const BinaryPath, NikrunHome, TempDir: string): TSelfDeferredRemoval;
var
  CandidateTrash, CurDir, ParentDir, LocalTrash: string;
  Pid: SizeUInt;
  Tick: QWord;
  LastErr: DWORD;
begin
  Result := Default(TSelfDeferredRemoval);
  LastErr := 0;
  Pid := SizeUInt(GetProcessID);
  Tick := GetTickCount64;

  // 1. Prefer the user temp directory when it resides on the same volume and outside NikrunHome.
  if (TempDir <> '') and (not IsPathInside(TempDir, NikrunHome)) then
  begin
    CandidateTrash := IncludeTrailingPathDelimiter(TempDir) +
      Format('nik-uninstall-%d-%d.exe', [Pid, Tick]);
    if MoveFileExW(PWideChar(UnicodeString(BinaryPath)),
         PWideChar(UnicodeString(CandidateTrash)), MOVEFILE_REPLACE_EXISTING) then
    begin
      Result.BinaryPath := CandidateTrash;
      Exit;
    end;
    LastErr := GetLastError;
  end;

  // 2. Cross-volume fallback (e.g. NikrunHome on D:\ while %TEMP% is on C:\): move the running
  //    executable to an ancestor directory outside NikrunHome on the same volume so NikrunHome can
  //    be removed synchronously before this process exits.
  CurDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(NikrunHome)));
  while CurDir <> '' do
  begin
    ParentDir := ExtractFileDir(CurDir);
    if (ParentDir = '') or
       SameText(IncludeTrailingPathDelimiter(ParentDir), IncludeTrailingPathDelimiter(CurDir)) then
      Break;
    CandidateTrash := IncludeTrailingPathDelimiter(ParentDir) +
      Format('.nik-uninstall-%d-%d.exe', [Pid, Tick]);
    if MoveFileExW(PWideChar(UnicodeString(BinaryPath)),
         PWideChar(UnicodeString(CandidateTrash)), MOVEFILE_REPLACE_EXISTING) then
    begin
      Result.BinaryPath := CandidateTrash;
      Exit;
    end;
    LastErr := GetLastError;
    CurDir := ExcludeTrailingPathDelimiter(ParentDir);
  end;

  // 3. Last resort when no external directory on the volume is writable: rename inside bin/.
  LocalTrash := Format('%s.delete-%d', [BinaryPath, Pid]);
  if MoveFileExW(PWideChar(UnicodeString(BinaryPath)),
       PWideChar(UnicodeString(LocalTrash)), MOVEFILE_REPLACE_EXISTING) then
  begin
    Result.BinaryPath := LocalTrash;
    Result.EmptyDir := ExtractFileDir(BinaryPath);
    Exit;
  end;
  LastErr := GetLastError;
  raise ENikError.CreateFmt('Failed to move running nik binary out of `%s` (Win32 error %d).',
    [BinaryPath, LastErr]);
end;

function TWindowsSelfPlatform.RemoveBinary(const Location: TSelfLocation; IsRunning: Boolean): TSelfDeferredRemoval;
begin
  // Windows deletes no running program, but renames it within its volume
  if IsRunning then
    Result := MoveRunningBinaryAside(Location.BinaryPath, Location.NikrunHome, TempDir)
  else
    Result := inherited RemoveBinary(Location, IsRunning);
end;

procedure TWindowsSelfPlatform.FinishRemoval(const Removal: TSelfDeferredRemoval);
const
  WinCreateNoWindow = DWORD($08000000);
var
  ComSpec, WorkDir, PostDeleteAction, ScriptCmd: string;
  WideCmdLine, WideWorkDir: UnicodeString;
  WorkDirPtr: PWideChar;
  StartupInfo: TStartupInfoW;
  ProcInfo: TProcessInformation;
begin
  if Removal.BinaryPath = '' then
    Exit;
  ComSpec := Trim(SysUtils.GetEnvironmentVariable('ComSpec'));
  if ComSpec = '' then
    ComSpec := 'cmd.exe';

  if Removal.EmptyDir <> '' then
    PostDeleteAction := 'rmdir "' + Removal.EmptyDir + '" >nul 2>nul & exit /b 0'
  else
    PostDeleteAction := 'exit /b 0';

  ScriptCmd :=
    'for /L %i in (1,1,10) do @(' +
    'del /f /q "' + Removal.BinaryPath + '" >nul 2>nul & ' +
    'if not exist "' + Removal.BinaryPath + '" (' + PostDeleteAction + ') ' +
    'else ping -n 2 127.0.0.1 >nul)';

  WideCmdLine := UnicodeString('"' + ComSpec + '" /d /s /c "' + ScriptCmd + '"');
  UniqueString(WideCmdLine);

  WorkDir := ExtractFileDir(ComSpec);
  if (WorkDir <> '') and DirectoryExists(WorkDir) then
  begin
    WideWorkDir := UnicodeString(WorkDir);
    WorkDirPtr := PWideChar(WideWorkDir);
  end
  else
    WorkDirPtr := nil;

  StartupInfo := Default(TStartupInfoW);
  StartupInfo.cb := SizeOf(TStartupInfoW);
  StartupInfo.dwFlags := STARTF_USESHOWWINDOW;
  StartupInfo.wShowWindow := SW_HIDE;
  ProcInfo := Default(TProcessInformation);

  // bInheritHandles = False keeps caller stdout/stderr pipes uninherited so shells/CI do not block,
  // and WorkDirPtr in System32 ensures cmd.exe never holds a directory handle inside NikrunHome.
  if CreateProcessW(nil, PWideChar(WideCmdLine), nil, nil, False, WinCreateNoWindow,
       nil, WorkDirPtr, StartupInfo, ProcInfo) then
  begin
    CloseHandle(ProcInfo.hThread);
    CloseHandle(ProcInfo.hProcess);
  end;
end;

{$ENDIF}

function NewSelfPlatform: TSelfPlatform;
{$IFDEF WINDOWS}
const
  EnvironmentSubKey = 'Environment';
  UninstallSubKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\Nikrun CLI';
var
  TestRoot: string;
begin
  TestRoot := ExcludeTrailingPathDelimiter(Trim(SysUtils.GetEnvironmentVariable(EnvSelfTestWinRegRoot)));
  if TestRoot <> '' then
    Result := TWindowsSelfPlatform.Create(TestRoot + '\Environment', TestRoot + '\Uninstall', False)
  else
    Result := TWindowsSelfPlatform.Create(EnvironmentSubKey, UninstallSubKey, True);
end;
{$ELSE}
begin
  Result := TUnixSelfPlatform.Create;
end;
{$ENDIF}

end.
