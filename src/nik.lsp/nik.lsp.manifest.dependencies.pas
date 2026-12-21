unit nik.lsp.manifest.dependencies;

{ The dependencies of an open nik.yaml: where one comes from, what nik.lock pinned for it and the directory it
  has on disk. Hover, inlay hints, definition and diagnostics share these lookups. }

interface

uses
  nik.manifest.types, nik.pkg.types, nik.lsp.manifest.document;

type
  { What a dependency names as its source; both are '' when it names neither. }
  TManifestDependencySource = record
    Url: string; // without the version
    Path: string;
  end;

{ The source of the dependency declared on line KeyLine: 'name: ../lib', 'name: https://...@^1.0', a mapping in
  braces or one on the lines below. For a line 'url: ...' or 'path: ...' of such a mapping, that value. }
function ReadDependencySource(Doc: TManifestDocument; KeyLine: Integer): TManifestDependencySource;
{ 'https://host/repo@^1.0' without '@^1.0'; '' for a text without '://'. }
function UrlWithoutVersion(const Spec: string): string;
function FindLockedPackage(const Lock: TLockFile; const Url: string; out Package: TLockedPackage): Boolean;
{ The local target and the state in nik.lock as Markdown lines, '' when nothing is known. }
function DescribeDependency(Doc: TManifestDocument; KeyLine: Integer): string;
{ The same as an inlay hint; False when there is nothing to say. }
function TryDependencyHint(Doc: TManifestDocument; KeyLine: Integer; out Caption, Tooltip: string): Boolean;
{ nik.yaml of the package at Url as nik.lock pinned it, from the package cache; '' when it is not there. }
function CachedManifestOf(Doc: TManifestDocument; const Url: string): string;
{ The directory of the package Spec stands for, on disk or in the package cache; '' when it is not there. }
function DependencyDir(Doc: TManifestDocument; const Spec: TDependencySpec): string;

implementation

uses
  SysUtils, nik.paths, nik.sdk, nik.fetch.cache, nik.pkg.lock, nik.manifest.resolve;

function UrlWithoutVersion(const Spec: string): string;
var
  SchemePos, SlashPos, I: Integer;
begin
  Result := Trim(Spec);
  SchemePos := Pos('://', Result);
  if SchemePos <= 0 then
    Exit('');
  SlashPos := Pos('/', Copy(Result, SchemePos + 3, MaxInt));
  if SlashPos <= 0 then
    Exit;
  for I := Length(Result) downto SchemePos + 3 + SlashPos do
    if Result[I] = '@' then
      Exit(Copy(Result, 1, I - 1));
end;

procedure AddToSource(var Source: TManifestDependencySource; const Key, Value: string);
begin
  if Key = 'url' then
    Source.Url := Value
  else if Key = 'path' then
    Source.Path := Value;
end;

function ReadDependencySource(Doc: TManifestDocument; KeyLine: Integer): TManifestDependencySource;
var
  Key: TManifestLine;
  Entries: TManifestFlowEntryArray;
  I: Integer;
begin
  Result := Default(TManifestDependencySource);
  Key := Doc[KeyLine];
  if Key.HasFlowValue then
  begin
    Entries := Key.EntriesIn(Key.Tokens.Value);
    for I := 0 to High(Entries) do
      AddToSource(Result, Entries[I].KeyName, Key.ScalarIn(Entries[I].Value));
  end
  else if Pos('://', Key.ScalarValue) > 0 then
    Result.Url := UrlWithoutVersion(Key.ScalarValue)
  else if not Key.Tokens.Value.IsEmpty then
    Result.Path := Key.ScalarValue
  else
    for I := KeyLine + 1 to Doc.LineCount - 1 do
      if Doc[I].IsEntry and (Doc[I].ParentLine = KeyLine) then
        AddToSource(Result, Doc[I].KeyName, Doc[I].ScalarValue);
end;

{ Whether Package is what a dependency URL names. The URL in nik.lock is the spelling nik.yaml had when the
  entry was written; nik keeps the entry while the package id stays, as for an ssh:// URL that became https://,
  so the comparison goes by the repository and not by the text. }
{$push}{$warn 6018 off}
function IsPackageAt(const Package: TLockedPackage; const Url: string): Boolean;

  function RepoIdOf(const Raw: string; out Id: string): Boolean;
  var
    Err: string;
  begin
    Result := NormalizeRemoteUrlBase(Raw, True, Id, Err);
    if Result then
      Id := BuildGitPkgId(Id, '');
  end;

