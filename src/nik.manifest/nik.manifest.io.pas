unit nik.manifest.io;

interface

uses
  SysUtils, nik.manifest.types;

function FindManifestFile(const AExplicitPath: string = ''): string;
function LoadManifestFile(const AManifestPath: string): TParsedManifest;
function ParseManifestText(const AText, AManifestPath, AProjectDir: string): TParsedManifest;

function LoadTemplateFile(const ATemplatePath: string): TParsedTemplate;
function ParseTemplateText(const AText, ATemplatePath: string): TParsedTemplate;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.yaml, nik.platform, nik.sdk, nik.semver, nik.pkg.spec,
  nik.manifest.schema, nik.manifest.kind, nik.manifest.fields, nik.manifest.build, nik.manifest.windows,
  nik.fpc.catalog;

type
  TOverlayScope = (osRoot, osTest, osTarget, osProfile, osTemplateRoot, osTemplateSub);

{ Rejects a profile name with a character outside ProfileNameChars. }
procedure CheckProfileName(const Name, SectionPath, ManifestPath: string; Line: Integer);
var
  I: Integer;
begin
  for I := 1 to Length(Name) do
    if not (Name[I] in ProfileNameChars) then
      RaiseSourceError(ManifestPath, Line, Format('Invalid profile name `%s` in `%s`: use lowercase ' +
        'letters, digits and `-`.', [Name, SectionPath]));
  if Name = '' then
    RaiseSourceError(ManifestPath, Line, Format('Empty profile name in `%s`.', [SectionPath]));
end;

function NormalizeToolchainTarget(const ARaw: string; ALine: Integer;
  const AFieldName, AManifestPath: string): string;
begin
  if not TryNormalizeTargetTriplet(ARaw, Result) then
    RaiseSourceError(AManifestPath, ALine,
      Format('Invalid `%s` `%s` (expected %s).',
        [AFieldName, ARaw, FormatSupportedTargetsList(True)]));
end;

// Lower case with the triplet aliases of 'toolchain.target' (x86_64-windows, aarch64-macos, ...) resolved.
function CanonicalTargetSelector(const Selector: string): string;
begin
  Result := ResolveTargetTripletAlias(Selector);
end;

procedure ValidateTargetSelector(const ASelector: string; ALine: Integer;
  const AContext, AManifestPath: string);
var
  I: Integer;
  Lower, Hint: string;
  Targets: TStringArray;
begin
  Lower := CanonicalTargetSelector(ASelector);
  Targets := ManifestScopeKeys(msTargets);
  for I := 0 to High(Targets) do
    if Lower = Targets[I] then
      Exit;

  Hint := SuggestClosestKey(Lower, Targets);
  if Hint <> '' then
    RaiseSourceError(AManifestPath, ALine,
      Format('Unknown target selector `%s` in `%s` (did you mean `%s`?).',
        [ASelector, AContext, Hint]))
  else
    RaiseSourceError(AManifestPath, ALine,
      Format('Unknown target selector `%s` in `%s` (expected `windows`, `linux`, `darwin`, `unix`, `x86_64`, `aarch64`, or `<cpu>-<os>`).',
        [ASelector, AContext]));
end;

{ One optional string of a dependency in mapping form, with the line of its value. }
procedure ReadDependencyField(Map: TYamlNode; const Key, Context, ManifestPath: string;
  var Field: TDependencyField);
var
  Sub: TYamlNode;
begin
  Sub := Map.Find(Key);
  if Sub = nil then
    Exit;
  Field.Value := ExpectScalarString(Sub, Context + '.' + Key, ManifestPath, False);
  Field.Line := Sub.Line;
end;

procedure ParseDependenciesSection(ANode: TYamlNode; const AContext, AManifestPath: string;
  out ADeps: TDependencySpecArray);
var
  I, J: Integer;
  Entry: TYamlKeyValue;
  ValNode: TYamlNode;
  Spec: TDependencySpec;
  DepCtx: string;
  Fields: TDependencyFields;
  DummyHas: Boolean;
