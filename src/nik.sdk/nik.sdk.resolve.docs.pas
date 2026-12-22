unit nik.sdk.resolve.docs;

{ Documentation SDK component: finding the installed one of a Free Pascal version, and installing it
  alongside a Compiler. }

interface

uses
  SysUtils, nik.sdk, nik.sdk.component, nik.sdk.remote.index,
  nik.sdk.component.docs;

function ListInstalledDocs: TDocsManifestArray;

function InstallRemoteDocsEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TDocsManifest;

function IsExactRemoteDocsMatch(const Manifest: TDocsManifest;
  const Remote: TRemoteComponentEntry): Boolean;

{ The newest Documentation for FpcVersion. }
function TryFindInstalledDocs(const FpcVersion: string; out Found: TDocsManifest): Boolean;

{ Ensures Documentation for FpcVersion is installed when Index lists it.
  Returns True when installed or already intact locally, False when Index has no matching Documentation entry. }
function TryEnsureDocsForVersion(const Index: TSdkIndex; const FpcVersion: string;
  const Options: TSdkInstallOptions; out InstalledDocs: TDocsManifest): Boolean;

implementation

uses
  nik.platform, nik.sdk.installed;

function ListInstalledDocs: TDocsManifestArray;
var
  List: TSdkComponentList;
  I: Integer;
begin
  Result := nil;
  List := ListInstalledComponents(sckDocs);
  try
    SetLength(Result, List.Count);
    for I := 0 to List.Count - 1 do
      Result[I] := (List[I] as TSdkDocs).Manifest;
  finally
    List.Free;
  end;
end;

function InstallRemoteDocsEntry(const Entry: TRemoteComponentEntry;
  const Options: TSdkInstallOptions): TDocsManifest;
var
  Component: TSdkComponent;
begin
  Component := InstallRemoteComponent(Entry, Options);
  try
    Result := (Component as TSdkDocs).Manifest;
  finally
    Component.Free;
  end;
end;

function IsExactRemoteDocsMatch(const Manifest: TDocsManifest;
  const Remote: TRemoteComponentEntry): Boolean;
begin
  Result := Manifest.BuildInfo.IsSameBuild(Remote.BuildInfo);
end;

function TryFindInstalledDocs(const FpcVersion: string; out Found: TDocsManifest): Boolean;
var
  List: TSdkComponentList;
  I: Integer;
begin
  Result := False;
  Found := Default(TDocsManifest);
  if not IsExactFpcVersion(Trim(FpcVersion)) then
    Exit;
  List := ListInstalledComponents(sckDocs);
  try
    for I := 0 to List.Count - 1 do
      if SameText(List[I].BuildInfo.FpcVersion, Trim(FpcVersion)) then
      begin
        Found := (List[I] as TSdkDocs).Manifest;
        Exit(True);
      end;
  finally
    List.Free;
  end;
end;

function TryEnsureDocsForVersion(const Index: TSdkIndex; const FpcVersion: string;
  const Options: TSdkInstallOptions; out InstalledDocs: TDocsManifest): Boolean;
var
  Entry: TRemoteComponentEntry;
  List: TSdkComponentList;
  I: Integer;
begin
  InstalledDocs := Default(TDocsManifest);
  if not Index.TryFindNewest(sckDocs, Trim(FpcVersion), TPlatform.Unknown, Entry) then
    Exit(False);

  if not Options.Force then
  begin
    List := ListInstalledComponents(sckDocs);
    try
      for I := 0 to List.Count - 1 do
        if List[I].BuildInfo.IsSameBuild(Entry.BuildInfo) and List[I].IsInstalledIntact then
        begin
          InstalledDocs := (List[I] as TSdkDocs).Manifest;
          Exit(True);
        end;
    finally
      List.Free;
    end;
  end;

  InstalledDocs := InstallRemoteDocsEntry(Entry, Options);
  Result := True;
end;

end.
