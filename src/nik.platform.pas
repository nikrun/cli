unit nik.platform;

{ Neutral platform model: canonical target/alias constants, typed CPU architecture
  and OS enums, supported target catalog, alias normalization, and TPlatform. }

interface

uses
  SysUtils;

const
  { Friendly OS / OS-family names accepted in nik.yaml targets: overlays. }
  OsAliasWindows = 'windows';
  OsAliasMacOs   = 'macos';
  OsFamilyUnix   = 'unix';

  { Special target value meaning the current host machine. }
  TargetNative = 'native';

  { Canonical <cpuArch>-<os> target triplets supported by Nikrun. }
  TargetX86_64Win64   = 'x86_64-win64';
  TargetAarch64Win64  = 'aarch64-win64';
  TargetX86_64Linux   = 'x86_64-linux';
  TargetAarch64Linux  = 'aarch64-linux';
  TargetX86_64Darwin  = 'x86_64-darwin';
  TargetAarch64Darwin = 'aarch64-darwin';

  { Friendly <cpuArch>-<os> aliases accepted in toolchain.target, --target, and targets: overlays. }
  TargetAliasX86_64Windows  = 'x86_64-' + OsAliasWindows;
  TargetAliasAarch64Windows = 'aarch64-' + OsAliasWindows;
  TargetAliasX86_64MacOs    = 'x86_64-' + OsAliasMacOs;
  TargetAliasAarch64MacOs   = 'aarch64-' + OsAliasMacOs;

type
  { Supported CPU architectures (caUnknown = unset / outside the supported set). }
  TCpuArch = (caUnknown, caX86_64, caAarch64);

  { Supported operating systems (osUnknown = unset / outside the supported set). }
  TOs = (osUnknown, osWin64, osLinux, osDarwin);

  { Neutral (CpuArch, OS) platform pair shared by host and target roles. }
  TPlatform = record
    CpuArch: TCpuArch;
    Os: TOs;
    class function Create(NewCpuArch: TCpuArch; NewOs: TOs): TPlatform; static;
    class function Unknown: TPlatform; static;
    class function FromParts(const CpuArchRaw, OsRaw: string): TPlatform; static;
    class function TryParse(const Raw: string; out Value: TPlatform): Boolean; static;
    class function Parse(const Raw: string): TPlatform; static;
    function WithFallback(const Fallback: TPlatform): TPlatform;
    function IsKnown: Boolean;
    function IsWindows: Boolean;
    function IsLinux: Boolean;
    function IsDarwin: Boolean;
    function IsUnix: Boolean;
    function CpuArchName: string;
    function OsName: string;
    function Triplet: string;
    function MatchesTriplet(const Raw: string): Boolean;
    function CanEmulate(const Target: TPlatform): Boolean;
    function CanRun(const Target: TPlatform): Boolean;
    { The host whose SDK components this platform also uses when it has none of its own: x86_64-win64 on
      Windows ARM64, which runs them under Prism. Unknown for all other platforms; Apple Silicon keeps
      native SDK components although Rosetta runs x86_64 programs. }
    function SdkFallbackHost: TPlatform;
    function ExecutableExt: string;
    function SharedLibPrefix: string;
    function SharedLibExt: string;
    function LinuxGnuMultiarch: string;
    function DefaultDynamicLinker: string;
    function DefaultMacOsMinVersion: string;
    class operator =(const A, B: TPlatform): Boolean;
    class operator <>(const A, B: TPlatform): Boolean;
  end;
  TPlatformArray = array of TPlatform;

  TSupportedTargetInfo = record
    Platform: TPlatform;
    DisplayName: string;
    Description: string;
  end;

  TTargetTripletAlias = record
    Alias: string;
    Canonical: string;
  end;