begin
  ADeps := nil;
  if ANode.Kind = ynkNull then
    Exit;
  if ANode.Kind <> ynkMapping then
    RaiseSourceError(AManifestPath, ANode.Line,
      Format('`%s` must be a mapping of package names.', [AContext]));

  SetLength(ADeps, ANode.EntryCount);
  for I := 0 to ANode.EntryCount - 1 do
  begin
    Entry := ANode.GetEntry(I);
    for J := 0 to I - 1 do
      if SameText(ADeps[J].Name, Entry.Key) then
        RaiseSourceError(AManifestPath, Entry.KeyLine,
          Format('Dependency `%s` in `%s` duplicates `%s` (dependency names are case-insensitive).',
            [Entry.Key, AContext, ADeps[J].Name]));
    ValNode := Entry.Value;
    Spec := Default(TDependencySpec);
    Spec.Name := Entry.Key;
    Spec.DefinedLine := Entry.KeyLine;
    DepCtx := AContext + '.' + Entry.Key;
    DummyHas := False;

    if ValNode.Kind = ynkScalar then
    begin
      ParseScalarDependencySpec(
        Entry.Key,
        ExpectScalarString(ValNode, DepCtx, AManifestPath),
        ValNode.Line,
        AManifestPath,
        Spec
      );
    end
    else if ValNode.Kind = ynkMapping then
    begin
      ValidateAllowedKeys(ValNode, ManifestScopeKeys(msDependency), DepCtx, AManifestPath);
      Fields := Default(TDependencyFields);
      ReadDependencyField(ValNode, 'path', DepCtx, AManifestPath, Fields.Path);
      ReadDependencyField(ValNode, 'url', DepCtx, AManifestPath, Fields.Url);
      ReadDependencyField(ValNode, 'version', DepCtx, AManifestPath, Fields.Version);
      ReadDependencyField(ValNode, 'rev', DepCtx, AManifestPath, Fields.Rev);
      ReadDependencyField(ValNode, 'branch', DepCtx, AManifestPath, Fields.Branch);
      ReadDependencyField(ValNode, 'tag', DepCtx, AManifestPath, Fields.Tag);
      ReadDependencyField(ValNode, 'subpath', DepCtx, AManifestPath, Fields.Subpath);
      ReadDependencyField(ValNode, 'sha256', DepCtx, AManifestPath, Fields.Sha256);
      ReadOptStrList(ValNode, 'unitPaths', DepCtx, AManifestPath, DummyHas, Spec.UnitPaths);
      ReadOptStrList(ValNode, 'includePaths', DepCtx, AManifestPath, DummyHas, Spec.IncludePaths);
      ReadOptBool(ValNode, 'includePathsFromUnitPaths', DepCtx, AManifestPath,
        Spec.HasIncludePathsFromUnitPaths, Spec.IncludePathsFromUnitPaths);
      ParseMappedDependencySpec(Fields, Entry.Key, DepCtx, Entry.KeyLine, AManifestPath, Spec);
    end
    else
      RaiseSourceError(AManifestPath, Entry.KeyLine,
        Format('Dependency `%s` must be a compact path/URL string or a mapping.', [Entry.Key]));

    ADeps[I] := Spec;
  end;
end;

{$push}{$warn 6018 off}
{ Free Pascal compiles units and libraries in all modes but iso and extendedpascal: a library or a package (and
  its tests, which compile its units) cannot use them. }
procedure CheckModeForKind(Kind: TManifestKind; const Mode: string; Line: Integer;
  const Context, ManifestPath: string);
var
  Parsed: TFpcMode;
begin
  if ArtifactKindOf(Kind).SupportsIsoModes then
    Exit;
  if TryParseFpcMode(Mode, Parsed) and (not FpcModeInfo(Parsed).SupportsUnitsAndLibraries) then
    RaiseSourceError(ManifestPath, Line, Format(
      'Mode `%s` (`%s`) cannot be used with a `%s`: Free Pascal supports libraries and units only in the other modes.',
      [Mode, Context, ArtifactKindOf(Kind).Name]));
