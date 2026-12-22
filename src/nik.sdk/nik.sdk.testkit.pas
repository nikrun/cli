unit nik.sdk.testkit;

{ Fake SDK components, a local SDK mirror and a collecting log sink for the tests of the SDK units (not part
  of nik). The component.json files are written as text, so that they do not depend on the code under test. }

interface

uses
  SysUtils, Classes, fpjson, nik.log, nik.sdk.component, nik.sdk.component.compiler, nik.sdk.component.targetunits,
  nik.sdk.component.crosstools, nik.sdk.component.sysroot, nik.sdk.component.docs;

{ Writes a fake component of Kind into Dir: component.json and the files that make it count as intact.
  Version is the Free Pascal version, the version of Cross-Tools or the baseline of a Sysroot. Triplet is the
  host of a Compiler or of Cross-Tools and the target of Target Units or a Sysroot; Documentation has none.
  Cross-Tools always target Linux. }
procedure WriteFakeComponent(const Dir: string; Kind: TSdkComponentKind; const Id, Version, Triplet: string;
  const Commit: string = ''; const BuiltAtUtc: string = '');
{ WriteFakeComponent into the place below the current nikrun home where the component would be installed;
  returns that folder. }
function InstallFakeComponent(Kind: TSdkComponentKind; const Id, Version, Triplet: string;
  const Commit: string = ''; const BuiltAtUtc: string = ''): string;

{ Writes the component.json with the fields of Manifest into Dir, for tests that need other paths than a fake
  component has. }
procedure WriteManifest(const Dir: string; const Manifest: TCompilerManifest); overload;
procedure WriteManifest(const Dir: string; const Manifest: TTargetUnitsManifest); overload;
procedure WriteManifest(const Dir: string; const Manifest: TCrossToolsManifest); overload;
procedure WriteManifest(const Dir: string; const Manifest: TSysrootManifest); overload;
procedure WriteManifest(const Dir: string; const Manifest: TDocsManifest); overload;

{ Packs the contents of SourceDir into ZipPath, below Prefix when given. }
procedure ZipDirectory(const ZipPath, SourceDir: string; const Prefix: string = '');

type
  { A folder with SDK archives and the index.json that lists them. }
  TFakeSdkMirror = class
  private
    FDir: string;
    FIndex: TJSONObject;
  public
    constructor Create(const Dir: string);
    destructor Destroy; override;
    { Adds the archive of a fake component. }
    procedure Add(Kind: TSdkComponentKind; const Id, Version, Triplet: string; const Commit: string = '';
      const BuiltAtUtc: string = '');
    { Adds the archive of the component in SourceDir. }
    procedure AddDirectory(Kind: TSdkComponentKind; const SourceDir: string);
    { The entry added last, to make it differ from its archive. }
    function LastEntry(Kind: TSdkComponentKind): TJSONObject;
    { Writes index.json and returns its URL. }
    function IndexUrl: string;
  end;

  { Collects the messages, one per line, as `kind: text`. }
  TCollectingLogSink = class(TLogSink)
  private
    FLines: TStringList;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Log(Kind: TLogKind; const Message: string); override;
    function Has(const Line: string): Boolean;
    function Text: string;
    procedure Clear;
  end;

implementation

uses
  Zipper, jsonparser, nik.paths, nik.fs, nik.sha256, nik.sdk, nik.testkit;

const
  INDEX_KEYS: array[TSdkComponentKind] of string = ('compilers', 'targetUnits', 'crossTools', 'sysroots', 'docs');

function PlatformJson(const Triplet: string): TJSONObject;
var
  Dash: Integer;
begin
  Dash := Pos('-', Triplet);
  Result := TJSONObject.Create;
  Result.Add('os', Copy(Triplet, Dash + 1, MaxInt));
  Result.Add('cpu', Copy(Triplet, 1, Dash - 1));
  Result.Add('triplet', Triplet);
end;

function ChannelOf(const Version: string): string;
begin
  if (Version <> '') and (Version[Length(Version)] in ['1', '3', '5', '7', '9']) then
    Result := 'insider'
  else
    Result := 'stable';
end;

procedure WriteFakeComponent(const Dir: string; Kind: TSdkComponentKind; const Id, Version, Triplet: string;
  const Commit: string; const BuiltAtUtc: string);
