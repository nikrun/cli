unit nik.pkg.spec;

{$mode objfpc}{$H+}

{ Syntax of the entries under 'dependencies' in nik.yaml: the compact string form ('./libs/core',
  'https://host/owner/repo@^1.2.0', archive URLs) and the values of the mapping form, turned into a
  TDependencySpec. Reading the YAML stays in nik.manifest.io; errors name the manifest file and line. }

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
  SysUtils, nik.archive, nik.pkg.types, nik.semver, nik.git;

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
    RaiseManifestError(ManifestPath, Line,
      Format('Archive dependency ''%s'' uses ssh://, which works for Git repositories only. ' +
        'Download the archive over https:// or use a local file.', [DepName]));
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
        RaiseManifestError(AManifestPath, ALine,
          Format('Dependency ''%s'' has an empty version/commit specifier after ''@''.', [AName]));

      if not NormalizeRemoteUrlBase(BaseUrl, True, ASpec.Url, ErrMsg) then
        RaiseManifestError(AManifestPath, ALine, ErrMsg);

      if IsHexCommitSpecifier(SpecPart) then
        ASpec.Rev := NormalizeHexCommit(SpecPart)
      else if TSemVerConstraint.TryParse(SpecPart, DummyConstraint, ErrMsg) then
        ASpec.VersionSpec := SpecPart
      else if IsValidBranchName(SpecPart) then
        ASpec.Ref := SpecPart
      else
        RaiseManifestError(AManifestPath, ALine,
          Format('Invalid version, commit, branch or tag specifier ''%s'' for dependency ''%s'' (SemVer such as ^0.1.0, a 7..40 char commit hash, or a branch/tag name).', [SpecPart, AName]));

      ASpec.Kind := dskGitRepo;
      Exit;
    end;

    if IsSupportedArchivePath(Raw) then
    begin
      if not NormalizeRemoteUrlBase(Raw, False, ASpec.Url, ErrMsg) then
        RaiseManifestError(AManifestPath, ALine, ErrMsg);
      CheckArchiveUrlScheme(ASpec.Url, AName, AManifestPath, ALine);
      ASpec.Kind := dskArchiveUrl;
      Exit;
    end;

    if not NormalizeRemoteUrlBase(Raw, True, ASpec.Url, ErrMsg) then
      RaiseManifestError(AManifestPath, ALine, ErrMsg);

    RaiseManifestError(AManifestPath, ALine,
      Format('Git dependency ''%s'' URL ''%s'' must include ''@<version>'', ''@<commit>'', ''@<branch>'' or ''@<tag>'' (e.g. %s@^0.1.0), or end in .zip/.tar.gz/.tgz.',
        [AName, Raw, ASpec.Url]));
  end;

  RaiseManifestError(AManifestPath, ALine,
    Format('Ambiguous dependency ''%s'' value ''%s'': prefix remote URLs with ''https://'' (e.g. https://github.com/owner/repo@^0.1.0) or local paths with ''./'' or ''../''.',
      [AName, Raw]));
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
      RaiseManifestError(ManifestPath, Fields.Subpath.Line, ErrMsg);
  end;

  if Fields.Sha256.Value <> '' then
  begin
    if not ValidateHexSha256(Fields.Sha256.Value, Spec.Sha256) then
      RaiseManifestError(ManifestPath, Fields.Sha256.Line,
        Format('Invalid SHA-256 hex digest ''%s'' in ''%s.sha256'' (expected 64 hex characters).', [Fields.Sha256.Value, Context]));
  end;

  if (Ord(Fields.Version.Value <> '') + Ord(Fields.Rev.Value <> '') +
      Ord(Fields.Branch.Value <> '') + Ord(Fields.Tag.Value <> '')) > 1 then
    RaiseManifestError(ManifestPath, KeyLine,
      Format('Dependency ''%s'' can specify only one of ''version'', ''rev'', ''branch'' and ''tag''.', [Name]));

  if Fields.Version.Value <> '' then
  begin
    if not TSemVerConstraint.TryParse(Fields.Version.Value, DummyConstraint, ErrMsg) then
      RaiseManifestError(ManifestPath, Fields.Version.Line, ErrMsg);
    Spec.VersionSpec := Trim(Fields.Version.Value);
  end;

  if Fields.Rev.Value <> '' then
  begin
    if not IsHexCommitSpecifier(Fields.Rev.Value) then
      RaiseManifestError(ManifestPath, Fields.Rev.Line,
        Format('Invalid commit hash ''%s'' in ''%s.rev''. Use a 7..40 char hex commit hash (or the ''branch'' or ''tag'' key).',
          [Fields.Rev.Value, Context]));
    Spec.Rev := NormalizeHexCommit(Fields.Rev.Value);
  end;

  if Fields.Branch.Value <> '' then
  begin
    if not IsValidBranchName(Fields.Branch.Value) then
      RaiseManifestError(ManifestPath, Fields.Branch.Line,
        Format('Invalid branch name ''%s'' in ''%s.branch''.', [Fields.Branch.Value, Context]));
    Spec.Branch := Trim(Fields.Branch.Value);
  end;

  if Fields.Tag.Value <> '' then
  begin
    if not IsValidTagName(Fields.Tag.Value) then
      RaiseManifestError(ManifestPath, Fields.Tag.Line,
        Format('Invalid tag name ''%s'' in ''%s.tag''.', [Fields.Tag.Value, Context]));
    Spec.Tag := Trim(Fields.Tag.Value);
  end;

  if (Fields.Path.Value = '') and (Fields.Url.Value = '') then
    RaiseManifestError(ManifestPath, KeyLine,
      Format('Dependency ''%s'' must specify ''path'' or ''url''.', [Name]));

  if Fields.Path.Value <> '' then
  begin
    if HasExplicitUrlScheme(Fields.Path.Value) then
      RaiseManifestError(ManifestPath, Fields.Path.Line,
        Format('''%s.path'' must be a local filesystem path, not a URL (use ''url'' for remote sources).', [Context]));
    Spec.Path := Trim(Fields.Path.Value);
  end;

  if Fields.Url.Value <> '' then
  begin
    if FindUrlPathAtSeparator(Fields.Url.Value) > 0 then
      RaiseManifestError(ManifestPath, Fields.Url.Line,
        Format('In mapping form, specify ''version'', ''rev'', ''branch'' or ''tag'' as separate keys instead of ''@...'' inside ''%s.url''.', [Context]));
  end;

  if (Fields.Path.Value <> '') and (Fields.Url.Value = '') then
  begin
    if (Spec.VersionSpec <> '') or (Spec.Rev <> '') or (Spec.Branch <> '') or (Spec.Tag <> '') then
      RaiseManifestError(ManifestPath, KeyLine,
        Format('Local dependency ''%s'' cannot specify ''version'', ''rev'', ''branch'' or ''tag'' without ''url''.', [Name]));

    if IsSupportedArchivePath(Spec.Path) then
      Spec.Kind := dskLocalArchive
    else
    begin
      if Spec.Sha256 <> '' then
        RaiseManifestError(ManifestPath, Fields.Sha256.Line,
          Format('''%s.sha256'' is only valid on archive dependencies (.zip, .tar.gz, .tgz).', [Context]));
      Spec.Kind := dskLocalPath;
    end;
  end
  else if (Fields.Url.Value <> '') and (Fields.Path.Value = '') then
  begin
    if IsSupportedArchivePath(Fields.Url.Value) and (Spec.VersionSpec = '') and (Spec.Rev = '') and
       (Spec.Branch = '') and (Spec.Tag = '') then
    begin
      if not NormalizeRemoteUrlBase(Fields.Url.Value, False, Spec.Url, ErrMsg) then
        RaiseManifestError(ManifestPath, Fields.Url.Line, ErrMsg);
      CheckArchiveUrlScheme(Spec.Url, Name, ManifestPath, Fields.Url.Line);
      Spec.Kind := dskArchiveUrl;
    end
    else
    begin
      if not NormalizeRemoteUrlBase(Fields.Url.Value, True, Spec.Url, ErrMsg) then
        RaiseManifestError(ManifestPath, Fields.Url.Line, ErrMsg);
      if (Spec.VersionSpec = '') and (Spec.Rev = '') and (Spec.Branch = '') and (Spec.Tag = '') then
        RaiseManifestError(ManifestPath, KeyLine,
          Format('Git dependency ''%s'' with ''url'' must specify ''version'', ''rev'', ''branch'' or ''tag''.', [Name]));
      if Spec.Sha256 <> '' then
        RaiseManifestError(ManifestPath, Fields.Sha256.Line,
          Format('''%s.sha256'' is only supported on direct archive dependencies (Git dependencies verify tree integrity via nik.lock).', [Context]));
      Spec.Kind := dskGitRepo;
    end;
  end
  else
  begin
    // Both 'url' and 'path' specified: local checkout/archive overriding a remote URL across the dependency tree
    if not NormalizeRemoteUrlBase(Fields.Url.Value, not IsSupportedArchivePath(Fields.Url.Value), Spec.Url, ErrMsg) then
      RaiseManifestError(ManifestPath, Fields.Url.Line, ErrMsg);
    if IsSupportedArchivePath(Spec.Path) then
      Spec.Kind := dskLocalArchive
    else
      Spec.Kind := dskLocalPath;
  end;
end;

end.