end;

procedure ParseOverlayNode(AMap: TYamlNode; AKind: TManifestKind; AScope: TOverlayScope;
  const AContextPrefix, AManifestPath: string; out AOverlay: TManifestOverlay);
var
  Sec, Sub: TYamlNode;
  ParsedVersion: TSemVer;
begin
  AOverlay := Default(TManifestOverlay);
  if AMap.Kind = ynkNull then
    Exit;
  if AMap.Kind <> ynkMapping then
    RaiseSourceError(AManifestPath, AMap.Line, Format('Expected mapping in `%s`.', [AContextPrefix]));

  case AScope of
    osRoot:
      ValidateAllowedKeys(AMap, ManifestScopeKeys(msArtifact), AContextPrefix, AManifestPath);
    osTemplateRoot:
      ValidateAllowedKeys(AMap, ManifestScopeKeys(msTemplateRoot), AContextPrefix, AManifestPath);
    osTest, osTarget, osProfile, osTemplateSub:
      begin
        if AMap.HasKey('profiles') then
          RaiseSourceError(AManifestPath, AMap.Find('profiles').Line,
            Format('`profiles` cannot be nested inside `%s`.', [AContextPrefix]));
        if AMap.HasKey('targets') then
          RaiseSourceError(AManifestPath, AMap.Find('targets').Line,
            Format('`targets` cannot be nested inside `%s`.', [AContextPrefix]));
        if AMap.HasKey('test') then
          RaiseSourceError(AManifestPath, AMap.Find('test').Line,
            Format('`test` cannot be nested inside `%s`.', [AContextPrefix]));

        if AScope = osTest then
        begin
          if AMap.HasKey('entry') then
            RaiseSourceError(AManifestPath, AMap.Find('entry').Line,
              Format('`%s.entry` is no longer supported: `nik test` discovers `*_test.pas` / `*.test.pas` units automatically (place test units next to the units they test).',
                [AContextPrefix]));
          if AMap.HasKey('output') then
            RaiseSourceError(AManifestPath, AMap.Find('output').Line,
              Format('`%s.output` is no longer supported: the test binary is written to the checkout-local test cache (.nik/cache).',
                [AContextPrefix]));
          ValidateAllowedKeys(AMap, ManifestScopeKeys(msTest), AContextPrefix, AManifestPath);
        end
        else if AScope = osTemplateSub then
          ValidateAllowedKeys(AMap, ManifestScopeKeys(msTemplateSub), AContextPrefix, AManifestPath)
        else
          ValidateAllowedKeys(AMap, ManifestScopeKeys(msSubOverlay), AContextPrefix, AManifestPath);
      end;
  else
    raise ENikError.CreateFmt('Unsupported TOverlayScope ordinal: %d', [Ord(AScope)]);
  end;

  ReadOptStr(AMap, 'name', AContextPrefix, AManifestPath, False, AOverlay.HasName, AOverlay.Name);
  if AOverlay.HasName and (not ArtifactKindOf(AKind).IsValidName(AOverlay.Name)) then
    RaiseSourceError(AManifestPath, AMap.Find('name').Line,
      Format('Invalid `%s.name` `%s`: use a plain name without path separators, `..`, `:` or wildcard characters.',
        [AContextPrefix, AOverlay.Name]));
  ReadOptStr(AMap, 'version', AContextPrefix, AManifestPath, False, AOverlay.HasVersion, AOverlay.Version);
  if AOverlay.HasVersion and (not TSemVer.TryParse(AOverlay.Version, ParsedVersion, False)) then
    RaiseSourceError(AManifestPath, AMap.Find('version').Line,
      Format('Invalid `%s.version` `%s` (expected a SemVer version MAJOR.MINOR.PATCH such as `1.0.0`, optionally with a pre-release or build suffix such as `1.0.0-beta.1`).',
        [AContextPrefix, AOverlay.Version]));
  ReadOptStr(AMap, 'description', AContextPrefix, AManifestPath, True, AOverlay.HasDescription, AOverlay.Description);
  ReadOptStr(AMap, 'license', AContextPrefix, AManifestPath, False, AOverlay.HasLicense, AOverlay.License);
  ReadOptStr(AMap, 'repository', AContextPrefix, AManifestPath, False, AOverlay.HasRepository, AOverlay.Repository);
  ReadOptStrList(AMap, 'authors', AContextPrefix, AManifestPath, AOverlay.HasAuthors, AOverlay.Authors);
  // authors is set only at the top level: no layer below inherits authors that '$reset' could clear
  if (Length(AOverlay.Authors) > 0) and SameText(AOverlay.Authors[0], '$reset') then
    RaiseSourceError(AManifestPath, AMap.Find('authors').GetItem(0).Line,
      Format('`$reset` cannot be used in `%s.authors`: `authors` is set only at the top level, so there are ' +
        'no inherited authors to clear.', [AContextPrefix]));

  // Entry & output validation (disallowed on 'package' outside 'test')
  Sub := AMap.Find('entry');
  if Sub <> nil then
  begin
    if not ArtifactKindOf(AKind).AllowsKey('entry') then
      RaiseSourceError(AManifestPath, Sub.Line,
        '`package` defines a source unit package without a binary and cannot specify `entry` (use `program` for an executable or `library` for a shared library).');
    AOverlay.HasEntry := True;
    AOverlay.EntryLine := Sub.Line;
    AOverlay.Entry := ExpectScalarString(Sub, AContextPrefix + '.entry', AManifestPath);
  end;

  Sub := AMap.Find('output');
  if Sub <> nil then
  begin
    if not ArtifactKindOf(AKind).AllowsKey('output') then
      RaiseSourceError(AManifestPath, Sub.Line,
        '`package` defines a source unit package without a binary and cannot specify `output` (use `program` for an executable or `library` for a shared library).');
    AOverlay.HasOutput := True;
    AOverlay.OutputLine := Sub.Line;
    AOverlay.Output := ExpectScalarString(Sub, AContextPrefix + '.output', AManifestPath);
  end;

  // toolchain
  Sec := AMap.FindValue('toolchain');
  if Sec <> nil then
  begin
    ExpectMapping(Sec, AContextPrefix + '.toolchain', AManifestPath);
    ValidateAllowedKeys(Sec, ManifestScopeKeys(msToolchain), AContextPrefix + '.toolchain', AManifestPath);

    Sub := Sec.Find('fpc');
    if Sub <> nil then
    begin
      AOverlay.Toolchain.HasFpcVersion := True;
      AOverlay.Toolchain.FpcVersionLine := Sub.Line;
      AOverlay.Toolchain.FpcVersion := ExpectScalarString(Sub, AContextPrefix + '.toolchain.fpc', AManifestPath, False);
      if not IsExactFpcVersion(AOverlay.Toolchain.FpcVersion) then
        RaiseSourceError(AManifestPath, Sub.Line,
          Format('Invalid `%s.toolchain.fpc` `%s` (expected exact Free Pascal version such as `3.2.2` or `3.3.1`).',
            [AContextPrefix, AOverlay.Toolchain.FpcVersion]));
    end;

    Sub := Sec.Find('target');
    if Sub <> nil then
    begin
      AOverlay.Toolchain.HasTarget := True;
      AOverlay.Toolchain.TargetLine := Sub.Line;
      AOverlay.Toolchain.Target := NormalizeToolchainTarget(
        ExpectScalarString(Sub, AContextPrefix + '.toolchain.target', AManifestPath, True),
        Sub.Line, AContextPrefix + '.toolchain.target', AManifestPath);
    end;
  end;

  // build
  Sec := AMap.FindValue('build');
  if Sec <> nil then
  begin
    ParseBuildSection(Sec, AContextPrefix + '.build', AManifestPath, AOverlay.Build);
    if AOverlay.Build.HasMode then
      CheckModeForKind(AKind, AOverlay.Build.Mode, Sec.Find('mode').Line, AContextPrefix + '.build.mode',
        AManifestPath);
  end;

  // windows
  Sec := AMap.Find('windows');
  if Sec <> nil then
  begin
    if not ArtifactKindOf(AKind).AllowsKey('windows') then
      RaiseSourceError(AManifestPath, Sec.Line,
        '`package` compiles into other projects without a binary of its own and cannot specify `windows` (use `program` or `library`).');
    ParseWindowsSection(Sec, AContextPrefix + '.windows', AManifestPath, AOverlay.Windows);
  end;

  // dependencies
  Sec := AMap.Find('dependencies');
  if Sec <> nil then
  begin
    AOverlay.HasDependencies := True;
    ParseDependenciesSection(Sec, AContextPrefix + '.dependencies', AManifestPath, AOverlay.Dependencies);
  end;
