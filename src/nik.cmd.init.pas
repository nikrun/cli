unit nik.cmd.init;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Pascaline.Cli.Command, nik.cmd, nik.manifest.types;

type
  { 'nik init': creates nik.yaml, a starter source file and .gitignore in the target directory. }
  TInitCommand = class(TReportingCommand)
  private
    procedure AddKindFlag(const FlagName, FlagDescription: string; IsHidden: Boolean);
    { The project kind selected by the kind flags; --program and --bin (and the other pairs) name the
      same kind. }
    function SelectedKind(Context: TCommandContext): TManifestKind;
  protected
    function CreateReporter(Context: TCommandContext): TReporter; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

  { What 'nik init' writes for one artifact kind: the starter source file and its Pascal identifier.
    The classes have no state; StarterFor gives the one of a kind. }
  TStarter = class
  public
    { The option of 'nik init' that selects the kind. }
    class function Flag: string; virtual; abstract;
    { Pascal identifier of the generated program or unit: a CamelCase form of the project name that is
      never a reserved word and, where MayHideStandardUnit, never a standard unit name. }
    class function Identifier(const ProjectName: string): string;
    { File name of the starter source in src/. }
    class function SourceFileName(const PasIdent: string): string; virtual;
    { The starter source in the given mode ('' for objfpc). }
    class function Source(const PasIdent, ProjectName, Mode: string): string; virtual; abstract;
  protected
    { A library or package unit named like a standard unit would hide it from every `uses` clause. }
    class function MayHideStandardUnit: Boolean; virtual;
    { Appended to a name that cannot be used as it is. }
    class function IdentifierSuffix: string; virtual;
    { The first line ('program X;'), the mode directive and the blank lines around it. }
    class function Header(const Keyword, PasIdent, Mode: string): string;
    { 'Hello from <project>' as the inside of a Pascal string literal. }
    class function Greeting(const ProjectName: string): string;
  end;

  TStarterClass = class of TStarter;

  TProgramStarter = class(TStarter)
  public
    class function Flag: string; override;
    class function SourceFileName(const PasIdent: string): string; override;
    class function Source(const PasIdent, ProjectName, Mode: string): string; override;
  protected
    class function MayHideStandardUnit: Boolean; override;
    class function IdentifierSuffix: string; override;
  end;

  TLibraryStarter = class(TStarter)
  public
    class function Flag: string; override;
    class function Source(const PasIdent, ProjectName, Mode: string): string; override;
  end;

  TPackageStarter = class(TStarter)
  public
    class function Flag: string; override;
    class function Source(const PasIdent, ProjectName, Mode: string): string; override;
  end;

{ The starter of Kind. }
function StarterFor(Kind: TManifestKind): TStarterClass;


{ The nik.yaml `nik init` writes: name, entry and FPC version plus the defaults of the template. }
function RenderInitializedManifestYaml(AKind: TManifestKind;
  const AProjectName, AEntryRelPath, AFpcVersion: string;
  AHasTemplate: Boolean; const ATemplate: TParsedTemplate): string;


{ Rejects (exit code 2) a template whose build.mode, in the base or in a target or profile, cannot
  compile the project kind: Free Pascal has no libraries or units in the modes iso and extendedpascal. }
procedure CheckTemplateModesForKind(Kind: TManifestKind; const Template: TParsedTemplate);

implementation

uses
  fpjson,
  nik.types,
  nik.host,
  nik.platform,
  nik.paths,
  nik.fs,
  nik.term,
  nik.cli,
  nik.sdk.config,
  nik.sdk.manager,
  nik.manifest.io,
  nik.manifest.kind,
  nik.manifest.resolve,
  nik.manifest.schema,
  nik.pkg.types,
  nik.pkg.source,
  nik.yaml,
  nik.fpc.catalog;

function SanitizePascalIdentifier(const ARawName: string): string;
var
  I: Integer;
  Ch: Char;
  CapNext: Boolean;
begin
  Result := '';
  CapNext := True;
  for I := 1 to Length(ARawName) do
  begin
    Ch := ARawName[I];
    if ((Ch >= 'A') and (Ch <= 'Z')) or ((Ch >= 'a') and (Ch <= 'z')) or
       ((Ch >= '0') and (Ch <= '9')) then
    begin
      if (Result = '') and (Ch >= '0') and (Ch <= '9') then
        Result := 'Project' + Ch
      else if CapNext and (Ch >= 'a') and (Ch <= 'z') then
        Result := Result + UpCase(Ch)
      else
        Result := Result + Ch;
      CapNext := False;
    end
    else
      CapNext := True;
  end;

  if Result = '' then
    Result := 'MainProject';
end;

function IsReservedPascalWord(const AIdent: string): Boolean;
const
  RESERVED: array[0..57] of string = (
    'and', 'array', 'as', 'asm', 'begin', 'case', 'class', 'const', 'constructor', 'destructor',
    'div', 'do', 'downto', 'else', 'end', 'except', 'exports', 'file', 'finalization', 'finally',
    'for', 'function', 'goto', 'if', 'implementation', 'in', 'inherited', 'initialization', 'inline',
    'interface', 'is', 'label', 'library', 'mod', 'nil', 'not', 'object', 'of', 'on', 'operator', 'or',
    'packed', 'procedure', 'program', 'property', 'raise', 'record', 'repeat', 'resourcestring', 'set',
    'shl', 'shr', 'string', 'then', 'threadvar', 'to', 'try', 'type');
