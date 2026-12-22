unit nik.sdk.component.test;

{ fpcunit tests for nik.sdk.component: kind tables, component.json validation and kind detection,
  and TSdkComponentList ownership and sorting. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry, fpjson, nik.types, nik.sdk.component, nik.sdk.buildinfo;

type
  TSdkComponentTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestComponentKindTablesAndRootDirs;
    procedure TestParseComponentJsonHeaderAndKindMismatch;
    procedure TestDetectDirectoryAndZipComponentKind;
    procedure TestComponentListOwnershipAndSort;
  end;

implementation

uses
  Zipper, nik.paths, nik.fs, nik.testkit;

type
  TDummyComponent = class(TSdkComponent)
  private
    FId: string;
    FOrder: Integer;
    FInstallPath: string;
  protected
    function GetInstallPath: string; override;
    procedure SetInstallPath(const Dir: string); override;
  public
    constructor Create(const ComponentId: string; OrderValue: Integer);
    class function Kind: TSdkComponentKind; override;
    class function LoadFrom(const Dir: string): TSdkComponent; override;
    function BuildInfo: TSdkBuildInfo; override;
    procedure CheckBeforeInstall(const SourceLabel: string); override;
    function IsInstalledIntact: Boolean; override;
  end;

constructor TDummyComponent.Create(const ComponentId: string; OrderValue: Integer);
begin
  inherited Create;
  FId := ComponentId;
  FOrder := OrderValue;
end;

class function TDummyComponent.Kind: TSdkComponentKind;
begin
  Result := sckSysroot;
end;

class function TDummyComponent.LoadFrom(const Dir: string): TSdkComponent;
begin
  Result := TDummyComponent.Create(ExtractFileName(Dir), 0);
end;

function TDummyComponent.GetInstallPath: string;
begin
  Result := FInstallPath;
end;

procedure TDummyComponent.SetInstallPath(const Dir: string);
begin
  FInstallPath := Dir;
end;

function TDummyComponent.BuildInfo: TSdkBuildInfo;
begin
  Result := Default(TSdkBuildInfo);
  Result.Id := FId;
  Result.FpcVersion := IntToStr(FOrder) + '.0.0';
end;

procedure TDummyComponent.CheckBeforeInstall(const SourceLabel: string);
begin
  if SourceLabel = '' then ;
end;

function TDummyComponent.IsInstalledIntact: Boolean;
begin
  Result := True;
end;

procedure ZipSingleEntry(const ZipPath, DiskFile, ArchiveEntryName: string);
var
  Zip: TZipper;
begin
  Zip := TZipper.Create;
  try
    Zip.FileName := ZipPath;
    Zip.Entries.AddFileEntry(DiskFile, ArchiveEntryName);
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
end;

procedure TSdkComponentTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-comp');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(JoinPath(FDir, 'home'));
end;

procedure TSdkComponentTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkComponentTests.TestComponentKindTablesAndRootDirs;
var
  Parsed: TSdkComponentKind;
  HomeDir: string;
begin
  HomeDir := GetNikrunHomeDir;
  AssertEquals('compiler', SdkComponentKindName(sckCompiler));
  AssertEquals('targetunits', SdkComponentKindName(sckTargetUnits));
  AssertEquals('crosstools', SdkComponentKindName(sckCrossTools));
  AssertEquals('sysroot', SdkComponentKindName(sckSysroot));
  AssertEquals('docs', SdkComponentKindName(sckDocs));

  AssertEquals('Compiler', SdkComponentKindLabel(sckCompiler));
  AssertEquals('Target Units', SdkComponentKindLabel(sckTargetUnits));
  AssertEquals('Cross-Tools', SdkComponentKindLabel(sckCrossTools));
  AssertEquals('Sysroot', SdkComponentKindLabel(sckSysroot));
  AssertEquals('Documentation', SdkComponentKindLabel(sckDocs));

  AssertEquals(JoinPath(JoinPath(HomeDir, 'sdk'), 'compilers'), SdkComponentRootDir(sckCompiler));
  AssertEquals(JoinPath(JoinPath(HomeDir, 'sdk'), 'targetunits'), SdkComponentRootDir(sckTargetUnits));
  AssertEquals(JoinPath(JoinPath(HomeDir, 'sdk'), 'crosstools'), SdkComponentRootDir(sckCrossTools));
  AssertEquals(JoinPath(JoinPath(HomeDir, 'sdk'), 'sysroots'), SdkComponentRootDir(sckSysroot));
  AssertEquals(JoinPath(JoinPath(HomeDir, 'sdk'), 'docs'), SdkComponentRootDir(sckDocs));

  AssertTrue(TryParseSdkComponentKind('compiler', Parsed));
  AssertTrue(Parsed = sckCompiler);
  AssertTrue(TryParseSdkComponentKind('TargetUnits', Parsed));
  AssertTrue(Parsed = sckTargetUnits);
  AssertTrue(TryParseSdkComponentKind('crosstools', Parsed));
  AssertTrue(Parsed = sckCrossTools);
  AssertTrue(TryParseSdkComponentKind('sysroot', Parsed));
  AssertTrue(Parsed = sckSysroot);
  AssertTrue(TryParseSdkComponentKind('docs', Parsed));
  AssertTrue(Parsed = sckDocs);
  AssertFalse(TryParseSdkComponentKind('targetpack', Parsed));
  AssertFalse(TryParseSdkComponentKind('', Parsed));
end;

procedure TSdkComponentTests.TestParseComponentJsonHeaderAndKindMismatch;
var
  Root: TJSONObject;
  Ver: Integer;
  Kind: TSdkComponentKind;
  Err: string;

  function ParseForKindError(const Json, SourceLabel: string; Expected: TSdkComponentKind): string;
  var
    Obj: TJSONObject;
    V: Integer;
  begin
    Result := '';
    Obj := nil;
    try
      try
        Obj := ParseComponentJsonForKind(Json, SourceLabel, Expected, V);
      except
        on E: ENikError do
          Result := E.Message;
      end;
    finally
      Obj.Free;
    end;
  end;

begin
  ParseComponentJsonHeader(#$EF#$BB#$BF'{"schemaVersion":1,"kind":"targetunits","id":"x"}', 'component.json',
    Root, Ver, Kind);
  try
    AssertEquals(1, Ver);
    AssertTrue(Kind = sckTargetUnits);
  finally
    Root.Free;
  end;

  Err := ParseForKindError('{"schemaVersion":1,"kind":"crosstools","id":"x"}',
    'component.json in /tmp/dir', sckTargetUnits);
  AssertEquals('component.json in /tmp/dir describes Cross-Tools, expected Target Units.', Err);

  Err := ParseForKindError('{"schemaVersion":1,"id":"x"}', 'component.json', sckCompiler);
  AssertTrue('missing kind fails', Pos('Missing `kind`', Err) > 0);

  Err := ParseForKindError('{"schemaVersion":2,"kind":"compiler"}', 'component.json', sckCompiler);
  AssertTrue('unsupported schemaVersion fails', Pos('schemaVersion', Err) > 0);

  Err := ParseForKindError('{"schemaVersion":1,"kind":"bogus"}', 'component.json', sckCompiler);
  AssertTrue('unknown kind fails', Pos('Unknown component kind', Err) > 0);
end;

procedure TSdkComponentTests.TestDetectDirectoryAndZipComponentKind;
var
  CompDir, FlatZip, WrappedZip, BadZip, DummyTxt: string;
  Err: string;
begin
  CompDir := JoinPath(FDir, 'src-dir');
  EnsureDirExists(CompDir);
  WriteFileTextUtf8(ComponentManifestPath(CompDir),
    '{"schemaVersion":1,"kind":"sysroot","id":"sysroot-1"}');

  AssertTrue(DetectDirectoryComponentKind(CompDir) = sckSysroot);
  AssertTrue(DetectLocalComponentKind(CompDir) = sckSysroot);

  FlatZip := JoinPath(FDir, 'flat.zip');
  ZipSingleEntry(FlatZip, ComponentManifestPath(CompDir), 'component.json');
  AssertTrue(DetectZipComponentKind(FlatZip) = sckSysroot);
  AssertTrue(DetectLocalComponentKind(FlatZip) = sckSysroot);

  WriteFileTextUtf8(ComponentManifestPath(CompDir),
    '{"schemaVersion":1,"kind":"crosstools","id":"tools-1"}');
  WrappedZip := JoinPath(FDir, 'wrapped.zip');
  ZipSingleEntry(WrappedZip, ComponentManifestPath(CompDir), 'tools-1/component.json');
  AssertTrue(DetectZipComponentKind(WrappedZip) = sckCrossTools);

  WriteFileTextUtf8(ComponentManifestPath(CompDir),
    '{"schemaVersion":1,"kind":"docs","id":"nikrun-fpc-docs-3.3.1-c4a4e0b0"}');
  AssertTrue(DetectDirectoryComponentKind(CompDir) = sckDocs);
  ZipSingleEntry(FlatZip, ComponentManifestPath(CompDir), 'component.json');
  AssertTrue(DetectZipComponentKind(FlatZip) = sckDocs);

  DummyTxt := JoinPath(FDir, 'readme.txt');
  WriteFileTextUtf8(DummyTxt, 'no manifest here');
  BadZip := JoinPath(FDir, 'bad.zip');
  ZipSingleEntry(BadZip, DummyTxt, 'readme.txt');
  Err := '';
  try
    DetectZipComponentKind(BadZip);
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('missing component.json in zip fails cleanly', Pos('component.json', Err) > 0);
end;

procedure TSdkComponentTests.TestComponentListOwnershipAndSort;
var
  List: TSdkComponentList;
  Extracted: TSdkComponent;
begin
  List := TSdkComponentList.Create(True);
  try
    List.Add(TDummyComponent.Create('second-a', 2));
    List.Add(TDummyComponent.Create('first', 1));
    List.Add(TDummyComponent.Create('second-b', 2));
    List.Sort;
    AssertEquals(3, List.Count);
    AssertEquals('first', List[0].Id);
    AssertEquals('stable sort preserves equal-order items', 'second-a', List[1].Id);
    AssertEquals('second-b', List[2].Id);

    Extracted := List.Extract(1);
    try
      AssertEquals('second-a', Extracted.Id);
      AssertEquals(2, List.Count);
    finally
      Extracted.Free;
    end;
  finally
    List.Free;
  end;
end;

initialization
  RegisterTest(TSdkComponentTests);

end.
