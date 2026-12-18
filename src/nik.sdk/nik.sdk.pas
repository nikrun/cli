unit nik.sdk;

{ Common Free Pascal SDK primitives shared between local SDKs, remote SDK index, and nik.lock:
  toolchain pins, update items, exact FPC version parsing/comparison, and short commit labels. }

interface

uses
  SysUtils, nik.platform;

const
  SDK_CHANNEL_STABLE  = 'stable';
  SDK_CHANNEL_INSIDER = 'insider';

type
  { Release channel of a Free Pascal Compiler or Target Units SDK component (scUnknown = unset). }
  TSdkChannel = (scUnknown, scStable, scInsider);

  { The Host Free Pascal SDK build nik.lock pins for one FPC version and host triplet.
    Note: serialized under the YAML key 'target:' in lockVersion: 1 for toolchain compatibility. }
  TSdkPin = record
    FpcVersion: string;
    HostTriplet: string;
    SdkId: string;
    GitCommit: string; // 40 hex digits, lower case
    Sha256: string;    // archive checksum, '' when unknown
    function HostPlatform: TPlatform;
    function SameKey(const Other: TSdkPin): Boolean;
    function Matches(const Version: string; Target: TPlatform): Boolean;
  end;
  TSdkPinArray = array of TSdkPin;

  TCompilerUpdateAction = (cuaUpToDate, cuaUpdated);

  TCompilerUpdateItem = record
    Channel: TSdkChannel;
    FpcVersion: string;
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    Action: TCompilerUpdateAction;
    PreviousId: string;
    PreviousCommit: string;
    CurrentId: string;
    CurrentCommit: string;
    InstallPath: string;
    RemovedPaths: TStringArray;
    function ActionName: string;
  end;
  TCompilerUpdateItemArray = array of TCompilerUpdateItem;

  TTargetUnitsUpdateItem = record
    Channel: TSdkChannel;
    FpcVersion: string;
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;
    Action: TCompilerUpdateAction;
    PreviousId: string;
    PreviousCommit: string;
    CurrentId: string;
    CurrentCommit: string;
    InstallPath: string;
    RemovedPaths: TStringArray;
    function ActionName: string;
  end;
  TTargetUnitsUpdateItemArray = array of TTargetUnitsUpdateItem;

  TDocsUpdateItem = record
    Channel: TSdkChannel;
    FpcVersion: string;
    FpcRef: string;
    DocsRef: string;
    Action: TCompilerUpdateAction;
    PreviousId: string;
    PreviousCommit: string;
    CurrentId: string;
    CurrentCommit: string;
    InstallPath: string;
    RemovedPaths: TStringArray;
    function ActionName: string;
  end;
  TDocsUpdateItemArray = array of TDocsUpdateItem;

{ The pin of Pins for FpcVersion and Target. }
function FindSdkPin(const Pins: TSdkPinArray; const FpcVersion: string; Target: TPlatform; out Pin: TSdkPin): Boolean;

{ Pins with Pin in place of the entry for its FPC version and host triplet; the others stay. }
function MergeSdkPin(const Pins: TSdkPinArray; const Pin: TSdkPin): TSdkPinArray;

{ Deterministic ASCII ordering for TSdkPin entries in nik.lock. }
function CompareSdkPins(const Left, Right: TSdkPin): Integer;

{ True for an exact Free Pascal version <major>.<minor>.<patch> (digits only, no ranges or names). }
function IsExactFpcVersion(const Raw: string): Boolean;
function TryParseExactVersionParts(const Raw: string; out Major, Minor, Patch: Integer): Boolean;

{ Compares two FPC versions in descending order (newer version < 0). }
function CompareFpcVersionDesc(const VerA, VerB: string): Integer;

{ The first 8 characters of a Git commit in lower case, 'unknown' when there is none. }
function ShortCommitOrUnknown(const GitCommit: string): string;

