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
  end;

implementation

uses
  Zipper, nik.sdk, nik.paths, nik.fs, nik.host, nik.sha256, nik.testkit;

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
  HostOsStr := GetHostOs;
  HostCpuStr := GetHostCpu;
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

  Updates := UpdateCompilers('3.3.1', HostOsStr, HostCpuStr, FileUrl(IndexPath),
    TSdkInstallOptions.Create(False, False, True));
  AssertEquals(1, Length(Updates));
  AssertTrue(Updates[0].Channel = scInsider);
  AssertEquals('updated', Updates[0].ActionName);
  AssertEquals('oldcommit', Updates[0].PreviousCommit);
  AssertEquals('newcommit', Updates[0].CurrentCommit);
  AssertFalse('superseded compiler directory was removed',
    DirectoryExists(JoinPath(JoinPath(JoinPath(FHome, 'sdk'), 'compilers'), OldCompId)));
  AssertEquals('updated 3.3.1 plus untouched 3.2.2 remain installed', 2, Length(ListInstalledCompilers));
end;

initialization
  RegisterTest(TSdkUpdateTests);

end.