end;
{$pop}

{ Parses 'targets': selectors are stored in canonical form, selectors that only differ in case or alias are
  rejected, and 'toolchain.target' is not allowed (it picks the SDK, whose target selects these overlays). }
procedure ParseTargetsSection(TargetsNode: TYamlNode; Kind: TManifestKind; Scope: TOverlayScope;
  const Context, ManifestPath: string; out Targets: TNamedOverlayArray);
var
  I, J: Integer;
  Entry: TYamlKeyValue;
  Toolchain: TYamlNode;
begin
  Targets := nil;
  if TargetsNode.Kind <> ynkMapping then
    RaiseSourceError(ManifestPath, TargetsNode.Line,
      Format('`%s` must be a mapping of target selectors.', [Context]));

  SetLength(Targets, TargetsNode.EntryCount);
  for I := 0 to TargetsNode.EntryCount - 1 do
  begin
    Entry := TargetsNode.GetEntry(I);
    ValidateTargetSelector(Entry.Key, Entry.KeyLine, Context, ManifestPath);
    Targets[I].Name := CanonicalTargetSelector(Entry.Key);
    Targets[I].Line := Entry.KeyLine;
    for J := 0 to I - 1 do
      if Targets[J].Name = Targets[I].Name then
        RaiseSourceError(ManifestPath, Entry.KeyLine,
          Format('Target selector `%s` in `%s` duplicates `%s` (line %d); merge the two overlays.',
            [Entry.Key, Context, TargetsNode.GetEntry(J).Key, Targets[J].Line]));

    if Entry.Value.Kind = ynkMapping then
    begin
      Toolchain := Entry.Value.Find('toolchain');
      if (Toolchain <> nil) and (Toolchain.Kind = ynkMapping) and Toolchain.HasKey('target') then
        RaiseSourceError(ManifestPath, Toolchain.Find('target').Line,
          Format('`%s.%s.toolchain.target` is not allowed: the target selects the `targets` overlays. Set it in the base section or a profile instead.',
            [Context, Entry.Key]));
    end;

    ParseOverlayNode(Entry.Value, Kind, Scope, Context + '.' + Entry.Key, ManifestPath, Targets[I].Overlay);
  end;
