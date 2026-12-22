unit nik.manifest.dependency;

{ Syntax of the entries under 'dependencies' in nik.yaml: the compact string form ('./libs/core',
  'https://host/owner/repo@^1.2.0', archive URLs) and the values of the mapping form, turned into a
  TDependencySpec, and the URLs and paths in them. Reading the YAML stays in nik.manifest.io; errors name
  the manifest file and line. }

interface

uses
  nik.manifest.types;

type
  { One optional string of the mapping form and the line of its value; Value '' = not given. }
  TDependencyField = record
    Value: string;
    Line: Integer;
  end;

  TDependencyFields = record
    Path: TDependencyField;
    Url: TDependencyField;
    Version: TDependencyField;
    Rev: TDependencyField;
    Branch: TDependencyField;
    Tag: TDependencyField;
    Subpath: TDependencyField;
    Sha256: TDependencyField;
  end;

function HasExplicitUrlScheme(const S: string): Boolean;
function HasExplicitLocalPathPrefix(const S: string): Boolean;
function ValidateCleanSubpath(const ARaw: string; out AClean: string; out AErrMsg: string): Boolean;

function NormalizeRemoteUrlBase(const ARawUrl: string; AStripDotGit: Boolean;
  out ANormUrl: string; out AErrMsg: string): Boolean;

{ Position of the '@' in the path of a URL that separates a version, commit or branch, 0 if there is none. }
function FindUrlPathAtSeparator(const ARawUrl: string): Integer;

{ Compact form 'name: value' at ALine. Fills Kind, Path, Url, VersionSpec, Rev and Branch of ASpec. }
procedure ParseScalarDependencySpec(const AName, ARaw: string; ALine: Integer;
  const AManifestPath: string; var ASpec: TDependencySpec);

{ Mapping form: checks the combination of Fields and fills Kind, Path, Url, VersionSpec, Rev, Branch,
  Subpath and Sha256 of Spec. Context names the entry in messages ('program.dependencies.lib'),
  KeyLine is the line of its key. }
procedure ParseMappedDependencySpec(const Fields: TDependencyFields; const Name, Context: string;
  KeyLine: Integer; const ManifestPath: string; var Spec: TDependencySpec);

implementation

uses
  nik.sha256, SysUtils, nik.types, nik.archive, nik.paths, nik.url, nik.semver, nik.git;

function HasExplicitUrlScheme(const S: string): Boolean;
var
  T: string;
begin
  T := Trim(S);
  Result := StartsWithIgnoreCase(T, 'https://') or
            StartsWithIgnoreCase(T, 'http://') or
            StartsWithIgnoreCase(T, 'ssh://') or
            StartsWithIgnoreCase(T, 'file://');
end;

function HasExplicitLocalPathPrefix(const S: string): Boolean;
var
  T: string;