var
  Lower: string;
  I: Integer;
begin
  Lower := LowerCase(AIdent);
  for I := Low(RESERVED) to High(RESERVED) do
    if RESERVED[I] = Lower then
      Exit(True);
  Result := (Lower = 'unit') or (Lower = 'uses') or (Lower = 'var') or (Lower = 'while') or
            (Lower = 'with') or (Lower = 'xor');
end;

function IsStandardUnitName(const AIdent: string): Boolean;
const
  UNITS: array[0..23] of string = (
    'system', 'sysutils', 'classes', 'types', 'math', 'strings', 'strutils', 'dateutils', 'variants',
    'contnrs', 'character', 'typinfo', 'process', 'fpjson', 'jsonparser', 'sockets', 'syncobjs',
    'windows', 'unix', 'baseunix', 'objpas', 'ctypes', 'getopts', 'inifiles');
var
  Lower: string;
  I: Integer;
begin
  Lower := LowerCase(AIdent);
  for I := Low(UNITS) to High(UNITS) do
    if UNITS[I] = Lower then
      Exit(True);
  Result := False;
end;

function FormatYamlScalar(const S: string; AForceQuote: Boolean = False): string;
begin
  if (not AForceQuote) and YamlPlainScalarSafe(S) then
    Exit(S);
  Result := YamlQuoteDouble(S);
end;

function FormatYamlBool(B: Boolean): string;
begin
  if B then
    Result := 'true'
  else
    Result := 'false';
end;

function FormatYamlInlineList(const AItems: TStringArray): string;
var
  I: Integer;
begin
  Result := '[';
  for I := 0 to High(AItems) do
  begin
    if I > 0 then
      Result := Result + ', ';
    // Inside [...] the flow indicators end a plain scalar.
    Result := Result + FormatYamlScalar(AItems[I], LastDelimiter(',[]{}', AItems[I]) > 0);
  end;
  Result := Result + ']';
end;

function FormatRawInlineList(const AItems: TStringArray): string;
var
  I: Integer;
begin
  Result := '[';
  for I := 0 to High(AItems) do
  begin
    if I > 0 then
      Result := Result + ', ';
    Result := Result + AItems[I];
  end;
  Result := Result + ']';
end;

function HasAnyWarningsOverlay(const AWarn: TWarningsOverlay): Boolean;
begin
  Result := AWarn.HasAsErrors or AWarn.HasHints or AWarn.HasNotes or AWarn.HasSuppress;
end;

function HasAnyBuildOverlay(const ABuild: TBuildOverlay): Boolean;
begin
  Result :=
    ABuild.HasMode or ABuild.HasLongStrings or ABuild.HasCOperators or ABuild.HasModeSwitches or
    ABuild.HasSubsystem or ABuild.HasPic or ABuild.HasCpuType or ABuild.HasFpuType or ABuild.HasStackSize or
    ABuild.HasUnitPaths or ABuild.HasIncludePaths or ABuild.HasIncludePathsFromUnitPaths or ABuild.HasLibraryPaths or
    ABuild.HasObjectPaths or ABuild.HasResourcePaths or
    ABuild.HasDefines or ABuild.HasUndefines or
    ABuild.HasDebugInfo or ABuild.HasHeaptrc or ABuild.HasAssertions or ABuild.HasChecks or
    HasAnyWarningsOverlay(ABuild.Warnings) or
    ABuild.HasOptimization or ABuild.HasSmartLink or ABuild.HasStripSymbols or
    ABuild.HasLinkLibraries or ABuild.HasLinkerArgs or ABuild.HasFpcArgs;
end;

{$push}{$warn 6018 off}
procedure EmitBuildSectionLines(ALines: TStringList; const AIndent: string;
  const ABuild: TBuildOverlay; AForceDefaultModeAndSrc: Boolean);
var
  SubIndent, WarnIndent, SubStr, PicStr: string;
