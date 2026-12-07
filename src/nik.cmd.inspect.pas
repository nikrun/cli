unit nik.cmd.inspect;

{$mode objfpc}{$H+}

{ 'nik inspect': read-only inspection of project configuration and source code without compiling.
  Subcommands: 'nik inspect manifest', 'nik inspect schema', 'nik inspect outline', 'nik inspect unit'. }

interface

uses
  SysUtils, fpjson, Pascaline.Cli.Command, nik.cmd, nik.inspect;

type
  { What 'nik inspect manifest' reports. Empty strings stand for values that do not exist (JSON null). }
  TManifestFacts = record
    ManifestPath: string;
    ProjectDir: string;
    Kind: string;
    Name: string;
    { debug and release first, then the profiles of nik.yaml in file order, each name once. }
    Profiles: TStringArray;
    ActiveProfile: string;
    { toolchain.fpc after the overlays; '' when nik.yaml names none (a package may omit it). }
    FpcVersion: string;
    { The target the build compiles for: the installed SDK's, else toolchain.target or the host. }
    TargetTriplet: string;
    { The target nik installs SDKs for on this machine. }
    HostTriplet: string;
    { Absolute path of the entry; '' for a package or a manifest without entry. }
    EntryPath: string;
    SdkInstalled: Boolean;
    SdkId: string;
  end;

{ Finds nik.yaml (ManifestOverride or upwards from the current directory, like 'nik build'), resolves it for
  ProfileName and looks up the installed SDK the build would use. Raises ENikError for a missing or invalid
  manifest and an unknown profile; a missing SDK is a fact (SdkInstalled = False), not an error. }
function QueryManifestFacts(const ManifestOverride, ProfileName: string): TManifestFacts;

{ The JSON result of 'nik inspect manifest --json'; the caller frees it. }
function ManifestFactsToJson(const Facts: TManifestFacts): TJSONObject;

{ The human-readable summary, one line per fact. }
function FormatManifestFacts(const Facts: TManifestFacts): string;

{ The JSON result of 'nik inspect schema [--section <name>] --json'; the caller frees it. }
function ManifestSchemaToJson(const SectionFilter: string): TJSONObject;

{ The human-readable nik.yaml schema summary, optionally filtered to one section. }
function FormatManifestSchema(const SectionFilter: string): string;

{ The JSON result of 'nik inspect outline <file> --json'; the caller frees it. }
function InspectOutlineToJson(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean): TJSONObject;

{ The human-readable summary of a Pascal file's outline. }
function FormatInspectOutline(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean): string;

{ The JSON result of 'nik inspect unit <unit> --json'; the caller frees it. }
function InspectUnitToJson(const UnitRes: TInspectUnitResult; IncludeSource: Boolean): TJSONObject;

{ The human-readable summary of a resolved unit's interface, uses and optional symbols. }
function FormatInspectUnit(const UnitRes: TInspectUnitResult; IncludeSource, IncludeOutline: Boolean): string;

type
  { 'nik inspect manifest': the resolved facts of nik.yaml, as text or JSON. }
  TManifestCommand = class(TReportingCommand)
  protected
    function CreateReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik inspect schema': the nik.yaml schema keys, types, defaults and allowed values. }
  TSchemaCommand = class(TReportingCommand)
  protected
    function CreateReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik inspect outline': structural symbol and uses-clause outline of a Pascal source file. }
  TOutlineCommand = class(TReportingCommand)
  protected
    function CreateReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { 'nik inspect unit': resolve a unit name and inspect its interface source, uses and symbols. }
  TUnitCommand = class(TReportingCommand)
  protected
    function CreateReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { Parent command grouping read-only inspection subcommands (manifest, schema, outline, unit). }
  TInspectCommand = class(TCommand)
  public
    constructor Create;
  end;

implementation

uses
  nik.types, nik.term, nik.cli, nik.paths, nik.platform, nik.manifest.types, nik.manifest.kind,
  nik.manifest.schema, nik.manifest.io, nik.manifest.resolve, nik.project, nik.pkg.lock;

const
  BuiltInProfiles: array[0..1] of string = ('debug', 'release');

function ListProfiles(const Manifest: TParsedManifest): TStringArray;
var
  I, J: Integer;
  Known: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(BuiltInProfiles));
  for I := 0 to High(BuiltInProfiles) do
    Result[I] := BuiltInProfiles[I];
  for I := 0 to High(Manifest.Profiles) do
  begin
    Known := False;
    for J := 0 to High(Result) do
      if SameText(Result[J], Manifest.Profiles[I].Name) then
        Known := True;
    if not Known then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Manifest.Profiles[I].Name;
    end;
  end;
end;

{ The SDK pins of nik.lock; a broken nik.lock pins nothing here (nik build and nik pkg report it). }
function LoadPins(const ProjectDir: string): TSdkPinArray;
begin
  try
    Result := LoadLockFile(ProjectDir).Toolchain;
  except
    on ENikError do
      Result := nil;
  end;
end;

{ The installed SDK 'nik build --offline' would use; False when none fits. Never downloads anything. }
function TryFindBuildSdk(const FpcVersion, TargetSpec: string; const Pins: TSdkPinArray;
  out Sdk: TInstalledSdk): Boolean;
var
  AutoInstalled: Boolean;
begin
  Sdk := Default(TInstalledSdk);
  try
    // Without auto-install and offline the lookup only reads the installed SDKs and raises when none fits.
    Sdk := ResolveProjectSdk(FpcVersion, TargetSpec, False, True, True, False, Pins, AutoInstalled);
    Result := True;
  except
    on ENikError do
      Result := False;
  end;
end;

function QueryManifestFacts(const ManifestOverride, ProfileName: string): TManifestFacts;
var
  Parsed: TParsedManifest;
  Resolved: TResolvedManifest;
  TargetCpu, TargetOs: string;
  Sdk: TInstalledSdk;
begin
  Result := Default(TManifestFacts);
  Parsed := LoadManifestFile(FindManifestFile(ManifestOverride));
  Result.HostTriplet := GetHostTriplet;

  // First pass for the toolchain, as in 'nik build'; it also rejects an unknown profile. Unlike the build,
  // a missing entry or toolchain.fpc is reported as a fact, not as an error.
  SplitTripletSpec(ResolveEffectiveTargetSpec(Parsed, ProfileName, False), TargetCpu, TargetOs);
  Resolved := ResolveManifestConfig(Parsed, ProfileName, TargetCpu, TargetOs, False, False, False);

  Result.FpcVersion := Trim(Resolved.FpcSpec);
  if (Result.FpcVersion <> '') and
     TryFindBuildSdk(Result.FpcVersion, Resolved.TargetSpec, LoadPins(Parsed.ProjectDir), Sdk) then
  begin
    Result.SdkInstalled := True;
    Result.SdkId := Sdk.Manifest.SdkId;
    Result.TargetTriplet := LowerCase(Sdk.Manifest.TargetTriplet);
  end
  else if SameText(Resolved.TargetSpec, 'native') then
    Result.TargetTriplet := Result.HostTriplet
  else
    Result.TargetTriplet := LowerCase(Resolved.TargetSpec);

  // Second pass for the exact target, so that its 'targets' overlays apply as in the build.
  SplitTripletSpec(Result.TargetTriplet, TargetCpu, TargetOs);
  Resolved := ResolveManifestConfig(Parsed, ProfileName, TargetCpu, TargetOs, False, False, False);

  Result.ManifestPath := Resolved.ManifestPath;
  Result.ProjectDir := Resolved.ProjectDir;
  Result.Kind := ArtifactKindOf(Resolved.Kind).Name;
  Result.Name := Resolved.ProjectName;
  Result.Profiles := ListProfiles(Parsed);
  Result.ActiveProfile := Resolved.ProfileName;
  if Trim(Resolved.Entry) <> '' then
    Result.EntryPath := ResolveRelativePath(Resolved.ProjectDir, Resolved.Entry);
end;

function StringOrNull(const Value: string): TJSONData;
begin
  if Value = '' then
    Result := TJSONNull.Create
  else
    Result := TJSONString.Create(Value);
end;

function ManifestFactsToJson(const Facts: TManifestFacts): TJSONObject;
var
  Profiles: TJSONArray;
  Resolved: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('manifestPath', Facts.ManifestPath);
  Result.Add('projectDir', Facts.ProjectDir);
  Result.Add('kind', Facts.Kind);
  Result.Add('name', Facts.Name);
  Profiles := TJSONArray.Create;
  for I := 0 to High(Facts.Profiles) do
    Profiles.Add(Facts.Profiles[I]);
  Result.Add('profiles', Profiles);
  Result.Add('activeProfile', Facts.ActiveProfile);

  Resolved := TJSONObject.Create;
  Resolved.Add('fpcVersion', StringOrNull(Facts.FpcVersion));
  Resolved.Add('targetTriplet', Facts.TargetTriplet);
  Resolved.Add('hostTriplet', Facts.HostTriplet);
  Resolved.Add('entryPath', StringOrNull(Facts.EntryPath));
  Resolved.Add('sdkInstalled', Facts.SdkInstalled);
  Resolved.Add('sdkId', StringOrNull(Facts.SdkId));
  Result.Add('resolved', Resolved);
end;

function ValueOr(const Value, Missing: string): string;
begin
  if Value = '' then
    Result := Missing
  else
    Result := Value;
end;

function FormatManifestFacts(const Facts: TManifestFacts): string;
var
  Profiles: string;
  I: Integer;
begin
  Profiles := '';
  for I := 0 to High(Facts.Profiles) do
  begin
    if I > 0 then
      Profiles := Profiles + ', ';
    Profiles := Profiles + Facts.Profiles[I];
  end;
  Result := Facts.Name + ' (' + Facts.Kind + ')' + LineEnding +
    '  Manifest : ' + Facts.ManifestPath + LineEnding +
    '  Profile  : ' + Facts.ActiveProfile + ' (available: ' + Profiles + ')' + LineEnding +
    '  FPC      : ' + ValueOr(Facts.FpcVersion, 'not set (toolchain.fpc)') + LineEnding +
    '  Target   : ' + Facts.TargetTriplet + ' (host ' + Facts.HostTriplet + ')' + LineEnding +
    '  Entry    : ' + ValueOr(Facts.EntryPath, 'none') + LineEnding +
    '  SDK      : ' + ValueOr(Facts.SdkId, 'not installed');
end;

type
  { What 'nik inspect manifest' reports: the facts of the project. }
  TManifestReporter = class(TReporter)
  public
    procedure Queried(const Facts: TManifestFacts); virtual; abstract;
  end;

  TManifestTextReporter = class(TManifestReporter)
  public
    procedure Queried(const Facts: TManifestFacts); override;
  end;

  { --json: errors are a JSON object on stdout as well, like those of the other commands. }
  TManifestJsonReporter = class(TManifestReporter)
  public
    function IsJson: Boolean; override;
    procedure Queried(const Facts: TManifestFacts); override;
  end;

procedure TManifestTextReporter.Queried(const Facts: TManifestFacts);
begin
  Context.WriteLine(FormatManifestFacts(Facts));
end;

function TManifestJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TManifestJsonReporter.Queried(const Facts: TManifestFacts);
var
  Root: TJSONObject;
begin
  Root := ManifestFactsToJson(Facts);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TManifestCommand }

constructor TManifestCommand.Create;
var
  Flag: TFlagSpec;
begin
  inherited Create('manifest', 'Show the resolved project settings of nik.yaml');
  Description := 'Reads and resolves `nik.yaml` like `nik build` and shows the result: kind and name, ' +
    'the profiles, and for the chosen profile the Free Pascal version, target, entry and whether its SDK is ' +
    'installed. It never compiles and never downloads or installs an SDK, so editors such as Nikrun for ' +
    'VS Code can ask it at any time.';
  Examples :=
    '```'#10 +
    'nik inspect manifest'#10 +
    'nik inspect manifest --json'#10 +
    'nik inspect manifest --json --profile release --manifest ../app'#10 +
    '```';
  Flag := StringFlag('profile', 'p', 'name', 'Resolve nik.yaml with the named profile');
  Flag.Default := 'debug';
  AddFlag(Flag);
  AddFlag(ManifestFlag);
  AddFlag(JsonFlag);
end;

function TManifestCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) then
    Result := TManifestJsonReporter.Create
  else
    Result := TManifestTextReporter.Create;