begin
  T := Trim(S);
  if T = '' then
    Exit(False);
  if (T = '.') or (T = '..') then
    Exit(True);
  if (Copy(T, 1, 2) = './') or (Copy(T, 1, 2) = '.\') or
     (Copy(T, 1, 3) = '../') or (Copy(T, 1, 3) = '..\') then
    Exit(True);
  if (T[1] = '/') or (T[1] = '\') then
    Exit(True);
  if (Length(T) >= 3) and (T[2] = ':') and ((T[3] = '/') or (T[3] = '\')) and
     (((T[1] >= 'A') and (T[1] <= 'Z')) or ((T[1] >= 'a') and (T[1] <= 'z'))) then
    Exit(True);
  Result := False;
end;

function ValidateCleanSubpath(const ARaw: string; out AClean: string; out AErrMsg: string): Boolean;
var
  Norm, Seg: string;
  I, StartIdx: Integer;
begin
  Result := False;
  AClean := '';
  AErrMsg := '';
  Norm := NormalizeForwardSlashes(Trim(ARaw));
  while (Length(Norm) >= 2) and (Copy(Norm, 1, 2) = './') do
    Delete(Norm, 1, 2);

  if Norm = '' then
  begin
    AErrMsg := '`subpath` cannot be empty.';
    Exit;
  end;

  if (Norm[1] = '/') or ((Length(Norm) >= 2) and (Norm[2] = ':')) then
  begin
    AErrMsg := Format('`subpath` must be a relative directory inside the package, got `%s`.', [ARaw]);
    Exit;
  end;

  while (Length(Norm) > 0) and (Norm[Length(Norm)] = '/') do
    Delete(Norm, Length(Norm), 1);

  if Norm = '' then
  begin
    AErrMsg := '`subpath` cannot point to root `/`.';
    Exit;
  end;

  StartIdx := 1;
  for I := 1 to Length(Norm) + 1 do
  begin
    if (I > Length(Norm)) or (Norm[I] = '/') then
    begin
      Seg := Copy(Norm, StartIdx, I - StartIdx);
      if (Seg = '') or (Seg = '.') or (Seg = '..') then
      begin
        AErrMsg := Format('`subpath` cannot contain empty, `.`, or `..` segments: `%s`.', [ARaw]);
        Exit;
      end;
      StartIdx := I + 1;
    end;
  end;

  AClean := Norm;
  Result := True;
end;

function NormalizeRemoteUrlBase(const ARawUrl: string; AStripDotGit: Boolean;
  out ANormUrl: string; out AErrMsg: string): Boolean;
var
  S, Authority, PathPart: string;
  Parts: TUrlParts;
begin
  Result := False;
  ANormUrl := '';
  AErrMsg := '';
  S := Trim(ARawUrl);
  if S = '' then
  begin
    AErrMsg := 'URL cannot be empty.';
    Exit;
  end;

  if not TryParseUrl(S, Parts) then
  begin
    AErrMsg := Format('URL `%s` must start with https://, http://, or ssh://.', [S]);
    Exit;
  end;
  if (Parts.Scheme <> 'https') and (Parts.Scheme <> 'http') and (Parts.Scheme <> 'ssh') and
     (Parts.Scheme <> 'file') then
  begin
    AErrMsg := Format('Unsupported URL scheme `%s://` in `%s` (expected https://, http://, or ssh://).',
      [Parts.Scheme, S]);
    Exit;
  end;

  if Parts.Scheme = 'file' then
  begin
    // RFC 8089: file:///abs/path or file://localhost/abs/path; reject relative file://../foo
    if ((Parts.Host <> '') and (Parts.Host <> 'localhost')) or (Parts.Path = '') then
    begin
      AErrMsg := Format(
        'Relative file:// URLs (`%s`) are invalid. Use `./` or `../` directly for local paths.',
        [S]);
      Exit;
    end;
    PathPart := NormalizeForwardSlashes(Copy(S, Pos('://', S) + 3, MaxInt));
    while (Length(PathPart) > 1) and (PathPart[Length(PathPart)] = '/') do
      Delete(PathPart, Length(PathPart), 1);
    if AStripDotGit and EndsWithIgnoreCase(PathPart, '.git') and (Length(PathPart) > 4) then
      Delete(PathPart, Length(PathPart) - 3, 4);
    ANormUrl := 'file://' + PathPart;
    Exit(True);
  end;

  if (Parts.Host = '') or (Parts.Path = '') then
  begin
    AErrMsg := Format('URL `%s` must include a host and path (e.g. https://github.com/owner/repo).', [S]);
    Exit;
  end;

  // A user name only for ssh://: credentials in nik.yaml would be committed with it
  Authority := Parts.HostAndPort;
  if Parts.UserInfo <> '' then
  begin
    if (Parts.Scheme <> 'ssh') or (Pos(':', Parts.UserInfo) > 0) then
    begin
      AErrMsg := Format('Embedding credentials in nik.yaml URL `%s` is disallowed for security.', [S]);
      Exit;
    end;
    Authority := Parts.UserInfo + '@' + Authority;
  end;

  PathPart := Parts.Path;
  while (Length(PathPart) > 1) and (PathPart[Length(PathPart)] = '/') do
    Delete(PathPart, Length(PathPart), 1);

  if (PathPart = '') or (PathPart = '/') then
  begin
    AErrMsg := Format('URL `%s` is missing a repository or archive path.', [S]);
    Exit;
  end;

  if AStripDotGit and EndsWithIgnoreCase(PathPart, '.git') and (Length(PathPart) > 5) then
    Delete(PathPart, Length(PathPart) - 3, 4);

  ANormUrl := Parts.Scheme + '://' + Authority + PathPart;
  Result := True;
end;

function FindUrlPathAtSeparator(const ARawUrl: string): Integer;
var
  SchemeSep, RestSlash, PathStart, I: Integer;
  Scheme, Rest: string;
begin
  Result := 0;
  SchemeSep := Pos('://', ARawUrl);
  if SchemeSep <= 1 then
    Exit;
  Scheme := LowerCase(Copy(ARawUrl, 1, SchemeSep - 1));
  Rest := Copy(ARawUrl, SchemeSep + 3, MaxInt);
  if Scheme = 'file' then
    PathStart := SchemeSep + 3
  else
  begin
    RestSlash := Pos('/', Rest);
    if RestSlash <= 0 then
      Exit;
    PathStart := SchemeSep + 2 + RestSlash;
  end;

  for I := Length(ARawUrl) downto PathStart + 1 do
    if ARawUrl[I] = '@' then
      Exit(I);
end;

// Archives are downloaded over HTTP(S) or read from file:///; ssh:// works for Git repositories only.
procedure CheckArchiveUrlScheme(const NormUrl, DepName, ManifestPath: string; Line: Integer);
begin
  if SameText(Copy(NormUrl, 1, 6), 'ssh://') then
    RaiseSourceError(ManifestPath, Line,
      'Archive dependency `%s` uses ssh://, which works for Git repositories only. ' +
      'Download the archive over https:// or use a local file.', [DepName]);
end;

procedure ParseScalarDependencySpec(const AName, ARaw: string; ALine: Integer;
  const AManifestPath: string; var ASpec: TDependencySpec);
var
  Raw, BaseUrl, SpecPart, ErrMsg: string;
  AtPos: Integer;
  DummyConstraint: TSemVerConstraint;
begin
  Raw := Trim(ARaw);
  if HasExplicitLocalPathPrefix(Raw) then
  begin
    ASpec.Path := Raw;
    if IsSupportedArchivePath(Raw) then
      ASpec.Kind := dskLocalArchive
    else
      ASpec.Kind := dskLocalPath;
    Exit;
  end;

  if HasExplicitUrlScheme(Raw) then
  begin
    AtPos := FindUrlPathAtSeparator(Raw);
    if AtPos > 0 then
    begin
      BaseUrl := Copy(Raw, 1, AtPos - 1);
      SpecPart := Trim(Copy(Raw, AtPos + 1, MaxInt));
      if SpecPart = '' then
        RaiseSourceError(AManifestPath, ALine,
          'Dependency `%s` has an empty version/commit specifier after `@`.', [AName]);

      if not NormalizeRemoteUrlBase(BaseUrl, True, ASpec.Url, ErrMsg) then
        RaiseSourceError(AManifestPath, ALine, ErrMsg);

      if IsHexCommitSpecifier(SpecPart) then
        ASpec.Pin := TGitPin.Make(gpkCommit, NormalizeHexCommit(SpecPart))
      else if TSemVerConstraint.TryParse(SpecPart, DummyConstraint, ErrMsg) then
        ASpec.Pin := TGitPin.Make(gpkVersion, SpecPart)
      else if IsValidBranchName(SpecPart) then
        ASpec.Pin := TGitPin.Make(gpkRef, SpecPart)
      else
        RaiseSourceError(AManifestPath, ALine,
          'Invalid version, commit, branch or tag specifier `%s` for dependency `%s` (SemVer such as ^0.1.0, a 7..40 char commit hash, or a branch/tag name).',
          [SpecPart, AName]);

      ASpec.Kind := dskGitRepo;
      Exit;
    end;

    if IsSupportedArchivePath(Raw) then
    begin
      if not NormalizeRemoteUrlBase(Raw, False, ASpec.Url, ErrMsg) then
        RaiseSourceError(AManifestPath, ALine, ErrMsg);
      CheckArchiveUrlScheme(ASpec.Url, AName, AManifestPath, ALine);
      ASpec.Kind := dskArchiveUrl;
      Exit;
    end;

    if not NormalizeRemoteUrlBase(Raw, True, ASpec.Url, ErrMsg) then
      RaiseSourceError(AManifestPath, ALine, ErrMsg);

    RaiseSourceError(AManifestPath, ALine,
      'Git dependency `%s` URL `%s` must include `@<version>`, `@<commit>`, `@<branch>` or `@<tag>` (e.g. `%s@^0.1.0`), or end in `.zip`/`.tar.gz`/`.tgz`.',
      [AName, Raw, ASpec.Url]);
  end;

  RaiseSourceError(AManifestPath, ALine,
    'Ambiguous dependency `%s` value `%s`: prefix remote URLs with `https://` (e.g. https://github.com/owner/repo@^0.1.0) or local paths with `./` or `../`.',
    [AName, Raw]);
end;

procedure ParseMappedDependencySpec(const Fields: TDependencyFields; const Name, Context: string;
  KeyLine: Integer; const ManifestPath: string; var Spec: TDependencySpec);
var
  ErrMsg: string;
  DummyConstraint: TSemVerConstraint;
begin
  if Fields.Subpath.Value <> '' then
  begin
    if not ValidateCleanSubpath(Fields.Subpath.Value, Spec.Subpath, ErrMsg) then
      RaiseSourceError(ManifestPath, Fields.Subpath.Line, ErrMsg);
  end;

  if Fields.Sha256.Value <> '' then
  begin
    if not TryNormalizeSha256Hex(Fields.Sha256.Value, Spec.Sha256) then
      RaiseSourceError(ManifestPath, Fields.Sha256.Line,
        'Invalid SHA-256 hex digest `%s` in `%s.sha256` (expected 64 hex characters).',
        [Fields.Sha256.Value, Context]);
  end;

  if (Ord(Fields.Version.Value <> '') + Ord(Fields.Rev.Value <> '') +
      Ord(Fields.Branch.Value <> '') + Ord(Fields.Tag.Value <> '')) > 1 then
    RaiseSourceError(ManifestPath, KeyLine,
      'Dependency `%s` can specify only one of `version`, `rev`, `branch` and `tag`.', [Name]);

  if Fields.Version.Value <> '' then
  begin
    if not TSemVerConstraint.TryParse(Fields.Version.Value, DummyConstraint, ErrMsg) then
      RaiseSourceError(ManifestPath, Fields.Version.Line, ErrMsg);
    Spec.Pin := TGitPin.Make(gpkVersion, Trim(Fields.Version.Value));
  end;

  if Fields.Rev.Value <> '' then
  begin
    if not IsHexCommitSpecifier(Fields.Rev.Value) then
      RaiseSourceError(ManifestPath, Fields.Rev.Line,
        'Invalid commit hash `%s` in `%s.rev`. Use a 7..40 char hex commit hash (or the `branch` or `tag` key).',
        [Fields.Rev.Value, Context]);
    Spec.Pin := TGitPin.Make(gpkCommit, NormalizeHexCommit(Fields.Rev.Value));
  end;

  if Fields.Branch.Value <> '' then
  begin
    if not IsValidBranchName(Fields.Branch.Value) then
      RaiseSourceError(ManifestPath, Fields.Branch.Line,
        'Invalid branch name `%s` in `%s.branch`.', [Fields.Branch.Value, Context]);
    Spec.Pin := TGitPin.Make(gpkBranch, Trim(Fields.Branch.Value));
  end;

  if Fields.Tag.Value <> '' then
  begin
    if not IsValidTagName(Fields.Tag.Value) then
      RaiseSourceError(ManifestPath, Fields.Tag.Line,
        'Invalid tag name `%s` in `%s.tag`.', [Fields.Tag.Value, Context]);
    Spec.Pin := TGitPin.Make(gpkTag, Trim(Fields.Tag.Value));
  end;

  if (Fields.Path.Value = '') and (Fields.Url.Value = '') then
    RaiseSourceError(ManifestPath, KeyLine,
      'Dependency `%s` must specify `path` or `url`.', [Name]);

  if Fields.Path.Value <> '' then
  begin
    if HasExplicitUrlScheme(Fields.Path.Value) then
      RaiseSourceError(ManifestPath, Fields.Path.Line,
        '`%s.path` must be a local filesystem path, not a URL (use `url` for remote sources).', [Context]);
    Spec.Path := Trim(Fields.Path.Value);
  end;

  if Fields.Url.Value <> '' then
  begin
    if FindUrlPathAtSeparator(Fields.Url.Value) > 0 then
      RaiseSourceError(ManifestPath, Fields.Url.Line,
        'In mapping form, specify `version`, `rev`, `branch` or `tag` as separate keys instead of `@...` inside `%s.url`.',
        [Context]);
  end;

  if (Fields.Path.Value <> '') and (Fields.Url.Value = '') then
  begin
    if Spec.Pin.Kind <> gpkNone then
      RaiseSourceError(ManifestPath, KeyLine,
        'Local dependency `%s` cannot specify `version`, `rev`, `branch` or `tag` without `url`.', [Name]);

    if IsSupportedArchivePath(Spec.Path) then
      Spec.Kind := dskLocalArchive
    else
    begin
      if Spec.Sha256 <> '' then
        RaiseSourceError(ManifestPath, Fields.Sha256.Line,
          '`%s.sha256` is only valid on archive dependencies (.zip, .tar.gz, .tgz).', [Context]);
      Spec.Kind := dskLocalPath;
    end;
  end
  else if (Fields.Url.Value <> '') and (Fields.Path.Value = '') then
  begin
    if IsSupportedArchivePath(Fields.Url.Value) and (Spec.Pin.Kind = gpkNone) then
    begin
      if not NormalizeRemoteUrlBase(Fields.Url.Value, False, Spec.Url, ErrMsg) then
        RaiseSourceError(ManifestPath, Fields.Url.Line, ErrMsg);
      CheckArchiveUrlScheme(Spec.Url, Name, ManifestPath, Fields.Url.Line);
      Spec.Kind := dskArchiveUrl;
    end
    else
    begin
      if not NormalizeRemoteUrlBase(Fields.Url.Value, True, Spec.Url, ErrMsg) then
        RaiseSourceError(ManifestPath, Fields.Url.Line, ErrMsg);
      if Spec.Pin.Kind = gpkNone then
        RaiseSourceError(ManifestPath, KeyLine,
          'Git dependency `%s` with `url` must specify `version`, `rev`, `branch` or `tag`.', [Name]);
      if Spec.Sha256 <> '' then
        RaiseSourceError(ManifestPath, Fields.Sha256.Line,
          '`%s.sha256` is only supported on direct archive dependencies (Git dependencies verify tree integrity via nik.lock).',
          [Context]);
      Spec.Kind := dskGitRepo;
    end;
  end
  else
  begin
    // Both 'url' and 'path' specified: local checkout/archive overriding a remote URL across the dependency tree
    if not NormalizeRemoteUrlBase(Fields.Url.Value, not IsSupportedArchivePath(Fields.Url.Value), Spec.Url, ErrMsg) then
      RaiseSourceError(ManifestPath, Fields.Url.Line, ErrMsg);
    if IsSupportedArchivePath(Spec.Path) then
      Spec.Kind := dskLocalArchive
    else
      Spec.Kind := dskLocalPath;
  end;
end;

end.