var
  Root, Git, Paths: TJSONObject;
begin
  Root := TJSONObject.Create;
  try
    Root.Add('schemaVersion', 1);
    Root.Add('kind', SdkComponentKindName(Kind));
    Root.Add('id', Id);
    Root.Add('builtAtUtc', BuiltAtUtc);
    Paths := TJSONObject.Create;
    Root.Add('paths', Paths);
    if Kind in [sckCompiler, sckTargetUnits, sckDocs] then
    begin
      Root.Add('channel', ChannelOf(Version));
      Root.Add('fpc', TJSONObject.Create(['version', Version]));
      Git := TJSONObject.Create;
      Git.Add('commit', Commit);
      Root.Add('git', Git);
    end;
    case Kind of
      sckCompiler:
        begin
          Root.Add('host', PlatformJson(Triplet));
          Paths.Add('bin', 'bin');
          Paths.Add('fpc', 'bin/fpcfake');
          Paths.Add('units', 'units');
          WriteFileTextUtf8(JoinPath(Dir, 'bin/fpcfake'), 'not a compiler');
        end;
      sckTargetUnits:
        begin
          Root.Add('target', PlatformJson(Triplet));
          Paths.Add('units', 'units');
          WriteFileTextUtf8(JoinPath(Dir, 'units/system.ppu'), 'ppu');
        end;
      sckCrossTools:
        begin
          Root.Add('version', Version);
          Root.Add('host', PlatformJson(Triplet));
          Root.Add('targetOs', 'linux');
          Root.Add('targets', TJSONArray.Create(['x86_64-linux', 'aarch64-linux']));
          Paths.Add('bin', 'bin');
          WriteFileTextUtf8(JoinPath(Dir, 'bin/readme'), 'tools');
        end;
      sckSysroot:
        begin
          Root.Add('baseline', Version);
          Root.Add('target', PlatformJson(Triplet));
          Paths.Add('sysroot', 'sysroot');
          WriteFileTextUtf8(JoinPath(Dir, 'sysroot/lib/libc.so.6'), 'libc');
        end;
    else
      Paths.Add('xml', 'xml');
      WriteFileTextUtf8(JoinPath(Dir, 'xml/sysutils.xml'), '<fpdoc-descriptions/>');
    end;
    WriteFileTextUtf8(ComponentManifestPath(Dir), Root.AsJSON);
  finally
    Root.Free;
  end;
end;

function InstallFakeComponent(Kind: TSdkComponentKind; const Id, Version, Triplet: string;
  const Commit: string; const BuiltAtUtc: string): string;
begin
  Result := JoinPath(SdkComponentRootDir(Kind), Id);
  WriteFakeComponent(Result, Kind, Id, Version, Triplet, Commit, BuiltAtUtc);
end;

{ Writes the fields that every kind has, with Fields and Paths, which it frees, into the component.json of Dir. }
procedure WriteManifestJson(const Dir: string; Kind: TSdkComponentKind; const Id, BuiltAtUtc: string;
  Fields, Paths: TJSONObject);
begin
  try
    Fields.Add('schemaVersion', SDK_COMPONENT_SCHEMA_VERSION);
    Fields.Add('kind', SdkComponentKindName(Kind));
    Fields.Add('id', Id);
    Fields.Add('builtAtUtc', BuiltAtUtc);
    Fields.Add('paths', Paths);
    WriteFileTextUtf8(ComponentManifestPath(Dir), Fields.AsJSON);
  finally
    Fields.Free;
  end;
end;

function PartsJson(const Os, Cpu, Triplet: string): TJSONObject;
begin
  Result := TJSONObject.Create(['os', Os, 'cpu', Cpu, 'triplet', Triplet]);
end;

function GitJson(const Repo, Ref, Commit: string): TJSONObject;
begin
  Result := TJSONObject.Create(['repo', Repo, 'ref', Ref, 'commit', Commit]);
end;

procedure WriteManifest(const Dir: string; const Manifest: TCompilerManifest);
var
  Paths, CrossCompilers: TJSONObject;
  Cross: TSdkCrossCompiler;