const
  { Named presets matching the canonical supported targets. }
  PlatformX86_64Win64:   TPlatform = (CpuArch: caX86_64;  Os: osWin64);
  PlatformAarch64Win64:  TPlatform = (CpuArch: caAarch64; Os: osWin64);
  PlatformX86_64Linux:   TPlatform = (CpuArch: caX86_64;  Os: osLinux);
  PlatformAarch64Linux:  TPlatform = (CpuArch: caAarch64; Os: osLinux);
  PlatformX86_64Darwin:  TPlatform = (CpuArch: caX86_64;  Os: osDarwin);
  PlatformAarch64Darwin: TPlatform = (CpuArch: caAarch64; Os: osDarwin);

  SupportedTargetCount = 6;
  SupportedTargets: array[0..SupportedTargetCount - 1] of TSupportedTargetInfo = (
    (Platform: (CpuArch: caX86_64;  Os: osWin64);
     DisplayName: 'Windows x64';         Description: '64-bit x86 Windows target.'),
    (Platform: (CpuArch: caAarch64; Os: osWin64);
     DisplayName: 'Windows ARM64';       Description: '64-bit ARM Windows target.'),
    (Platform: (CpuArch: caX86_64;  Os: osLinux);
     DisplayName: 'Linux x64';           Description: '64-bit x86 Linux target.'),
    (Platform: (CpuArch: caAarch64; Os: osLinux);
     DisplayName: 'Linux ARM64';         Description: '64-bit ARM Linux target.'),
    (Platform: (CpuArch: caX86_64;  Os: osDarwin);
     DisplayName: 'macOS Intel';         Description: '64-bit x86 macOS target.'),
    (Platform: (CpuArch: caAarch64; Os: osDarwin);
     DisplayName: 'macOS Apple Silicon'; Description: '64-bit ARM macOS target.')
  );

  TargetTripletAliasCount = 4;
  TargetTripletAliases: array[0..TargetTripletAliasCount - 1] of TTargetTripletAlias = (
    (Alias: TargetAliasX86_64Windows;  Canonical: TargetX86_64Win64),
    (Alias: TargetAliasAarch64Windows; Canonical: TargetAarch64Win64),
    (Alias: TargetAliasX86_64MacOs;    Canonical: TargetX86_64Darwin),
    (Alias: TargetAliasAarch64MacOs;   Canonical: TargetAarch64Darwin)
  );

function CpuArchName(CpuArch: TCpuArch): string;
function OsName(Os: TOs): string;
function TryParseCpuArch(const Raw: string; out CpuArch: TCpuArch): Boolean;
function TryParseOs(const Raw: string; out Os: TOs): Boolean;
function ParseCpuArch(const Raw: string): TCpuArch;
function ParseOs(const Raw: string): TOs;
function FormatPlatformTriplet(CpuArch: TCpuArch; Os: TOs): string;

function IsSupportedCpuArch(const Raw: string): Boolean;
function IsSupportedOs(const Raw: string): Boolean;
function IsSupportedTargetTriplet(const Triplet: string): Boolean;
function ResolveTargetTripletAlias(const Raw: string): string;
function TryNormalizeTargetTriplet(const Raw: string; out Canonical: string): Boolean;
function TargetTripletAliasNames: TStringArray;
function FormatSupportedTargetsList(IncludeNative: Boolean = True): string;

implementation

const
  CpuArchNames: array[TCpuArch] of string = ('', 'x86_64', 'aarch64');
  OsNames: array[TOs] of string = ('', 'win64', 'linux', 'darwin');

{ TPlatform }

class function TPlatform.Create(NewCpuArch: TCpuArch; NewOs: TOs): TPlatform;
begin
  Result.CpuArch := NewCpuArch;
  Result.Os := NewOs;
end;

class function TPlatform.Unknown: TPlatform;
begin
  Result.CpuArch := caUnknown;
  Result.Os := osUnknown;
end;

class function TPlatform.FromParts(const CpuArchRaw, OsRaw: string): TPlatform;
begin
  Result := Create(ParseCpuArch(CpuArchRaw), ParseOs(OsRaw));
end;

class function TPlatform.TryParse(const Raw: string; out Value: TPlatform): Boolean;
var
  Resolved: string;
  DashPos: Integer;
  Arch: TCpuArch;
  OsVal: TOs;
begin
  Value := Unknown;
  Resolved := ResolveTargetTripletAlias(Raw);
  DashPos := Pos('-', Resolved);
  if DashPos <= 1 then
    Exit(False);
  if not TryParseCpuArch(Copy(Resolved, 1, DashPos - 1), Arch) then
    Exit(False);
  if not TryParseOs(Copy(Resolved, DashPos + 1, MaxInt), OsVal) then
    Exit(False);
  Value := Create(Arch, OsVal);
  Result := True;
end;

class function TPlatform.Parse(const Raw: string): TPlatform;
begin
  if not TryParse(Raw, Result) then
    Result := Unknown;
end;

function TPlatform.WithFallback(const Fallback: TPlatform): TPlatform;
begin
  Result := Self;
  if Result.CpuArch = caUnknown then
    Result.CpuArch := Fallback.CpuArch;
  if Result.Os = osUnknown then
    Result.Os := Fallback.Os;
end;