end;

function FindManifestFile(const AExplicitPath: string): string;
var
  Candidate: string;
begin
  if Trim(AExplicitPath) <> '' then
  begin
    Candidate := ExpandFileName(NormalizeNativeSeparators(Trim(AExplicitPath)));
    if DirectoryExists(Candidate) then
    begin
      Result := ManifestInDir(Candidate);
      if Result <> '' then
        Exit;
      raise ENikError.CreateFmt('No `nik.yaml` found in directory: `%s` (run `nik init` to initialize a project)', [Candidate]);
    end;
    if FileExists(Candidate) then
      Exit(Candidate);
    raise ENikError.CreateFmt('Manifest file not found: `%s`', [Candidate]);
  end;

  Result := FindManifestUpwards(GetCurrentDir);
  if Result = '' then
    raise ENikError.Create('No nik.yaml found in the current directory or a parent directory below the home ' +
      'directory. Run `nik init` to initialize a project.');
end;

{ The schemaVersion of a manifest or template root: 1, also when it is not given. }
function ReadSchemaVersion(Root: TYamlNode; const ManifestPath: string): Integer;
var
  SchemaNode: TYamlNode;
begin
  Result := 1;
  SchemaNode := Root.Find('schemaVersion');
  if (SchemaNode <> nil) and ((not SchemaNode.AsInteger(Result)) or (Result <> 1)) then
    RaiseSourceError(ManifestPath, SchemaNode.Line,
      Format('Unsupported schemaVersion `%s` (expected 1).', [SchemaNode.ScalarValue]));
