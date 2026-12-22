unit nik.sdk.filter;

{ The filter of 'nik sdk list' for installed components and for those of the SDK index: release channel,
  version and target. }

interface

uses
  SysUtils, nik.platform, nik.sdk, nik.sdk.buildinfo, nik.sdk.component, nik.sdk.remote.index;

type
  TSdkFilter = record
    // scUnknown, '' and an unknown platform let everything pass
    Channel: TSdkChannel;
    Version: string;
    Target: TPlatform;
    // The flags as given, `--channel stable --version 3.2.2`; '' without any
    Description: string;
    { Reads the values of --channel, --version and --target; one that is empty does not filter. }
    class function Parse(const ChannelFlag, VersionFlag, TargetFlag: string): TSdkFilter; static;
    { Whether Build has the channel and version. A component without a channel (Cross-Tools, a Sysroot) never
      passes a channel filter. }
    function AcceptsRelease(const Build: TSdkBuildInfo): Boolean;
    { Whether a Compiler passes. It builds for its own host and for the targets of its TargetUnits. }
    function AcceptsCompiler(const Compiler: TSdkBuildInfo; const TargetUnits: TSdkBuildInfoArray): Boolean;
    { Whether Target Units pass: on their own, or because they belong to one of Compilers, those that pass. The
      filter selects Compilers; what is said about one names all its targets. }
    function AcceptsTargetUnits(const Units: TSdkBuildInfo; const Compilers: TSdkBuildInfoArray): Boolean;
    { Whether a component of another kind passes. }
    function Accepts(Component: TSdkComponent): Boolean;
    { The installed components of every kind that pass; the caller frees the list. AnyInstalled is True when
      there is any, whether it passes or not. }
    function SelectInstalled(out AnyInstalled: Boolean): TSdkComponentList;
    { The Compilers and the Target Units of Index that pass. }
    procedure SelectRemote(const Index: TSdkIndex; out Compilers: TRemoteComponentArray;
      out TargetUnits: TSdkBuildInfoArray);
  end;

{ The target triplets of those TargetUnits that belong to Compiler: same version, same commit. }
function TargetsOfCompiler(const Compiler: TSdkBuildInfo; const TargetUnits: TSdkBuildInfoArray): TStringArray;
{ The builds of the components of Kind in Components. }
function BuildsOfKind(Components: TSdkComponentList; Kind: TSdkComponentKind): TSdkBuildInfoArray;

implementation

uses
  nik.types, nik.cross, nik.sdk.installed;

procedure AddBuild(var Builds: TSdkBuildInfoArray; const Build: TSdkBuildInfo);
begin
  SetLength(Builds, Length(Builds) + 1);
  Builds[High(Builds)] := Build;
end;

function IsUnitsOfCompiler(const Units, Compiler: TSdkBuildInfo): Boolean;
begin
  Result := SameText(Units.FpcVersion, Compiler.FpcVersion) and SameText(Units.GitCommit, Compiler.GitCommit);
end;

function TargetsOfCompiler(const Compiler: TSdkBuildInfo; const TargetUnits: TSdkBuildInfoArray): TStringArray;
var
  Units: TSdkBuildInfo;
begin
  Result := nil;
  for Units in TargetUnits do
    if IsUnitsOfCompiler(Units, Compiler) then
      AppendString(Result, Units.Triplet);
end;

function BuildsOfKind(Components: TSdkComponentList; Kind: TSdkComponentKind): TSdkBuildInfoArray;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to Components.Count - 1 do
    if Components[I].Kind = Kind then
      AddBuild(Result, Components[I].BuildInfo);
end;

{ TSdkFilter }

class function TSdkFilter.Parse(const ChannelFlag, VersionFlag, TargetFlag: string): TSdkFilter;

  procedure Describe(const Flag, Value: string);
  begin
    if Value = '' then
      Exit;
    if Result.Description <> '' then
      Result.Description := Result.Description + ' ';
    Result.Description := Result.Description + Flag + ' ' + Value;
  end;