function TPlatform.IsKnown: Boolean;
begin
  Result := (CpuArch <> caUnknown) and (Os <> osUnknown);
end;

function TPlatform.IsWindows: Boolean;
begin
  Result := Os = osWin64;
end;

function TPlatform.IsLinux: Boolean;
begin
  Result := Os = osLinux;
end;

function TPlatform.IsDarwin: Boolean;
begin
  Result := Os = osDarwin;
end;

function TPlatform.IsUnix: Boolean;
begin
  Result := Os in [osLinux, osDarwin];
end;

function TPlatform.CpuArchName: string;
begin
  Result := nik.platform.CpuArchName(CpuArch);
end;

function TPlatform.OsName: string;
begin
  Result := nik.platform.OsName(Os);
end;

function TPlatform.Triplet: string;
begin
  Result := FormatPlatformTriplet(CpuArch, Os);
end;

function TPlatform.MatchesTriplet(const Raw: string): Boolean;
begin
  Result := IsKnown and SameText(Trim(Raw), Triplet);
end;

function TPlatform.CanEmulate(const Target: TPlatform): Boolean;
begin
  // Windows ARM64 runs x86_64 PE binaries under Prism; Apple Silicon runs x86_64 under Rosetta 2
  Result := ((Self = PlatformAarch64Win64) and (Target = PlatformX86_64Win64)) or
            ((Self = PlatformAarch64Darwin) and (Target = PlatformX86_64Darwin));
end;

function TPlatform.SdkFallbackHost: TPlatform;
begin
  if Self = PlatformAarch64Win64 then
    Result := PlatformX86_64Win64
  else
    Result := TPlatform.Unknown;
end;

function TPlatform.CanRun(const Target: TPlatform): Boolean;
begin
  Result := IsKnown and Target.IsKnown and ((Self = Target) or CanEmulate(Target));
end;