end;

function TManifestCommand.Execute(Context: TCommandContext): Integer;
begin
  (Reporter as TManifestReporter).Queried(
    QueryManifestFacts(Context.FlagString('manifest'), Context.FlagString('profile')));
  Result := 0;
end;

{ TSchemaCommand & helpers }

type
  TSchemaSectionEntry = record
    Name: string;
    Description: string;
    FieldPrefix: string;
    UseScope: Boolean;
    Scope: TManifestScope;
    CheckPackageAllowed: Boolean;
  end;
  TSchemaSectionEntryArray = array of TSchemaSectionEntry;

function SchemaSections: TSchemaSectionEntryArray;

  procedure AddSection(const Name, Description, FieldPrefix: string; UseScope: Boolean;
    Scope: TManifestScope; CheckPackageAllowed: Boolean);
  var
    N: Integer;
  begin
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N].Name := Name;
    Result[N].Description := Description;
    Result[N].FieldPrefix := FieldPrefix;
    Result[N].UseScope := UseScope;
    Result[N].Scope := Scope;
    Result[N].CheckPackageAllowed := CheckPackageAllowed;
  end;

begin
  Result := nil;
  AddSection('root', 'Top-level keys of nik.yaml (choose one of program, library, or package)',
    'root', True, msDocRoot, False);
  AddSection('artifact', 'Metadata and sections below program, library, or package',
    'artifact', True, msArtifact, True);
  AddSection('toolchain', 'Free Pascal SDK version and target triplet selection',
    'toolchain', True, msToolchain, False);
  AddSection('build', 'Compiler dialect, search paths, defines, checks, warnings and optimization',
    'build', True, msBuild, False);
  AddSection('warnings', 'Compiler warning, hint, note and message suppression settings (build.warnings)',
    'warnings', True, msWarnings, False);
  AddSection('dependencies', 'Mapping keys below dependencies.<alias> (paths, URLs, constraints)',
    'dependencies', True, msDependency, False);
  AddSection('test', 'Test build overlay (test.*); tests are auto-discovered',
    'test', True, msTest, False);
  AddSection('targets', 'Platform selectors below targets.<selector>',
    'targets', True, msTargets, False);
  AddSection('profiles', 'Built-in profiles below profiles.<name> (custom names are also allowed)',
    'profiles', False, msDocRoot, False);
  AddSection('overlay', 'Keys allowed inside targets.<selector> and profiles.<name>',
    'overlay', True, msSubOverlay, True);
  AddSection('windows', 'Windows icon, version properties and application manifest (windows.*)',
    'windows', True, msWindows, False);
  AddSection('windows.info', 'Windows VERSIONINFO string properties (windows.info.*)',
    'windows.info', True, msWindowsInfo, False);
  AddSection('windows.manifest', 'Embedded Windows application manifest settings (windows.manifest.*)',
    'windows.manifest', True, msWindowsManifest, False);