begin
  Paths := TJSONObject.Create(['bin', Manifest.Paths.BinDir, 'fpc', Manifest.Paths.FpcBinary,
    'ppc', Manifest.Paths.PpcBinary, 'fpcmkcfg', Manifest.Paths.FpcmkcfgBinary, 'units', Manifest.Paths.UnitsDir,
    'rtlSource', Manifest.Paths.RtlSourceDir, 'packagesSource', Manifest.Paths.PackagesSourceDir]);
  CrossCompilers := TJSONObject.Create;
  Paths.Add('crossCompilers', CrossCompilers);
  for Cross in Manifest.Paths.CrossCompilers do
    CrossCompilers.Add(Cross.TargetCpuArch, Cross.BinaryPath);
  WriteManifestJson(Dir, sckCompiler, Manifest.Id, Manifest.BuiltAtUtc, TJSONObject.Create([
    'channel', SdkChannelName(Manifest.Channel),
    'fpc', TJSONObject.Create(['version', Manifest.FpcVersion]),
    'git', GitJson(Manifest.GitRepo, Manifest.GitRef, Manifest.GitCommit),
    'host', PartsJson(Manifest.HostOs, Manifest.HostCpuArch, Manifest.HostTriplet)]), Paths);
end;

procedure WriteManifest(const Dir: string; const Manifest: TTargetUnitsManifest);
begin
  WriteManifestJson(Dir, sckTargetUnits, Manifest.Id, Manifest.BuiltAtUtc, TJSONObject.Create([
    'channel', SdkChannelName(Manifest.Channel),
    'fpc', TJSONObject.Create(['version', Manifest.FpcVersion]),
    'git', GitJson(Manifest.GitRepo, Manifest.GitRef, Manifest.GitCommit),
    'target', PartsJson(Manifest.TargetOs, Manifest.TargetCpuArch, Manifest.TargetTriplet)]),
    TJSONObject.Create(['units', Manifest.Paths.UnitsDir]));
end;

procedure WriteManifest(const Dir: string; const Manifest: TCrossToolsManifest);
var
  Targets: TJSONArray;
  Prefixes: TJSONObject;
  Target: string;
  I: Integer;
begin
  Targets := TJSONArray.Create;
  for Target in Manifest.Targets do
    Targets.Add(Target);
  Prefixes := TJSONObject.Create;
  for I := 0 to High(Manifest.Paths.Prefixes) do
    Prefixes.Add(Manifest.Paths.Prefixes[I].TargetTriplet, Manifest.Paths.Prefixes[I].Prefix);
  WriteManifestJson(Dir, sckCrossTools, Manifest.Id, Manifest.BuiltAtUtc, TJSONObject.Create([
    'version', Manifest.Version,
    'host', PartsJson(Manifest.HostOs, Manifest.HostCpuArch, Manifest.HostTriplet),
    'targetOs', Manifest.TargetOs, 'targets', Targets]),
    TJSONObject.Create(['bin', Manifest.Paths.BinDir, 'prefixes', Prefixes]));
end;

procedure WriteManifest(const Dir: string; const Manifest: TSysrootManifest);
begin
  WriteManifestJson(Dir, sckSysroot, Manifest.Id, Manifest.BuiltAtUtc, TJSONObject.Create([
    'baseline', Manifest.Baseline, 'distro', Manifest.Distro,
    'target', PartsJson(Manifest.TargetOs, Manifest.TargetCpuArch, Manifest.TargetTriplet)]),
    TJSONObject.Create(['sysroot', Manifest.Paths.SysrootDir, 'dynamicLinker', Manifest.Paths.DynamicLinker]));
end;

procedure WriteManifest(const Dir: string; const Manifest: TDocsManifest);
begin
  WriteManifestJson(Dir, sckDocs, Manifest.Id, Manifest.BuiltAtUtc, TJSONObject.Create([
    'channel', SdkChannelName(Manifest.Channel),
    'fpc', TJSONObject.Create(['version', Manifest.FpcVersion, 'ref', Manifest.FpcRef]),
    'git', GitJson(Manifest.GitRepo, Manifest.GitRef, Manifest.GitCommit)]),
    TJSONObject.Create(['xml', Manifest.Paths.XmlDir, 'examples', Manifest.Paths.ExamplesDir,
    'tex', Manifest.Paths.TexDir, 'syntax', Manifest.Paths.SyntaxDir, 'grammar', Manifest.Paths.GrammarFile]));
end;