var
  PackageId, UrlId, Err: string;
begin
  case Package.Kind of
    lpkGit:
      Result := RepoIdOf(Package.Url, PackageId) and RepoIdOf(Url, UrlId) and (PackageId = UrlId);
    lpkArchive:
      Result := NormalizeRemoteUrlBase(Package.Url, False, PackageId, Err) and
        NormalizeRemoteUrlBase(Url, False, UrlId, Err) and SameText(PackageId, UrlId);
  else
    Result := False;
  end;
end;
{$pop}

function FindLockedPackage(const Lock: TLockFile; const Url: string; out Package: TLockedPackage): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Lock.Packages) do
    if IsPackageAt(Lock.Packages[I], Url) then
    begin
      Package := Lock.Packages[I];
      Exit(True);
    end;
  Package := Default(TLockedPackage);
  Result := False;
end;

function LocalTarget(Doc: TManifestDocument; const Path: string; out Exists: Boolean): string;
begin
  Result := ResolveRelativePath(Doc.ProjectDir, Path);
  Exists := DirectoryExists(Result) or FileExists(Result);
  Result := NormalizeForwardSlashes(Result);
end;

function DescribeLockedPackage(const Package: TLockedPackage): string;
begin
  Result := '- **Locked (`nik.lock`):**';
  if Package.Version <> '' then
    Result := Result + ' `' + Package.Version + '`'
  else if Package.Tag <> '' then
    Result := Result + ' `tag: ' + Package.Tag + '`'
  else if Package.Branch <> '' then
    Result := Result + ' `branch: ' + Package.Branch + '`';
  if Package.Rev <> '' then
    Result := Result + ' (`' + ShortCommitOrUnknown(Package.Rev) + '`)';
  if Package.Integrity <> '' then
    Result := Result + #10'- **Integrity:** `' + Copy(Package.Integrity, 1, 23) + '…`'
  else if Package.Sha256 <> '' then
    Result := Result + #10'- **SHA-256:** `' + Copy(Package.Sha256, 1, 16) + '…`';
end;

function DescribeDependency(Doc: TManifestDocument; KeyLine: Integer): string;
var
  Source: TManifestDependencySource;
  Package: TLockedPackage;
  Exists: Boolean;
begin
  Result := '';
  if Doc.ProjectDir = '' then
    Exit;
  Source := ReadDependencySource(Doc, KeyLine);
  if Source.Path <> '' then
  begin
    Result := '- **Local target:** `' + LocalTarget(Doc, Source.Path, Exists) + '` ';
    if Exists then
      Result := Result + '*(exists)*'
    else
      Result := Result + '*(missing on disk)*';
  end;
  if (Source.Url <> '') and FindLockedPackage(Doc.Lock, Source.Url, Package) then
  begin
    if Result <> '' then
      Result := Result + #10;
    Result := Result + DescribeLockedPackage(Package);
  end;
end;

procedure SetLockedHint(const Package: TLockedPackage; out Caption, Tooltip: string);
begin
  Caption := 'locked';
  if Package.Version <> '' then
    Caption := 'locked: ' + Package.Version
  else if Package.Tag <> '' then
    Caption := 'locked: tag ' + Package.Tag
  else if Package.Branch <> '' then
    Caption := 'locked: branch ' + Package.Branch
  else if Package.Rev <> '' then
    Caption := 'locked: ' + ShortCommitOrUnknown(Package.Rev);

  Tooltip := 'Locked in `nik.lock`';
  if Package.Rev <> '' then
    Tooltip := Tooltip + ' (`' + ShortCommitOrUnknown(Package.Rev) + '`)';
  if Package.Integrity <> '' then
    Tooltip := Tooltip + #10'Integrity: `' + Package.Integrity + '`'
  else if Package.Sha256 <> '' then
    Tooltip := Tooltip + #10'SHA-256: `' + Package.Sha256 + '`';
end;

function TryDependencyHint(Doc: TManifestDocument; KeyLine: Integer; out Caption, Tooltip: string): Boolean;
var
  Source: TManifestDependencySource;
  Package: TLockedPackage;
  Target: string;
  Exists: Boolean;