begin
  if (not AForceDefaultModeAndSrc) and (not HasAnyBuildOverlay(ABuild)) then
    Exit;

  ALines.Add(AIndent + 'build:');
  SubIndent := AIndent + '  ';

  if ABuild.HasMode then
    ALines.Add(SubIndent + 'mode: ' + FormatYamlScalar(ABuild.Mode))
  else if AForceDefaultModeAndSrc then
    ALines.Add(SubIndent + 'mode: ' + FpcModeInfo(fmObjFpc).Name);

  if ABuild.HasLongStrings then
    ALines.Add(SubIndent + 'longStrings: ' + FormatYamlBool(ABuild.LongStrings));
  if ABuild.HasCOperators then
    ALines.Add(SubIndent + 'cOperators: ' + FormatYamlBool(ABuild.COperators));
  if ABuild.HasModeSwitches then
    ALines.Add(SubIndent + 'modeSwitches: ' + FormatYamlInlineList(ABuild.ModeSwitches));

  if ABuild.HasSubsystem then
  begin
    case ABuild.Subsystem of
      asConsole: SubStr := 'console';
      asGui:     SubStr := 'gui';
    else
      raise ENikError.CreateFmt('Unsupported TAppSubsystem ordinal: %d', [Ord(ABuild.Subsystem)]);
    end;
    ALines.Add(SubIndent + 'subsystem: ' + SubStr);
  end;

  if ABuild.HasPic then
  begin
    case ABuild.Pic of
      pmAuto: PicStr := 'auto';
      pmOn:   PicStr := 'true';
      pmOff:  PicStr := 'false';
    else
      raise ENikError.CreateFmt('Unsupported TPicMode ordinal: %d', [Ord(ABuild.Pic)]);
    end;
    ALines.Add(SubIndent + 'pic: ' + PicStr);
  end;

  if ABuild.HasCpuType then
    ALines.Add(SubIndent + 'cpuType: ' + FormatYamlScalar(ABuild.CpuType));
  if ABuild.HasFpuType then
    ALines.Add(SubIndent + 'fpuType: ' + FormatYamlScalar(ABuild.FpuType));
  if ABuild.HasStackSize then
    ALines.Add(SubIndent + 'stackSize: ' + IntToStr(ABuild.StackSize));

  if ABuild.HasUnitPaths then
    ALines.Add(SubIndent + 'unitPaths: ' + FormatYamlInlineList(ABuild.UnitPaths))
  else if AForceDefaultModeAndSrc then
    ALines.Add(SubIndent + 'unitPaths: [src]');

  if ABuild.HasIncludePaths then
    ALines.Add(SubIndent + 'includePaths: ' + FormatYamlInlineList(ABuild.IncludePaths));
  if ABuild.HasIncludePathsFromUnitPaths then
    ALines.Add(SubIndent + 'includePathsFromUnitPaths: ' + FormatYamlBool(ABuild.IncludePathsFromUnitPaths));
  if ABuild.HasLibraryPaths then
    ALines.Add(SubIndent + 'libraryPaths: ' + FormatYamlInlineList(ABuild.LibraryPaths));
  if ABuild.HasObjectPaths then
    ALines.Add(SubIndent + 'objectPaths: ' + FormatYamlInlineList(ABuild.ObjectPaths));
  if ABuild.HasResourcePaths then
    ALines.Add(SubIndent + 'resourcePaths: ' + FormatYamlInlineList(ABuild.ResourcePaths));

  if ABuild.HasDefines then
    ALines.Add(SubIndent + 'defines: ' + FormatYamlInlineList(ABuild.Defines));
  if ABuild.HasUndefines then
    ALines.Add(SubIndent + 'undefines: ' + FormatYamlInlineList(ABuild.Undefines));

  if ABuild.HasDebugInfo then
    ALines.Add(SubIndent + 'debugInfo: ' + FormatYamlScalar(ABuild.DebugInfo));
  if ABuild.HasHeaptrc then
    ALines.Add(SubIndent + 'heaptrc: ' + FormatYamlBool(ABuild.Heaptrc));
  if ABuild.HasAssertions then
    ALines.Add(SubIndent + 'assertions: ' + FormatYamlBool(ABuild.Assertions));
  if ABuild.HasChecks then
    ALines.Add(SubIndent + 'checks: ' + FormatYamlInlineList(ABuild.Checks));

  if HasAnyWarningsOverlay(ABuild.Warnings) then
  begin
    ALines.Add(SubIndent + 'warnings:');
    WarnIndent := SubIndent + '  ';
    if ABuild.Warnings.HasAsErrors then
      ALines.Add(WarnIndent + 'asErrors: ' + FormatYamlBool(ABuild.Warnings.AsErrors));
    if ABuild.Warnings.HasHints then
      ALines.Add(WarnIndent + 'hints: ' + FormatYamlBool(ABuild.Warnings.Hints));
    if ABuild.Warnings.HasNotes then
      ALines.Add(WarnIndent + 'notes: ' + FormatYamlBool(ABuild.Warnings.Notes));
    if ABuild.Warnings.HasSuppress then
      ALines.Add(WarnIndent + 'suppress: ' + FormatRawInlineList(ABuild.Warnings.Suppress));
  end;

  if ABuild.HasOptimization then
    ALines.Add(SubIndent + 'optimization: ' + IntToStr(ABuild.Optimization));
  if ABuild.HasSmartLink then
    ALines.Add(SubIndent + 'smartLink: ' + FormatYamlBool(ABuild.SmartLink));
  if ABuild.HasStripSymbols then
    ALines.Add(SubIndent + 'stripSymbols: ' + FormatYamlBool(ABuild.StripSymbols));
  if ABuild.HasLinkLibraries then
    ALines.Add(SubIndent + 'linkLibraries: ' + FormatYamlInlineList(ABuild.LinkLibraries));
  if ABuild.HasLinkerArgs then
    ALines.Add(SubIndent + 'linkerArgs: ' + FormatYamlInlineList(ABuild.LinkerArgs));
  if ABuild.HasFpcArgs then
    ALines.Add(SubIndent + 'fpcArgs: ' + FormatYamlInlineList(ABuild.FpcArgs));
