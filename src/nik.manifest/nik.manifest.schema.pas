unit nik.manifest.schema;

{ The keys, types, defaults, enum values and documentation nik.yaml allows in each section.
  The manifest reader validates against this table, the language server offers completion and hover from it,
  and 'nik help manifest' / 'nik export manifest-schema' render it, so all share one source of truth. }

interface

uses
  SysUtils, nik.manifest.types;

const
  NIK_MANIFEST_SCHEMA_URL = 'https://nikrun.dev/schemas/nik-v1.schema.json';
  NIK_MANIFEST_SCHEMA_HEADER = '# yaml-language-server: $schema=' + NIK_MANIFEST_SCHEMA_URL;

type
  TManifestScope = (
    msDocRoot,          // manifest document root
    msTemplateDocRoot,  // template document root
    msArtifact,         // program / library / package
    msTest,             // <artifact>.test
    msSubOverlay,       // <artifact>.targets.<selector> / <artifact>.profiles.<name>
    msTemplateRoot,     // template
    msTemplateSub,      // template.targets.<selector> / template.profiles.<name>
    msToolchain,
    msBuild,
    msWarnings,         // build.warnings
    msDependency,       // dependencies.<alias> as a mapping
    msTargets,          // selectors below targets
    msWindows,
    msWindowsInfo,
    msWindowsManifest
  );

  TManifestValueKind = (
    mvkScalar,
    mvkMapping,
    mvkSequence,
    mvkScalarOrMapping
  );

  { The type of a value as the JSON schema checks it; mvtOther for one of its own (a mapping, a choice of
    types, a version). }
  TManifestValueType = (mvtOther, mvtBoolean, mvtInteger, mvtString, mvtEnum, mvtStringList, mvtEnumList,
    mvtIntegerList);

  TManifestKeySpec = record
    Name: string;
    ValueKind: TManifestValueKind;
    { The type as hover, completion and 'nik help' show it; ValueType follows from it. }
    TypeLabel: string;
    ValueType: TManifestValueType;
    DefaultLabel: string;
    FpcFlagLabel: string;
    Summary: string;
    DetailsMarkdown: string;
  end;
  TManifestKeySpecArray = array of TManifestKeySpec;

  TManifestEnumSpec = record
    Value: string;
    Detail: string;
    Documentation: string;
  end;
  TManifestEnumSpecArray = array of TManifestEnumSpec;

function ManifestScopeKeys(Scope: TManifestScope): TStringArray;
function ManifestValueKindName(Kind: TManifestValueKind): string;
{ 'boolean', 'integer', 'string' (also 'string (<what>)'), 'enum', 'string[]', 'enum[]' and 'integer[]';
  mvtOther for any other label. }
function ManifestValueTypeOfLabel(const TypeLabel: string): TManifestValueType;
function ManifestScopeKeySpecs(Scope: TManifestScope): TManifestKeySpecArray;
function ManifestBuiltInProfileSpecs: TManifestKeySpecArray;
function IsAdditiveManifestListField(const FieldPath: string): Boolean;
function ManifestFieldEnumSpecs(const FieldPath: string; AllowReset: Boolean): TManifestEnumSpecArray;
{ The values of ManifestFieldEnumSpecs(FieldPath, False): what the reader accepts for the field; empty for a
  field without a fixed set of values. }
function ManifestFieldEnumValues(const FieldPath: string): TStringArray;

implementation

uses
  nik.types, nik.platform, nik.fpc.catalog;

const
  DocRootKeys: array[0..3] of string = ('schemaVersion', 'program', 'library', 'package');
  TemplateDocRootKeys: array[0..1] of string = ('schemaVersion', 'template');
  ArtifactKeys: array[0..14] of string = (
    'name', 'version', 'description', 'license', 'repository', 'authors',
    'entry', 'output',
    'toolchain', 'build', 'windows', 'dependencies', 'test', 'targets', 'profiles');
  TestKeys: array[0..2] of string = ('toolchain', 'build', 'dependencies');
  SubOverlayKeys: array[0..7] of string = (
    'name', 'version', 'entry', 'output', 'toolchain', 'build', 'windows', 'dependencies');
  TemplateRootKeys: array[0..9] of string = (
    'version', 'description', 'license', 'repository', 'authors',
    'toolchain', 'build', 'dependencies', 'targets', 'profiles');
  TemplateSubKeys: array[0..3] of string = ('version', 'toolchain', 'build', 'dependencies');
  ToolchainKeys: array[0..1] of string = ('fpc', 'target');
  BuildKeys: array[0..29] of string = (
    'mode', 'longStrings', 'cOperators', 'inline', 'modeSwitches',
    'subsystem', 'pic', 'cpuType', 'fpuType', 'stackSize',
    'unitPaths', 'includePaths', 'includePathsFromUnitPaths', 'libraryPaths', 'objectPaths', 'resourcePaths',
    'excludePaths',
    'defines', 'undefines',
    'debugInfo', 'heaptrc', 'assertions', 'checks',
    'warnings',
    'optimization', 'smartLink', 'stripSymbols', 'linkLibraries', 'linkerArgs', 'fpcArgs');
  WarningsKeys: array[0..3] of string = ('asErrors', 'hints', 'notes', 'suppress');
  DependencyKeys: array[0..11] of string = (
    'path', 'url', 'version', 'rev', 'branch', 'tag', 'subpath', 'sha256',
    'unitPaths', 'includePaths', 'includePathsFromUnitPaths', 'excludePaths');
  WindowsKeys: array[0..4] of string = ('icon', 'version', 'info', 'manifest', 'resources');
  WindowsInfoKeys: array[0..7] of string = (
    'company', 'product', 'description', 'copyright', 'comments',
    'internalName', 'originalFilename', 'flags');
  WindowsManifestKeys: array[0..5] of string = (
    'executionLevel', 'dpiAwareness', 'longPaths', 'utf8', 'supportedOS', 'file');

function ToArray(const Keys: array of string): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Keys));
  for I := 0 to High(Keys) do
    Result[I] := Keys[Low(Keys) + I];
end;

function BuildTargetOverlayKeys: TStringArray;
var
  BaseCount, I: Integer;
begin
  Result := nil;
  BaseCount := 8;
  SetLength(Result, BaseCount + Length(SupportedTargets));
  Result[0] := OsFamilyUnix;
  Result[1] := OsAliasWindows;
  Result[2] := OsName(osWin64);
  Result[3] := OsName(osLinux);
  Result[4] := OsName(osDarwin);
  Result[5] := OsAliasMacOs;
  Result[6] := CpuArchName(caX86_64);
  Result[7] := CpuArchName(caAarch64);
  for I := Low(SupportedTargets) to High(SupportedTargets) do
    Result[BaseCount + I] := SupportedTargets[I].Platform.Triplet;
end;