end;

function SelectSchemaSections(const SectionFilter: string): TSchemaSectionEntryArray;
var
  All: TSchemaSectionEntryArray;
  Wanted, ValidNames: string;
  I: Integer;
begin
  All := SchemaSections;
  Wanted := Trim(SectionFilter);
  if Wanted = '' then
    Exit(All);

  ValidNames := '';
  for I := 0 to High(All) do
  begin
    if I > 0 then
      ValidNames := ValidNames + ', ';
    ValidNames := ValidNames + All[I].Name;
    if SameText(All[I].Name, Wanted) then
    begin
      Result := nil;
      SetLength(Result, 1);
      Result[0] := All[I];
      Exit;
    end;
  end;

  raise ENikError.CreateFmt('Unknown schema section ''%s'' (available: %s).', [Wanted, ValidNames]);
end;

function KeysForSchemaSection(const Section: TSchemaSectionEntry): TManifestKeySpecArray;
begin
  if Section.UseScope then
    Result := ManifestScopeKeySpecs(Section.Scope)
  else
    Result := ManifestBuiltInProfileSpecs;
end;

function ManifestSchemaToJson(const SectionFilter: string): TJSONObject;
var
  Selected: TSchemaSectionEntryArray;
  SectionsArr, KeysArr, ValuesArr, DisallowedArr: TJSONArray;
  SecObj, KeyObj, ValObj: TJSONObject;
  Keys: TManifestKeySpecArray;
  Enums: TManifestEnumSpecArray;
  I, J, K: Integer;
  FieldPath: string;
