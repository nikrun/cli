unit nik.cmd.inspect;

{$mode objfpc}{$H+}

{ 'nik inspect': read-only inspection of project configuration and source code without compiling.
  Subcommands: 'nik inspect manifest', 'nik inspect schema', 'nik inspect outline', 'nik inspect unit',
  'nik inspect symbol'. }

interface

uses
  SysUtils, fpjson, Pascaline.Cli.Command, nik.cmd, nik.inspect;

type
  { What 'nik inspect manifest' reports. Empty strings stand for values that do not exist (JSON null). }
  TManifestFacts = nik.inspect.TManifestFacts;
  TManifestEntry = nik.inspect.TManifestEntry;
  TManifestEntryArray = nik.inspect.TManifestEntryArray;
  TRecursiveManifestResult = nik.inspect.TRecursiveManifestResult;

{ Finds nik.yaml (ManifestOverride or upwards from the current directory, like 'nik build'), resolves it for
  ProfileName and looks up the installed SDK the build would use. Raises ENikError for a missing or invalid
  manifest and an unknown profile; a missing SDK is a fact (SdkInstalled = False), not an error. }
function QueryManifestFacts(const ManifestOverride, ProfileName: string): TManifestFacts;

{ The JSON result of 'nik inspect manifest --json'; the caller frees it. }
function ManifestFactsToJson(const Facts: TManifestFacts): TJSONObject;

{ The human-readable summary, one line per fact. }
function FormatManifestFacts(const Facts: TManifestFacts): string;

{ Discovers and inspects all nik.yaml/nik.yml manifests under RootDir (skipping .nik, .git, node_modules). }
function QueryManifestFactsRecursive(const RootDir, ProfileName: string): TRecursiveManifestResult;

{ The JSON result of 'nik inspect manifest --recursive --json'; the caller frees it. }
function RecursiveManifestResultToJson(const Res: TRecursiveManifestResult): TJSONObject;

{ The human-readable summary of a recursive manifest scan. }
function FormatRecursiveManifestFacts(const Res: TRecursiveManifestResult): string;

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

{ The JSON result of 'nik inspect symbol <query> --json'; the caller frees it. }
function InspectSymbolToJson(const SymRes: TInspectSymbolResult): TJSONObject;

{ The human-readable summary of matched symbols with signatures and PasDoc comments. }
function FormatInspectSymbol(const SymRes: TInspectSymbolResult): string;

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

  { 'nik inspect symbol': search symbols with signatures and PasDoc documentation. }
  TSymbolCommand = class(TReportingCommand)
  protected
    function CreateReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { Parent command grouping read-only inspection subcommands (manifest, schema, outline, unit, symbol). }
  TInspectCommand = class(TCommand)
  public
    constructor Create;
  end;

implementation

uses
  nik.types, nik.term, nik.cli, nik.paths, nik.platform, nik.manifest.types, nik.manifest.kind,
  nik.manifest.schema, nik.manifest.jsonschema, nik.manifest.io, nik.manifest.resolve, nik.project, nik.pkg.lock;

function QueryManifestFacts(const ManifestOverride, ProfileName: string): TManifestFacts;
begin
  Result := nik.inspect.QueryManifestFacts(ManifestOverride, ProfileName);
end;

function ManifestFactsToJson(const Facts: TManifestFacts): TJSONObject;
begin
  Result := nik.inspect.ManifestFactsToJson(Facts);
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

function QueryManifestFactsRecursive(const RootDir, ProfileName: string): TRecursiveManifestResult;
begin
  Result := nik.inspect.QueryManifestFactsRecursive(RootDir, ProfileName);
end;

function RecursiveManifestResultToJson(const Res: TRecursiveManifestResult): TJSONObject;
begin
  Result := nik.inspect.RecursiveManifestResultToJson(Res);
end;

function RelativeProjectDir(const RootDir, ProjectDir: string): string;
var
  RootPrefix: string;