begin
  Result := Default(TSdkFilter);
  if (Trim(ChannelFlag) <> '') and (not TryParseSdkChannel(ChannelFlag, Result.Channel)) then
    raise ENikError.CreateWithCodeFmt('Invalid --channel `%s` (expected `stable` or `insider`).',
      [Trim(ChannelFlag)], 2);
  Result.Version := VersionFlag;
  if Trim(TargetFlag) <> '' then
    Result.Target := ResolvePlatformTriplet(RequireValidTargetTriplet(Trim(TargetFlag)));
  Describe('--channel', Trim(ChannelFlag));
  Describe('--version', VersionFlag);
  Describe('--target', Trim(TargetFlag));
end;

function TSdkFilter.AcceptsRelease(const Build: TSdkBuildInfo): Boolean;
begin
  Result := ((Channel = scUnknown) or (Build.Channel = Channel)) and
    ((Version = '') or SameText(Build.Version, Version));
end;

function TSdkFilter.AcceptsCompiler(const Compiler: TSdkBuildInfo; const TargetUnits: TSdkBuildInfoArray): Boolean;
var
  Triplet: string;
begin
  Result := AcceptsRelease(Compiler);
  if (not Result) or (not Target.IsKnown) or (Compiler.Platform = Target) then
    Exit;
  for Triplet in TargetsOfCompiler(Compiler, TargetUnits) do
    if Target.MatchesTriplet(Triplet) then
      Exit;
  Result := False;
end;

function TSdkFilter.AcceptsTargetUnits(const Units: TSdkBuildInfo; const Compilers: TSdkBuildInfoArray): Boolean;
var
  Compiler: TSdkBuildInfo;
begin
  Result := AcceptsRelease(Units) and ((not Target.IsKnown) or (Units.Platform = Target));
  if Result then
    Exit;
  for Compiler in Compilers do
    if IsUnitsOfCompiler(Units, Compiler) then
      Exit(True);
end;

function TSdkFilter.Accepts(Component: TSdkComponent): Boolean;
begin
  Result := AcceptsRelease(Component.BuildInfo) and ((not Target.IsKnown) or Component.SupportsTarget(Target));
end;

function TSdkFilter.SelectInstalled(out AnyInstalled: Boolean): TSdkComponentList;
var
  Kind: TSdkComponentKind;
  Installed, TargetUnits: TSdkComponentList;
  Builds, Compilers: TSdkBuildInfoArray;
  Passes: Boolean;
begin
  AnyInstalled := False;
  TargetUnits := ListInstalledComponents(sckTargetUnits);
  try
    Builds := BuildsOfKind(TargetUnits, sckTargetUnits);
  finally
    TargetUnits.Free;
  end;

  Compilers := nil;
  Result := TSdkComponentList.Create;
  // The Compilers come first
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
  begin
    Installed := ListInstalledComponents(Kind);
    try
      AnyInstalled := AnyInstalled or (Installed.Count > 0);
      while Installed.Count > 0 do
      begin
        case Kind of
          sckCompiler:    Passes := AcceptsCompiler(Installed[0].BuildInfo, Builds);
          sckTargetUnits: Passes := AcceptsTargetUnits(Installed[0].BuildInfo, Compilers);
        else
          Passes := Accepts(Installed[0]);
        end;
        if Passes then
          Result.Add(Installed.Extract(0))
        else
          Installed.Extract(0).Free;
      end;
    finally
      Installed.Free;
    end;
    if Kind = sckCompiler then
      Compilers := BuildsOfKind(Result, sckCompiler);
  end;
end;

procedure TSdkFilter.SelectRemote(const Index: TSdkIndex; out Compilers: TRemoteComponentArray;
  out TargetUnits: TSdkBuildInfoArray);
var
  Entry: TRemoteComponentEntry;
  AllUnits, CompilerBuilds: TSdkBuildInfoArray;
  Build: TSdkBuildInfo;
begin
  Compilers := nil;
  TargetUnits := nil;
  AllUnits := nil;
  CompilerBuilds := nil;
  for Entry in Index.TargetUnits do
    AddBuild(AllUnits, Entry.BuildInfo);
  for Entry in Index.Compilers do
    if AcceptsCompiler(Entry.BuildInfo, AllUnits) then
    begin
      SetLength(Compilers, Length(Compilers) + 1);
      Compilers[High(Compilers)] := Entry;
      AddBuild(CompilerBuilds, Entry.BuildInfo);
    end;
  for Build in AllUnits do
    if AcceptsTargetUnits(Build, CompilerBuilds) then
      AddBuild(TargetUnits, Build);
end;

end.
