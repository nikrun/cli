unit nik.pkg.lock;

interface

uses
  SysUtils, Classes, nik.types, nik.pkg.types, nik.fetch.cache;

const
  NIK_LOCK_FILENAME = 'nik.lock';
  NIK_PKG_MARKER    = SOURCE_CACHE_MARKER;

function LoadLockFile(const ProjectDir: string): TLockFile;
procedure SortLockedPackages(var Packages: TLockedPackageArray);
function LockedPackageEquals(const A, B: TLockedPackage): Boolean;
function LockedPackageSetsMatch(const Existing, Desired: TLockedPackageArray): Boolean;
function FormatLockFileText(const Packages: TLockedPackageArray): string;
{ Writes nik.lock when its text changes. Without packages there is no nik.lock. }
function SyncLockFileOnDisk(const ProjectDir: string; const Desired: TLockedPackageArray): Boolean;

implementation

uses
  nik.paths, nik.fs, nik.sha256, nik.yaml, nik.git;

function ExpectLockStr(Map: TYamlNode; const Key, LockPath: string; Required: Boolean): string;
var
  Sub: TYamlNode;
begin
  Result := '';
  Sub := Map.FindValue(Key);
  if Sub = nil then
  begin
    if Required then
      RaiseSourceError(LockPath, Map.Line, 'Missing required lockfile field `%s`.', [Key]);
    Exit;
  end;
  if Sub.Kind <> ynkScalar then
    RaiseSourceError(LockPath, Sub.Line, 'Field `%s` in nik.lock must be a string.', [Key]);
  Result := Trim(Sub.ScalarValue);
  if Required and (Result = '') then
    RaiseSourceError(LockPath, Sub.Line, 'Field `%s` in nik.lock cannot be empty.', [Key]);
end;

{$push}{$warn 6018 off}
function LoadLockFile(const ProjectDir: string): TLockFile;
var
  LockPath, KindStr, NormHex: string;
  Root, VerNode, PkgsNode, ItemNode: TYamlNode;
  VerVal, I: Integer;
  Pkg: TLockedPackage;