begin
  RootPrefix := IncludeTrailingPathDelimiter(RootDir);
  {$IFDEF WINDOWS}
  if SameText(ProjectDir, RootDir) then
    Exit('.');
  if SameText(Copy(ProjectDir, 1, Length(RootPrefix)), RootPrefix) then
    Exit(NormalizeForwardSlashes(Copy(ProjectDir, Length(RootPrefix) + 1, MaxInt)));
  {$ELSE}
  if ProjectDir = RootDir then
    Exit('.');
  if Copy(ProjectDir, 1, Length(RootPrefix)) = RootPrefix then
    Exit(NormalizeForwardSlashes(Copy(ProjectDir, Length(RootPrefix) + 1, MaxInt)));
  {$ENDIF}
  Result := NormalizeForwardSlashes(ProjectDir);
end;

function FormatRecursiveManifestFacts(const Res: TRecursiveManifestResult): string;
var
  I: Integer;
  Entry: TManifestEntry;
  RelDir, SdkState, Line: string;
begin
  if Length(Res.Manifests) = 0 then
    Exit('No nik.yaml manifests found under ' + Res.RootDir + '.');
  Result := '';
  for I := 0 to High(Res.Manifests) do
  begin
    Entry := Res.Manifests[I];
    RelDir := RelativeProjectDir(Res.RootDir, Entry.ProjectDir);
    if Entry.Success then
    begin
      if Entry.Facts.SdkInstalled then
        SdkState := Entry.Facts.SdkId
      else
        SdkState := 'not installed';
      Line := Entry.Facts.Name + ' (' + Entry.Facts.Kind + ')  ' + RelDir +
        '  fpc=' + ValueOr(Entry.Facts.FpcVersion, 'none') +
        '  profile=' + Entry.Facts.ActiveProfile +
        '  sdk=' + SdkState;
    end
    else
      Line := RelDir + '  error: ' + Entry.ErrorMessage;
    if I > 0 then
      Result := Result + LineEnding;
    Result := Result + Line;
  end;
end;

type
  { What 'nik inspect manifest' reports: the facts of the project. }
  TManifestReporter = class(TReporter)
  public
    procedure Queried(const Facts: TManifestFacts); virtual; abstract;
    procedure QueriedRecursive(const Res: TRecursiveManifestResult); virtual; abstract;
  end;

  TManifestTextReporter = class(TManifestReporter)
  public
    procedure Queried(const Facts: TManifestFacts); override;
    procedure QueriedRecursive(const Res: TRecursiveManifestResult); override;
  end;

  { --json: errors are a JSON object on stdout as well, like those of the other commands. }
  TManifestJsonReporter = class(TManifestReporter)
  public
    function IsJson: Boolean; override;
    procedure Queried(const Facts: TManifestFacts); override;
    procedure QueriedRecursive(const Res: TRecursiveManifestResult); override;
  end;

procedure TManifestTextReporter.Queried(const Facts: TManifestFacts);
begin
  Context.WriteLine(FormatManifestFacts(Facts));
end;

procedure TManifestTextReporter.QueriedRecursive(const Res: TRecursiveManifestResult);
begin
  Context.WriteLine(FormatRecursiveManifestFacts(Res));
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

procedure TManifestJsonReporter.QueriedRecursive(const Res: TRecursiveManifestResult);
var
  Root: TJSONObject;
begin
  Root := RecursiveManifestResultToJson(Res);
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
  AddFlag(BoolFlag('recursive', 'r', 'Find and inspect all nik.yaml manifests under a directory'));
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
var
  TargetDir: string;
begin
  if Context.FlagBool('recursive') then
  begin
    TargetDir := Trim(Context.FlagString('manifest'));
    if TargetDir = '' then
      TargetDir := GetCurrentDir;
    (Reporter as TManifestReporter).QueriedRecursive(
      QueryManifestFactsRecursive(TargetDir, Context.FlagString('profile')));
  end
  else
    (Reporter as TManifestReporter).Queried(
      QueryManifestFacts(Context.FlagString('manifest'), Context.FlagString('profile')));
  Result := 0;
end;

{ TSchemaCommand & helpers }

function ManifestSchemaToJson(const SectionFilter: string): TJSONObject;
begin
  Result := nik.inspect.ManifestSchemaToJson(SectionFilter);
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

  TSchemaJsonSchemaReporter = class(TSchemaReporter)
  public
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

procedure TSchemaJsonSchemaReporter.Queried(const SectionFilter: string);
var
  Root: TJSONObject;