{ Release channel ('stable' or 'insider') helpers for Free Pascal Compilers and Target Units. }
function SdkChannelName(Channel: TSdkChannel): string;
function TryParseSdkChannel(const Raw: string; out Channel: TSdkChannel): Boolean;
function ParseSdkChannel(const Raw, SourceLabel: string): TSdkChannel;
procedure RequireKnownSdkChannel(Channel: TSdkChannel; const SourceLabel: string);

implementation

uses
  nik.types;

function IsAllAsciiDigits(const S: string): Boolean;
var
  I: Integer;
begin
  if S = '' then
    Exit(False);
  for I := 1 to Length(S) do
    if not IsAsciiDigit(S[I]) then
      Exit(False);
  Result := True;
end;

{ TSdkPin }

function TSdkPin.HostPlatform: TPlatform;
begin
  Result := TPlatform.Parse(HostTriplet);
end;

function TSdkPin.SameKey(const Other: TSdkPin): Boolean;
begin
  Result := (FpcVersion = Other.FpcVersion) and (HostTriplet = Other.HostTriplet);
end;

function TSdkPin.Matches(const Version: string; Target: TPlatform): Boolean;
begin
  Result := Target.IsKnown and SameText(FpcVersion, Version) and Target.MatchesTriplet(HostTriplet);
end;

{ TCompilerUpdateItem }

{$push}{$warn 6018 off}
function TCompilerUpdateItem.ActionName: string;
begin
  case Action of
    cuaUpdated:
      Result := 'updated';
    cuaUpToDate:
      Result := 'up_to_date';
  else
    raise ENikError.Create('Unexpected compiler update action.');
  end;
end;
{$pop}

{ TTargetUnitsUpdateItem }

{$push}{$warn 6018 off}
function TTargetUnitsUpdateItem.ActionName: string;
begin
  case Action of
    cuaUpdated:
      Result := 'updated';
    cuaUpToDate:
      Result := 'up_to_date';
  else
    raise ENikError.Create('Unexpected target units update action.');
  end;
end;
{$pop}

{ TDocsUpdateItem }

{$push}{$warn 6018 off}
function TDocsUpdateItem.ActionName: string;
begin
  case Action of
    cuaUpdated:
      Result := 'updated';
    cuaUpToDate:
      Result := 'up_to_date';
  else
    raise ENikError.Create('Unexpected docs update action.');
  end;
end;
{$pop}

{ TSdkPinArray helpers }

function FindSdkPin(const Pins: TSdkPinArray; const FpcVersion: string; Target: TPlatform; out Pin: TSdkPin): Boolean;
var
  I: Integer;
begin
  Pin := Default(TSdkPin);
  if not Target.IsKnown then
    Exit(False);
  for I := 0 to High(Pins) do
    if Pins[I].Matches(FpcVersion, Target) then
    begin
      Pin := Pins[I];
      Exit(True);
    end;
  Result := False;
end;

function MergeSdkPin(const Pins: TSdkPinArray; const Pin: TSdkPin): TSdkPinArray;
var
  I: Integer;
begin
  Result := Copy(Pins);
  for I := 0 to High(Result) do
    if Result[I].SameKey(Pin) then
    begin
      Result[I] := Pin;
      Exit;
    end;
  SetLength(Result, Length(Result) + 1);
  Result[High(Result)] := Pin;
end;

function CompareSdkPins(const Left, Right: TSdkPin): Integer;
begin
  Result := CompareStr(Left.HostTriplet, Right.HostTriplet);
  if Result = 0 then
    Result := CompareStr(Left.FpcVersion, Right.FpcVersion);
end;

{ Version and commit helpers }

function TryParseExactVersionParts(const Raw: string; out Major, Minor, Patch: Integer): Boolean;
var
  S, MajStr, Rest, MinStr, PatStr: string;
  Dot1, Dot2, Err1, Err2, Err3: Integer;
