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
    { Whether a component other than a Compiler passes. }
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

function TargetsOfCompiler(const Compiler: TSdkBuildInfo; const TargetUnits: TSdkBuildInfoArray): TStringArray;
var
  Units: TSdkBuildInfo;
begin
  Result := nil;
  for Units in TargetUnits do
    if SameText(Units.FpcVersion, Compiler.FpcVersion) and SameText(Units.GitCommit, Compiler.GitCommit) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Units.Triplet;
    end;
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

function TSdkFilter.Accepts(Component: TSdkComponent): Boolean;
begin
  Result := AcceptsRelease(Component.BuildInfo) and ((not Target.IsKnown) or Component.SupportsTarget(Target));
end;

function TSdkFilter.SelectInstalled(out AnyInstalled: Boolean): TSdkComponentList;
var
  Kind: TSdkComponentKind;
  Installed, TargetUnits: TSdkComponentList;
  Builds: TSdkBuildInfoArray;
  Passes: Boolean;
begin
  AnyInstalled := False;
  TargetUnits := ListInstalledComponents(sckTargetUnits);
  try
    Builds := BuildsOfKind(TargetUnits, sckTargetUnits);
  finally
    TargetUnits.Free;
  end;

  Result := TSdkComponentList.Create;
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
  begin
    Installed := ListInstalledComponents(Kind);
    try
      AnyInstalled := AnyInstalled or (Installed.Count > 0);
      while Installed.Count > 0 do
      begin
        if Kind = sckCompiler then
          Passes := AcceptsCompiler(Installed[0].BuildInfo, Builds)
        else
          Passes := Accepts(Installed[0]);
        if Passes then
          Result.Add(Installed.Extract(0))
        else
          Installed.Extract(0).Free;
      end;
    finally
      Installed.Free;
    end;
  end;
end;

procedure TSdkFilter.SelectRemote(const Index: TSdkIndex; out Compilers: TRemoteComponentArray;
  out TargetUnits: TSdkBuildInfoArray);
var
  Entry: TRemoteComponentEntry;
  Build: TSdkBuildInfo;
begin
  Compilers := nil;
  TargetUnits := nil;
  for Entry in Index.TargetUnits do
  begin
    Build := Entry.BuildInfo;
    if AcceptsRelease(Build) and ((not Target.IsKnown) or (Build.Platform = Target)) then
      AddBuild(TargetUnits, Build);
  end;
  for Entry in Index.Compilers do
    // The host only
    if AcceptsCompiler(Entry.BuildInfo, nil) then
    begin
      SetLength(Compilers, Length(Compilers) + 1);
      Compilers[High(Compilers)] := Entry;
    end;
end;

end.