end;
{$pop}

procedure EmitDependenciesSectionLines(ALines: TStringList; const AIndent: string;
  const ADeps: TDependencySpecArray);
var
  I: Integer;
  DepIndent, SubIndent, CompactVal: string;
  HasExtraFields: Boolean;
begin
  if Length(ADeps) = 0 then
    Exit;

  ALines.Add(AIndent + 'dependencies:');
  DepIndent := AIndent + '  ';
  SubIndent := DepIndent + '  ';
  for I := 0 to High(ADeps) do
  begin
    HasExtraFields := (ADeps[I].Tag <> '') or
                      (ADeps[I].Subpath <> '') or
                      (ADeps[I].Sha256 <> '') or
                      (Length(ADeps[I].UnitPaths) > 0) or
                      (Length(ADeps[I].IncludePaths) > 0) or
                      ((ADeps[I].Path <> '') and (ADeps[I].Url <> ''));

    CompactVal := '';
    if not HasExtraFields then
      CompactVal := DependencySourceOf(ADeps[I].Kind).CompactSpec(ADeps[I]);

    if CompactVal <> '' then
      ALines.Add(DepIndent + FormatYamlScalar(ADeps[I].Name) + ': ' + FormatYamlScalar(CompactVal))
    else
    begin
      ALines.Add(DepIndent + FormatYamlScalar(ADeps[I].Name) + ':');
      if ADeps[I].Url <> '' then
        ALines.Add(SubIndent + 'url: ' + FormatYamlScalar(ADeps[I].Url));
      if ADeps[I].Path <> '' then
        ALines.Add(SubIndent + 'path: ' + FormatYamlScalar(ADeps[I].Path));
      if ADeps[I].VersionSpec <> '' then
        ALines.Add(SubIndent + 'version: ' + FormatYamlScalar(ADeps[I].VersionSpec, True));
      if ADeps[I].Rev <> '' then
        ALines.Add(SubIndent + 'rev: ' + FormatYamlScalar(ADeps[I].Rev));
      if ADeps[I].Branch <> '' then
        ALines.Add(SubIndent + 'branch: ' + FormatYamlScalar(ADeps[I].Branch));
      if ADeps[I].Tag <> '' then
        ALines.Add(SubIndent + 'tag: ' + FormatYamlScalar(ADeps[I].Tag));
      if ADeps[I].Subpath <> '' then
        ALines.Add(SubIndent + 'subpath: ' + FormatYamlScalar(ADeps[I].Subpath));
      if ADeps[I].Sha256 <> '' then
        ALines.Add(SubIndent + 'sha256: ' + FormatYamlScalar(ADeps[I].Sha256));
      if Length(ADeps[I].UnitPaths) > 0 then
        ALines.Add(SubIndent + 'unitPaths: ' + FormatYamlInlineList(ADeps[I].UnitPaths));
      if Length(ADeps[I].IncludePaths) > 0 then
        ALines.Add(SubIndent + 'includePaths: ' + FormatYamlInlineList(ADeps[I].IncludePaths));
    end;
  end;
end;

procedure EmitSubOverlayLines(ALines: TStringList; const AIndent: string;
  const AOverlay: TManifestOverlay);
var
  HasTc: Boolean;
begin
  if AOverlay.HasVersion then
    ALines.Add(AIndent + 'version: ' + FormatYamlScalar(AOverlay.Version));

  HasTc := AOverlay.Toolchain.HasFpcVersion or AOverlay.Toolchain.HasTarget;
  if HasTc then
  begin
    ALines.Add(AIndent + 'toolchain:');
    if AOverlay.Toolchain.HasFpcVersion then
      ALines.Add(AIndent + '  fpc: ' + FormatYamlScalar(AOverlay.Toolchain.FpcVersion));
    if AOverlay.Toolchain.HasTarget then
      ALines.Add(AIndent + '  target: ' + FormatYamlScalar(AOverlay.Toolchain.Target));
  end;

  EmitBuildSectionLines(ALines, AIndent, AOverlay.Build, False);
  if AOverlay.HasDependencies then
    EmitDependenciesSectionLines(ALines, AIndent, AOverlay.Dependencies);
end;

function RenderInitializedManifestYaml(AKind: TManifestKind;
  const AProjectName, AEntryRelPath, AFpcVersion: string;
  AHasTemplate: Boolean; const ATemplate: TParsedTemplate): string;
var
  Lines: TStringList;
  RootKey, ProjVer: string;
  Base: TManifestOverlay;
  I: Integer;
