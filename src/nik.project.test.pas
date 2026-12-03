unit nik.project.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the lock that keeps parallel builds out of the same unit cache. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.fs, nik.project;

type
  TUnitCacheLockTests = class(TTestCase)
  private
    FRoot: string;
    FCacheDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestSecondBuildWaitsAndGivesUp;
    procedure TestLockIsFreeAgainAfterRelease;
    procedure TestLockFileLivesBesideTheCache;
  end;

implementation

uses
  nik.testkit;

procedure TUnitCacheLockTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-project-test');
  FCacheDir := FRoot + PathDelim + '.nik' + PathDelim + 'cache' + PathDelim + 'sdk-debug';
end;

procedure TUnitCacheLockTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

procedure TUnitCacheLockTests.TestSecondBuildWaitsAndGivesUp;
var
  First: IFileLock;
  Started: QWord;
begin
  First := AcquireUnitCacheLock(FCacheDir, 1000, True);
  AssertTrue(First <> nil);
  Started := GetTickCount64;
  try
    AcquireUnitCacheLock(FCacheDir, 300, True);
    Fail('Expected ENikError while another build holds the cache');
  except
    on E: ENikError do
    begin
      AssertTrue(E.Message, Pos('another nik', E.Message) > 0);
      AssertTrue(E.Message, Pos(First.LockPath, E.Message) > 0);
    end;
  end;
  AssertTrue('waited before giving up', GetTickCount64 - Started >= 250);
end;

procedure TUnitCacheLockTests.TestLockIsFreeAgainAfterRelease;
var
  Lock: IFileLock;
begin
  Lock := AcquireUnitCacheLock(FCacheDir, 1000, True);
  Lock := nil;
  Lock := AcquireUnitCacheLock(FCacheDir, 0, True);
  AssertTrue(Lock <> nil);
end;

procedure TUnitCacheLockTests.TestLockFileLivesBesideTheCache;
var
  Lock: IFileLock;
begin
  Lock := AcquireUnitCacheLock(FCacheDir + PathDelim, 1000, True);
  AssertEquals(FCacheDir + '.lock', Lock.LockPath);
  ForceDirectories(FCacheDir);
  DeleteDirectoryRecursive(FCacheDir);
  AssertTrue('emptying the cache keeps the lock', FileExists(Lock.LockPath));
end;

initialization
  RegisterTest(TUnitCacheLockTests);
end.
