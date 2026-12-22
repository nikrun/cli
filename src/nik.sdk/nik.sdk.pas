unit nik.sdk;

{ Common Free Pascal SDK primitives shared between local SDKs and the remote SDK index:
  channels, exact FPC version parsing/comparison, and short commit labels. }

interface

uses
  SysUtils;

const
  SDK_CHANNEL_STABLE  = 'stable';
  SDK_CHANNEL_INSIDER = 'insider';

type
  { Release channel of a Free Pascal Compiler or Target Units SDK component (scUnknown = unset). }
  TSdkChannel = (scUnknown, scStable, scInsider);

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
  nik.types, nik.semver;

{ Version and commit helpers }

function TryParseExactVersionParts(const Raw: string; out Major, Minor, Patch: Integer): Boolean;
var
  Ver: TSemVer;
begin
  Major := 0;
  Minor := 0;
  Patch := 0;
  Result := TSemVer.TryParseCore(Raw, Ver, False) and
            (Ver.Major <= High(Integer)) and
            (Ver.Minor <= High(Integer)) and
            (Ver.Patch <= High(Integer));
  if Result then
  begin
    Major := Integer(Ver.Major);
    Minor := Integer(Ver.Minor);
    Patch := Integer(Ver.Patch);
  end;
end;

function IsExactFpcVersion(const Raw: string): Boolean;
var
  Major, Minor, Patch: Integer;
begin
  Result := TryParseExactVersionParts(Raw, Major, Minor, Patch);
end;

function CompareFpcVersionDesc(const VerA, VerB: string): Integer;
var
  ParsedA, ParsedB: TSemVer;
begin
  if TSemVer.TryParseCore(VerA, ParsedA, False) and
     TSemVer.TryParseCore(VerB, ParsedB, False) then
    Exit(ParsedB.CompareCoreTo(ParsedA));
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
    raise ENikError.CreateFmt('Missing channel in %s (expected `stable` or `insider`).', [SourceLabel]);
  if not TryParseSdkChannel(Raw, Result) then
    raise ENikError.CreateFmt('Invalid channel `%s` in %s (expected `stable` or `insider`).',
      [Trim(Raw), SourceLabel]);
end;

{$push}{$warn 6018 off}
procedure RequireKnownSdkChannel(Channel: TSdkChannel; const SourceLabel: string);
begin
  case Channel of
    scStable, scInsider:
      ;
    scUnknown:
      raise ENikError.CreateFmt('Missing channel in %s (expected `stable` or `insider`).', [SourceLabel]);
  else
    raise ENikError.CreateFmt('Unsupported TSdkChannel ordinal: %d', [Ord(Channel)]);
  end;
end;
{$pop}

end.
