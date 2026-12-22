unit nik.sdk.installed;

{ The installed SDK components of every kind: listing, installing and removing them goes through
  TSdkComponentStore here, whatever the kind. }

interface

uses
  nik.sdk.component, nik.sdk.remote.index, nik.sdk.component.compiler;

function SdkComponentClass(Kind: TSdkComponentKind): TSdkComponentClass;

{ The readable components of Kind, damaged ones included, in the order of TSdkBuildInfo.CompareTo: the first
  one for a version and platform is the newest build. The caller frees the list, which owns them. }
function ListInstalledComponents(Kind: TSdkComponentKind): TSdkComponentList;
function ListInstalledCompilers: TCompilerManifestArray;

{ Installs the component in Path, a .zip archive or a directory; its component.json says of which kind. The
  caller frees the result. }
function InstallLocalComponent(const Path: string; const Options: TSdkInstallOptions): TSdkComponent;
{ Downloads and installs Entry, or reuses it when it is installed. The caller frees the result. }
function InstallRemoteComponent(const Entry: TRemoteComponentEntry; const Options: TSdkInstallOptions): TSdkComponent;
{ Deletes the directory of an installed component. }
procedure UninstallComponent(Component: TSdkComponent);

implementation

uses
  SysUtils, nik.paths, nik.log, nik.sdk.store, nik.sdk.component.targetunits, nik.sdk.component.crosstools,
  nik.sdk.component.sysroot, nik.sdk.component.docs;

const
  COMPONENT_CLASSES: array[TSdkComponentKind] of TSdkComponentClass = (
    TSdkCompiler, TSdkTargetUnits, TSdkCrossTools, TSdkSysroot, TSdkDocs);

function SdkComponentClass(Kind: TSdkComponentKind): TSdkComponentClass;
begin
  Result := COMPONENT_CLASSES[Kind];
end;

function ListInstalledComponents(Kind: TSdkComponentKind): TSdkComponentList;
var
  Store: TSdkComponentStore;
begin
  Store := TSdkComponentStore.Create(SdkComponentClass(Kind));
  try
    Result := Store.List;
  finally
    Store.Free;
  end;
end;

function ListInstalledCompilers: TCompilerManifestArray;
var
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  List := ListInstalledComponents(sckCompiler);
  try
    SetLength(Result, List.Count);
    for I := 0 to List.Count - 1 do
      Result[I] := (List[I] as TSdkCompiler).Manifest;
  finally
    List.Free;
  end;
end;

function InstallLocalComponent(const Path: string; const Options: TSdkInstallOptions): TSdkComponent;
var
  LocalPath: string;
  Store: TSdkComponentStore;
begin
  LocalPath := ExpandFileName(NormalizeNativeSeparators(Trim(Path)));
  Store := TSdkComponentStore.Create(SdkComponentClass(DetectLocalComponentKind(LocalPath)));
  try
    if DirectoryExists(LocalPath) then
    begin
      if not Options.Quiet then
        LogPhaseStep(lpExtract, 'Installing %s from local directory: `%s`', [Store.KindLabel, LocalPath]);
      Result := Store.InstallFromDirectory(LocalPath, Options);
    end
    else
    begin
      if not Options.Quiet then
        LogPhaseStep(lpExtract, 'Installing %s from local archive: `%s`',
          [Store.KindLabel, ExtractFileName(LocalPath)]);
      Result := Store.InstallFromZip(LocalPath, '', Options);
    end;
  finally
    Store.Free;
  end;
end;

function InstallRemoteComponent(const Entry: TRemoteComponentEntry; const Options: TSdkInstallOptions): TSdkComponent;
var
  Store: TSdkComponentStore;
begin
  Store := TSdkComponentStore.Create(SdkComponentClass(Entry.Archive.Kind));
  try
    Result := Store.InstallRemote(Entry.Archive, Options);
  finally
    Store.Free;
  end;
end;

procedure UninstallComponent(Component: TSdkComponent);
var
  Store: TSdkComponentStore;
begin
  Store := TSdkComponentStore.Create(SdkComponentClass(Component.Kind));
  try
    // The directory it was listed from: a copied one may be named otherwise than its id
    Store.UninstallById(ExtractFileName(ExcludeTrailingPathDelimiter(Component.InstallPath)));
  finally
    Store.Free;
  end;
end;

end.