begin
  Root := BuildManifestJsonSchema;
  try
    Context.WriteLine(Root.FormatJSON([], 2));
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
    'nik inspect schema --json-schema'#10 +
    '```';
  AddFlag(StringFlag('section', 's', 'name',
    'Show only the named schema section (e.g. build, windows, dependencies)'));
  AddFlag(JsonFlag);
  AddFlag(BoolFlag('json-schema', #0, 'Output a Draft-07 JSON Schema document for nik.yaml'));
end;

function TSchemaCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) then
    Result := TSchemaJsonReporter.Create
  else if Context.FlagBool('json-schema') then
    Result := TSchemaJsonSchemaReporter.Create
  else
    Result := TSchemaTextReporter.Create;
end;

function TSchemaCommand.Execute(Context: TCommandContext): Integer;
begin
  if Context.FlagBool('json-schema') then
  begin
    if JsonRequested(Context) then
      raise ENikError.CreateWithCode('Options --json-schema and --json cannot be used together.', 2);
    if Trim(Context.FlagString('section')) <> '' then
      raise ENikError.CreateWithCode('Options --json-schema and --section cannot be used together.', 2);
  end;
  (Reporter as TSchemaReporter).Queried(Context.FlagString('section'));
  Result := 0;
end;

{ Inspect outline formatting & reporting }

function InspectOutlineToJson(const Outline: TInspectOutlineResult; InterfaceOnly: Boolean): TJSONObject;
begin
  Result := nik.inspect.InspectOutlineToJson(Outline, InterfaceOnly);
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
begin
  Result := nik.inspect.InspectUnitToJson(UnitRes, IncludeSource);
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

{ Inspect symbol formatting & reporting }

function InspectSymbolToJson(const SymRes: TInspectSymbolResult): TJSONObject;
begin
  Result := nik.inspect.InspectSymbolToJson(SymRes);
end;

function FormatInspectSymbol(const SymRes: TInspectSymbolResult): string;
var
  I, LineIdx: Integer;
  Qualified, OriginMeta, Header: string;
  DocLines: TStringArray;
  M: TInspectSymbolMatch;
begin
  if Length(SymRes.Matches) = 0 then
    Exit('No symbols matched "' + SymRes.Query + '" in scope ' + SymRes.EffectiveScope + '.');

  Header := Format('Matches for "%s" (scope: %s, %d match(es)',
    [SymRes.Query, SymRes.EffectiveScope, Length(SymRes.Matches)]);
  if SymRes.Truncated then
    Header := Header + Format(', truncated at %d)', [SymRes.Limit])
  else
    Header := Header + ')';
  Result := Header;

  for I := 0 to High(SymRes.Matches) do
  begin
    M := SymRes.Matches[I];
    if M.Container <> '' then
      Qualified := M.UnitName + '.' + M.Container + '.' + M.Name
    else
      Qualified := M.UnitName + '.' + M.Name;

    OriginMeta := M.Kind + ', ' + M.Origin;
    if M.PackageName <> '' then
      OriginMeta := OriginMeta + ': ' + M.PackageName;
    if M.Section <> '' then
      OriginMeta := OriginMeta + ', ' + M.Section;

    Result := Result + LineEnding + LineEnding +
      Qualified + ' [' + OriginMeta + ']' + LineEnding +
      Format('  %s:%d:%d', [M.FilePath, M.Line, M.Column]);
    if M.Signature <> '' then
      Result := Result + LineEnding + '  ' + M.Signature;
    if M.Doc <> '' then
    begin
      DocLines := nil;
      LineIdx := 1;
      { Split multi-line PasDoc text on #10 cleanly. }
      while LineIdx <= Length(M.Doc) do
      begin
        SetLength(DocLines, Length(DocLines) + 1);
        DocLines[High(DocLines)] := '';
        while (LineIdx <= Length(M.Doc)) and (M.Doc[LineIdx] <> #10) do
        begin
          if M.Doc[LineIdx] <> #13 then
            DocLines[High(DocLines)] := DocLines[High(DocLines)] + M.Doc[LineIdx];
          Inc(LineIdx);
        end;
        Inc(LineIdx);
      end;
      for LineIdx := 0 to High(DocLines) do
        if DocLines[LineIdx] <> '' then
          Result := Result + LineEnding + '  /// ' + DocLines[LineIdx];
    end;
  end;
end;

type
  { What 'nik inspect symbol' reports. }
  TSymbolReporter = class(TReporter)
  public
    procedure Queried(const SymRes: TInspectSymbolResult); virtual; abstract;
  end;

  TSymbolTextReporter = class(TSymbolReporter)
  public
    procedure Queried(const SymRes: TInspectSymbolResult); override;
  end;

  TSymbolJsonReporter = class(TSymbolReporter)
  public
    function IsJson: Boolean; override;
    procedure Queried(const SymRes: TInspectSymbolResult); override;
  end;

procedure TSymbolTextReporter.Queried(const SymRes: TInspectSymbolResult);
begin
  Context.WriteLine(FormatInspectSymbol(SymRes));
end;

function TSymbolJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TSymbolJsonReporter.Queried(const SymRes: TInspectSymbolResult);
var
  Root: TJSONObject;
begin
  Root := InspectSymbolToJson(SymRes);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TSymbolCommand }

constructor TSymbolCommand.Create;
var
  Flag: TFlagSpec;
begin
  inherited Create('symbol', 'Search Pascal symbols with full signatures and PasDoc comments');
  Description := 'Searches Pascal symbols across the project, dependencies or pinned Free Pascal SDK without ' +
    'compiling, returning declaration coordinates, full Pascal signatures and PasDoc comments.';
  Examples :=
    '```'#10 +
    'nik inspect symbol QueryManifestFacts --json'#10 +
    'nik inspect symbol TJSONObject.FindPath --unit fpjson --json'#10 +
    'nik inspect symbol fpjson.TJSONObject --exact --json'#10 +
    'nik inspect symbol FormatDateTime --scope sdk --json'#10 +
    '```';
  AddArgument('query', 'Symbol name, TClass.Method, or Unit.Symbol', True, False);
  AddFlag(StringFlag('unit', 'u', 'name', 'Search only inside the named Pascal unit'));
  Flag := StringFlag('scope', 's', 'name', 'Search scope: project, deps, sdk, or all');
  Flag.Default := 'project';
  AddFlag(Flag);
  AddFlag(BoolFlag('exact', #0, 'Match symbol names exactly (case-insensitive)'));
  Flag := StringFlag('limit', 'n', 'count', 'Maximum number of matches to return');
  Flag.Default := '25';
  AddFlag(Flag);
  AddFlag(BoolFlag('all-sections', #0, 'Include implementation-section symbols in addition to interface symbols'));
  Flag := StringFlag('profile', 'p', 'name', 'Resolve nik.yaml with the named profile');
  Flag.Default := 'debug';
  AddFlag(Flag);
  AddFlag(ManifestFlag);
  AddFlag(BoolFlag('test', #0, 'Include test unitPaths and test dependencies when searching'));
  AddFlag(JsonFlag);
end;

function TSymbolCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) then
    Result := TSymbolJsonReporter.Create
  else
    Result := TSymbolTextReporter.Create;
end;

function TSymbolCommand.Execute(Context: TCommandContext): Integer;
var
  LimitStr: string;
  LimitVal, ErrCode: Integer;
  SymRes: TInspectSymbolResult;
begin
  LimitStr := Trim(Context.FlagString('limit'));
  System.Val(LimitStr, LimitVal, ErrCode);
  if (ErrCode <> 0) or (LimitVal <= 0) then
    raise ENikError.CreateFmt('Invalid --limit value ''%s'' (expected a positive integer).', [LimitStr]);

  SymRes := InspectSymbol(
    Context.Args[0],
    Context.FlagString('unit'),
    Context.FlagString('scope'),
    Context.FlagString('manifest'),
    Context.FlagString('profile'),
    Context.FlagBool('test'),
    Context.FlagBool('exact'),
    Context.FlagBool('all-sections'),
    LimitVal
  );
  (Reporter as TSymbolReporter).Queried(SymRes);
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
    'nik inspect symbol TJSONObject.FindPath --unit fpjson --json'#10 +
    '```';
  AddCommand(TManifestCommand.Create);
  AddCommand(TSchemaCommand.Create);
  AddCommand(TOutlineCommand.Create);
  AddCommand(TUnitCommand.Create);
  AddCommand(TSymbolCommand.Create);
end;

end.
