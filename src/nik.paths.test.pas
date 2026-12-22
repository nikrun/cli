unit nik.paths.test;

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
    procedure TestPascalSourceFiles;
    procedure TestYmlOnly;
    procedure TestYamlWinsOverYml;
    procedure TestSearchUpwardsStopsBelowTheHomeDirectory;
    procedure TestSearchUpwardsOutsideTheHomeDirectory;
  end;

  TAppendUniqueDirTests = class(TTestCase)
  published
    procedure TestSkipsEmptyAndRepeatedDirectories;
    procedure TestCaseOfDirectoriesFollowsThePlatform;
    procedure TestSeparatorsDoNotMakeADirectoryNew;
  end;

  TSafePathTests = class(TTestCase)
  published
    procedure TestSafePathSegments;
    procedure TestSafeRelativePaths;
  end;

  TPathHelperTests = class(TTestCase)
  protected
    procedure TearDown; override;
  published
    procedure TestJoinPath;
    procedure TestSamePathText;
    procedure TestSamePath;
    procedure TestIsAbsolutePath;
    procedure TestExecutableSearchSkipsTheCurrentDirectory;
    procedure TestResolveRelativePath;
    procedure TestPathInside;
    procedure TestSeparatorNormalization;
    procedure TestHomeOverrideDecidesTheNikrunDirectories;
    procedure TestInspectSearchDirectoryPathFindsFirstMissingOrFileSegment;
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

procedure TManifestInDirTests.TestSearchUpwardsStopsBelowTheHomeDirectory;
var
  Home, Sub: string;
begin
  Home := JoinPath(FRoot, 'home');
  Sub := JoinPath(JoinPath(Home, 'proj'), 'src');
  ForceDirectories(Sub);
  // A stray manifest in the home directory or above it belongs to no project below
  WriteFileTextUtf8(JoinPath(FRoot, 'nik.yaml'), 'schemaVersion: 1');
  WriteFileTextUtf8(JoinPath(Home, 'nik.yaml'), 'schemaVersion: 1');
  AssertEquals('nothing below the home directory', '', FindManifestUpwards(Sub, Home));
  AssertEquals('the home directory itself as start', JoinPath(Home, 'nik.yaml'), FindManifestUpwards(Home, Home));
  WriteFileTextUtf8(JoinPath(JoinPath(Home, 'proj'), 'nik.yml'), 'schemaVersion: 1');
  AssertEquals('the nearest one', JoinPath(JoinPath(Home, 'proj'), 'nik.yml'),
    FindManifestUpwards(Sub + DirectorySeparator, Home));
end;

procedure TManifestInDirTests.TestSearchUpwardsOutsideTheHomeDirectory;
var
  Sub: string;
begin
  Sub := JoinPath(JoinPath(FRoot, 'work'), 'src');
  ForceDirectories(Sub);
  AssertEquals('none', '', FindManifestUpwards(Sub, JoinPath(FRoot, 'home')));
  WriteFileTextUtf8(JoinPath(FRoot, 'nik.yaml'), 'schemaVersion: 1');
  AssertEquals('up to the root', JoinPath(FRoot, 'nik.yaml'), FindManifestUpwards(Sub, JoinPath(FRoot, 'home')));
  AssertEquals('without a home directory', JoinPath(FRoot, 'nik.yaml'), FindManifestUpwards(Sub, ''));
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

procedure TAppendUniqueDirTests.TestSeparatorsDoNotMakeADirectoryNew;
var
  Dirs: TStringArray;
begin
  // A directory written with '/' and with '\' is the same; the list keeps it with native separators
  Dirs := nil;
  AppendUniqueDir(Dirs, 'src/win/');
  AppendUniqueDir(Dirs, 'src\win');
  AssertEquals(1, Length(Dirs));
  AssertEquals('src' + DirectorySeparator + 'win', Dirs[0]);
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