{$push}{$warn 6018 off}
function ManifestScopeKeys(Scope: TManifestScope): TStringArray;
begin
  case Scope of
    msDocRoot:         Result := ToArray(DocRootKeys);
    msTemplateDocRoot: Result := ToArray(TemplateDocRootKeys);
    msArtifact:        Result := ToArray(ArtifactKeys);
    msTest:            Result := ToArray(TestKeys);
    msSubOverlay:      Result := ToArray(SubOverlayKeys);
    msTemplateRoot:    Result := ToArray(TemplateRootKeys);
    msTemplateSub:     Result := ToArray(TemplateSubKeys);
    msToolchain:       Result := ToArray(ToolchainKeys);
    msBuild:           Result := ToArray(BuildKeys);
    msWarnings:        Result := ToArray(WarningsKeys);
    msDependency:      Result := ToArray(DependencyKeys);
    msTargets:         Result := BuildTargetOverlayKeys;
    msWindows:         Result := ToArray(WindowsKeys);
    msWindowsInfo:     Result := ToArray(WindowsInfoKeys);
    msWindowsManifest: Result := ToArray(WindowsManifestKeys);
  else
    raise ENikError.CreateFmt('Unsupported TManifestScope ordinal: %d', [Ord(Scope)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function ManifestValueKindName(Kind: TManifestValueKind): string;
begin
  case Kind of
    mvkScalar:          Result := 'scalar';
    mvkMapping:         Result := 'mapping';
    mvkSequence:        Result := 'sequence';
    mvkScalarOrMapping: Result := 'scalar-or-mapping';
  else
    raise ENikError.CreateFmt('Unsupported TManifestValueKind ordinal: %d', [Ord(Kind)]);
  end;
end;
{$pop}

function ManifestValueTypeOfLabel(const TypeLabel: string): TManifestValueType;
begin
  if TypeLabel = 'boolean' then
    Result := mvtBoolean
  else if TypeLabel = 'integer' then
    Result := mvtInteger
  else if (TypeLabel = 'string') or (Pos('string (', TypeLabel) = 1) then
    Result := mvtString
  else if TypeLabel = 'enum' then
    Result := mvtEnum
  else if TypeLabel = 'string[]' then
    Result := mvtStringList
  else if TypeLabel = 'enum[]' then
    Result := mvtEnumList
  else if TypeLabel = 'integer[]' then
    Result := mvtIntegerList
  else
    Result := mvtOther;
end;

function MakeKeySpec(const KeyName: string; ValKind: TManifestValueKind;
  const TypeLbl, DefaultLbl, FpcFlagLbl, SummaryText, DetailsMd: string): TManifestKeySpec;
begin
  Result.Name := KeyName;
  Result.ValueKind := ValKind;
  Result.TypeLabel := TypeLbl;
  Result.ValueType := ManifestValueTypeOfLabel(TypeLbl);
  Result.DefaultLabel := DefaultLbl;
  Result.FpcFlagLabel := FpcFlagLbl;
  Result.Summary := SummaryText;
  Result.DetailsMarkdown := DetailsMd;
end;

function MakeEnumSpec(const EnumVal, DetailText, DocText: string): TManifestEnumSpec;
begin
  Result.Value := EnumVal;
  Result.Detail := DetailText;
  Result.Documentation := DocText;
end;

procedure AppendKeySpec(var Specs: TManifestKeySpecArray; const Spec: TManifestKeySpec);
var
  N: Integer;
begin
  N := Length(Specs);
  SetLength(Specs, N + 1);
  Specs[N] := Spec;
end;

procedure AppendEnumSpec(var Specs: TManifestEnumSpecArray; const EnumVal, DetailText, DocText: string);
var
  N: Integer;
begin
  N := Length(Specs);
  SetLength(Specs, N + 1);
  Specs[N] := MakeEnumSpec(EnumVal, DetailText, DocText);
end;

function DocRootKeySpecs: TManifestKeySpecArray;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec('schemaVersion', mvkScalar, 'integer', '1', '',
    'Manifest schema version (`1`).',
    'Optional manifest format version. Must be `1` when specified.'));
  AppendKeySpec(Result, MakeKeySpec('program', mvkMapping, 'mapping', '', '',
    'Executable Free Pascal application (`program MyApp;`).',
    'Declares a standalone executable target. Requires `entry` and `toolchain.fpc`.'));
  AppendKeySpec(Result, MakeKeySpec('library', mvkMapping, 'mapping', '', '',
    'Native shared library (`.dll` / `lib*.so` / `lib*.dylib`).',
    'Declares a native shared library (`library MyLib;`). Automatically enables PIC (`-Cg`) on Unix targets when `build.pic` is `auto`.'));
  AppendKeySpec(Result, MakeKeySpec('package', mvkMapping, 'mapping', '', '',
    'Reusable source-first Object Pascal unit package.',
    'Declares a reusable collection of Object Pascal units without a standalone binary (`entry`, `output` and `windows` are not allowed; use `nik test` with `*_test.pas` / `*.test.pas` units for package tests).'));
  AppendKeySpec(Result, MakeKeySpec('template', mvkMapping, 'mapping', '', '',
    'Blueprint defaults applied by `nik init` (`~/.nikrun/template.yaml`).',
    'Configures default metadata, `toolchain`, `build`, `dependencies`, `targets` and `profiles` written when scaffolding new projects with `nik init`.'));
end;

function ArtifactKeySpecs: TManifestKeySpecArray;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec('name', mvkScalar, 'string', 'directory name', '',
    'Artifact or package identifier.',
    'Project, library, or package name. Defaults to the containing directory name when omitted.'));
  AppendKeySpec(Result, MakeKeySpec('version', mvkScalar, 'string (SemVer)', DefaultProjectVersion, '',
    'Project or package SemVer version.',
    'Semantic version string (e.g. `0.1.0`, `1.2.0`). Defaults to `' + DefaultProjectVersion + '`.'));
  AppendKeySpec(Result, MakeKeySpec('description', mvkScalar, 'string', '', '',
    'Short human-readable summary of the project or package.',
    'Optional project or package description metadata.'));
  AppendKeySpec(Result, MakeKeySpec('license', mvkScalar, 'string (SPDX)', '', '',
    'SPDX license identifier (e.g. `MIT`, `GPL-3.0-or-later`).',
    'Optional SPDX license expression for this project or package.'));
  AppendKeySpec(Result, MakeKeySpec('repository', mvkScalar, 'string (URL)', '', '',
    'Canonical source repository URL.',
    'Optional canonical Git repository URL (e.g. `https://github.com/owner/repo`).'));
  AppendKeySpec(Result, MakeKeySpec('authors', mvkSequence, 'string[]', '[]', '',
    'List of project or package authors.',
    'Optional list of author names or `Name <email>` entries.'));
  AppendKeySpec(Result, MakeKeySpec('entry', mvkScalar, 'string (path)', '', '<entry.pas>',
    'Main Free Pascal entry source file (`.pas` / `.lpr` / `.dpr`).',
    'Relative path to the main program or library source file passed to `ppc*`. **Required** on `program` and `library`.'));
  AppendKeySpec(Result, MakeKeySpec('output', mvkScalar, 'string (path)', '.nik/bin/<name>',
    FpcFlagOn(ffExeOutputDir) + ' / ' + FpcFlagOn(ffOutputName),
    'Output binary path (OS file extension added automatically).',
    'Relative output path for the compiled executable or shared library. Platform extensions (`.exe`, `.dll`, `.so`, `.dylib`) are appended automatically if omitted.'));
  AppendKeySpec(Result, MakeKeySpec('toolchain', mvkMapping, 'mapping', '', '',
    'Free Pascal SDK version and target platform configuration.',
    'Configures the exact hermetic Free Pascal SDK (`toolchain.fpc`) and optional target triplet (`toolchain.target`).'));
  AppendKeySpec(Result, MakeKeySpec('build', mvkMapping, 'mapping', '', '',
    'Dialect, search paths, defines, checks, warnings, and optimization options.',
    'Declarative compiler and linker configuration translated deterministically into `ppc*` arguments.'));
  AppendKeySpec(Result, MakeKeySpec('dependencies', mvkMapping, 'mapping', '', '',
    'Local path/archive and remote Git/archive package dependencies.',
    'Maps local dependency aliases to `./` / `../` local paths or `https://...@<semver|commit|branch|tag>` remote packages. Resolved via MVS and locked in `nik.lock`.'));
  AppendKeySpec(Result, MakeKeySpec('windows', mvkMapping, 'mapping', '', '',
    'Icon, version information and application manifest of the Windows binary.',
    'Embedded into the `.exe` or `.dll` as a Windows resource when targeting `win64` (linked through the generated unit `nikmanifest`). Not available on `package`.'));
  AppendKeySpec(Result, MakeKeySpec('test', mvkMapping, 'mapping', '', '',
    'Test target overlay (`nik test`).',
    'Overlay applied when compiling and running tests (test-only `unitPaths`, `defines`, `heaptrc`, and `test.dependencies`). `nik test` discovers `*_test.pas` / `*.test.pas` fpcunit units next to your code automatically; there is no `entry` or `output`.'));
  AppendKeySpec(Result, MakeKeySpec('targets', mvkMapping, 'mapping', '', '',
    'Automatic OS and CPU architecture overlays.',
    'Platform-specific overlays applied automatically in order of specificity: `unix` -> OS (`windows`/`linux`/`darwin`) -> CPU (`x86_64`/`aarch64`) -> exact `<cpu>-<os>` triplet.'));
  AppendKeySpec(Result, MakeKeySpec('profiles', mvkMapping, 'mapping', '', '',
    'Named build profiles (`debug`, `release`, or custom profiles).',
    'Profile overlays selected via `-p` / `--profile` (defaults to `debug`). `debug` and `release` carry built-in defaults that you can customize here.'));
