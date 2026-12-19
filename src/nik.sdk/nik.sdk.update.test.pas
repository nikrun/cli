unit nik.sdk.update.test;

{ fpcunit tests for nik.sdk.update: snapshot updates and cleanup of superseded compiler directories. }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.sdk.component, nik.sdk.resolve, nik.sdk.update;

type
  TSdkUpdateTests = class(TTestCase)
  private
    FDir: string;
    FHome: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestUpdateCompilers;
    procedure TestUpdateSdkInstallsMissingDocsAndUpdatesExistingDocs;
  end;

implementation

uses
  Zipper, nik.sdk, nik.paths, nik.fs, nik.host, nik.sha256, nik.testkit,
  nik.sdk.component.targetunits, nik.sdk.component.docs, nik.sdk.resolve.cross, nik.sdk.resolve.docs;

procedure ZipDirFlat(const ZipPath, SourceDir: string);
var
  Zip: TZipper;

  procedure AddDir(const AbsDir, RelPrefix: string);
  var
    Rec: TSearchRec;
    AbsChild, RelChild: string;
  begin
    if FindFirst(JoinPath(AbsDir, '*'), faAnyFile, Rec) <> 0 then
      Exit;
    try
      repeat
        if (Rec.Name = '.') or (Rec.Name = '..') then
          Continue;
        AbsChild := JoinPath(AbsDir, Rec.Name);
        if RelPrefix <> '' then
          RelChild := RelPrefix + '/' + Rec.Name
        else
          RelChild := Rec.Name;
        if (Rec.Attr and faDirectory) <> 0 then
          AddDir(AbsChild, RelChild)
        else
          Zip.Entries.AddFileEntry(AbsChild, RelChild);
      until SysUtils.FindNext(Rec) <> 0;
    finally
      SysUtils.FindClose(Rec);
    end;
  end;

begin
  Zip := TZipper.Create;
  try
    Zip.FileName := ZipPath;
    AddDir(SourceDir, '');
    Zip.ZipAllFiles;
  finally
    Zip.Free;
  end;
end;

procedure TSdkUpdateTests.SetUp;
begin
  FDir := UniqueTempDir('nik-sdk-update');
  FHome := JoinPath(FDir, 'home');
  EnsureDirExists(FDir);
  SetNikrunHomeOverride(FHome);
end;

procedure TSdkUpdateTests.TearDown;
begin
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FDir);
end;

procedure TSdkUpdateTests.TestUpdateCompilers;
var
  MirrorDir, StagingSrc, ZipPath, IndexPath, HostOsStr, HostCpuStr, HostTrip, OldCompId, NewCompId: string;
  Updates: TCompilerUpdateItemArray;