begin
  Selected := SelectSchemaSections(SectionFilter);
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    SectionsArr := TJSONArray.Create;
    for I := 0 to High(Selected) do
    begin
      SecObj := TJSONObject.Create;
      SecObj.Add('name', Selected[I].Name);
      SecObj.Add('description', Selected[I].Description);
      KeysArr := TJSONArray.Create;
      Keys := KeysForSchemaSection(Selected[I]);
      for J := 0 to High(Keys) do
      begin
        KeyObj := TJSONObject.Create;
        KeyObj.Add('name', Keys[J].Name);
        KeyObj.Add('kind', ManifestValueKindName(Keys[J].ValueKind));
        KeyObj.Add('type', Keys[J].TypeLabel);
        KeyObj.Add('summary', Keys[J].Summary);
        if Keys[J].DefaultLabel <> '' then
          KeyObj.Add('default', Keys[J].DefaultLabel);
        if Keys[J].FpcFlagLabel <> '' then
          KeyObj.Add('fpcFlag', Keys[J].FpcFlagLabel);
        if Keys[J].DetailsMarkdown <> '' then
          KeyObj.Add('details', Keys[J].DetailsMarkdown);
        if Selected[I].CheckPackageAllowed and (not TPackageKind.AllowsKey(Keys[J].Name)) then
        begin
          DisallowedArr := TJSONArray.Create;
          DisallowedArr.Add(TPackageKind.Name);
          KeyObj.Add('disallowedOn', DisallowedArr);
        end;

        FieldPath := Selected[I].FieldPrefix + '.' + Keys[J].Name;
        if IsAdditiveManifestListField(FieldPath) then
          KeyObj.Add('additive', True);

        Enums := ManifestFieldEnumSpecs(FieldPath, False);
        if Length(Enums) > 0 then
        begin
          ValuesArr := TJSONArray.Create;
          for K := 0 to High(Enums) do
          begin
            ValObj := TJSONObject.Create;
            ValObj.Add('value', Enums[K].Value);
            ValObj.Add('detail', Enums[K].Detail);
            ValObj.Add('description', Enums[K].Documentation);
            ValuesArr.Add(ValObj);
          end;
          KeyObj.Add('values', ValuesArr);
        end;
        KeysArr.Add(KeyObj);
      end;
      SecObj.Add('keys', KeysArr);
      SectionsArr.Add(SecObj);
    end;
    Result.Add('sections', SectionsArr);
  except
    Result.Free;
    raise;
  end;
end;

function FormatManifestSchema(const SectionFilter: string): string;
var
  Selected: TSchemaSectionEntryArray;
  Keys: TManifestKeySpecArray;
  Enums: TManifestEnumSpecArray;
  I, J, K, MaxNameLen: Integer;
  FieldPath, Meta, EnumLine, Output: string;
