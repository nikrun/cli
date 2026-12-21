unit nik.self.testkit;

{ The platform of `nik self` for unit tests: everything of the real platform, except that it uses the shell
  profiles of a test directory or registry keys of its own, stops no process and starts none. }

interface

uses
  SysUtils, nik.self.platform;

type
  TTestSelfPlatform = class({$IFDEF WINDOWS}TWindowsSelfPlatform{$ELSE}TUnixSelfPlatform{$ENDIF})
  private
    FUserHomeDir: string;
    {$IFDEF WINDOWS}
    FRegistryRoot: string;
    {$ENDIF}
  protected
    {$IFDEF WINDOWS}
    function TempDir: string; override;
    {$ELSE}
    function UserHomeDir: string; override;
    {$ENDIF}
  public
    { The directory a running binary is moved to first (Windows); the system one when empty. }
    WantedTempDir: string;
    { The binaries StopProcesses was called for. }
    StopRequests: TStringArray;
    { The process the last of these calls spared. }
    SparedPid: SizeUInt;
    { The binaries FinishRemoval was called for. }
    FinishedRemovals: TStringArray;

    constructor Create(const HomeDir: string);
    { Removes the registry keys. }
    destructor Destroy; override;
    function StopProcesses(const BinaryPath: string; CallerPid: SizeUInt): Integer; override;
    procedure FinishRemoval(const Removal: TSelfDeferredRemoval); override;

    {$IFDEF WINDOWS}
    { The value ValueName of the key 'Environment' or 'Uninstall' of this platform; '' when there is none. }
    function RegistryText(const Key, ValueName: string; out ValueType: LongWord): string;
    procedure SetRegistryText(const Key, ValueName, Value: string; ValueType: LongWord);
    {$ENDIF}
  end;

implementation

uses
  nik.types
  {$IFDEF WINDOWS}
  , Windows
  {$ENDIF};

{$IFDEF WINDOWS}
const
  RegistryParent = 'Software\NikrunSelfUnitTests';

function NewGuidText: string;
var
  Guid: TGUID;
begin
  if CreateGUID(Guid) <> 0 then
    raise Exception.Create('cannot create a GUID for the test keys');
  Result := LowerCase(Copy(GUIDToString(Guid), 2, 36));
end;
{$ENDIF}

constructor TTestSelfPlatform.Create(const HomeDir: string);
begin
  {$IFDEF WINDOWS}
  FRegistryRoot := RegistryParent + '\' + NewGuidText;
  inherited Create(FRegistryRoot + '\Environment', FRegistryRoot + '\Uninstall', False);
  {$ELSE}
  inherited Create;
  {$ENDIF}
  FUserHomeDir := HomeDir;
end;

destructor TTestSelfPlatform.Destroy;
{$IFDEF WINDOWS}

  procedure DeleteKey(const SubKey: string);
  begin
    // A key with subkeys stays, so the parent survives while another test run uses it
    RegDeleteKeyW(HKEY_CURRENT_USER, PWideChar(UnicodeString(SubKey)));
  end;

begin
  DeleteKey(FRegistryRoot + '\Environment');
  DeleteKey(FRegistryRoot + '\Uninstall');
  DeleteKey(FRegistryRoot);
  DeleteKey(RegistryParent);
{$ELSE}
begin
{$ENDIF}
  inherited Destroy;
end;

{$IFDEF WINDOWS}
function TTestSelfPlatform.TempDir: string;
begin
  Result := WantedTempDir;
  if Result = '' then
    Result := inherited TempDir;
end;

function TTestSelfPlatform.RegistryText(const Key, ValueName: string; out ValueType: LongWord): string;
var
  Handle: HKEY;
  Buf: array[0..1023] of WideChar;
  Size: DWORD;
begin
  Result := '';
  ValueType := REG_NONE;
  if RegOpenKeyExW(HKEY_CURRENT_USER, PWideChar(UnicodeString(FRegistryRoot + '\' + Key)), 0, KEY_READ, Handle) <>
     ERROR_SUCCESS then
    Exit;
  try
    FillChar(Buf, SizeOf(Buf), 0);
    Size := SizeOf(Buf) - SizeOf(WideChar);
    if RegQueryValueExW(Handle, PWideChar(UnicodeString(ValueName)), nil, @ValueType, PByte(@Buf[0]), @Size) =
       ERROR_SUCCESS then
      Result := string(UnicodeString(PWideChar(@Buf[0])));
  finally
    RegCloseKey(Handle);
  end;
end;

procedure TTestSelfPlatform.SetRegistryText(const Key, ValueName, Value: string; ValueType: LongWord);
var
  Handle: HKEY;
  Text: UnicodeString;
begin
  Text := UnicodeString(Value);
  if RegCreateKeyExW(HKEY_CURRENT_USER, PWideChar(UnicodeString(FRegistryRoot + '\' + Key)), 0, nil,
       REG_OPTION_NON_VOLATILE, KEY_WRITE, nil, Handle, nil) <> ERROR_SUCCESS then
    raise Exception.CreateFmt('cannot create the test key %s', [Key]);
  try
    RegSetValueExW(Handle, PWideChar(UnicodeString(ValueName)), 0, ValueType, PByte(PWideChar(Text)),
      (Length(Text) + 1) * SizeOf(WideChar));
  finally
    RegCloseKey(Handle);
  end;
end;
{$ELSE}
function TTestSelfPlatform.UserHomeDir: string;
begin
  Result := FUserHomeDir;
end;
{$ENDIF}

function TTestSelfPlatform.StopProcesses(const BinaryPath: string; CallerPid: SizeUInt): Integer;
begin
  AppendString(StopRequests, BinaryPath);
  SparedPid := CallerPid;
  Result := 0;
end;

procedure TTestSelfPlatform.FinishRemoval(const Removal: TSelfDeferredRemoval);
begin
  AppendString(FinishedRemovals, Removal.BinaryPath);
end;

end.