end;

{ The 'profiles' section of Owner (Context names Owner), each profile parsed as an overlay of Scope. }
function ParseProfilesSection(Owner: TYamlNode; Kind: TManifestKind; Scope: TOverlayScope;
  const Context, ManifestPath: string): TNamedOverlayArray;
var
  ProfilesNode: TYamlNode;
  Entry: TYamlKeyValue;
  I: Integer;
begin
  Result := nil;
  ProfilesNode := Owner.FindValue('profiles');
  if ProfilesNode = nil then
    Exit;
  if ProfilesNode.Kind <> ynkMapping then
    RaiseSourceError(ManifestPath, ProfilesNode.Line,
      Format('`%s.profiles` must be a mapping of profile names.', [Context]));
  SetLength(Result, ProfilesNode.EntryCount);
  for I := 0 to ProfilesNode.EntryCount - 1 do
  begin
    Entry := ProfilesNode.GetEntry(I);
    CheckProfileName(Entry.Key, Context + '.profiles', ManifestPath, Entry.KeyLine);
    Result[I].Name := Entry.Key;
    Result[I].Line := Entry.KeyLine;
    ParseOverlayNode(Entry.Value, Kind, Scope, Context + '.profiles.' + Entry.Key, ManifestPath,
      Result[I].Overlay);
  end;
end;

function ParseManifestText(const AText, AManifestPath, AProjectDir: string): TParsedManifest;
var
  Root, ArtifactNode, TestNode, TargetsNode: TYamlNode;
  I: Integer;
  Entry: TYamlKeyValue;
  FoundArtifactKey: string;
  ArtifactKind: TArtifactKindClass;
begin
  Result := Default(TParsedManifest);
  Result.ManifestPath := AManifestPath;
  Result.ProjectDir := ExcludeTrailingPathDelimiter(AProjectDir);
  Result.SchemaVersion := 1;

  Root := ParseYamlText(AText, AManifestPath);
  try
    if Root.Kind <> ynkMapping then
      RaiseSourceError(AManifestPath, Root.Line, 'Manifest root must be a YAML mapping.');

    ValidateAllowedKeys(Root, ManifestScopeKeys(msDocRoot), 'manifest root', AManifestPath);

    Result.SchemaVersion := ReadSchemaVersion(Root, AManifestPath);

    FoundArtifactKey := '';
    ArtifactNode := nil;
    for I := 0 to Root.EntryCount - 1 do
    begin
      Entry := Root.GetEntry(I);
      if FindArtifactKind(Entry.Key, ArtifactKind) then
      begin
        if FoundArtifactKey <> '' then
          RaiseSourceError(AManifestPath, Entry.KeyLine,
            Format('Manifest can only declare one artifact root (found both `%s` and `%s`).',
              [FoundArtifactKey, Entry.Key]));
        FoundArtifactKey := Entry.Key;
        ArtifactNode := Entry.Value;
        Result.RootLine := Entry.KeyLine;
        Result.Kind := ArtifactKind.Kind;
      end;
    end;

    if FoundArtifactKey = '' then
      RaiseSourceError(AManifestPath, Root.Line,
        'Manifest must declare `program`, `library`, or `package` as its top-level artifact key.');

    if ArtifactNode.Kind <> ynkMapping then
      RaiseSourceError(AManifestPath, Result.RootLine,
        Format('`%s` must be a YAML mapping.', [FoundArtifactKey]));

    ParseOverlayNode(ArtifactNode, Result.Kind, osRoot, FoundArtifactKey, AManifestPath, Result.Base);

    // Nested test section
    TestNode := ArtifactNode.FindValue('test');
    if TestNode <> nil then
    begin
      Result.HasTest := True;
      Result.TestLine := TestNode.Line;
      ParseOverlayNode(TestNode, Result.Kind, osTest, FoundArtifactKey + '.test', AManifestPath, Result.Test);
    end;

    // Nested targets section
    TargetsNode := ArtifactNode.FindValue('targets');
    if TargetsNode <> nil then
      ParseTargetsSection(TargetsNode, Result.Kind, osTarget, FoundArtifactKey + '.targets', AManifestPath,
        Result.Targets);

    Result.Profiles := ParseProfilesSection(ArtifactNode, Result.Kind, osProfile, FoundArtifactKey,
      AManifestPath);
  finally
    Root.Free;
  end;