begin
  Result := Default(TLockFile);
  Result.LockVersion := 1;
  LockPath := JoinPath(ProjectDir, NIK_LOCK_FILENAME);
  Result.FilePath := LockPath;
  if not FileExists(LockPath) then
    Exit;

  Result.ExistsOnDisk := True;
  Root := ParseYamlFile(LockPath);
  try
    if Root.Kind = ynkNull then
      Exit;
    if Root.Kind <> ynkMapping then
      RaiseSourceError(LockPath, Root.Line, 'Top-level nik.lock document must be a mapping.');

    VerNode := Root.Find('lockVersion');
    if VerNode = nil then
      RaiseSourceError(LockPath, Root.Line, 'Missing `lockVersion` (expected 1).');
    if (not VerNode.AsInteger(VerVal)) or (VerVal <> 1) then
      RaiseSourceError(LockPath, VerNode.Line,
        'Unsupported `lockVersion` `%s` (expected 1).', [VerNode.ScalarValue]);

    PkgsNode := Root.FindValue('packages');
    if PkgsNode = nil then
      Exit;
    if PkgsNode.Kind <> ynkSequence then
      RaiseSourceError(LockPath, PkgsNode.Line, '`packages` in nik.lock must be a sequence.');

    SetLength(Result.Packages, PkgsNode.Count);
    for I := 0 to PkgsNode.Count - 1 do
    begin
      ItemNode := PkgsNode.GetItem(I);
      if ItemNode.Kind <> ynkMapping then
        RaiseSourceError(LockPath, ItemNode.Line, 'Package entry in nik.lock must be a mapping.');

      Pkg := Default(TLockedPackage);
      Pkg.Id := ExpectLockStr(ItemNode, 'id', LockPath, True);
      KindStr := LowerCase(ExpectLockStr(ItemNode, 'kind', LockPath, True));
      if KindStr = 'git' then
        Pkg.Kind := lpkGit
      else if KindStr = 'archive' then
        Pkg.Kind := lpkArchive
      else
        RaiseSourceError(LockPath, ItemNode.Line, 'Unknown package kind `%s` in nik.lock.', [KindStr]);

      Pkg.Url := ExpectLockStr(ItemNode, 'url', LockPath, False);
      Pkg.Path := ExpectLockStr(ItemNode, 'path', LockPath, False);
      Pkg.Subpath := ExpectLockStr(ItemNode, 'subpath', LockPath, False);
      Pkg.Version := ExpectLockStr(ItemNode, 'version', LockPath, False);
      Pkg.Branch := ExpectLockStr(ItemNode, 'branch', LockPath, False);
      if (Pkg.Branch <> '') and (not IsValidBranchName(Pkg.Branch)) then
        RaiseSourceError(LockPath, ItemNode.Line, 'Invalid `branch` in nik.lock entry `%s`.', [Pkg.Id]);
      Pkg.Tag := ExpectLockStr(ItemNode, 'tag', LockPath, False);
      if (Pkg.Tag <> '') and (not IsValidTagName(Pkg.Tag)) then
        RaiseSourceError(LockPath, ItemNode.Line, 'Invalid `tag` in nik.lock entry `%s`.', [Pkg.Id]);
      Pkg.Rev := LowerCase(ExpectLockStr(ItemNode, 'rev', LockPath, False));
      Pkg.Integrity := LowerCase(ExpectLockStr(ItemNode, 'integrity', LockPath, False));
      Pkg.Sha256 := LowerCase(ExpectLockStr(ItemNode, 'sha256', LockPath, False));

      case Pkg.Kind of
        lpkGit:
          begin
            // The rev reaches `git fetch`/`git checkout` and names a cache directory, so it must be a
            // plain 40-digit commit hash; anything else could be read as a git option or a path.
            if (Pkg.Url = '') or not IsFullHexCommit(Pkg.Rev) then
              RaiseSourceError(LockPath, ItemNode.Line,
                'Git entry `%s` in nik.lock requires `url` and a 40-digit hexadecimal `rev`.', [Pkg.Id]);
            if (Pkg.Integrity = '') or (not TryNormalizeSha256Hex(Pkg.Integrity, NormHex)) then
              RaiseSourceError(LockPath, ItemNode.Line,
                'Git entry `%s` in nik.lock has invalid `integrity`.', [Pkg.Id]);
            Pkg.Integrity := 'sha256-' + NormHex;
          end;
        lpkArchive:
          begin
            if ((Pkg.Url = '') and (Pkg.Path = '')) or (not TryNormalizeSha256Hex(Pkg.Sha256, NormHex)) then
              RaiseSourceError(LockPath, ItemNode.Line,
                'Archive entry `%s` in nik.lock requires `url`/`path` and 64-char `sha256`.', [Pkg.Id]);
            Pkg.Sha256 := NormHex;
          end;
      else
        raise ENikError.Create('Internal error: unexpected TLockedPackageKind.');
      end;

      Result.Packages[I] := Pkg;
    end;
  finally
    Root.Free;
  end;
end;
{$pop}

// nik.lock may hold several versions of one id (different targets or profiles need different ones),
// so the order uses every field and does not depend on the order the entries were found in.
function CompareLockedPackages(const A, B: TLockedPackage): Integer;
begin
  Result := CompareStr(A.Id, B.Id);
  if Result = 0 then
    Result := Ord(A.Kind) - Ord(B.Kind);
  if Result = 0 then
    Result := CompareStr(A.Version, B.Version);
  if Result = 0 then
    Result := CompareStr(A.Branch, B.Branch);
  if Result = 0 then
    Result := CompareStr(A.Tag, B.Tag);
  if Result = 0 then
    Result := CompareStr(A.Rev, B.Rev);
  if Result = 0 then
    Result := CompareStr(A.Sha256, B.Sha256);
  if Result = 0 then
    Result := CompareStr(A.Integrity, B.Integrity);
  if Result = 0 then
    Result := CompareStr(A.Url, B.Url);
  if Result = 0 then
    Result := CompareStr(A.Path, B.Path);
  if Result = 0 then
    Result := CompareStr(A.Subpath, B.Subpath);
end;

procedure SortLockedPackages(var Packages: TLockedPackageArray);
var
  I, J: Integer;
  Tmp: TLockedPackage;
begin
  for I := 0 to High(Packages) - 1 do
    for J := I + 1 to High(Packages) do
      if CompareLockedPackages(Packages[J], Packages[I]) < 0 then
      begin
        Tmp := Packages[I];
        Packages[I] := Packages[J];
        Packages[J] := Tmp;
      end;
end;