begin
  RootKey := ArtifactKindOf(AKind).Name;
  if AHasTemplate then
    Base := ATemplate.Base
  else
    Base := Default(TManifestOverlay);

  if Base.HasVersion and (Trim(Base.Version) <> '') then
    ProjVer := Base.Version
  else
    ProjVer := '0.1.0';

  Lines := TStringList.Create;
  try
    Lines.Add(NIK_MANIFEST_SCHEMA_HEADER);
    Lines.Add('schemaVersion: 1');
    Lines.Add('');
    Lines.Add(RootKey + ':');
    Lines.Add('  name: ' + FormatYamlScalar(AProjectName));
    Lines.Add('  version: ' + FormatYamlScalar(ProjVer));

    if Base.HasDescription and (Trim(Base.Description) <> '') then
      Lines.Add('  description: ' + FormatYamlScalar(Base.Description, True));
    if Base.HasLicense and (Trim(Base.License) <> '') then
      Lines.Add('  license: ' + FormatYamlScalar(Base.License));
    if Base.HasRepository and (Trim(Base.Repository) <> '') then
      Lines.Add('  repository: ' + FormatYamlScalar(Base.Repository, True));
    if Base.HasAuthors and (Length(Base.Authors) > 0) then
      Lines.Add('  authors: ' + FormatYamlInlineList(Base.Authors));

    if ArtifactKindOf(AKind).ProducesBinary then
      Lines.Add('  entry: ' + FormatYamlScalar(AEntryRelPath));

    Lines.Add('');
    Lines.Add('  toolchain:');
    Lines.Add('    fpc: ' + FormatYamlScalar(AFpcVersion));
    if Base.Toolchain.HasTarget and (Trim(Base.Toolchain.Target) <> '') and
       (not SameText(Base.Toolchain.Target, TargetNative)) then
      Lines.Add('    target: ' + FormatYamlScalar(Base.Toolchain.Target));

    Lines.Add('');
    EmitBuildSectionLines(Lines, '  ', Base.Build, True);

    if Base.HasDependencies and (Length(Base.Dependencies) > 0) then
    begin
      Lines.Add('');
      EmitDependenciesSectionLines(Lines, '  ', Base.Dependencies);
    end;

    if AHasTemplate and (Length(ATemplate.Targets) > 0) then
    begin
      Lines.Add('');
      Lines.Add('  targets:');
      for I := 0 to High(ATemplate.Targets) do
      begin
        Lines.Add('    ' + FormatYamlScalar(ATemplate.Targets[I].Name) + ':');
        EmitSubOverlayLines(Lines, '      ', ATemplate.Targets[I].Overlay);
      end;
    end;

    if AHasTemplate and (Length(ATemplate.Profiles) > 0) then
    begin
      Lines.Add('');
      Lines.Add('  profiles:');
      for I := 0 to High(ATemplate.Profiles) do
      begin
        Lines.Add('    ' + FormatYamlScalar(ATemplate.Profiles[I].Name) + ':');
        EmitSubOverlayLines(Lines, '      ', ATemplate.Profiles[I].Overlay);
      end;
    end;

    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

{ The mode directive of the starter source: the same mode as build.mode in nik.yaml (a different one in
  the source would win over it), with long strings where the mode has short strings by default. }
function StarterModeDirective(const Mode: string): string;
var
  Lower: string;
  ParsedMode: TFpcMode;
begin
  Lower := LowerCase(Trim(Mode));
  if Lower = '' then
    ParsedMode := fmObjFpc
  else if not TryParseFpcMode(Lower, ParsedMode) then
    Exit(FpcDirectiveWithArg(fdMode, Lower, True));

  Result := FpcModeDirective(ParsedMode);
  if FpcModeInfo(ParsedMode).StarterNeedsLongStrings then
    Result := Result + FpcFlagDirectiveToggle(ffLongStrings, True);
end;

{ TStarter }

class function TStarter.Identifier(const ProjectName: string): string;
begin
  Result := SanitizePascalIdentifier(ProjectName);
  if IsReservedPascalWord(Result) or (MayHideStandardUnit and IsStandardUnitName(Result)) then
    Result := Result + IdentifierSuffix;
end;

class function TStarter.SourceFileName(const PasIdent: string): string;
begin
  Result := PasIdent + '.pas';
end;

class function TStarter.MayHideStandardUnit: Boolean;
begin
  Result := True;
end;

class function TStarter.IdentifierSuffix: string;
begin
  Result := 'Unit';
end;

class function TStarter.Header(const Keyword, PasIdent, Mode: string): string;
begin
  Result :=
    Keyword + ' ' + PasIdent + ';' + LineEnding +
    LineEnding +
    StarterModeDirective(Mode) + LineEnding +
    LineEnding;
end;