end;

function LoadManifestFile(const AManifestPath: string): TParsedManifest;
var
  FullPath, ProjDir: string;
begin
  FullPath := ExpandFileName(NormalizeNativeSeparators(AManifestPath));
  ProjDir := ExcludeTrailingPathDelimiter(ExtractFileDir(FullPath));
  Result := ParseManifestText(ReadFileTextUtf8(FullPath), FullPath, ProjDir);
end;

function ParseTemplateText(const AText, ATemplatePath: string): TParsedTemplate;
var
  Root, TemplateNode, TargetsNode: TYamlNode;
  I: Integer;
begin
  Result := Default(TParsedTemplate);
  Result.TemplatePath := ATemplatePath;
  Result.SchemaVersion := 1;

  Root := ParseYamlText(AText, ATemplatePath);
  try
    if Root.Kind <> ynkMapping then
      RaiseSourceError(ATemplatePath, Root.Line, 'Template root must be a YAML mapping.');

    ValidateAllowedKeys(Root, ManifestScopeKeys(msTemplateDocRoot), 'template root', ATemplatePath);

    Result.SchemaVersion := ReadSchemaVersion(Root, ATemplatePath);

    TemplateNode := Root.Find('template');
    if TemplateNode = nil then
      RaiseSourceError(ATemplatePath, Root.Line,
        'Template file must declare `template` as its top-level mapping key.');
    for I := 0 to Root.EntryCount - 1 do
      if Root.GetEntry(I).Key = 'template' then
        Result.RootLine := Root.GetEntry(I).KeyLine;
    if TemplateNode.Kind <> ynkMapping then
      RaiseSourceError(ATemplatePath, Result.RootLine, '`template` must be a YAML mapping.');

    ParseOverlayNode(TemplateNode, mkProgram, osTemplateRoot, 'template', ATemplatePath, Result.Base);

    TargetsNode := TemplateNode.FindValue('targets');
    if TargetsNode <> nil then
      ParseTargetsSection(TargetsNode, mkProgram, osTemplateSub, 'template.targets', ATemplatePath,
        Result.Targets);

    Result.Profiles := ParseProfilesSection(TemplateNode, mkProgram, osTemplateSub, 'template',
      ATemplatePath);
  finally
    Root.Free;
  end;
end;

function LoadTemplateFile(const ATemplatePath: string): TParsedTemplate;
var
  FullPath: string;
begin
  FullPath := ExpandFileName(NormalizeNativeSeparators(Trim(ATemplatePath)));
  if not FileExists(FullPath) then
    raise ENikError.CreateFmt('Template file not found: `%s`', [FullPath]);
  Result := ParseTemplateText(ReadFileTextUtf8(FullPath), FullPath);
end;

end.