end;

function TargetsKeySpecs: TManifestKeySpecArray;
var
  I: Integer;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec(OsAliasWindows, mvkMapping, 'target overlay', '', '',
    'Applied when targeting Windows (`win64`).', 'Alias for `win64`; applied automatically for Windows SDK targets.'));
  AppendKeySpec(Result, MakeKeySpec(OsName(osLinux), mvkMapping, 'target overlay', '', '',
    'Applied when targeting Linux.', 'Applied automatically for `x86_64-linux` and `aarch64-linux` targets.'));
  AppendKeySpec(Result, MakeKeySpec(OsName(osDarwin), mvkMapping, 'target overlay', '', '',
    'Applied when targeting macOS (`darwin`).', 'Applied automatically for `x86_64-darwin` and `aarch64-darwin` targets.'));
  AppendKeySpec(Result, MakeKeySpec(OsAliasMacOs, mvkMapping, 'target overlay', '', '',
    'Applied when targeting macOS (alias for `darwin`).', 'Alias for `darwin`; applied automatically on macOS targets.'));
  AppendKeySpec(Result, MakeKeySpec(OsFamilyUnix, mvkMapping, 'target overlay', '', '',
    'Applied on all Unix-family targets (`linux` and `darwin`).', 'OS-family overlay applied before specific `linux` or `darwin` target overlays.'));
  AppendKeySpec(Result, MakeKeySpec(OsName(osWin64), mvkMapping, 'target overlay', '', '',
    'Applied when targeting 64-bit Windows (`win64`).', 'Canonical Free Pascal OS target overlay for Windows.'));
  AppendKeySpec(Result, MakeKeySpec(CpuArchName(caX86_64), mvkMapping, 'target overlay', '', '',
    'Applied on 64-bit x86 (`x86_64`) targets across all OSes.', 'CPU architecture overlay applied after OS overlays and before exact `<cpu>-<os>` triplets.'));
  AppendKeySpec(Result, MakeKeySpec(CpuArchName(caAarch64), mvkMapping, 'target overlay', '', '',
    'Applied on 64-bit ARM (`aarch64`) targets across all OSes.', 'CPU architecture overlay applied after OS overlays and before exact `<cpu>-<os>` triplets.'));
  for I := Low(SupportedTargets) to High(SupportedTargets) do
    AppendKeySpec(Result, MakeKeySpec(SupportedTargets[I].Platform.Triplet, mvkMapping, 'target overlay', '', '',
      'Exact target triplet overlay for ' + SupportedTargets[I].DisplayName + '.',
      'Most specific target overlay for `' + SupportedTargets[I].Platform.Triplet + '`.'));
end;

function ToolchainKeySpecs: TManifestKeySpecArray;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec('fpc', mvkScalar, 'string (exact version)', '', '',
    'Required exact Free Pascal Compiler version (e.g. `3.2.2`, `3.2.4`, `3.3.1`).',
    'Pins the exact Free Pascal Compiler & RTL version from `~/.nikrun/sdk/compilers/`. Automatically provisioned on `nik build` when missing locally.'));
  AppendKeySpec(Result, MakeKeySpec('target', mvkScalar, 'string (triplet)', TargetNative,
    FpcFlagLabel(ffTargetCpu) + ' ' + FpcFlagLabel(ffTargetOs),
    'Target CPU-OS triplet or `native`.',
    'Selects the target platform (`native`, `x86_64-win64`, `aarch64-win64`, `x86_64-linux`, `aarch64-linux`, `x86_64-darwin`, `aarch64-darwin`).'));
end;