class function TStarter.Greeting(const ProjectName: string): string;
begin
  Result := 'Hello from ' + StringReplace(ProjectName, '''', '''''', [rfReplaceAll]);
end;

{ TProgramStarter }

class function TProgramStarter.Flag: string;
begin
  Result := '--program';
end;

class function TProgramStarter.SourceFileName(const PasIdent: string): string;
begin
  Result := 'main.pas';
end;

class function TProgramStarter.Source(const PasIdent, ProjectName, Mode: string): string;
begin
  Result := Header('program', PasIdent, Mode) +
    'begin' + LineEnding +
    '  WriteLn(''' + Greeting(ProjectName) + '!'');' + LineEnding +
    'end.' + LineEnding;
end;

class function TProgramStarter.MayHideStandardUnit: Boolean;
begin
  // A program is no unit: it may share the name of one.
  Result := False;
end;

class function TProgramStarter.IdentifierSuffix: string;
begin
  Result := 'App';
end;

{ TLibraryStarter }

class function TLibraryStarter.Flag: string;
begin
  Result := '--lib';
end;

class function TLibraryStarter.Source(const PasIdent, ProjectName, Mode: string): string;
begin
  Result := Header('library', PasIdent, Mode) +
    'function AddInts(A, B: Int32): Int32; cdecl;' + LineEnding +
    'begin' + LineEnding +
    '  AddInts := A + B;' + LineEnding +
    'end;' + LineEnding +
    LineEnding +
    'exports' + LineEnding +
    '  AddInts;' + LineEnding +
    LineEnding +
    'begin' + LineEnding +
    'end.' + LineEnding;
end;

{ TPackageStarter }

class function TPackageStarter.Flag: string;
begin
  Result := '--pkg';
end;

class function TPackageStarter.Source(const PasIdent, ProjectName, Mode: string): string;
begin
  Result := Header('unit', PasIdent, Mode) +
    'interface' + LineEnding +
    LineEnding +
    'function Greeting: string;' + LineEnding +
    LineEnding +
    'implementation' + LineEnding +
    LineEnding +
    'function Greeting: string;' + LineEnding +
    'begin' + LineEnding +
    '  Greeting := ''' + Greeting(ProjectName) + ''';' + LineEnding +
    'end;' + LineEnding +
    LineEnding +
    'end.' + LineEnding;
end;

const
  Starters: array[TManifestKind] of TStarterClass = (TProgramStarter, TLibraryStarter, TPackageStarter);

function StarterFor(Kind: TManifestKind): TStarterClass;
begin
  if (Ord(Kind) < Ord(Low(TManifestKind))) or (Ord(Kind) > Ord(High(TManifestKind))) then
    raise ENikError.CreateFmt('Unsupported TManifestKind ordinal: %d', [Ord(Kind)]);
  Result := Starters[Kind];
end;

procedure CheckTemplateModesForKind(Kind: TManifestKind; const Template: TParsedTemplate);
var
  KindFlag: string;

  procedure CheckMode(const Build: TBuildOverlay; const Where: string);
  var
    Lower: string;
    ParsedMode: TFpcMode;
  begin
    if not Build.HasMode then
      Exit;
    Lower := LowerCase(Trim(Build.Mode));
    if TryParseFpcMode(Lower, ParsedMode) and (not FpcModeInfo(ParsedMode).SupportsUnitsAndLibraries) then
      raise ENikError.CreateWithCode(Format(
        'Mode ''%s'' (%s in %s) cannot be used with %s: Free Pascal supports libraries and units only in the other modes. Choose another mode or create a program.',
        [Lower, Where, Template.TemplatePath, KindFlag]), 2);
  end;

var
  I: Integer;
begin
  if ArtifactKindOf(Kind).SupportsIsoModes then
    Exit;
  KindFlag := StarterFor(Kind).Flag;
  CheckMode(Template.Base.Build, 'build.mode');
  for I := 0 to High(Template.Targets) do
    CheckMode(Template.Targets[I].Overlay.Build, 'targets.' + Template.Targets[I].Name + '.build.mode');
  for I := 0 to High(Template.Profiles) do
    CheckMode(Template.Profiles[I].Overlay.Build, 'profiles.' + Template.Profiles[I].Name + '.build.mode');
end;

type
  { A project 'nik init' created. }
  TInitializedProject = record
    ProjectDir: string;
    ManifestPath: string;
    Kind: TManifestKind;
    Name: string;
    FpcVersion: string;
    TemplatePath: string;   // '' without a template
    CreatedFiles: TStringArray;
  end;

  { What 'nik init' reports. Errors are reported by TReportingCommand.Run (as a JSON object with --json). }
  TInitReporter = class(TReporter)
  public
    procedure Initialized(const Project: TInitializedProject); virtual; abstract;
  end;

  TInitTextReporter = class(TInitReporter)
  public
    procedure Initialized(const Project: TInitializedProject); override;
  end;

  TInitJsonReporter = class(TInitReporter)
  public
    function IsJson: Boolean; override;
    procedure Initialized(const Project: TInitializedProject); override;
  end;

{ TInitTextReporter }

procedure TInitTextReporter.Initialized(const Project: TInitializedProject);
begin
  WriteSuccess(Format('Initialized %s project ''%s'' (FPC %s) at %s',
    [ArtifactKindOf(Project.Kind).Name, Project.Name, Project.FpcVersion, Project.ManifestPath]));
  if Project.TemplatePath <> '' then
    WriteInfo('Applied template: ' + Project.TemplatePath);
end;

{ TInitJsonReporter }

function TInitJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TInitJsonReporter.Initialized(const Project: TInitializedProject);
var
  I: Integer;
  Root: TJSONObject;
  CreatedArr: TJSONArray;
begin
  Root := TJSONObject.Create;
  CreatedArr := TJSONArray.Create;
  try
    Root.Add('success', True);
    Root.Add('projectDir', Project.ProjectDir);
    Root.Add('manifestPath', Project.ManifestPath);
    Root.Add('kind', ArtifactKindOf(Project.Kind).Name);
    Root.Add('name', Project.Name);
    Root.Add('fpcVersion', Project.FpcVersion);
    Root.Add('usedTemplate', Project.TemplatePath <> '');
    if Project.TemplatePath <> '' then
      Root.Add('templatePath', Project.TemplatePath)
    else
      Root.Add('templatePath', TJSONNull.Create);
    for I := 0 to High(Project.CreatedFiles) do
      CreatedArr.Add(Project.CreatedFiles[I]);
    Root.Add('createdFiles', CreatedArr);
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TInitCommand }

constructor TInitCommand.Create;
begin
  inherited Create('init', 'Initialize a new Free Pascal project (nik.yaml)');
  Group := 'Project commands';
  Description := 'Creates a `nik.yaml` and a starter source file in the target directory.';
  Examples :=
    '```'#10 +
    'nik init'#10 +
    'nik init my-app --fpc 3.2.2'#10 +
    'nik init my-lib --lib'#10 +
    'nik init my-units --pkg'#10 +
    '```';
  AddArgument('dir', 'Target project directory (default: the current directory)', False, False);
  AddKindFlag('program', 'Initialize an executable application (default)', False);
  AddKindFlag('lib', 'Initialize a native shared library (.dll / .so / .dylib)', False);
  AddKindFlag('pkg', 'Initialize a reusable Object Pascal source unit package', False);
  AddKindFlag('bin', 'Same as --program', True);
  AddKindFlag('library', 'Same as --lib', True);
  AddKindFlag('package', 'Same as --pkg', True);
  AddFlag(StringFlag('name', #0, 'name', 'Project/package name (default: the directory name)'));
  AddFlag(StringFlag('fpc', #0, 'version', 'Exact Free Pascal SDK version (e.g. 3.2.2, 3.3.1)'));
  AddFlag(StringFlag('template', #0, 'file',
    'Template YAML file (default: ~/.nikrun/template.yaml if present)'));
  AddFlag(BoolFlag('force', 'f', 'Overwrite an existing nik.yaml (or nik.yml) file'));
  AddFlag(JsonFlag);
end;

procedure TInitCommand.AddKindFlag(const FlagName, FlagDescription: string; IsHidden: Boolean);
var
  Flag: TFlagSpec;
begin
  Flag := BoolFlag(FlagName, #0, FlagDescription);
  Flag.Hidden := IsHidden;
  AddFlag(Flag);
end;

function TInitCommand.CreateReporter(Context: TCommandContext): TReporter;
begin
  if JsonRequested(Context) then
    Result := TInitJsonReporter.Create
  else
    Result := TInitTextReporter.Create;
end;

function TInitCommand.SelectedKind(Context: TCommandContext): TManifestKind;
var
  Kinds: set of TManifestKind;
  Kind: TManifestKind;
  Count: Integer;
begin
  Kinds := [];
  if Context.FlagBool('program') or Context.FlagBool('bin') then
    Include(Kinds, mkProgram);
  if Context.FlagBool('lib') or Context.FlagBool('library') then
    Include(Kinds, mkLibrary);
  if Context.FlagBool('pkg') or Context.FlagBool('package') then
    Include(Kinds, mkPackage);

  Result := mkProgram;
  Count := 0;
  for Kind := Low(TManifestKind) to High(TManifestKind) do
    if Kind in Kinds then
    begin
      Result := Kind;
      Inc(Count);
    end;
  if Count > 1 then
    raise ENikError.Create('Cannot combine --program, --lib, and --pkg in a single ''nik init'' command.');
end;

function TInitCommand.Execute(Context: TCommandContext): Integer;
var
  DirArg, NameOverride, FpcOverride, TemplateOverride: string;
  Force, HasTemplate: Boolean;
  Project: TInitializedProject;
  PasIdent, ExistingManifest: string;
  EffMode, EntryRel, StarterPath, GitIgnorePath, YamlText: string;
  Template: TParsedTemplate;
  Validated: TParsedManifest;
  Starter: TStarterClass;

  procedure RecordCreatedFile(const FilePath: string);
  var
    N: Integer;
  begin
    N := Length(Project.CreatedFiles);
    SetLength(Project.CreatedFiles, N + 1);
    Project.CreatedFiles[N] := FilePath;
  end;

begin
  Project := Default(TInitializedProject);
  DirArg := '';
  if Length(Context.Args) > 0 then
    DirArg := Context.Args[0];
  NameOverride := Context.FlagString('name');
  FpcOverride := Context.FlagString('fpc');
  TemplateOverride := Context.FlagString('template');
  Force := Context.FlagBool('force');
  Project.Kind := SelectedKind(Context);

  if Trim(FpcOverride) <> '' then
  begin
    FpcOverride := Trim(FpcOverride);
    if not IsExactFpcVersion(FpcOverride) then
      raise ENikError.CreateFmt(
        'Invalid --fpc version ''%s'' (expected exact Free Pascal version such as ''3.2.2'' or ''3.3.1'').',
        [FpcOverride]);
  end;

  if Trim(DirArg) <> '' then
    Project.ProjectDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Trim(DirArg))))
  else
    Project.ProjectDir := ExcludeTrailingPathDelimiter(ExpandFileName(GetCurrentDir));

  // An existing manifest (nik.yaml or nik.yml) is the one --force replaces, so the project never
  // ends up with two of them.
  ExistingManifest := ManifestInDir(Project.ProjectDir);
  if (ExistingManifest <> '') and (not Force) then
    raise ENikError.CreateFmt(
      'Project manifest already exists in %s (pass --force to overwrite %s).',
      [Project.ProjectDir, ExtractFileName(ExistingManifest)]);
  if ExistingManifest <> '' then
    Project.ManifestPath := ExistingManifest
  else
    Project.ManifestPath := JoinPath(Project.ProjectDir, ManifestFileName);

  // Decide and check the project name before anything is detected, read or created.
  if Trim(NameOverride) <> '' then
    Project.Name := Trim(NameOverride)
  else
    Project.Name := ExtractFileName(Project.ProjectDir);
  if Trim(Project.Name) = '' then
    Project.Name := 'my-app';
  if not ArtifactKindOf(Project.Kind).IsValidName(Project.Name) then
    raise ENikError.CreateFmt(
      'Invalid project name ''%s'': use a plain name without path separators, ''..'', '':'' or wildcard characters (pass --name <NAME> to choose another).',
      [Project.Name]);

  // Load optional template (~/.nikrun/template.yaml or explicit --template)
  HasTemplate := False;
  Template := Default(TParsedTemplate);
  if Trim(TemplateOverride) <> '' then
  begin
    Template := LoadTemplateFile(TemplateOverride);
    Project.TemplatePath := Template.TemplatePath;
    HasTemplate := True;
  end
  else if FileExists(GetNikrunTemplateFile) then
  begin
    Template := LoadTemplateFile(GetNikrunTemplateFile);
    Project.TemplatePath := Template.TemplatePath;
    HasTemplate := True;
  end;
  if HasTemplate then
    CheckTemplateModesForKind(Project.Kind, Template);

  // Resolve concrete FPC version for nik.yaml
  if FpcOverride <> '' then
    Project.FpcVersion := FpcOverride
  else if HasTemplate and Template.Base.Toolchain.HasFpcVersion then
    Project.FpcVersion := Template.Base.Toolchain.FpcVersion
  else if not TryDetectInstalledHostVersion(Project.FpcVersion) then
    raise ENikError.CreateFmt(
      'Cannot determine Free Pascal version for nik.yaml (no SDK installed in %s and no toolchain.fpc in %s). Run ''nik sdk install 3.2.2'' first or pass ''--fpc <version>''.',
      [GetNikrunSdksDir, GetNikrunTemplateFile]);

  Starter := StarterFor(Project.Kind);
  PasIdent := Starter.Identifier(Project.Name);
  StarterPath := JoinPath(JoinPath(Project.ProjectDir, 'src'), Starter.SourceFileName(PasIdent));
  EntryRel := '';
  if ArtifactKindOf(Project.Kind).ProducesBinary then
    EntryRel := 'src/' + Starter.SourceFileName(PasIdent);

  YamlText := RenderInitializedManifestYaml(Project.Kind, Project.Name, EntryRel, Project.FpcVersion,
    HasTemplate, Template);

  // Self-verify generated nik.yaml against strict manifest schema + resolver before writing
  Validated := ParseManifestText(YamlText, Project.ManifestPath, Project.ProjectDir);
  ResolveManifestConfig(Validated, 'debug', GetHostPlatform, False,
    ArtifactKindOf(Project.Kind).ProducesBinary);

  // Everything is validated: only now touch the file system.
  EnsureDirExists(Project.ProjectDir);

  if HasTemplate and Template.Base.Build.HasMode then
    EffMode := Template.Base.Build.Mode
  else
    EffMode := FpcModeInfo(fmObjFpc).Name;

  if not FileExists(StarterPath) then
  begin
    EnsureDirExists(ExtractFileDir(StarterPath));
    WriteFileTextUtf8(StarterPath, Starter.Source(PasIdent, Project.Name, EffMode));
    RecordCreatedFile(StarterPath);
  end;

  GitIgnorePath := JoinPath(Project.ProjectDir, '.gitignore');
  if not FileExists(GitIgnorePath) then
  begin
    WriteFileTextUtf8(GitIgnorePath, '.nik/' + LineEnding);
    RecordCreatedFile(GitIgnorePath);
  end;

  WriteFileTextUtf8(Project.ManifestPath, YamlText);
  RecordCreatedFile(Project.ManifestPath);

  (Reporter as TInitReporter).Initialized(Project);
  Result := 0;
end;

end.