begin
  Selected := SelectSchemaSections(SectionFilter);
  Output := '';
  for I := 0 to High(Selected) do
  begin
    if I > 0 then
      Output := Output + LineEnding + LineEnding;
    Output := Output + '[' + Selected[I].Name + '] -- ' + Selected[I].Description;
    Keys := KeysForSchemaSection(Selected[I]);
    MaxNameLen := 0;
    for J := 0 to High(Keys) do
      if Length(Keys[J].Name) > MaxNameLen then
        MaxNameLen := Length(Keys[J].Name);

    for J := 0 to High(Keys) do
    begin
      Meta := Keys[J].TypeLabel;
      if Keys[J].DefaultLabel <> '' then
        Meta := Meta + ', default: ' + Keys[J].DefaultLabel;
      if Keys[J].FpcFlagLabel <> '' then
        Meta := Meta + ', flag: ' + Keys[J].FpcFlagLabel;
      FieldPath := Selected[I].FieldPrefix + '.' + Keys[J].Name;
      if IsAdditiveManifestListField(FieldPath) then
        Meta := Meta + ', additive';
      if Selected[I].CheckPackageAllowed and (not TPackageKind.AllowsKey(Keys[J].Name)) then
        Meta := Meta + ', not on package';

      Output := Output + LineEnding + '  ' + Keys[J].Name +
        StringOfChar(' ', MaxNameLen - Length(Keys[J].Name) + 2) +
        Meta + ' -- ' + Keys[J].Summary;

      Enums := ManifestFieldEnumSpecs(FieldPath, False);
      if Length(Enums) > 0 then
      begin
        EnumLine := '';
        for K := 0 to High(Enums) do
        begin
          if K > 0 then
            EnumLine := EnumLine + ', ';
          EnumLine := EnumLine + Enums[K].Value;
        end;
        Output := Output + LineEnding + '  ' + StringOfChar(' ', MaxNameLen + 2) +
          'values: ' + EnumLine;
      end;
    end;
  end;
  Result := Output;
end;

type
  { What 'nik inspect schema' reports. }
  TSchemaReporter = class(TReporter)
  public
    procedure Queried(const SectionFilter: string); virtual; abstract;
  end;

  TSchemaTextReporter = class(TSchemaReporter)
  public
    procedure Queried(const SectionFilter: string); override;
  end;

  TSchemaJsonReporter = class(TSchemaReporter)
  public
    function IsJson: Boolean; override;
    procedure Queried(const SectionFilter: string); override;
  end;

procedure TSchemaTextReporter.Queried(const SectionFilter: string);
begin
  Context.WriteLine(FormatManifestSchema(SectionFilter));
end;

function TSchemaJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSchemaJsonReporter.Queried(const SectionFilter: string);
var
  Root: TJSONObject;
begin
  Root := ManifestSchemaToJson(SectionFilter);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TSchemaCommand }

constructor TSchemaCommand.Create;
begin
  inherited Create('schema', 'Show the nik.yaml manifest schema, keys, defaults and allowed values');
  Description := 'Prints the declarative nik.yaml schema directly from nik''s manifest table, optionally ' +
    'filtered to a single section. Never reads project files, compiles, or accesses the network.';
  Examples :=
    '```'#10 +
    'nik inspect schema'#10 +
    'nik inspect schema --section build'#10 +
    'nik inspect schema --section build --json'#10 +
    'nik inspect schema --json'#10 +
    '```';
  AddFlag(StringFlag('section', 's', 'name',
    'Show only the named schema section (e.g. build, windows, dependencies)'));
  AddFlag(JsonFlag);
end;

function TSchemaCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) then
    Result := TSchemaJsonReporter.Create
  else
    Result := TSchemaTextReporter.Create;
end;

function TSchemaCommand.Execute(Context: TCommandContext): Integer;
begin
  (Reporter as TSchemaReporter).Queried(Context.FlagString('section'));
  Result := 0;
end;

{ Inspect outline formatting & reporting }

function PosObj(Line, Col: Integer): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('line', Line);
  Result.Add('column', Col);
end;

function SymbolsToJsonArray(const Symbols: TInspectSymbolArray): TJSONArray;
var
  SymObj, RangeObj: TJSONObject;
  ChildrenArr: TJSONArray;
  NodeChildren: array of TJSONArray;
  I, ParentIdx: Integer;