{$push}{$warn 6018 off}
function TPlatform.ExecutableExt: string;
begin
  case Os of
    osWin64:
      Result := '.exe';
    osLinux, osDarwin, osUnknown:
      Result := '';
  else
    raise Exception.CreateFmt('Unsupported TOs ordinal: %d', [Ord(Os)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function TPlatform.SharedLibPrefix: string;
begin
  case Os of
    osLinux, osDarwin:
      Result := 'lib';
    osWin64, osUnknown:
      Result := '';
  else
    raise Exception.CreateFmt('Unsupported TOs ordinal: %d', [Ord(Os)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function TPlatform.SharedLibExt: string;
begin
  case Os of
    osWin64:   Result := '.dll';
    osLinux:   Result := '.so';
    osDarwin:  Result := '.dylib';
    osUnknown: Result := '';
  else
    raise Exception.CreateFmt('Unsupported TOs ordinal: %d', [Ord(Os)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function TPlatform.LinuxGnuMultiarch: string;
begin
  if Os <> osLinux then
    Exit('');
  case CpuArch of
    caX86_64,
    caAarch64:
      Result := CpuArchName + '-linux-gnu';
    caUnknown:
      Result := '';
  else
    raise Exception.CreateFmt('Unsupported TCpuArch ordinal: %d', [Ord(CpuArch)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function TPlatform.DefaultDynamicLinker: string;
begin
  if Os <> osLinux then
    Exit('');
  case CpuArch of
    caX86_64:  Result := '/lib64/ld-linux-x86-64.so.2';
    caAarch64: Result := '/lib/ld-linux-aarch64.so.1';
    caUnknown: Result := '';
  else
    raise Exception.CreateFmt('Unsupported TCpuArch ordinal: %d', [Ord(CpuArch)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function TPlatform.DefaultMacOsMinVersion: string;
begin
  if Os <> osDarwin then
    Exit('');
  case CpuArch of
    caAarch64: Result := '11.0';
    caX86_64:  Result := '10.15';
    caUnknown: Result := '';
  else
    raise Exception.CreateFmt('Unsupported TCpuArch ordinal: %d', [Ord(CpuArch)]);
  end;
end;
{$pop}

class operator TPlatform.=(const A, B: TPlatform): Boolean;
begin
  Result := (A.CpuArch = B.CpuArch) and (A.Os = B.Os);
end;

class operator TPlatform.<>(const A, B: TPlatform): Boolean;
begin
  Result := (A.CpuArch <> B.CpuArch) or (A.Os <> B.Os);
end;

{$push}{$warn 6018 off}
function CpuArchName(CpuArch: TCpuArch): string;
begin
  case CpuArch of
    caUnknown,
    caX86_64,
    caAarch64:
      Result := CpuArchNames[CpuArch];
  else
    raise Exception.CreateFmt('Unsupported TCpuArch ordinal: %d', [Ord(CpuArch)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function OsName(Os: TOs): string;
begin
  case Os of
    osUnknown,
    osWin64,
    osLinux,
    osDarwin:
      Result := OsNames[Os];
  else
    raise Exception.CreateFmt('Unsupported TOs ordinal: %d', [Ord(Os)]);
  end;
end;
{$pop}

function TryParseCpuArch(const Raw: string; out CpuArch: TCpuArch): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(Trim(Raw));
  if Lower = CpuArchNames[caX86_64] then
  begin
    CpuArch := caX86_64;
    Exit(True);
  end;
  if Lower = CpuArchNames[caAarch64] then
  begin
    CpuArch := caAarch64;
    Exit(True);
  end;
  CpuArch := caUnknown;
  Result := False;
end;

function TryParseOs(const Raw: string; out Os: TOs): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(Trim(Raw));
  if Lower = OsNames[osWin64] then
  begin
    Os := osWin64;
    Exit(True);
  end;
  if Lower = OsNames[osLinux] then
  begin
    Os := osLinux;
    Exit(True);
  end;
  if Lower = OsNames[osDarwin] then
  begin
    Os := osDarwin;
    Exit(True);
  end;
  Os := osUnknown;
  Result := False;
end;

function ParseCpuArch(const Raw: string): TCpuArch;
begin
  if not TryParseCpuArch(Raw, Result) then
    Result := caUnknown;
end;

function ParseOs(const Raw: string): TOs;
begin
  if not TryParseOs(Raw, Result) then
    Result := osUnknown;
end;

function FormatPlatformTriplet(CpuArch: TCpuArch; Os: TOs): string;
begin
  if (CpuArch = caUnknown) or (Os = osUnknown) then
    Exit('');
  Result := CpuArchName(CpuArch) + '-' + OsName(Os);
end;

function IsSupportedCpuArch(const Raw: string): Boolean;
begin
  Result := ParseCpuArch(Raw) <> caUnknown;
end;

function IsSupportedOs(const Raw: string): Boolean;
begin
  Result := ParseOs(Raw) <> osUnknown;
end;

function IsSupportedTargetTriplet(const Triplet: string): Boolean;
var
  I: Integer;
begin
  for I := Low(SupportedTargets) to High(SupportedTargets) do
    if SameText(SupportedTargets[I].Platform.Triplet, Triplet) then
      Exit(True);
  Result := False;
end;

function ResolveTargetTripletAlias(const Raw: string): string;
var
  I: Integer;
begin
  Result := LowerCase(Trim(Raw));
  for I := Low(TargetTripletAliases) to High(TargetTripletAliases) do
    if Result = TargetTripletAliases[I].Alias then
      Exit(TargetTripletAliases[I].Canonical);
end;

function TryNormalizeTargetTriplet(const Raw: string; out Canonical: string): Boolean;
var
  Lower: string;
begin
  Canonical := '';
  Lower := LowerCase(Trim(Raw));
  if (Lower = '') or (Lower = TargetNative) then
  begin
    Canonical := TargetNative;
    Exit(True);
  end;
  Lower := ResolveTargetTripletAlias(Lower);
  if IsSupportedTargetTriplet(Lower) then
  begin
    Canonical := Lower;
    Exit(True);
  end;
  Result := False;
end;

function TargetTripletAliasNames: TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(TargetTripletAliases));
  for I := Low(TargetTripletAliases) to High(TargetTripletAliases) do
    Result[I] := TargetTripletAliases[I].Alias;
end;

function FormatSupportedTargetsList(IncludeNative: Boolean): string;
var
  Items: TStringArray;
  Count, I: Integer;
begin
  Items := nil;
  Count := Length(SupportedTargets);
  if IncludeNative then
    Inc(Count);
  SetLength(Items, Count);
  I := 0;
  if IncludeNative then
  begin
    Items[0] := TargetNative;
    I := 1;
  end;
  for Count := Low(SupportedTargets) to High(SupportedTargets) do
  begin
    Items[I] := SupportedTargets[Count].Platform.Triplet;
    Inc(I);
  end;

  Result := '';
  for I := 0 to High(Items) do
  begin
    if I = 0 then
      Result := Items[I]
    else if I = High(Items) then
      Result := Result + ', or ' + Items[I]
    else
      Result := Result + ', ' + Items[I];
  end;
end;

end.