begin
  HostOsStr := GetHostPlatform.OsName;
  HostCpuStr := GetHostPlatform.CpuArchName;
  HostTrip := HostCpuStr + '-' + HostOsStr;
  OldCompId := 'nikrun-fpc-sdk-3.3.1-old-' + HostTrip;
  NewCompId := 'nikrun-fpc-sdk-3.3.1-new-' + HostTrip;

  WriteFakeSdkBuild(FHome, OldCompId, '3.3.1', 'oldcommit', '2026-01-01T00:00:00Z');
  WriteFakeSdkBuild(FHome, 'nikrun-fpc-sdk-3.2.2-' + HostTrip, '3.2.2', 'c322', '2026-01-01T00:00:00Z');

  // Build a newer remote compiler zip in a temp mirror
  MirrorDir := JoinPath(FDir, 'mirror');
  StagingSrc := JoinPath(FDir, 'new-sdk-home');
  EnsureDirExists(MirrorDir);
  WriteFakeSdkBuild(StagingSrc, NewCompId, '3.3.1', 'newcommit', '2026-06-01T00:00:00Z');
  ZipPath := JoinPath(MirrorDir, NewCompId + '.zip');
  ZipDirFlat(ZipPath, JoinPath(JoinPath(JoinPath(StagingSrc, 'sdk'), 'compilers'), NewCompId));

  IndexPath := JoinPath(MirrorDir, 'index.json');
  WriteFileTextUtf8(IndexPath,
    '{"schemaVersion":1,"compilers":[{"id":"' + NewCompId + '","channel":"insider","fpc":{"version":"3.3.1"},' +
    '"git":{"commit":"newcommit"},"builtAtUtc":"2026-06-01T00:00:00Z",' +
    '"host":{"os":"' + HostOsStr + '","cpu":"' + HostCpuStr + '","triplet":"' + HostTrip + '"},' +
    '"fileName":"' + NewCompId + '.zip","sha256":"' + Sha256FileHex(ZipPath) + '",' +
    '"downloadUrl":"' + FileUrl(ZipPath) + '"}]}');

  Updates := UpdateCompilers('3.3.1', FileUrl(IndexPath),
    TSdkInstallOptions.Create(False, True));
  AssertEquals(1, Length(Updates));
  AssertTrue(Updates[0].Channel = scInsider);
  AssertEquals('updated', Updates[0].ActionName);
  AssertEquals('oldcommit', Updates[0].PreviousCommit);
  AssertEquals('newcommit', Updates[0].CurrentCommit);
  AssertFalse('superseded compiler directory was removed',
    DirectoryExists(JoinPath(JoinPath(JoinPath(FHome, 'sdk'), 'compilers'), OldCompId)));
  AssertEquals('updated 3.3.1 plus untouched 3.2.2 remain installed', 2, Length(ListInstalledCompilers));
end;

procedure TSdkUpdateTests.TestUpdateSdkInstallsMissingDocsAndUpdatesExistingDocs;
var
  MirrorDir, StagingComp, StagingDocs331, StagingDocs322, CompZip, DocsZip331, DocsZip322: string;
  IndexPath, HostOsStr, HostCpuStr, HostTrip, CompId331, OldDocs322Id, NewDocs322Id, Docs331Id: string;
  Res: TSdkUpdateResult;
  DocsList: TInstalledDocsArray;

  procedure WriteDocsStage(const TargetDir, DocsId, FpcVer, DocsCommit, BuiltAt: string; Channel: TSdkChannel);
  var
    M: TDocsManifest;
  begin
    EnsureDirExists(JoinPath(TargetDir, 'xml'));
    WriteFileTextUtf8(JoinPath(JoinPath(TargetDir, 'xml'), 'sysutils.xml'), '<fpdoc-descriptions/>');
    M := Default(TDocsManifest);
    M.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
    M.Id := DocsId;
    M.Channel := Channel;
    M.FpcVersion := FpcVer;
    M.FpcRef := 'main';
    M.GitRepo := 'https://gitlab.com/freepascal.org/fpc/documentation.git';
    M.GitRef := 'main';
    M.GitCommit := DocsCommit;
    M.BuiltAtUtc := BuiltAt;
    M.Paths.XmlDir := 'xml';
    M.WriteTo(TargetDir);
  end;

