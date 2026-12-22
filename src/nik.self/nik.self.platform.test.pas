unit nik.self.platform.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.self.platform;

type
  { The class for Linux and macOS works on files only, so these tests run on Windows as well. }
  TUnixSelfPlatformTests = class(TTestCase)
  private
    FHome: string;
    FPlatform: TSelfPlatform;
    function Profile(const Name: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestExistingProfilesAreChanged;
    procedure TestABlockWithoutAnEndTakesNoLinesAlong;
    procedure TestAProfileIsCreatedWhenThereIsNone;
    procedure TestOtherDirectoriesAreNamedInFull;
    procedure TestADirectoryInPathIsLeftAlone;
    procedure TestNoAppListAndPlainRemoval;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.self.shellpath, nik.testkit;

const
  HomeBlock = SelfProfileMarkerStart + #10'export PATH="$HOME/.nikrun/bin:$PATH"'#10 + SelfProfileMarkerEnd + #10;

type
  THomeSelfPlatform = class(TUnixSelfPlatform)
  protected
    function UserHomeDir: string; override;
  public
    Home: string;
  end;

function THomeSelfPlatform.UserHomeDir: string;
begin
  Result := Home;
end;

function TUnixSelfPlatformTests.Profile(const Name: string): string;
begin
  Result := JoinPath(FHome, Name);
end;

procedure TUnixSelfPlatformTests.SetUp;
begin
  FHome := UniqueTempDir('nik-self-platform');
  EnsureDirExists(FHome);
  FPlatform := THomeSelfPlatform.Create;
  THomeSelfPlatform(FPlatform).Home := FHome;
end;

procedure TUnixSelfPlatformTests.TearDown;
begin
  FreeAndNil(FPlatform);
  DeleteDirectoryRecursive(FHome);
end;

procedure TUnixSelfPlatformTests.TestExistingProfilesAreChanged;
var
  BinDir: string;
  Change: TSelfPathChange;
begin
  BinDir := JoinPath(FHome, '.nikrun/bin');
  WriteFileTextUtf8(Profile('.zshrc'), 'a=1'#10);
  WriteFileTextUtf8(Profile('.bashrc'), 'b=2'#10);
  WriteFileTextUtf8(Profile('.bash_profile'), HomeBlock + 'c=3'#10);

  Change := FPlatform.AddToUserPath(BinDir);
  AssertTrue(Change.Changed);
  AssertFalse(Change.AlreadyOnPath);
  AssertEquals(Profile('.zshrc') + '|' + Profile('.bashrc'), string.Join('|', Change.Profiles));
  AssertEquals('a=1'#10#10 + HomeBlock, ReadFileTextUtf8(Profile('.zshrc')));
  AssertFalse('no profile is added', FileExists(Profile('.profile')));

  Change := FPlatform.AddToUserPath(BinDir);
  AssertFalse('the second time nothing changes', Change.Changed);
  AssertEquals(0, Length(Change.Profiles));

  Change := FPlatform.RemoveFromUserPath(BinDir);
  AssertTrue(Change.Changed);
  AssertEquals(Profile('.zshrc') + '|' + Profile('.bashrc') + '|' + Profile('.bash_profile'),
    string.Join('|', Change.Profiles));
  AssertEquals('a=1'#10, ReadFileTextUtf8(Profile('.zshrc')));
  AssertEquals('c=3'#10, ReadFileTextUtf8(Profile('.bash_profile')));
  AssertFalse(FPlatform.RemoveFromUserPath(BinDir).Changed);
end;

procedure TUnixSelfPlatformTests.TestABlockWithoutAnEndTakesNoLinesAlong;
const
  Damaged = SelfProfileMarkerStart + #10'export PATH="$HOME/.nikrun/bin:$PATH"'#10'alias b=2'#10;
var
  BinDir: string;
begin
  BinDir := JoinPath(FHome, '.nikrun/bin');
  WriteFileTextUtf8(Profile('.zshrc'), Damaged);
  AssertTrue(FPlatform.AddToUserPath(BinDir).Changed);
  AssertEquals(Damaged + #10 + HomeBlock, ReadFileTextUtf8(Profile('.zshrc')));
  AssertTrue(FPlatform.RemoveFromUserPath(BinDir).Changed);
  AssertEquals(Damaged, ReadFileTextUtf8(Profile('.zshrc')));
end;

procedure TUnixSelfPlatformTests.TestAProfileIsCreatedWhenThereIsNone;
var
  Change: TSelfPathChange;
begin
  Change := FPlatform.AddToUserPath(JoinPath(FHome, '.nikrun/bin'));
  AssertEquals(Profile('.profile'), string.Join('|', Change.Profiles));
  AssertEquals(HomeBlock, ReadFileTextUtf8(Profile('.profile')));
end;

procedure TUnixSelfPlatformTests.TestOtherDirectoriesAreNamedInFull;
var
  BinDir: string;
begin
  BinDir := JoinPath(FHome, 'elsewhere/bin');
  WriteFileTextUtf8(Profile('.zshrc'), HomeBlock);
  AssertFalse('the block of another nikrun home stays', FPlatform.RemoveFromUserPath(BinDir).Changed);
  FPlatform.AddToUserPath(BinDir);
  AssertEquals(SelfProfileMarkerStart + #10'export PATH="' + BinDir + ':$PATH"'#10 + SelfProfileMarkerEnd + #10,
    ReadFileTextUtf8(Profile('.zshrc')));
end;

procedure TUnixSelfPlatformTests.TestADirectoryInPathIsLeftAlone;
var
  Dirs: TStringArray;
  Change: TSelfPathChange;
begin
  Dirs := GetEnvironmentVariable('PATH').Split([PathSeparator], TStringSplitOptions.ExcludeEmpty);
  Change := FPlatform.AddToUserPath(Dirs[0]);
  AssertTrue(Change.AlreadyOnPath);
  AssertFalse(Change.Changed);
  AssertFalse(FileExists(Profile('.profile')));
end;

procedure TUnixSelfPlatformTests.TestNoAppListAndPlainRemoval;
var
  Location: TSelfLocation;
  Message: string;
begin
  Location.NikrunHome := FHome;
  Location.BinDir := FHome;
  Location.BinaryPath := JoinPath(FHome, 'nik');
  AssertFalse(FPlatform.RegisterApp(Location, '1.0.0'));
  AssertFalse(FPlatform.UnregisterApp(Location));

  WriteFileTextUtf8(Location.BinaryPath, 'nik');
  AssertEquals('nothing is left for later', '', FPlatform.RemoveBinary(Location, True).BinaryPath);
  AssertFalse(FileExists(Location.BinaryPath));

  Message := '';
  try
    FPlatform.RemoveBinary(Location, False);
  except
    on E: ENikError do
      Message := E.Message;
  end;
  AssertEquals('Failed to delete `' + Location.BinaryPath + '`. Ensure no process is locking it.', Message);
end;

initialization
  RegisterTest(TUnixSelfPlatformTests);

end.