begin
  Result := False;
  Major := 0;
  Minor := 0;
  Patch := 0;

  S := Trim(Raw);
  Dot1 := Pos('.', S);
  if Dot1 <= 1 then
    Exit;
  MajStr := Copy(S, 1, Dot1 - 1);
  Rest := Copy(S, Dot1 + 1, MaxInt);

  Dot2 := Pos('.', Rest);
  if Dot2 <= 1 then
    Exit;
  MinStr := Copy(Rest, 1, Dot2 - 1);
  PatStr := Copy(Rest, Dot2 + 1, MaxInt);

  if Pos('.', PatStr) > 0 then
    Exit;

  if (not IsAllAsciiDigits(MajStr)) or (not IsAllAsciiDigits(MinStr)) or (not IsAllAsciiDigits(PatStr)) then
    Exit;

  Val(MajStr, Major, Err1);
  Val(MinStr, Minor, Err2);
  Val(PatStr, Patch, Err3);
  Result := (Err1 = 0) and (Err2 = 0) and (Err3 = 0);
end;

function IsExactFpcVersion(const Raw: string): Boolean;
var
  Major, Minor, Patch: Integer;
begin
  Result := TryParseExactVersionParts(Raw, Major, Minor, Patch);
end;

function CompareFpcVersionDesc(const VerA, VerB: string): Integer;
var
  MajA, MinA, PatA, MajB, MinB, PatB: Integer;
begin
  if TryParseExactVersionParts(VerA, MajA, MinA, PatA) and
     TryParseExactVersionParts(VerB, MajB, MinB, PatB) then
  begin
    if MajA <> MajB then
      Exit(MajB - MajA);
    if MinA <> MinB then
      Exit(MinB - MinA);
    Exit(PatB - PatA);
  end;
  Result := CompareText(VerB, VerA);
end;

function ShortCommitOrUnknown(const GitCommit: string): string;
var
  Trimmed: string;
begin
  Trimmed := LowerCase(Trim(GitCommit));
  if Trimmed <> '' then
    Result := Copy(Trimmed, 1, 8)
  else
    Result := 'unknown';
end;

{$push}{$warn 6018 off}
function SdkChannelName(Channel: TSdkChannel): string;
begin
  case Channel of
    scStable:  Result := SDK_CHANNEL_STABLE;
    scInsider: Result := SDK_CHANNEL_INSIDER;
    scUnknown: Result := '';
  else
    raise ENikError.CreateFmt('Unsupported TSdkChannel ordinal: %d', [Ord(Channel)]);
  end;
end;
{$pop}

function TryParseSdkChannel(const Raw: string; out Channel: TSdkChannel): Boolean;
var
  Norm: string;
begin
  Norm := LowerCase(Trim(Raw));
  if Norm = SDK_CHANNEL_STABLE then
  begin
    Channel := scStable;
    Exit(True);
  end;
  if Norm = SDK_CHANNEL_INSIDER then
  begin
    Channel := scInsider;
    Exit(True);
  end;
  Channel := scUnknown;
  Result := False;
end;

function ParseSdkChannel(const Raw, SourceLabel: string): TSdkChannel;
begin
  if Trim(Raw) = '' then
    raise ENikError.CreateFmt('Missing channel in %s (expected ''stable'' or ''insider'').', [SourceLabel]);
  if not TryParseSdkChannel(Raw, Result) then
    raise ENikError.CreateFmt('Invalid channel ''%s'' in %s (expected ''stable'' or ''insider'').',
      [Trim(Raw), SourceLabel]);
end;

{$push}{$warn 6018 off}
procedure RequireKnownSdkChannel(Channel: TSdkChannel; const SourceLabel: string);
begin
  case Channel of
    scStable, scInsider:
      ;
    scUnknown:
      raise ENikError.CreateFmt('Missing channel in %s (expected ''stable'' or ''insider'').', [SourceLabel]);
  else
    raise ENikError.CreateFmt('Unsupported TSdkChannel ordinal: %d', [Ord(Channel)]);
  end;
end;
{$pop}

end.