function BuildKeySpecs: TManifestKeySpecArray;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec('mode', mvkScalar, 'enum', FpcModeInfo(fmObjFpc).Name, FpcFlagLabel(ffModeOrSwitch),
    FpcFlagInfo(ffModeOrSwitch).Summary,
    'Sets the project-wide Free Pascal syntax mode (`objfpc`, `delphi`, `delphiunicode`, `fpc`, `tp`, `macpas`, `iso`, `extendedpascal`). Individual units may still override via `{$mode ...}`.'));
  AppendKeySpec(Result, MakeKeySpec('longStrings', mvkScalar, 'boolean', 'true', FpcFlagLabel(ffLongStrings),
    FpcFlagInfo(ffLongStrings).Summary,
    'When `true` (default), `string` maps to dynamically managed `AnsiString` (`-Sh`). When `false`, `string` defaults to `ShortString` (`-Sh-`).'));
  AppendKeySpec(Result, MakeKeySpec('cOperators', mvkScalar, 'boolean', 'false', FpcFlagLabel(ffCOperators),
    FpcFlagInfo(ffCOperators).Summary,
    'Passes `-Sc` when `true` or `-Sc-` when `false`.'));
  AppendKeySpec(Result, MakeKeySpec('inline', mvkScalar, 'boolean', 'true', FpcFlagLabel(ffInline),
    FpcFlagInfo(ffInline).Summary,
    'Passes `-Si` when `true` or `-Si-` when `false`.'));
  AppendKeySpec(Result, MakeKeySpec('modeSwitches', mvkSequence, 'string[]', '[]', FpcFlagValue(ffModeOrSwitch, '<switch>'),
    'Project-wide Free Pascal modeswitches (e.g. `advancedRecords`, `typeHelpers`).',
    'Passes `-M<switch>` for each item. Merges **additively** across overlays (place `"$reset"` first to clear inherited items).'));
  AppendKeySpec(Result, MakeKeySpec('subsystem', mvkScalar, 'enum', 'console', FpcFlagOn(ffWinGuiApp) + ' (Windows)',
    FpcFlagInfo(ffWinGuiApp).Summary,
    '`gui` passes `-WG` on Windows targets to omit the console window; ignored on Unix targets.'));
  AppendKeySpec(Result, MakeKeySpec('pic', mvkScalar, 'auto | boolean', 'auto', FpcFlagLabel(ffPic),
    FpcFlagInfo(ffPic).Summary,
    '`auto` enables `-Cg` automatically for `library` targets on Unix. `true` forces `-Cg`; `false` passes `-Cg-`.'));
  AppendKeySpec(Result, MakeKeySpec('cpuType', mvkScalar, 'string', '', FpcFlagLabel(ffCpuType),
    FpcFlagInfo(ffCpuType).Summary,
    'Forwards `-Cp<cpuType>` to `ppc*` for target-specific instruction scheduling.'));
  AppendKeySpec(Result, MakeKeySpec('fpuType', mvkScalar, 'string', '', FpcFlagLabel(ffFpuType),
    FpcFlagInfo(ffFpuType).Summary,
    'Forwards `-Cf<fpuType>` to `ppc*`.'));
  AppendKeySpec(Result, MakeKeySpec('stackSize', mvkScalar, 'integer', '', FpcFlagLabel(ffStackSize),
    FpcFlagInfo(ffStackSize).Summary,
    'Passes `-Cs<bytes>` to configure the stack size limit.'));
  AppendKeySpec(Result, MakeKeySpec('unitPaths', mvkSequence, 'string[]', '[]', FpcFlagLabel(ffUnitPath),
    FpcFlagInfo(ffUnitPath).Summary,
    'Adds `-Fu<dir>` for `.pas` / `.pp` unit discovery. Accepts patterns: `src/**` is `src` and every folder below it, `vendor/*` its direct subfolders. Merges **additively** across overlays (`"$reset"` first clears inherited paths).'));
  AppendKeySpec(Result, MakeKeySpec('includePaths', mvkSequence, 'string[]', '[]', FpcFlagLabel(ffIncludePath),
    FpcFlagInfo(ffIncludePath).Summary,
    'Adds `-Fi<dir>` for include files. Merges **additively** across overlays (`"$reset"` first clears inherited paths).'));
  AppendKeySpec(Result, MakeKeySpec('includePathsFromUnitPaths', mvkScalar, 'boolean', 'true', FpcFlagLabel(ffIncludePath),
    'Also use all `unitPaths` as include file search directories.',
    'Default `true`: every resolved `unitPaths` entry is also passed as `-Fi<dir>` before `includePaths` (duplicates removed). Set `false` to use only `includePaths`.'));
  AppendKeySpec(Result, MakeKeySpec('libraryPaths', mvkSequence, 'string[]', '[]', FpcFlagLabel(ffLibraryPath),
    FpcFlagInfo(ffLibraryPath).Summary,
    'Adds `-Fl<dir>` so the linker can locate static/shared native libraries. Merges **additively** across overlays.'));
  AppendKeySpec(Result, MakeKeySpec('objectPaths', mvkSequence, 'string[]', '[]', FpcFlagLabel(ffObjectPath),
    FpcFlagInfo(ffObjectPath).Summary,
    'Adds `-Fo<dir>`. Merges **additively** across overlays.'));
  AppendKeySpec(Result, MakeKeySpec('resourcePaths', mvkSequence, 'string[]', '[]',
    FpcFlagLabel(ffIncludePath) + ' ' + FpcFlagLabel(ffObjectPath),
    'Resource (`.res` / `.rc` / `.lfm`) search directories.',
    'Registers each directory in both `-Fi` and `-Fo` for resource lookup. Merges **additively** across overlays.'));
  AppendKeySpec(Result, MakeKeySpec('excludePaths', mvkSequence, 'string[]', '[]', '',
    'Directories the search-path patterns leave out, with everything below them.',
    'Applies to the folders that patterns such as `src/**` find in `unitPaths`, `includePaths`, `libraryPaths`, `objectPaths` and `resourcePaths`; entries may be patterns themselves. Paths written without a wildcard are always kept. Merges **additively** across overlays (`"$reset"` first clears inherited paths).'));
  AppendKeySpec(Result, MakeKeySpec('defines', mvkSequence, 'string[]', '[DEBUG] / [RELEASE]', FpcFlagLabel(ffDefine),
    FpcFlagInfo(ffDefine).Summary,
    'Passes `-d<SYMBOL>` to both `ppc*` and `nik lsp` CodeTools indexing. Merges **additively** across overlays (`"$reset"` first replaces inherited symbols).'));
  AppendKeySpec(Result, MakeKeySpec('undefines', mvkSequence, 'string[]', '[]', FpcFlagLabel(ffUndefine),
    FpcFlagInfo(ffUndefine).Summary,
    'Passes `-u<SYMBOL>` prior to `-d` flags. Merges **additively** across overlays.'));
  AppendKeySpec(Result, MakeKeySpec('debugInfo', mvkScalar, 'enum | boolean', 'dwarf2 (debug) / none (release)',
    FpcDebugInfoSpec(fdiDwarf2).FlagLabel + ' / ' + FpcFlagOn(ffDebugDwarf3) + ' / ' + FpcFlagOn(ffDebugStabs) + ' / ' + FpcFlagOn(ffDebugExternal),
    'Debug symbol format (`dwarf2`, `dwarf3`, `lineinfo`, `external`, `stabs`, `none`).',
    'Controls debug info generation: `dwarf2` (`-gl -gw2`), `dwarf3` (`-gl -gw3`), `lineinfo` (`-gl`), `external` (`-gl -gw2 -Xg`), `stabs` (`-gl -gs`), or `none` (`-g-`).'));
  AppendKeySpec(Result, MakeKeySpec('heaptrc', mvkScalar, 'boolean', 'false (true in test)',
    FpcFlagOn(ffDebugHeaptrc) + ' ' + FpcFlagOn(ffDebugLineInfo),
    'Link the Free Pascal `heaptrc` memory-leak detector.',
    'Passes `-gh -gl` when `true` (enabled by default in the `test` overlay).'));
  AppendKeySpec(Result, MakeKeySpec('assertions', mvkScalar, 'boolean', 'true (debug/test) / false (release)', FpcFlagLabel(ffAssertions),
    FpcFlagInfo(ffAssertions).Summary,
    'Passes `-Sa` when `true` or `-Sa-` when `false`.'));
  AppendKeySpec(Result, MakeKeySpec('checks', mvkSequence, 'enum[]', '[range, overflow, io] (debug)',
    FpcFlagOn(ffCheckRange) + ' ' + FpcFlagOn(ffCheckOverflow) + ' ' + FpcFlagOn(ffCheckIo) + ' ' + FpcFlagOn(ffCheckStack) + ' ' + FpcFlagOn(ffCheckObject),
    'Runtime safety checks (`range`, `overflow`, `io`, `stack`, `object`, `all`, `none`).',
    'Maps items to Free Pascal check switches: `range` (`-Cr`), `overflow` (`-Co`), `io` (`-Ci`), `stack` (`-Ct`), `object` (`-CR`). Merges **additively** across overlays (`"$reset"` or `none` resets).'));
  AppendKeySpec(Result, MakeKeySpec('warnings', mvkMapping, 'mapping', '',
    FpcFlagOn(ffWarningsAsErrors) + ' / ' + FpcFlagOn(ffShowHints) + ' / ' + FpcFlagOn(ffShowNotes) + ' / ' + FpcFlagOn(ffSuppressMessage),
    'Compiler warning, hint, note, and message suppression controls.',
    'Configures `asErrors` (`-Sew`), `hints` (`-vh`), `notes` (`-vn`), and `suppress` (`-vm<code>`).'));
  AppendKeySpec(Result, MakeKeySpec('optimization', mvkScalar, '0..4 | none | default | boolean', '0 (debug) / 2 (release)',
    FpcFlagOff(ffOptimization) + ' / ' + FpcFlagValue(ffOptimization, '1..4'),
    FpcFlagInfo(ffOptimization).Summary,
    '`0` / `none` / `false` disables optimizations (`-O-`); `1`..`4` passes `-O1`..`-O4`; `default` / `true` selects `-O2`.'));
  AppendKeySpec(Result, MakeKeySpec('smartLink', mvkScalar, 'boolean', 'false (true in release)',
    FpcFlagOn(ffCreateSmartLink) + ' ' + FpcFlagOn(ffLinkSmart),
    'Create smartlinkable units and strip unused code/data.',
    'Passes `-CX -XX` when `true` to dead-strip unreferenced procedures and symbols at link time.'));
  AppendKeySpec(Result, MakeKeySpec('stripSymbols', mvkScalar, 'boolean', 'false (true in release)', FpcFlagOn(ffStripSymbols),
    FpcFlagInfo(ffStripSymbols).Summary,
    'Passes `-Xs` when `true` to reduce final executable or library size.'));
  AppendKeySpec(Result, MakeKeySpec('linkLibraries', mvkSequence, 'string[]', '[]', FpcFlagValue(ffLinkerArg, '-l<lib>'),
    'Native system/C libraries to link (e.g. `[pthread, dl, sqlite3]`).',
    'Forwards `-k-l<lib>` for each library name. Merges **additively** across overlays.'));
  AppendKeySpec(Result, MakeKeySpec('linkerArgs', mvkSequence, 'string[]', '[]', FpcFlagLabel(ffLinkerArg),
    FpcFlagInfo(ffLinkerArg).Summary,
    'Passes `-k<arg>` for each item. Merges **additively** across overlays.'));
  AppendKeySpec(Result, MakeKeySpec('fpcArgs', mvkSequence, 'string[]', '[]', '<raw arg>',
    'Escape-hatch compiler flags appended verbatim to `ppc*`.',
    'Appends raw Free Pascal flags immediately before the entry source file. Merges **additively** across overlays.'));
