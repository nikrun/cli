unit nik.sdk.uninstall;

{ Removing an installed Compiler or Target Units, together with the components that only they needed. }

interface

uses
  nik.platform, nik.sdk.component;

type
  TSdkUninstallResult = class
  private
    FRemoved: TSdkComponentList;
    FRemaining: TSdkComponentList;
  public
    constructor Create;
    destructor Destroy; override;
    // The components that were removed, whose directories are gone
    property Removed: TSdkComponentList read FRemoved;
    // The other builds or hosts of what was asked for that stay installed
    property Remaining: TSdkComponentList read FRemaining;
  end;

{ Removes the Compiler that builds with Version use, else one of another host. When none of Version remains,
  its Documentation and Target Units go too. The caller frees the result. }
function UninstallCompiler(const Version: string): TSdkUninstallResult;
{ Whether Target Units of Version for Target are installed, damaged ones included. }
function HasTargetUnits(const Version: string; Target: TPlatform): Boolean;
{ Removes the newest Target Units of Version for Target, damaged or not. The caller frees the result. }
function UninstallTargetUnits(const Version: string; Target: TPlatform): TSdkUninstallResult;

implementation

uses
  SysUtils, nik.types, nik.sdk, nik.sdk.installed, nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.resolve;

constructor TSdkUninstallResult.Create;
begin
  inherited Create;
  FRemoved := TSdkComponentList.Create;
  FRemaining := TSdkComponentList.Create;
end;

destructor TSdkUninstallResult.Destroy;
begin
  FRemaining.Free;
  FRemoved.Free;
  inherited Destroy;
end;

{ Takes Component over: it belongs to Removed also when deleting its directory fails. }
procedure Remove(Res: TSdkUninstallResult; Component: TSdkComponent);
begin
  Res.Removed.Add(Component);
  UninstallComponent(Component);
end;

{ The components of Kind for FpcVersion: removes them, or with Keep lists them as remaining; only those for
  Target when it is known. Returns how many there are. }
function HandleVersion(Res: TSdkUninstallResult; Kind: TSdkComponentKind; const FpcVersion: string;
  Target: TPlatform; Keep: Boolean): Integer;
var
  List: TSdkComponentList;
  I: Integer;
begin
  Result := 0;
  List := ListInstalledComponents(Kind);
  try
    I := 0;
    while I < List.Count do
    begin
      if (not SameText(List[I].BuildInfo.FpcVersion, FpcVersion)) or
         (Target.IsKnown and (not List[I].SupportsTarget(Target))) then
      begin
        Inc(I);
        Continue;
      end;
      Inc(Result);
      if Keep then
        Res.Remaining.Add(List.Extract(I))
      else
        Remove(Res, List.Extract(I));
    end;
  finally
    List.Free;
  end;
end;

{ Whether Target Units in Units need Component, Cross-Tools or a Sysroot. }
function IsNeededBy(Component: TSdkComponent; Units: TSdkComponentList): Boolean;
var
  I: Integer;
begin
  for I := 0 to Units.Count - 1 do
    if Component is TSdkCrossTools then
    begin
      if SameText((Units[I] as TSdkTargetUnits).Manifest.TargetOs, TSdkCrossTools(Component).Manifest.TargetOs) then
        Exit(True);
    end
    else if SameText(Units[I].BuildInfo.Triplet, Component.BuildInfo.Triplet) then
      Exit(True);
  Result := False;
end;

{ Removes the Cross-Tools and Sysroots that no installed Target Units need. }
procedure RemoveUnusedCompanions(Res: TSdkUninstallResult);
var
  Units, List: TSdkComponentList;
  Kind: TSdkComponentKind;
  I: Integer;
begin
  Units := ListInstalledComponents(sckTargetUnits);
  try
    for Kind in [sckCrossTools, sckSysroot] do
    begin
      List := ListInstalledComponents(Kind);
      try
        I := 0;
        while I < List.Count do
          if IsNeededBy(List[I], Units) then
            Inc(I)
          else
            Remove(Res, List.Extract(I));
      finally
        List.Free;
      end;
    end;
  finally
    Units.Free;
  end;
end;

{ The Compiler that builds with Version use, else the first one of another host; raises ENikError when none
  is installed. }
function CompilerToRemove(const Version: string): TCompilerManifest;
var
  Installed: TCompilerManifestArray;
  I: Integer;
begin
  if TryResolveInstalledCompiler(Version, Result) then
    Exit;
  if IsExactFpcVersion(Version) then
  begin
    Installed := ListInstalledCompilers;
    for I := 0 to High(Installed) do
      if SameText(Installed[I].FpcVersion, Version) then
        Exit(Installed[I]);
  end;
  Result := RequireInstalledCompiler(Version);
end;

function UninstallCompiler(const Version: string): TSdkUninstallResult;
var
  TrimmedVer: string;
begin
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version to uninstall. Example: `nik sdk uninstall 3.3.1`.');

  Result := TSdkUninstallResult.Create;
  try
    Remove(Result, TSdkCompiler.Create(CompilerToRemove(TrimmedVer)));
    if HandleVersion(Result, sckCompiler, TrimmedVer, TPlatform.Unknown, True) > 0 then
      Exit;
    HandleVersion(Result, sckDocs, TrimmedVer, TPlatform.Unknown, False);
    if HandleVersion(Result, sckTargetUnits, TrimmedVer, TPlatform.Unknown, False) > 0 then
      RemoveUnusedCompanions(Result);
  except
    Result.Free;
    raise;
  end;
end;

{ The newest Target Units of FpcVersion for Target, damaged or not; nil without any. The caller frees them. }
function FindTargetUnits(const FpcVersion: string; Target: TPlatform): TSdkComponent;
var
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  List := ListInstalledComponents(sckTargetUnits);
  try
    for I := 0 to List.Count - 1 do
      if SameText(List[I].BuildInfo.FpcVersion, FpcVersion) and List[I].SupportsTarget(Target) then
        Exit(List.Extract(I));
  finally
    List.Free;
  end;
end;

function HasTargetUnits(const Version: string; Target: TPlatform): Boolean;
var
  Units: TSdkComponent;
begin
  Units := FindTargetUnits(Trim(Version), Target);
  Result := Units <> nil;
  Units.Free;
end;

function UninstallTargetUnits(const Version: string; Target: TPlatform): TSdkUninstallResult;
var
  TrimmedVer: string;
  Units: TSdkComponent;
begin
  TrimmedVer := Trim(Version);
  if TrimmedVer = '' then
    raise ENikError.Create('Missing Free Pascal version to uninstall Target Units.');
  if not Target.IsKnown then
    raise ENikError.Create('Missing target triplet to uninstall Target Units.');
  Units := FindTargetUnits(TrimmedVer, Target);
  if Units = nil then
    raise ENikError.CreateFmt(
      'Installed Target Units `%s` for target `%s` not found. Run `nik sdk list` to inspect installed components.',
      [TrimmedVer, Target.Triplet]);

  Result := TSdkUninstallResult.Create;
  try
    Remove(Result, Units);
    if HandleVersion(Result, sckTargetUnits, TrimmedVer, Target, True) = 0 then
      RemoveUnusedCompanions(Result);
  except
    Result.Free;
    raise;
  end;
end;

end.
