unit nik.manifest.schema;

{$mode objfpc}{$H+}

{ The keys nik.yaml allows in each section. The manifest reader validates against this table and the
  language server offers completion and hover from it, so both always know the same keys. }

interface

uses
  SysUtils, nik.manifest.types;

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

function ManifestScopeKeys(Scope: TManifestScope): TStringArray;

{ False for a key the section lists that a manifest of Kind still rejects ('package' builds no binary, so it
  has no 'entry', 'output' or 'windows'). }
function ManifestKeyAllowedForKind(const Key: string; Kind: TManifestKind): Boolean;

implementation

uses
  nik.types;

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
  BuildKeys: array[0..27] of string = (
    'mode', 'longStrings', 'cOperators', 'modeSwitches',
    'subsystem', 'pic', 'cpuType', 'fpuType', 'stackSize',
    'unitPaths', 'includePaths', 'includePathsFromUnitPaths', 'libraryPaths', 'objectPaths', 'resourcePaths',
    'defines', 'undefines',
    'debugInfo', 'heaptrc', 'assertions', 'checks',
    'warnings',
    'optimization', 'smartLink', 'stripSymbols', 'linkLibraries', 'linkerArgs', 'fpcArgs');
  WarningsKeys: array[0..3] of string = ('asErrors', 'hints', 'notes', 'suppress');
  DependencyKeys: array[0..8] of string = (
    'path', 'url', 'version', 'rev', 'branch', 'subpath', 'sha256', 'unitPaths', 'includePaths');
  TargetKeys: array[0..13] of string = (
    'unix', 'windows', 'win64', 'linux', 'darwin', 'macos',
    'x86_64', 'aarch64',
    'x86_64-win64', 'aarch64-win64',
    'x86_64-linux', 'aarch64-linux',
    'x86_64-darwin', 'aarch64-darwin');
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
    msTargets:         Result := ToArray(TargetKeys);
    msWindows:         Result := ToArray(WindowsKeys);
    msWindowsInfo:     Result := ToArray(WindowsInfoKeys);
    msWindowsManifest: Result := ToArray(WindowsManifestKeys);
  else
    raise ENikError.CreateFmt('Unsupported TManifestScope ordinal: %d', [Ord(Scope)]);
  end;
end;
{$pop}

function ManifestKeyAllowedForKind(const Key: string; Kind: TManifestKind): Boolean;
begin
  Result := (Kind <> mkPackage) or ((Key <> 'entry') and (Key <> 'output') and (Key <> 'windows'));
end;

end.