procedure ZipDirectory(const ZipPath, SourceDir: string; const Prefix: string);
var
  Zip: TZipper;

  procedure AddDir(const AbsDir, RelPrefix: string);
  var
    Rec: TSearchRec;
    RelChild: string;
  begin
    if FindFirst(JoinPath(AbsDir, '*'), faAnyFile, Rec) <> 0 then
      Exit;
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        RelChild := Rec.Name;
        if RelPrefix <> '' then
          RelChild := RelPrefix + '/' + Rec.Name;
        if (Rec.Attr and faDirectory) <> 0 then
          AddDir(JoinPath(AbsDir, Rec.Name), RelChild)
        else
          Zip.Entries.AddFileEntry(JoinPath(AbsDir, Rec.Name), RelChild);
      until FindNext(Rec) <> 0;
    finally
      FindClose(Rec);
    end;
  end;

begin
  EnsureDirExists(ExtractFileDir(ZipPath));
  Zip := TZipper.Create;
  try
    Zip.FileName := ZipPath;
    AddDir(SourceDir, Prefix);
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
end;

{ TFakeSdkMirror }

constructor TFakeSdkMirror.Create(const Dir: string);
var
  Kind: TSdkComponentKind;
begin
  inherited Create;
  FDir := Dir;
  FIndex := TJSONObject.Create;
  FIndex.Add('schemaVersion', 1);
  for Kind := Low(TSdkComponentKind) to High(TSdkComponentKind) do
    FIndex.Add(INDEX_KEYS[Kind], TJSONArray.Create);
end;

destructor TFakeSdkMirror.Destroy;
begin
  FIndex.Free;
  inherited Destroy;
end;

procedure TFakeSdkMirror.Add(Kind: TSdkComponentKind; const Id, Version, Triplet: string; const Commit: string;
  const BuiltAtUtc: string);
var
  SourceDir: string;
begin
  SourceDir := JoinPath(JoinPath(FDir, 'src'), Id);
  WriteFakeComponent(SourceDir, Kind, Id, Version, Triplet, Commit, BuiltAtUtc);
  AddDirectory(Kind, SourceDir);
end;

procedure TFakeSdkMirror.AddDirectory(Kind: TSdkComponentKind; const SourceDir: string);
var
  Entry: TJSONObject;
  ZipPath: string;
begin
  // The index lists a component with the fields of its component.json plus those of the archive
  Entry := GetJSON(ReadFileTextUtf8(ComponentManifestPath(SourceDir))) as TJSONObject;
  FIndex.Arrays[INDEX_KEYS[Kind]].Add(Entry);
  ZipPath := JoinPath(FDir, Entry.Strings['id'] + '.zip');
  ZipDirectory(ZipPath, SourceDir);
  Entry.Add('fileName', ExtractFileName(ZipPath));
  Entry.Add('sha256', Sha256FileHex(ZipPath));
  Entry.Add('downloadUrl', FileUrl(ZipPath));
end;

function TFakeSdkMirror.LastEntry(Kind: TSdkComponentKind): TJSONObject;
var
  Entries: TJSONArray;
begin
  Entries := FIndex.Arrays[INDEX_KEYS[Kind]];
  Result := Entries.Objects[Entries.Count - 1];
end;

function TFakeSdkMirror.IndexUrl: string;
var
  IndexPath: string;
begin
  IndexPath := JoinPath(FDir, 'index.json');
  WriteFileTextUtf8(IndexPath, FIndex.AsJSON);
  Result := FileUrl(IndexPath);
end;

{ TCollectingLogSink }

constructor TCollectingLogSink.Create;
begin
  inherited Create;
  FLines := TStringList.Create;
end;

destructor TCollectingLogSink.Destroy;
begin
  FLines.Free;
  inherited Destroy;
end;

procedure TCollectingLogSink.Log(Kind: TLogKind; const Message: string);
const
  KIND_NAMES: array[TLogKind] of string = ('step', 'info', 'success', 'warn', 'note');
begin
  FLines.Add(KIND_NAMES[Kind] + ': ' + Message);
end;

function TCollectingLogSink.Has(const Line: string): Boolean;
begin
  Result := FLines.IndexOf(Line) >= 0;
end;

function TCollectingLogSink.Text: string;
begin
  Result := FLines.Text;
end;

procedure TCollectingLogSink.Clear;
begin
  FLines.Clear;
end;

end.