end;

function WarningsKeySpecs: TManifestKeySpecArray;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec('asErrors', mvkScalar, 'boolean', 'false', FpcFlagLabel(ffWarningsAsErrors),
    FpcFlagInfo(ffWarningsAsErrors).Summary,
    'Passes `-Sew` when `true` so any compiler warning fails the build.'));
  AppendKeySpec(Result, MakeKeySpec('hints', mvkScalar, 'boolean', 'false', FpcFlagLabel(ffShowHints),
    FpcFlagInfo(ffShowHints).Summary,
    'Passes `-vh` when `true` or `-vh-` when `false`.'));
  AppendKeySpec(Result, MakeKeySpec('notes', mvkScalar, 'boolean', 'true', FpcFlagLabel(ffShowNotes),
    FpcFlagInfo(ffShowNotes).Summary,
    'Passes `-vn` when `true` or `-vn-` when `false`.'));
  AppendKeySpec(Result, MakeKeySpec('suppress', mvkSequence, 'integer[]', '[]', FpcFlagLabel(ffSuppressMessage),
    FpcFlagInfo(ffSuppressMessage).Summary,
    'Passes `-vm<id>` for each positive message ID (for example `5024` for *Parameter not used*). Merges **additively** across overlays.'));
end;

function DependencyKeySpecs: TManifestKeySpecArray;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec('path', mvkScalar, 'string (local path)', '', '',
    'Local directory or archive path (`./...`, `../...`).',
    'Points to a local package directory or `.zip`/`.tar.gz` archive. When combined with `url`, overrides that remote URL locally across the entire dependency graph.'));
  AppendKeySpec(Result, MakeKeySpec('url', mvkScalar, 'string (URL)', '', '',
    'Remote Git repository root URL or direct archive URL.',
    'Canonical `https://` / `ssh://` Git repository URL (paired with `version`, `rev`, `branch`, or `tag`) or direct `.zip`/`.tar.gz`/`.tgz` URL.'));
  AppendKeySpec(Result, MakeKeySpec('version', mvkScalar, 'string (SemVer constraint)', '', '',
    'SemVer constraint for Git tag resolution (e.g. `^0.2.0`, `~1.4.0`, `1.2.3`).',
    'Resolved deterministically via Minimal Version Selection (MVS) and pinned in `nik.lock`. Mutually exclusive with `rev`, `branch`, and `tag`.'));
  AppendKeySpec(Result, MakeKeySpec('rev', mvkScalar, 'string (commit SHA)', '', '',
    'Exact Git commit hash (7..40 hex characters).',
    'Pins an immutable Git commit hash. Mutually exclusive with `version`, `branch`, and `tag`.'));
  AppendKeySpec(Result, MakeKeySpec('branch', mvkScalar, 'string (branch name)', '', '',
    'Tracks a Git branch (e.g. `main`).',
    '`nik.lock` pins the branch to the commit it resolved to; `nik pkg update` advances it. Mutually exclusive with `version`, `rev`, and `tag`.'));
  AppendKeySpec(Result, MakeKeySpec('tag', mvkScalar, 'string (tag name)', '', '',
    'Pins an exact Git tag (e.g. `2.4-stable`).',
    'Resolves `refs/tags/<tag>` without SemVer/MVS comparison and pins the commit in `nik.lock`. Mutually exclusive with `version`, `rev`, and `branch`.'));
  AppendKeySpec(Result, MakeKeySpec('subpath', mvkScalar, 'string (relative dir)', '', '',
    'Relative subdirectory inside a multi-package repository or archive.',
    'Selects a nested package folder inside a monorepo or archive (e.g. `lsp-protocol`).'));
  AppendKeySpec(Result, MakeKeySpec('sha256', mvkScalar, 'string (64 hex chars)', '', '',
    'Expected SHA-256 hex digest for direct `.zip`/`.tar.gz` archive dependencies.',
    'Verifies archive integrity on fetch (Git repository dependencies verify directory-tree SHA-256 automatically in `nik.lock`).'));
  AppendKeySpec(Result, MakeKeySpec('unitPaths', mvkSequence, 'string[]', '[]', FpcFlagLabel(ffUnitPath),
    'Explicit unit search paths for legacy packages without a `nik.yaml`.',
    'Provides `-Fu` directories relative to the dependency root when consuming third-party repositories that do not yet ship a `nik.yaml`.'));
  AppendKeySpec(Result, MakeKeySpec('includePaths', mvkSequence, 'string[]', '[]', FpcFlagLabel(ffIncludePath),
    'Explicit include search paths for legacy packages without a `nik.yaml`.',
    'Provides `-Fi` directories relative to the dependency root when consuming legacy repositories without a `nik.yaml`.'));
  AppendKeySpec(Result, MakeKeySpec('excludePaths', mvkSequence, 'string[]', '[]', '',
    'Directories the patterns of this dependency''s `unitPaths` and `includePaths` leave out.',
    'Relative to the dependency root; a matched directory is left out with everything below it.'));
  AppendKeySpec(Result, MakeKeySpec('includePathsFromUnitPaths', mvkScalar, 'boolean', 'true', FpcFlagLabel(ffIncludePath),
    'Also use all `unitPaths` of this dependency as include file search directories.',
    'Default `true`: every `unitPaths` entry of this dependency is also passed as `-Fi<dir>` before `includePaths` (duplicates removed). Set `false` to keep `-Fu` and `-Fi` strictly separate for this dependency.'));