function LockedPackageEquals(const A, B: TLockedPackage): Boolean;
begin
  Result := (A.Id = B.Id) and
            (A.Kind = B.Kind) and
            (A.Url = B.Url) and
            (A.Path = B.Path) and
            (A.Subpath = B.Subpath) and
            (A.Version = B.Version) and
            (A.Branch = B.Branch) and
            (A.Tag = B.Tag) and
            (A.Rev = B.Rev) and
            (A.Integrity = B.Integrity) and
            (A.Sha256 = B.Sha256);
end;

function LockedPackageSetsMatch(const Existing, Desired: TLockedPackageArray): Boolean;
var
  SortedA, SortedB: TLockedPackageArray;
  I: Integer;
begin
  if Length(Existing) <> Length(Desired) then
    Exit(False);

  SetLength(SortedA, Length(Existing));
  for I := 0 to High(Existing) do
    SortedA[I] := Existing[I];
  SortLockedPackages(SortedA);

  SetLength(SortedB, Length(Desired));
  for I := 0 to High(Desired) do
    SortedB[I] := Desired[I];
  SortLockedPackages(SortedB);

  for I := 0 to High(SortedA) do
    if not LockedPackageEquals(SortedA[I], SortedB[I]) then
      Exit(False);

  Result := True;
end;

{$push}{$warn 6018 off}
function FormatLockFileText(const Packages: TLockedPackageArray): string;
var
  Sorted: TLockedPackageArray;
  SB: TStringList;
  I: Integer;
  P: TLockedPackage;
begin
  SetLength(Sorted, Length(Packages));
  for I := 0 to High(Packages) do
    Sorted[I] := Packages[I];
  SortLockedPackages(Sorted);

  SB := TStringList.Create;
  try
    SB.LineBreak := #10;
    SB.Add('# Auto-generated by Nikrun (https://nikrun.dev). Commit this file to version control.');
    SB.Add('lockVersion: 1');
    SB.Add('');
    if Length(Sorted) = 0 then
      SB.Add('packages: []')
    else
    begin
      SB.Add('packages:');
      for I := 0 to High(Sorted) do
      begin
        P := Sorted[I];
        SB.Add('  - id: ' + YamlScalar(P.Id));
        case P.Kind of
          lpkGit:
            begin
              SB.Add('    kind: git');
              SB.Add('    url: ' + YamlScalar(P.Url));
              if P.Subpath <> '' then
                SB.Add('    subpath: ' + YamlScalar(P.Subpath));
              if P.Version <> '' then
                SB.Add('    version: ' + YamlScalar(P.Version));
              if P.Branch <> '' then
                SB.Add('    branch: ' + YamlScalar(P.Branch));
              if P.Tag <> '' then
                SB.Add('    tag: ' + YamlScalar(P.Tag));
              SB.Add('    rev: ' + P.Rev);
              SB.Add('    integrity: ' + P.Integrity);
            end;
          lpkArchive:
            begin
              SB.Add('    kind: archive');
              if P.Url <> '' then
                SB.Add('    url: ' + YamlScalar(P.Url));
              if P.Path <> '' then
                SB.Add('    path: ' + YamlScalar(P.Path));
              if P.Subpath <> '' then
                SB.Add('    subpath: ' + YamlScalar(P.Subpath));
              SB.Add('    sha256: ' + P.Sha256);
            end;
        else
          raise ENikError.Create('Internal error: unexpected TLockedPackageKind.');
        end;
      end;
    end;
    Result := SB.Text;
  finally
    SB.Free;
  end;
end;
{$pop}

function SyncLockFileOnDisk(const ProjectDir: string; const Desired: TLockedPackageArray): Boolean;
var
  LockPath, NewText, ExistingText: string;
begin
  Result := False;
  LockPath := JoinPath(ProjectDir, NIK_LOCK_FILENAME);

  if Length(Desired) = 0 then
  begin
    if FileExists(LockPath) then
    begin
      SysUtils.DeleteFile(LockPath);
      Result := True;
    end;
    Exit;
  end;

  NewText := FormatLockFileText(Desired);
  if FileExists(LockPath) then
  begin
    ExistingText := StringReplace(ReadFileTextUtf8(LockPath), #13#10, #10, [rfReplaceAll]);
    if ExistingText = NewText then
      Exit(False);
  end;

  WriteFileTextUtf8(LockPath, NewText);
  Result := True;
end;

end.