begin
  HostOsStr := GetHostPlatform.OsName;
  HostCpuStr := GetHostPlatform.CpuArchName;
  HostTrip := HostCpuStr + '-' + HostOsStr;
  CompId331 := 'nikrun-fpc-sdk-3.3.1-cur-' + HostTrip;
  Docs331Id := 'nikrun-fpc-docs-3.3.1-doc331';
  OldDocs322Id := 'nikrun-fpc-docs-3.2.2-old322';
  NewDocs322Id := 'nikrun-fpc-docs-3.2.2-new322';

  // Compiler 3.3.1 installed without docs; 3.2.2 has compiler + old docs
  WriteFakeSdkBuild(FHome, CompId331, '3.3.1', 'cur331', '2026-06-01T00:00:00Z');
  WriteFakeSdkBuild(FHome, 'nikrun-fpc-sdk-3.2.2-' + HostTrip, '3.2.2', 'cur322', '2026-06-01T00:00:00Z');
  WriteDocsStage(JoinPath(GetNikrunDocsDir, OldDocs322Id), OldDocs322Id, '3.2.2', 'olddoc322', '2026-01-01T00:00:00Z', scStable);

  MirrorDir := JoinPath(FDir, 'mirror-docs');
  StagingComp := JoinPath(FDir, 'stage-comp');
  StagingDocs331 := JoinPath(FDir, 'stage-docs-331');
  StagingDocs322 := JoinPath(FDir, 'stage-docs-322');
  EnsureDirExists(MirrorDir);

  WriteFakeSdkBuild(StagingComp, CompId331, '3.3.1', 'cur331', '2026-06-01T00:00:00Z');
  CompZip := JoinPath(MirrorDir, CompId331 + '.zip');
  ZipDirFlat(CompZip, JoinPath(JoinPath(JoinPath(StagingComp, 'sdk'), 'compilers'), CompId331));

  WriteDocsStage(StagingDocs331, Docs331Id, '3.3.1', 'doc331', '2026-12-15T00:00:00Z', scInsider);
  DocsZip331 := JoinPath(MirrorDir, Docs331Id + '.zip');
  ZipDirFlat(DocsZip331, StagingDocs331);

  WriteDocsStage(StagingDocs322, NewDocs322Id, '3.2.2', 'newdoc322', '2026-12-15T00:00:00Z', scStable);
  DocsZip322 := JoinPath(MirrorDir, NewDocs322Id + '.zip');
  ZipDirFlat(DocsZip322, StagingDocs322);

  IndexPath := JoinPath(MirrorDir, 'index.json');
  WriteFileTextUtf8(IndexPath,
    '{"schemaVersion":1,"compilers":[' +
    '{"id":"' + CompId331 + '","channel":"insider","fpc":{"version":"3.3.1"},"git":{"commit":"cur331"},' +
    '"builtAtUtc":"2026-06-01T00:00:00Z","host":{"os":"' + HostOsStr + '","cpu":"' + HostCpuStr + '","triplet":"' + HostTrip + '"},' +
    '"fileName":"' + CompId331 + '.zip","sha256":"' + Sha256FileHex(CompZip) + '","downloadUrl":"' + FileUrl(CompZip) + '"}],' +
    '"docs":[' +
    '{"id":"' + Docs331Id + '","channel":"insider","fpc":{"version":"3.3.1","ref":"main"},"git":{"ref":"main","commit":"doc331"},' +
    '"builtAtUtc":"2026-12-15T00:00:00Z","fileName":"' + Docs331Id + '.zip","sha256":"' + Sha256FileHex(DocsZip331) + '","downloadUrl":"' + FileUrl(DocsZip331) + '"},' +
    '{"id":"' + NewDocs322Id + '","channel":"stable","fpc":{"version":"3.2.2","ref":"release_3_2_2"},"git":{"ref":"release_3_2_4","commit":"newdoc322"},' +
    '"builtAtUtc":"2026-12-15T00:00:00Z","fileName":"' + NewDocs322Id + '.zip","sha256":"' + Sha256FileHex(DocsZip322) + '","downloadUrl":"' + FileUrl(DocsZip322) + '"}]}');

  Res := UpdateSdk('', FileUrl(IndexPath), TSdkInstallOptions.Create(False, True));
  AssertEquals(1, Length(Res.Compilers));
  AssertEquals('up_to_date', Res.Compilers[0].ActionName);
  AssertEquals(2, Length(Res.Docs));

  DocsList := ListInstalledDocs;
  AssertEquals(2, Length(DocsList));
  AssertEquals(Docs331Id, DocsList[0].Manifest.Id);
  AssertEquals(NewDocs322Id, DocsList[1].Manifest.Id);
  AssertFalse('superseded docs directory was removed',
    DirectoryExists(JoinPath(GetNikrunDocsDir, OldDocs322Id)));
end;

initialization
  RegisterTest(TSdkUpdateTests);

end.