end;

function WindowsKeySpecs: TManifestKeySpecArray;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec('icon', mvkScalar, 'string (path)', '', '',
    'Application `.ico` icon file relative to `nik.yaml`.',
    'Embedded into the Windows `.exe` or `.dll` resource (linked via `uses nikmanifest;`). Use an `.ico` containing multiple icon sizes.'));
  AppendKeySpec(Result, MakeKeySpec('version', mvkScalar, 'string (A.B.C[.D])', 'from effective version', '',
    'Numeric Windows `FILEVERSION` / `PRODUCTVERSION` (`A.B.C` or `A.B.C.D`).',
    'Each part must be `0`..`65535`. Defaults to `MAJOR.MINOR.PATCH` of the effective version (plus `+build.N` or `-insider.N` / `-dev.N` as the 4th part, or `0`).'));
  AppendKeySpec(Result, MakeKeySpec('info', mvkMapping, 'mapping', '', '',
    'Windows `VERSIONINFO` string properties shown in Explorer Details.',
    'Configures `company`, `product`, `description`, `copyright`, `comments`, `internalName`, `originalFilename`, and `flags`.'));
  AppendKeySpec(Result, MakeKeySpec('manifest', mvkMapping, 'mapping', '', '',
    'Embedded Windows application manifest (UAC, DPI awareness, UTF-8, long paths).',
    'An empty `manifest:` mapping already embeds a default manifest; without it, none is embedded (test runners still embed `asInvoker`).'));
  AppendKeySpec(Result, MakeKeySpec('resources', mvkSequence, 'string[]', '[]', '',
    'Extra `.rc` or `.res` resource files compiled and linked with the generated resource.',
    'Relative paths to extra Windows resource scripts/binaries. Merges **additively** across overlays (`"$reset"` first clears inherited items).'));
end;

function WindowsInfoKeySpecs: TManifestKeySpecArray;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec('company', mvkScalar, 'string', '', '',
    'Windows `CompanyName` version property.',
    'Shown in Explorer file properties when specified.'));
  AppendKeySpec(Result, MakeKeySpec('product', mvkScalar, 'string', 'name', '',
    'Windows `ProductName` version property.',
    'Defaults to the project `name` when omitted.'));
  AppendKeySpec(Result, MakeKeySpec('description', mvkScalar, 'string', 'description (else product)', '',
    'Windows `FileDescription` shown in Task Manager and Explorer Details.',
    'Defaults to the manifest `description`, or the resolved product name when omitted.'));
  AppendKeySpec(Result, MakeKeySpec('copyright', mvkScalar, 'string', '', '',
    'Windows `LegalCopyright` version property.',
    'Copyright notice embedded in the Windows `VERSIONINFO` resource.'));
  AppendKeySpec(Result, MakeKeySpec('comments', mvkScalar, 'string', '', '',
    'Windows `Comments` version property.',
    'Optional comments embedded in the Windows `VERSIONINFO` resource.'));
  AppendKeySpec(Result, MakeKeySpec('internalName', mvkScalar, 'string', 'name', '',
    'Windows `InternalName` version property.',
    'Defaults to the project `name` when omitted.'));
  AppendKeySpec(Result, MakeKeySpec('originalFilename', mvkScalar, 'string', '<output>.exe/.dll', '',
    'Windows `OriginalFilename` version property.',
    'Defaults to the file name of `output` with `.exe` (`program`) or `.dll` (`library`).'));
  AppendKeySpec(Result, MakeKeySpec('flags', mvkSequence, 'enum[]', '[]', '',
    'Windows version resource file flags (`debug`, `prerelease`, `privateBuild`).',
    'Sets `FILEFLAGS` bits in `VERSIONINFO`. Merges **additively** across overlays (`"$reset"` first clears inherited items).'));
end;

function WindowsManifestKeySpecs: TManifestKeySpecArray;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec('executionLevel', mvkScalar, 'enum', 'asInvoker', '',
    'Requested UAC execution level (`asInvoker`, `highestAvailable`, `requireAdministrator`).',
    'Controls Windows User Account Control elevation in the embedded application manifest. Cannot be combined with `manifest.file`.'));
  AppendKeySpec(Result, MakeKeySpec('dpiAwareness', mvkScalar, 'enum', 'none', '',
    'Process DPI awareness (`none`, `system`, `perMonitor`, `perMonitorV2`).',
    'Configures `<dpiAware>` / `<dpiAwareness>` in the embedded Windows manifest. Cannot be combined with `manifest.file`.'));
  AppendKeySpec(Result, MakeKeySpec('longPaths', mvkScalar, 'boolean', '', '',
    'Opt in to Windows paths longer than `MAX_PATH` (260 chars).',
    'Sets `<longPathAware>true</longPathAware>` when `true`. Cannot be combined with `manifest.file`.'));
  AppendKeySpec(Result, MakeKeySpec('utf8', mvkScalar, 'boolean', '', '',
    'Set UTF-8 as the process ANSI code page (`activeCodePage`).',
    'Sets `<activeCodePage>UTF-8</activeCodePage>` on Windows 10 1903+ when `true`. Cannot be combined with `manifest.file`.'));
  AppendKeySpec(Result, MakeKeySpec('supportedOS', mvkSequence, 'enum[]', '[win10]', '',
    'Supported Windows compatibility GUIDs (`win7`, `win8`, `win81`, `win10`).',
    '`win10` covers Windows 10 and Windows 11. Merges **additively** across overlays (`"$reset"` first clears inherited items). Cannot be combined with `manifest.file`.'));
  AppendKeySpec(Result, MakeKeySpec('file', mvkScalar, 'string (path)', '', '',
    'Custom hand-written `.manifest` XML file to embed unchanged.',
    'Mutually exclusive with all other `windows.manifest` keys (`executionLevel`, `dpiAwareness`, `longPaths`, `utf8`, `supportedOS`).'));
end;

{$push}{$warn 6018 off}
function SpecsPoolForScope(Scope: TManifestScope): TManifestKeySpecArray;
begin
  case Scope of
    msDocRoot,
    msTemplateDocRoot:
      Result := DocRootKeySpecs;
    msArtifact,
    msTest,
    msSubOverlay,
    msTemplateRoot,
    msTemplateSub:
      Result := ArtifactKeySpecs;
    msToolchain:
      Result := ToolchainKeySpecs;
    msBuild:
      Result := BuildKeySpecs;
    msWarnings:
      Result := WarningsKeySpecs;
    msDependency:
      Result := DependencyKeySpecs;
    msTargets:
      Result := TargetsKeySpecs;
    msWindows:
      Result := WindowsKeySpecs;
    msWindowsInfo:
      Result := WindowsInfoKeySpecs;
    msWindowsManifest:
      Result := WindowsManifestKeySpecs;
  else
    raise ENikError.CreateFmt('Unsupported TManifestScope ordinal: %d', [Ord(Scope)]);
  end;