begin
  Result := TJSONArray.Create;
  SetLength(NodeChildren, Length(Symbols));
  for I := 0 to High(Symbols) do
  begin
    SymObj := TJSONObject.Create;
    SymObj.Add('name', Symbols[I].Name);
    SymObj.Add('kind', Symbols[I].Kind);
    SymObj.Add('detail', StringOrNull(Symbols[I].Detail));
    SymObj.Add('section', StringOrNull(Symbols[I].Section));

    RangeObj := TJSONObject.Create;
    RangeObj.Add('start', PosObj(Symbols[I].StartLine, Symbols[I].StartColumn));
    RangeObj.Add('end', PosObj(Symbols[I].EndLine, Symbols[I].EndColumn));
    SymObj.Add('range', RangeObj);
    SymObj.Add('selection', PosObj(Symbols[I].SelectionLine, Symbols[I].SelectionColumn));

    ChildrenArr := TJSONArray.Create;
    SymObj.Add('children', ChildrenArr);
    NodeChildren[I] := ChildrenArr;

    ParentIdx := Symbols[I].ParentIndex;
    if (ParentIdx >= 0) and (ParentIdx < I) then
      NodeChildren[ParentIdx].Add(SymObj)
    else
      Result.Add(SymObj);
  end;
end;

function InspectOutlineToJson(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean): TJSONObject;
var
  UsesObj: TJSONObject;
  IfaceArr, ImplArr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    Result.Add('file', Outline.FilePath);
    Result.Add('moduleKind', Outline.ModuleKind);
    Result.Add('moduleName', Outline.ModuleName);
    Result.Add('manifestPath', StringOrNull(Outline.ManifestPath));
    Result.Add('profile', StringOrNull(Outline.Profile));
    Result.Add('interfaceOnly', InterfaceOnly);
    Result.Add('workspaceReady', Outline.WorkspaceReady);

    UsesObj := TJSONObject.Create;
    IfaceArr := TJSONArray.Create;
    for I := 0 to High(Outline.InterfaceUses) do
      IfaceArr.Add(Outline.InterfaceUses[I]);
    ImplArr := TJSONArray.Create;
    for I := 0 to High(Outline.ImplementationUses) do
      ImplArr.Add(Outline.ImplementationUses[I]);
    UsesObj.Add('interface', IfaceArr);
    UsesObj.Add('implementation', ImplArr);
    Result.Add('uses', UsesObj);

    Result.Add('symbols', SymbolsToJsonArray(Outline.Symbols));
  except
    Result.Free;
    raise;
  end;
end;

function JoinCommaStrings(const Items: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Items) do
  begin
    if I > 0 then
      Result := Result + ', ';
    Result := Result + Items[I];
  end;
end;

function AppendFormattedSymbols(const PrefixText: string; const Symbols: TInspectSymbolArray;
  const EmptyLabel: string): string;
var
  Line, DetailPart, SecPart: string;
  Depths: array of Integer;
  I, ParentIdx, Depth: Integer;
begin
  Result := PrefixText;
  if Length(Symbols) = 0 then
  begin
    Result := Result + LineEnding + EmptyLabel;
    Exit;
  end;

  SetLength(Depths, Length(Symbols));
  for I := 0 to High(Symbols) do
  begin
    ParentIdx := Symbols[I].ParentIndex;
    if (ParentIdx >= 0) and (ParentIdx < I) then
      Depth := Depths[ParentIdx] + 1
    else
      Depth := 0;
    Depths[I] := Depth;

    if Symbols[I].Section <> '' then
      SecPart := '[' + Symbols[I].Section + '] '
    else
      SecPart := '';

    if Symbols[I].Detail <> '' then
      DetailPart := ' : ' + Symbols[I].Detail
    else
      DetailPart := '';

    Line := StringOfChar(' ', (Depth + 1) * 2) + SecPart +
      Symbols[I].Kind + ' ' + Symbols[I].Name + DetailPart +
      Format('  (L%d-%d)', [Symbols[I].StartLine, Symbols[I].EndLine]);
    Result := Result + LineEnding + Line;
  end;
end;

function FormatInspectOutline(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean): string;
var
  Header: string;
begin
  Header := Outline.ModuleKind + ' ' + Outline.ModuleName + ' (' + Outline.FilePath + ')';
  if InterfaceOnly then
    Header := Header + ' [interface only]';

  Result := Header;
  if Outline.ManifestPath <> '' then
    Result := Result + LineEnding + 'Manifest: ' + Outline.ManifestPath + ' (profile ' + Outline.Profile + ')'
  else
    Result := Result + LineEnding + 'Manifest: none (standalone)';

  if Length(Outline.InterfaceUses) > 0 then
    Result := Result + LineEnding + 'Uses (interface): ' + JoinCommaStrings(Outline.InterfaceUses);
  if (not InterfaceOnly) and (Length(Outline.ImplementationUses) > 0) then
    Result := Result + LineEnding + 'Uses (implementation): ' + JoinCommaStrings(Outline.ImplementationUses);

  Result := AppendFormattedSymbols(Result, Outline.Symbols, '(no symbols)');
end;

type
  { What 'nik inspect outline' reports. }
  TOutlineReporter = class(TReporter)
  public
    procedure Queried(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean); virtual; abstract;
  end;

  TOutlineTextReporter = class(TOutlineReporter)
  public
    procedure Queried(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean); override;
  end;

  TOutlineJsonReporter = class(TOutlineReporter)
  public
    function IsJson: Boolean; override;
    procedure Queried(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean); override;
  end;