procedure TSafePathTests.TestSafePathSegments;
begin
  AssertTrue('regular sdk id is a safe segment', IsSafePathSegment('nikrun-fpc-sdk-3.2.2-0d122c49-x86_64-win64'));
  AssertTrue('file name is a safe segment', IsSafePathSegment('sdk.zip'));
  AssertTrue('inner space is allowed', IsSafePathSegment('my sdk'));
  AssertFalse('empty segment', IsSafePathSegment(''));
  AssertFalse('dot segment', IsSafePathSegment('.'));
  AssertFalse('dot-dot segment', IsSafePathSegment('..'));
  AssertFalse('dots-only segment', IsSafePathSegment('...'));
  AssertFalse('slash in segment', IsSafePathSegment('a/b'));
  AssertFalse('backslash in segment', IsSafePathSegment('a\b'));
  AssertFalse('parent traversal in segment', IsSafePathSegment('../x'));
  AssertFalse('drive colon in segment', IsSafePathSegment('C:'));
  AssertFalse('alternate data stream in segment', IsSafePathSegment('a:stream'));
  AssertFalse('leading blank', IsSafePathSegment(' lead'));
  AssertFalse('wildcard', IsSafePathSegment('a*b'));
  AssertFalse('control character', IsSafePathSegment('a'#10'b'));
end;

procedure TSafePathTests.TestSafeRelativePaths;
begin
  AssertTrue('plain relative path', IsSafeRelativePath('bin/x86_64-win64'));
  AssertTrue('backslash relative path', IsSafeRelativePath('bin\x86_64-win64\fpc.exe'));
  AssertTrue('dot-prefixed relative path', IsSafeRelativePath('./source/rtl'));
  AssertFalse('empty path', IsSafeRelativePath(''));
  AssertFalse('leading parent segment', IsSafeRelativePath('../x'));
  AssertFalse('parent segment in the middle', IsSafeRelativePath('a/../../x'));
  AssertFalse('backslash parent segment', IsSafeRelativePath('a\..\x'));
  AssertFalse('rooted path', IsSafeRelativePath('/etc/passwd'));
  AssertFalse('rooted backslash path', IsSafeRelativePath('\Windows'));
  AssertFalse('drive path', IsSafeRelativePath('C:\Windows'));
  AssertFalse('drive-relative path', IsSafeRelativePath('C:Windows'));
  AssertFalse('control character', IsSafeRelativePath('bin/a'#9'b'));
end;

procedure TPathHelperTests.TearDown;
begin
  SetNikrunHomeOverride('');
end;

procedure TPathHelperTests.TestJoinPath;
const
  S = DirectorySeparator;
begin
  AssertEquals('a' + S + 'b', JoinPath('a', 'b'));
  AssertEquals('trailing separator of the base', 'a' + S + 'b', JoinPath('a/', 'b'));
  AssertEquals('leading separators of the relative part', 'a' + S + 'b', JoinPath('a', '//b'));
  AssertEquals('separators are made native', 'a' + S + 'b' + S + 'c', JoinPath('a\b', 'c'));
  AssertEquals('empty base', 'x' + S + 'y', JoinPath('', 'x/y'));
  AssertEquals('empty relative part', 'x' + S + 'y', JoinPath('x\y', ''));
end;

procedure TPathHelperTests.TestSamePathText;
begin
  AssertTrue('same text', SamePathText('src/a.pas', 'src/a.pas'));
  AssertFalse('other name', SamePathText('src/a.pas', 'src/b.pas'));
  {$IFDEF WINDOWS}
  AssertTrue('case does not count on Windows', SamePathText('C:\Src\A.pas', 'c:\src\a.pas'));
  {$ELSE}
  AssertFalse('case counts', SamePathText('/src/A.pas', '/src/a.pas'));
  {$ENDIF}
end;

procedure TPathHelperTests.TestSamePath;
var
  Base: string;
begin
  Base := JoinPath(GetCurrentDir, 'Some');
  AssertTrue('a trailing separator', SamePath(Base, IncludeTrailingPathDelimiter(Base)));
  AssertTrue('either separator', SamePath(Base + '/a', Base + '\a'));
  AssertTrue('dots', SamePath(Base, JoinPath(Base, 'x/..')));
  AssertTrue('a relative path', SamePath(Base, 'Some'));
  AssertTrue('a root', SamePath(ExtractFileDrive(Base) + '/', ExtractFileDrive(Base) + '/x/..'));
  AssertFalse('another name', SamePath(Base, Base + '2'));
  AssertFalse('the directory above', SamePath(Base, GetCurrentDir));
  AssertFalse('no path is no place', SamePath('', ''));
  AssertFalse('nor the current directory', SamePath('', GetCurrentDir));
  AssertFalse('a blank belongs to the name', SamePath(' ' + Base, Base));
  {$IFDEF WINDOWS}
  AssertTrue('case does not count on Windows', SamePath(Base, UpperCase(Base)));
  {$ELSE}
  AssertFalse('case counts', SamePath(Base, JoinPath(GetCurrentDir, 'some')));
  {$ENDIF}
end;

procedure TPathHelperTests.TestExecutableSearchSkipsTheCurrentDirectory;
const
  Tool = 'nik-unit-probe-tool';
var
  Root, Planted, OnPath, ToolFile, Saved: string;
begin
  // A cloned repository may bring its own git.exe: running nik in it must not start that one
  Root := UniqueTempDir('nik-unit-exe-search');
  Planted := JoinPath(Root, 'repo');
  OnPath := JoinPath(Root, 'bin');
  ToolFile := Tool {$IFDEF WINDOWS} + '.exe'{$ENDIF};
  WriteFileTextUtf8(JoinPath(Planted, ToolFile), 'planted');
  WriteFileTextUtf8(JoinPath(OnPath, ToolFile), 'installed');
  Saved := GetCurrentDir;
  try
    AssertTrue(SetCurrentDir(Planted));
    AssertEquals('not found in the current directory', '',
      FindExecutableInDirs(Tool, JoinPath(Root, 'empty')));
    AssertEquals('nor through an empty or relative entry', '',
      FindExecutableInDirs(Tool, '.' + PathSeparator + PathSeparator + '..' + PathDelim + 'repo'));
    AssertEquals('the search along PATH skips it as well', '', FindExecutableInPath(Tool));
    AssertEquals('a full directory of the list is searched', JoinPath(OnPath, ToolFile),
      FindExecutableInDirs(Tool, '.' + PathSeparator + OnPath));
    {$IFDEF WINDOWS}
    AssertEquals('a quoted entry counts', JoinPath(OnPath, ToolFile),
      FindExecutableInDirs(Tool, '"' + OnPath + '"'));
    AssertEquals('a directory relative to the current drive does not count', '',
      FindExecutableInDirs(Tool, Copy(Planted, 1, 2) + 'repo'));
    {$ENDIF}
  finally
    SetCurrentDir(Saved);
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TPathHelperTests.TestIsAbsolutePath;
begin
  AssertTrue(IsAbsolutePath('/usr/lib'));
  AssertTrue(IsAbsolutePath('\Windows'));
  AssertTrue(IsAbsolutePath('C:\x'));
  AssertTrue(IsAbsolutePath('d:/x'));
  AssertTrue('surrounding blanks are ignored', IsAbsolutePath('  /x'));
  AssertFalse(IsAbsolutePath(''));
  AssertFalse(IsAbsolutePath('src/x.pas'));
  AssertFalse('a digit is no drive letter', IsAbsolutePath('1:x'));
end;

procedure TPathHelperTests.TestResolveRelativePath;
var
  Base: string;
begin
  Base := ExpandFileName(GetTempDir(False));
  AssertEquals('empty path stays the base', Base, ResolveRelativePath(Base, '  '));
  AssertEquals(ExpandFileName(JoinPath(Base, 'src')), ResolveRelativePath(Base, 'src'));
  AssertEquals('dot segments are resolved', ExpandFileName(JoinPath(Base, 'b')), ResolveRelativePath(Base, 'a/../b'));
  {$IFDEF WINDOWS}
  AssertEquals('absolute paths ignore the base', 'C:\other\x', ResolveRelativePath(Base, 'C:/other/x'));
  {$ELSE}
  AssertEquals('absolute paths ignore the base', '/other/x', ResolveRelativePath(Base, '/other/x'));
  {$ENDIF}
end;

procedure TPathHelperTests.TestPathInside;
var
  Base: string;
begin
  Base := JoinPath(ExpandFileName(GetTempDir(False)), 'pkg');
  AssertTrue('the base itself', IsPathInside(Base, Base + DirectorySeparator));
  AssertTrue('a directory below', IsPathInside(JoinPath(Base, 'src/sub'), Base));
  AssertTrue('".." that stays below', IsPathInside(JoinPath(Base, 'src/../lib'), Base));
  AssertFalse('".." that leaves', IsPathInside(JoinPath(Base, 'src/../../other'), Base));
  AssertFalse('a sibling with the base as prefix', IsPathInside(Base + '-other', Base));
  AssertTrue('the base with a trailing separator', IsPathInside(JoinPath(Base, 'src'), Base + DirectorySeparator));
  AssertTrue('either separator', IsPathInside(Base + '/src', NormalizeForwardSlashes(Base)));
  AssertTrue('below the root', IsPathInside(Base, ExtractFileDrive(Base) + DirectorySeparator));
  AssertFalse('the parent', IsPathInside(ExpandFileName(GetTempDir(False)), Base));
  {$IFDEF WINDOWS}
  AssertTrue('case does not count on Windows', IsPathInside(UpperCase(JoinPath(Base, 'src')), Base));
  {$ENDIF}
end;

procedure TPathHelperTests.TestSeparatorNormalization;
begin
  AssertEquals('a/b/c', NormalizeForwardSlashes('a\b/c'));
  AssertEquals('a' + DirectorySeparator + 'b' + DirectorySeparator + 'c', NormalizeNativeSeparators('a\b/c'));
end;

procedure TPathHelperTests.TestHomeOverrideDecidesTheNikrunDirectories;
var
  Home: string;
begin
  Home := UniqueTempDir('nik-paths-home');
  SetNikrunHomeOverride('  ' + Home + '  ');
  AssertEquals(ExpandFileName(Home), GetNikrunHomeDir);
  AssertEquals(JoinPath(ExpandFileName(Home), 'sdk'), GetNikrunSdkDir);
  AssertEquals(JoinPath(JoinPath(ExpandFileName(Home), 'sdk'), 'compilers'), GetNikrunCompilersDir);
  AssertEquals(JoinPath(JoinPath(ExpandFileName(Home), 'sdk'), 'targetunits'), GetNikrunTargetUnitsDir);
  AssertEquals(JoinPath(JoinPath(ExpandFileName(Home), 'sdk'), 'crosstools'), GetNikrunCrossToolsDir);
  AssertEquals(JoinPath(JoinPath(ExpandFileName(Home), 'sdk'), 'sysroots'), GetNikrunSysrootsDir);
  AssertEquals(JoinPath(JoinPath(ExpandFileName(Home), 'sdk'), 'docs'), GetNikrunDocsDir);
  AssertEquals(JoinPath(ExpandFileName(Home), 'cache'), GetNikrunCacheDir);
  AssertEquals(JoinPath(JoinPath(ExpandFileName(Home), 'cache'), 'pkg'), GetNikrunPkgCacheDir);
  AssertTrue('the SDK index cache lives below the nikrun home',
    Pos(ExpandFileName(Home), GetNikrunSdkIndexCacheFile) = 1);
  AssertFalse('nothing is created', DirectoryExists(Home));
end;

procedure TPathHelperTests.TestInspectSearchDirectoryPathFindsFirstMissingOrFileSegment;
var
  Root, Raw: string;
  InspectRes: TSearchDirectoryCheck;
begin
  Root := UniqueTempDir('nik-paths-inspect');
  try
    ForceDirectories(JoinPath(Root, 'components/lazdebuggers/lazdebuggerfp'));
    ForceDirectories(JoinPath(Root, 'sibling/ok'));
    WriteFileTextUtf8(JoinPath(Root, 'components/file.pas'), 'unit x;');

    InspectRes := InspectSearchDirectoryPath(Root, 'components/lazdebuggers/lazdebuggerfp');
    AssertEquals('existing directory', Ord(sdsOk), Ord(InspectRes.Status));

    Raw := 'components/azdebuggers/lazdebuggerfplldb';
    InspectRes := InspectSearchDirectoryPath(Root, Raw);
    AssertEquals('missing intermediate segment', Ord(sdsMissing), Ord(InspectRes.Status));
    AssertEquals('azdebuggers', InspectRes.FailingSegment);
    AssertEquals('azdebuggers',
      Copy(Raw, InspectRes.SegmentStartByte, InspectRes.SegmentEndByte - InspectRes.SegmentStartByte + 1));
    AssertTrue(Pos('`azdebuggers`', FormatSearchDirectoryMessage('unitPaths', Raw, InspectRes)) > 0);

    Raw := 'scr';
    InspectRes := InspectSearchDirectoryPath(Root, Raw);
    AssertEquals(Ord(sdsMissing), Ord(InspectRes.Status));
    AssertEquals('scr', InspectRes.FailingSegment);
    AssertEquals(1, InspectRes.SegmentStartByte);
    AssertEquals(3, InspectRes.SegmentEndByte);

    Raw := 'components/file.pas/sub';
    InspectRes := InspectSearchDirectoryPath(Root, Raw);
    AssertEquals('file instead of directory', Ord(sdsNotDirectory), Ord(InspectRes.Status));
    AssertEquals('file.pas', InspectRes.FailingSegment);
    AssertEquals('file.pas',
      Copy(Raw, InspectRes.SegmentStartByte, InspectRes.SegmentEndByte - InspectRes.SegmentStartByte + 1));

    Raw := './components/../sibling/missing/leaf';
    InspectRes := InspectSearchDirectoryPath(Root, Raw);
    AssertEquals(Ord(sdsMissing), Ord(InspectRes.Status));
    AssertEquals('missing', InspectRes.FailingSegment);
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TManifestInDirTests.TestPascalSourceFiles;
begin
  AssertTrue(IsPascalSourceFile('a/b.pas'));
  AssertTrue(IsPascalSourceFile('B.PP'));
  AssertTrue(IsPascalSourceFile('app.lpr'));
  AssertTrue(IsPascalSourceFile('app.dpr'));
  AssertFalse(IsPascalSourceFile('defs.inc'));
  AssertFalse(IsPascalSourceFile('nik.yaml'));
  AssertFalse(IsPascalSourceFile('a.p'));
  AssertTrue(IsPascalSourceOrIncludeFile('defs.INC'));
  AssertTrue(IsPascalSourceOrIncludeFile('a.pas'));
  AssertFalse(IsPascalSourceOrIncludeFile('a.lfm'));
end;

initialization
  RegisterTest(TManifestInDirTests);
  RegisterTest(TAppendUniqueDirTests);
  RegisterTest(TSafePathTests);
  RegisterTest(TPathHelperTests);

end.