end;
{$pop}

function ManifestScopeKeySpecs(Scope: TManifestScope): TManifestKeySpecArray;
var
  Keys: TStringArray;
  Pool: TManifestKeySpecArray;
  I, J: Integer;
  Found: Boolean;
begin
  Keys := ManifestScopeKeys(Scope);
  Pool := SpecsPoolForScope(Scope);
  Result := nil;
  SetLength(Result, Length(Keys));
  for I := 0 to High(Keys) do
  begin
    Found := False;
    for J := 0 to High(Pool) do
      if Pool[J].Name = Keys[I] then
      begin
        Result[I] := Pool[J];
        Found := True;
        Break;
      end;
    if not Found then
      raise ENikError.CreateFmt('Missing key spec for "%s" in scope %d', [Keys[I], Ord(Scope)]);
  end;
end;

{ 'Built-in defaults: `defines: [DEBUG]`, ...' of the built-in profile Name, from its settings. }
function DescribeBuiltInProfile(const Name: string): string;
var
  Build: TBuildOverlay;
  Parts: TStringArray;

  procedure Add(const Part: string);
  begin
    SetLength(Parts, Length(Parts) + 1);
    Parts[High(Parts)] := '`' + Part + '`';
  end;

begin
  if not TryGetBuiltInProfile(Name, Build) then
    raise ENikError.CreateFmt('`%s` is no built-in profile.', [Name]);
  Parts := nil;
  if Build.HasDefines then
    Add('defines: [' + string.Join(', ', Build.Defines) + ']');
  if Build.HasDebugInfo then
    Add('debugInfo: ' + Build.DebugInfo);
  if Build.HasAssertions then
    Add('assertions: ' + LowerCase(BoolToStr(Build.Assertions, True)));
  if Build.HasChecks then
    Add('checks: [' + string.Join(', ', Build.Checks) + ']');
  if Build.HasOptimization then
    Add('optimization: ' + IntToStr(Build.Optimization));
  if Build.HasSmartLink then
    Add('smartLink: ' + LowerCase(BoolToStr(Build.SmartLink, True)));
  if Build.HasStripSymbols then
    Add('stripSymbols: ' + LowerCase(BoolToStr(Build.StripSymbols, True)));
  Result := 'Built-in defaults: ' + string.Join(', ', Parts);
  if not Build.HasOptimization then
    Result := Result + '; no optimization level (the compiler default)';
  Result := Result + '.';
end;

function ManifestBuiltInProfileSpecs: TManifestKeySpecArray;
begin
  Result := nil;
  AppendKeySpec(Result, MakeKeySpec('debug', mvkMapping, 'profile overlay', '', '',
    'Default development profile (`-dDEBUG`, `dwarf2`, assertions & runtime checks).',
    DescribeBuiltInProfile('debug')));
  AppendKeySpec(Result, MakeKeySpec('release', mvkMapping, 'profile overlay', '', '',
    'Optimized production profile (`-dRELEASE`, `-O2`, smart-linking & symbol stripping).',
    DescribeBuiltInProfile('release')));
end;

function IsAdditiveManifestListField(const FieldPath: string): Boolean;
begin
  Result :=
    (FieldPath = 'build.modeSwitches') or
    (FieldPath = 'build.unitPaths') or
    (FieldPath = 'build.includePaths') or
    (FieldPath = 'build.libraryPaths') or
    (FieldPath = 'build.objectPaths') or
    (FieldPath = 'build.resourcePaths') or
    (FieldPath = 'build.excludePaths') or
    (FieldPath = 'build.defines') or
    (FieldPath = 'build.undefines') or
    (FieldPath = 'build.checks') or
    (FieldPath = 'warnings.suppress') or
    (FieldPath = 'build.linkLibraries') or
    (FieldPath = 'build.linkerArgs') or
    (FieldPath = 'build.fpcArgs') or
    (FieldPath = 'windows.resources') or
    (FieldPath = 'windows.info.flags') or
    (FieldPath = 'windows.manifest.supportedOS');
end;

function ManifestFieldEnumSpecs(const FieldPath: string; AllowReset: Boolean): TManifestEnumSpecArray;
var
  I: Integer;
  Mode: TFpcMode;
  ModeInfo: TFpcModeInfo;
  ModeDetail: string;
  DbgFmt: TFpcDebugInfoFormat;
  DbgSpec: TFpcDebugInfoSpec;
  Chk: TFpcRuntimeCheck;
  ChkInfo: TFpcRuntimeCheckInfo;
  Sw: TFpcModeSwitch;
  SwInfo: TFpcModeSwitchInfo;