procedure TOutlineTextReporter.Queried(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean);
begin
  Context.WriteLine(FormatInspectOutline(Outline, InterfaceOnly));
end;

function TOutlineJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TOutlineJsonReporter.Queried(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean);
var
  Root: TJSONObject;
begin
  Root := InspectOutlineToJson(Outline, InterfaceOnly);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TOutlineCommand }

constructor TOutlineCommand.Create;
var
  Flag: TFlagSpec;
begin
  inherited Create('outline', 'Show symbols, sections and uses clauses of a Pascal source file');
  Description := 'Parses a Pascal source file using CodeTools and nik.yaml defines without compiling, ' +
    'and prints its uses clauses and hierarchical symbols with 1-based line ranges.';
  Examples :=
    '```'#10 +
    'nik inspect outline src/app.pas'#10 +
    'nik inspect outline src/app.pas --interface-only --json'#10 +
    'nik inspect outline src/app.pas --profile release --manifest ../nik.yaml'#10 +
    '```';
  AddArgument('file', 'Pascal source file to inspect (.pas, .pp, .dpr, .lpr, .inc)', True, False);
  AddFlag(BoolFlag('interface-only', #0, 'Include only the unit interface section and interface uses'));
  Flag := StringFlag('profile', 'p', 'name', 'Resolve nik.yaml with the named profile');
  Flag.Default := 'debug';
  AddFlag(Flag);
  AddFlag(ManifestFlag);
  AddFlag(BoolFlag('test', #0, 'Include the test overlay when resolving nik.yaml'));
  AddFlag(JsonFlag);
end;

function TOutlineCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) then
    Result := TOutlineJsonReporter.Create
  else
    Result := TOutlineTextReporter.Create;
end;

function TOutlineCommand.Execute(Context: TCommandContext): Integer;
var
  InterfaceOnly: Boolean;
  Outline: TInspectOutlineResult;
begin
  InterfaceOnly := Context.FlagBool('interface-only');
  Outline := InspectFileOutline(
    Context.Args[0],
    Context.FlagString('manifest'),
    Context.FlagString('profile'),
    Context.FlagBool('test'),
    InterfaceOnly
  );
  (Reporter as TOutlineReporter).Queried(Outline, InterfaceOnly);
  Result := 0;
end;

{ Inspect unit formatting & reporting }

function InspectUnitToJson(const UnitRes: TInspectUnitResult; IncludeSource: Boolean): TJSONObject;
var
  UsesArr: TJSONArray;
  IfaceObj: TJSONObject;
  I: Integer;
begin
  Result := TJSONObject.Create;
  try
    Result.Add('success', True);
    Result.Add('schemaVersion', 1);
    Result.Add('unit', UnitRes.UnitName);
    Result.Add('origin', UnitRes.Origin);
    Result.Add('packageName', StringOrNull(UnitRes.PackageName));
    Result.Add('file', UnitRes.FilePath);
    Result.Add('manifestPath', StringOrNull(UnitRes.ManifestPath));
    Result.Add('profile', StringOrNull(UnitRes.Profile));

    UsesArr := TJSONArray.Create;
    for I := 0 to High(UnitRes.UsesUnits) do
      UsesArr.Add(UnitRes.UsesUnits[I]);
    Result.Add('uses', UsesArr);

    IfaceObj := TJSONObject.Create;
    IfaceObj.Add('startLine', UnitRes.InterfaceStartLine);
    IfaceObj.Add('endLine', UnitRes.InterfaceEndLine);
    if IncludeSource then
      IfaceObj.Add('source', StringOrNull(UnitRes.InterfaceSource))
    else
      IfaceObj.Add('source', TJSONNull.Create);
    Result.Add('interface', IfaceObj);

    Result.Add('symbols', SymbolsToJsonArray(UnitRes.Symbols));
  except
    Result.Free;
    raise;
  end;
end;

function FormatInspectUnit(const UnitRes: TInspectUnitResult; IncludeSource, IncludeOutline: Boolean): string;
var
  OriginLabel: string;
begin
  OriginLabel := UnitRes.Origin;
  if UnitRes.PackageName <> '' then
    OriginLabel := OriginLabel + ': ' + UnitRes.PackageName;

  Result := 'unit ' + UnitRes.UnitName + ' [' + OriginLabel + '] (' + UnitRes.FilePath + ')';
  if UnitRes.ManifestPath <> '' then
    Result := Result + LineEnding + 'Manifest: ' + UnitRes.ManifestPath + ' (profile ' + UnitRes.Profile + ')'
  else
    Result := Result + LineEnding + 'Manifest: none (standalone)';

  if Length(UnitRes.UsesUnits) > 0 then
    Result := Result + LineEnding + 'Uses: ' + JoinCommaStrings(UnitRes.UsesUnits);

  if UnitRes.InterfaceStartLine > 0 then
    Result := Result + LineEnding +
      Format('Interface: L%d-%d', [UnitRes.InterfaceStartLine, UnitRes.InterfaceEndLine]);

  if IncludeOutline then
    Result := AppendFormattedSymbols(Result, UnitRes.Symbols, '  (no interface symbols)');

  if IncludeSource and (UnitRes.InterfaceSource <> '') then
    Result := Result + LineEnding + LineEnding + UnitRes.InterfaceSource;
end;

type
  { What 'nik inspect unit' reports. }
  TUnitReporter = class(TReporter)
  public
    procedure Queried(const UnitRes: TInspectUnitResult; IncludeSource, IncludeOutline: Boolean); virtual; abstract;
  end;

  TUnitTextReporter = class(TUnitReporter)
  public
    procedure Queried(const UnitRes: TInspectUnitResult; IncludeSource, IncludeOutline: Boolean); override;
  end;

  TUnitJsonReporter = class(TUnitReporter)
  public
    function IsJson: Boolean; override;
    procedure Queried(const UnitRes: TInspectUnitResult; IncludeSource, IncludeOutline: Boolean); override;
  end;

procedure TUnitTextReporter.Queried(const UnitRes: TInspectUnitResult; IncludeSource, IncludeOutline: Boolean);
begin
  Context.WriteLine(FormatInspectUnit(UnitRes, IncludeSource, IncludeOutline));
end;

function TUnitJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

{$push}{$warn 5024 off}
procedure TUnitJsonReporter.Queried(const UnitRes: TInspectUnitResult; IncludeSource, IncludeOutline: Boolean);
var
  Root: TJSONObject;
begin
  Root := InspectUnitToJson(UnitRes, IncludeSource);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;
{$pop}

{ TUnitCommand }

constructor TUnitCommand.Create;
var
  Flag: TFlagSpec;
begin
  inherited Create('unit', 'Resolve a Pascal unit and inspect its interface source, uses and symbols');
  Description := 'Resolves a unit name across project unitPaths, dependencies and the pinned Free Pascal SDK ' +
    '(source/rtl and source/packages) without compiling, and prints its interface section, uses clause and ' +
    'optional symbol outline.';
  Examples :=
    '```'#10 +
    'nik inspect unit SysUtils --json'#10 +
    'nik inspect unit fpjson --no-source --outline --json'#10 +
    'nik inspect unit nik.pkg.semver --no-source'#10 +
    '```';
  AddArgument('unit', 'Pascal unit name (e.g. SysUtils, fpjson, nik.pkg.semver)', True, False);
  AddFlag(BoolFlag('outline', #0, 'Include parsed interface symbols in the output'));
  AddFlag(BoolFlag('no-source', #0, 'Omit the interface source code and return metadata only'));
  Flag := StringFlag('profile', 'p', 'name', 'Resolve nik.yaml with the named profile');
  Flag.Default := 'debug';
  AddFlag(Flag);
  AddFlag(ManifestFlag);
  AddFlag(BoolFlag('test', #0, 'Include test unitPaths and test dependencies when resolving'));
  AddFlag(JsonFlag);
end;

function TUnitCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) then
    Result := TUnitJsonReporter.Create
  else
    Result := TUnitTextReporter.Create;
end;

function TUnitCommand.Execute(Context: TCommandContext): Integer;
var
  IncludeSource, IncludeOutline: Boolean;
  UnitRes: TInspectUnitResult;
begin
  IncludeSource := not Context.FlagBool('no-source');
  IncludeOutline := Context.FlagBool('outline');
  UnitRes := InspectUnit(
    Context.Args[0],
    Context.FlagString('manifest'),
    Context.FlagString('profile'),
    Context.FlagBool('test'),
    IncludeSource,
    IncludeOutline
  );
  (Reporter as TUnitReporter).Queried(UnitRes, IncludeSource, IncludeOutline);
  Result := 0;
end;

{ TInspectCommand }

constructor TInspectCommand.Create;
begin
  inherited Create('inspect', 'Inspect project configuration and source code without compiling');
  Group := 'Project commands';
  Description := 'Read-only inspection of `nik.yaml` and project sources for editors, scripts and AI agents. ' +
    'Never compiles and never downloads or installs an SDK.';
  Examples :=
    '```'#10 +
    'nik inspect manifest'#10 +
    'nik inspect manifest --json'#10 +
    'nik inspect manifest --json --profile release --manifest ../app'#10 +
    'nik inspect schema'#10 +
    'nik inspect schema --section build --json'#10 +
    'nik inspect outline src/app.pas --interface-only --json'#10 +
    'nik inspect unit SysUtils --no-source --outline --json'#10 +
    '```';
  AddCommand(TManifestCommand.Create);
  AddCommand(TSchemaCommand.Create);
  AddCommand(TOutlineCommand.Create);
  AddCommand(TUnitCommand.Create);
end;

end.
