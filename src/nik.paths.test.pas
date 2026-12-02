unit nik.paths.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the manifest lookup in a directory and the list of unique directories. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.paths, nik.fs, nik.testkit;

type
  TManifestInDirTests = class(TTestCase)
  private
    FRoot: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestNoManifest;
    procedure TestYmlOnly;
    procedure TestYamlWinsOverYml;
  end;

  TAppendUniqueDirTests = class(TTestCase)
  published
    procedure TestSkipsEmptyAndRepeatedDirectories;
    procedure TestCaseOfDirectoriesFollowsThePlatform;
  end;

implementation

procedure TManifestInDirTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-paths-test');
  EnsureDirExists(FRoot);
end;

procedure TManifestInDirTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TManifestInDirTests.TestNoManifest;
begin
  AssertEquals('', ManifestInDir(FRoot));
  AssertEquals('', ManifestInDir(JoinPath(FRoot, 'missing')));
end;

procedure TManifestInDirTests.TestYmlOnly;
begin
  WriteFileTextUtf8(JoinPath(FRoot, AltManifestFileName), 'schemaVersion: 1');
  AssertEquals(JoinPath(FRoot, 'nik.yml'), ManifestInDir(FRoot));
end;

procedure TManifestInDirTests.TestYamlWinsOverYml;
begin
  WriteFileTextUtf8(JoinPath(FRoot, 'nik.yml'), 'schemaVersion: 1');
  WriteFileTextUtf8(JoinPath(FRoot, 'nik.yaml'), 'schemaVersion: 1');
  AssertEquals(JoinPath(FRoot, ManifestFileName), ManifestInDir(FRoot));
end;

procedure TAppendUniqueDirTests.TestSkipsEmptyAndRepeatedDirectories;
var
  Dirs: TStringArray;
begin
  Dirs := nil;
  AppendUniqueDir(Dirs, 'src' + DirectorySeparator);
  AppendUniqueDir(Dirs, '');
  AppendUniqueDir(Dirs, '  ');
  AppendUniqueDir(Dirs, 'src');
  AppendUniqueDir(Dirs, ' tests ');
  AssertEquals(2, Length(Dirs));
  AssertEquals('src', Dirs[0]);
  AssertEquals('tests', Dirs[1]);
end;

procedure TAppendUniqueDirTests.TestCaseOfDirectoriesFollowsThePlatform;
var
  Dirs: TStringArray;
begin
  Dirs := nil;
  AppendUniqueDir(Dirs, 'Src');
  AppendUniqueDir(Dirs, 'src');
  {$IFDEF WINDOWS}
  AssertEquals('Windows paths ignore case', 1, Length(Dirs));
  {$ELSE}
  AssertEquals('paths differing in case are different directories', 2, Length(Dirs));
  {$ENDIF}
end;

initialization
  RegisterTest(TManifestInDirTests);
  RegisterTest(TAppendUniqueDirTests);

end.