begin
  Result := nil;

  if FieldPath = 'root.schemaVersion' then
  begin
    AppendEnumSpec(Result, '1', 'nik.yaml schema v1', 'Current declarative Nikrun manifest schema version.');
    Exit;
  end;

  if FieldPath = 'toolchain.target' then
  begin
    AppendEnumSpec(Result, TargetNative, 'Host CPU & OS (default)', 'Targets the current host machine architecture and operating system.');
    for I := Low(SupportedTargets) to High(SupportedTargets) do
      AppendEnumSpec(Result, SupportedTargets[I].Platform.Triplet,
        SupportedTargets[I].DisplayName + ' (' +
          FpcFlagValue(ffTargetCpu, SupportedTargets[I].Platform.CpuArchName) + ' ' +
          FpcFlagValue(ffTargetOs, SupportedTargets[I].Platform.OsName) + ')',
        SupportedTargets[I].Description);
    Exit;
  end;

  if FieldPath = 'build.mode' then
  begin
    for Mode := Low(TFpcMode) to High(TFpcMode) do
    begin
      ModeInfo := FpcModeInfo(Mode);
      ModeDetail := FpcModeArg(Mode);
      if ModeInfo.IsDefault then
        ModeDetail := ModeDetail + ' (default)';
      AppendEnumSpec(Result, ModeInfo.Name, ModeDetail, ModeInfo.Summary);
    end;
    Exit;
  end;

  if FieldPath = 'build.subsystem' then
  begin
    AppendEnumSpec(Result, 'console', 'Console application (default)', 'Standard terminal application with `stdin`/`stdout`/`stderr` streams.');
    AppendEnumSpec(Result, 'gui', 'GUI application (' + FpcFlagOn(ffWinGuiApp) + ' on Windows)',
      'Graphical Windows subsystem application without an attached console window (`' + FpcFlagOn(ffWinGuiApp) + '`).');
    Exit;
  end;

  if FieldPath = 'build.pic' then
  begin
    AppendEnumSpec(Result, 'auto', 'Automatic PIC (default)',
      'Enables `' + FpcFlagOn(ffPic) + '` automatically for `library` targets on Unix platforms.');
    AppendEnumSpec(Result, 'true', 'Force PIC (' + FpcFlagOn(ffPic) + ')',
      'Always generate position-independent code (`' + FpcFlagOn(ffPic) + '`).');
    AppendEnumSpec(Result, 'false', 'Disable PIC (' + FpcFlagOff(ffPic) + ')',
      'Explicitly disable position-independent code (`' + FpcFlagOff(ffPic) + '`).');
    Exit;
  end;

  if FieldPath = 'build.debugInfo' then
  begin
    for DbgFmt := Low(TFpcDebugInfoFormat) to High(TFpcDebugInfoFormat) do
    begin
      DbgSpec := FpcDebugInfoSpec(DbgFmt);
      AppendEnumSpec(Result, DbgSpec.Name, DbgSpec.FlagLabel + DbgSpec.DetailSuffix, DbgSpec.Summary);
    end;
    Exit;
  end;

  if FieldPath = 'build.optimization' then
  begin
    AppendEnumSpec(Result, '0', FpcFlagOff(ffOptimization) + ' (no optimization)', 'Fastest compilation and most accurate step-by-step debugging.');
    AppendEnumSpec(Result, '1', FpcFlagValue(ffOptimization, '1') + ' (level 1)', 'Debugger-friendly basic optimizations.');
    AppendEnumSpec(Result, '2', FpcFlagValue(ffOptimization, '2') + ' (release default)', 'Standard production optimizations (`-O2`).');
    AppendEnumSpec(Result, '3', FpcFlagValue(ffOptimization, '3') + ' (aggressive)', 'Aggressive loop/register optimizations (`-O3`).');
    AppendEnumSpec(Result, '4', FpcFlagValue(ffOptimization, '4') + ' (maximum)', 'Maximum optimization level (`-O4`; may reorder/inline aggressively).');
    AppendEnumSpec(Result, 'none', FpcFlagOff(ffOptimization) + ' (alias for 0)', 'Disable compiler optimizations.');
    AppendEnumSpec(Result, 'default', FpcFlagValue(ffOptimization, '2') + ' (alias for 2)', 'Use standard level 2 optimizations.');
    Exit;
  end;

  if (FieldPath = 'build.longStrings') or
     (FieldPath = 'build.cOperators') or
     (FieldPath = 'build.inline') or
     (FieldPath = 'build.includePathsFromUnitPaths') or
     (FieldPath = 'build.heaptrc') or
     (FieldPath = 'build.assertions') or
     (FieldPath = 'build.smartLink') or
     (FieldPath = 'build.stripSymbols') or
     (FieldPath = 'warnings.asErrors') or
     (FieldPath = 'warnings.hints') or
     (FieldPath = 'warnings.notes') or
     (FieldPath = 'depMapping.includePathsFromUnitPaths') or
     (FieldPath = 'windows.manifest.longPaths') or
     (FieldPath = 'windows.manifest.utf8') then
  begin
    AppendEnumSpec(Result, 'true', 'boolean', 'Enable this option.');
    AppendEnumSpec(Result, 'false', 'boolean', 'Disable this option.');
    Exit;
  end;

  if FieldPath = 'build.checks' then
  begin
    if AllowReset then
      AppendEnumSpec(Result, '$reset', 'Overlay list reset', 'Clears inherited `checks` from base/target layers before applying the remaining items.');
    for Chk := Low(TFpcRuntimeCheck) to High(TFpcRuntimeCheck) do
    begin
      ChkInfo := FpcRuntimeCheckInfo(Chk);
      AppendEnumSpec(Result, ChkInfo.Name, FpcFlagOn(ChkInfo.Flag) + ' (' + ChkInfo.ShortLabel + ')', ChkInfo.Summary);
    end;
    AppendEnumSpec(Result, 'all',
      FpcFlagOn(ffCheckRange) + ' ' + FpcFlagOn(ffCheckOverflow) + ' ' + FpcFlagOn(ffCheckIo) + ' ' + FpcFlagOn(ffCheckStack) + ' ' + FpcFlagOn(ffCheckObject),
      'Enable all runtime safety checks.');
    AppendEnumSpec(Result, 'none', 'Disable runtime checks', 'Clear and disable runtime safety checks.');
    Exit;
  end;

  if FieldPath = 'build.modeSwitches' then
  begin
    if AllowReset then
      AppendEnumSpec(Result, '$reset', 'Overlay list reset', 'Clears inherited `modeSwitches` before applying the remaining switches.');
    for Sw := Low(TFpcModeSwitch) to High(TFpcModeSwitch) do
    begin
      SwInfo := FpcModeSwitchInfo(Sw);
      AppendEnumSpec(Result, SwInfo.Name, FpcModeSwitchArg(Sw), SwInfo.Summary);
    end;
    Exit;
  end;

  if FieldPath = 'windows.info.flags' then
  begin
    if AllowReset then
      AppendEnumSpec(Result, '$reset', 'Overlay list reset', 'Clears inherited `windows.info.flags` before applying the remaining items.');
    AppendEnumSpec(Result, 'debug', 'VS_FF_DEBUG', 'Mark the Windows binary as a debug build in `VERSIONINFO`.');
    AppendEnumSpec(Result, 'prerelease', 'VS_FF_PRERELEASE', 'Mark the Windows binary as a pre-release build in `VERSIONINFO`.');
    AppendEnumSpec(Result, 'privateBuild', 'VS_FF_PRIVATEBUILD', 'Mark the Windows binary as a private build in `VERSIONINFO`.');
    Exit;
  end;

  if FieldPath = 'windows.manifest.executionLevel' then
  begin
    AppendEnumSpec(Result, 'asInvoker', 'asInvoker (default)', 'Run with the same permissions as the calling process.');
    AppendEnumSpec(Result, 'highestAvailable', 'highestAvailable', 'Run with the highest privileges available to the current user.');
    AppendEnumSpec(Result, 'requireAdministrator', 'requireAdministrator', 'Require UAC elevation to administrator privileges.');
    Exit;
  end;

  if FieldPath = 'windows.manifest.dpiAwareness' then
  begin
    AppendEnumSpec(Result, 'none', 'none (default)', 'No DPI awareness declaration in the application manifest.');
    AppendEnumSpec(Result, 'system', 'system', 'System-level DPI awareness (scaled when monitor DPI changes).');
    AppendEnumSpec(Result, 'perMonitor', 'perMonitor', 'Per-monitor DPI awareness (v1).');
    AppendEnumSpec(Result, 'perMonitorV2', 'perMonitorV2', 'Per-monitor v2 DPI awareness (recommended for modern Windows GUI apps).');
    Exit;
  end;

  if FieldPath = 'windows.manifest.supportedOS' then
  begin
    if AllowReset then
      AppendEnumSpec(Result, '$reset', 'Overlay list reset', 'Clears inherited `supportedOS` entries before applying the remaining items.');
    AppendEnumSpec(Result, 'win7', 'Windows 7', 'Declare compatibility with Windows 7.');
    AppendEnumSpec(Result, 'win8', 'Windows 8', 'Declare compatibility with Windows 8.');
    AppendEnumSpec(Result, 'win81', 'Windows 8.1', 'Declare compatibility with Windows 8.1.');
    AppendEnumSpec(Result, 'win10', 'Windows 10 / 11 (default)', 'Declare compatibility with Windows 10 and Windows 11.');
    Exit;
  end;

  if AllowReset and IsAdditiveManifestListField(FieldPath) then
    AppendEnumSpec(Result, '$reset', 'Overlay list reset', 'Clears inherited list items from earlier layers before appending subsequent items.');
end;

function ManifestFieldEnumValues(const FieldPath: string): TStringArray;
var
  Specs: TManifestEnumSpecArray;
  I: Integer;
begin
  Specs := ManifestFieldEnumSpecs(FieldPath, False);
  Result := nil;
  SetLength(Result, Length(Specs));
  for I := 0 to High(Specs) do
    Result[I] := Specs[I].Value;
end;

end.