begin
  Caption := '';
  Tooltip := '';
  Source := ReadDependencySource(Doc, KeyLine);
  if Source.Url <> '' then
  begin
    // Without a nik.lock nothing is locked yet, which needs no hint on every line
    if not Doc.Lock.ExistsOnDisk then
      Exit(False);
    if FindLockedPackage(Doc.Lock, Source.Url, Package) then
      SetLockedHint(Package, Caption, Tooltip)
    else
    begin
      Caption := 'not locked';
      Tooltip := 'Not yet recorded in `nik.lock`. Run `nik pkg fetch` or `nik build`.';
    end;
  end
  else if (Source.Path <> '') and (Doc.ProjectDir <> '') then
  begin
    Target := LocalTarget(Doc, Source.Path, Exists);
    if Exists then
    begin
      Caption := 'local';
      Tooltip := 'Local path: `' + Target + '`';
    end
    else
    begin
      Caption := 'missing on disk';
      Tooltip := 'Missing local path: `' + Target + '`';
    end;
  end;
  Result := Caption <> '';
end;

{ Dir or its folder Subpath; '' when it does not exist. }
function ExistingDir(const Dir, Subpath: string): string;
begin
  Result := Dir;
  if (Dir <> '') and (Subpath <> '') then
    Result := JoinPath(Dir, Subpath);
  if not DirectoryExists(Result) then
    Result := '';
end;

{ The cached directory of Package, or of Subpath in it instead of its own subpath; '' when it is not there. }
function CachedPackageDir(const Package: TLockedPackage; const Subpath: string): string;
var
  CacheDir, Commit, Integrity: string;
begin
  CacheDir := '';
  if (Package.Kind = lpkGit) and (Package.Rev <> '') then
    DefaultSourceCache.FindGitCommit(Package.Url, Package.Rev, Commit, CacheDir, Integrity)
  else if (Package.Kind = lpkArchive) and (Package.Sha256 <> '') then
    DefaultSourceCache.FindArchive(Package.Sha256, CacheDir);
  if Subpath <> '' then
    Result := ExistingDir(CacheDir, Subpath)
  else
    Result := ExistingDir(CacheDir, Package.Subpath);
end;

function CachedManifestOf(Doc: TManifestDocument; const Url: string): string;
var
  Lock: TLockFile;
  Dir: string;
  I: Integer;
begin
  Result := '';
  Lock := Doc.Lock;
  for I := 0 to High(Lock.Packages) do
    if IsPackageAt(Lock.Packages[I], Url) then
    begin
      Dir := CachedPackageDir(Lock.Packages[I], '');
      if Dir <> '' then
        Result := ManifestInDir(Dir);
      if Result <> '' then
        Exit;
    end;
end;

{ Whether nik.lock recorded Package for the remote or archived dependency Spec. }
function IsPackageOf(const Package: TLockedPackage; const Spec: TDependencySpec): Boolean;
begin
  if Spec.Kind = dskGitRepo then
    Result := (Package.Kind = lpkGit) and IsPackageAt(Package, Spec.Url) and
      ((Spec.Subpath = '') or SameText(Package.Subpath, Spec.Subpath))
  else
    Result := (Package.Kind = lpkArchive) and
      (((Spec.Url <> '') and IsPackageAt(Package, Spec.Url)) or
       ((Spec.Path <> '') and SameText(Package.Path, Spec.Path)));
end;

function DependencyDir(Doc: TManifestDocument; const Spec: TDependencySpec): string;
var
  Lock: TLockFile;
  CacheDir: string;
  I: Integer;
begin
  if Spec.Kind = dskLocalPath then
    Exit(ExistingDir(ResolveRelativePath(Doc.ProjectDir, Spec.Path), Spec.Subpath));

  Result := '';
  if (Spec.Kind <> dskGitRepo) and (Spec.Sha256 <> '') and
     DefaultSourceCache.FindArchive(Spec.Sha256, CacheDir) then
    Result := ExistingDir(CacheDir, Spec.Subpath);
  if Result <> '' then
    Exit;
  Lock := Doc.Lock;
  for I := 0 to High(Lock.Packages) do
    if IsPackageOf(Lock.Packages[I], Spec) then
    begin
      Result := CachedPackageDir(Lock.Packages[I], Spec.Subpath);
      if Result <> '' then
        Exit;
    end;
end;

end.
