unit nik.self.shellpath.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TSelfShellPathTests = class(TTestCase)
  published
    procedure TestSameFilePath;
    procedure TestIsDirInCurrentPathEnv;
    procedure TestWindowsPathListHelpers;
    procedure TestWindowsPathListWithQuotesAndEmptyEntries;
    procedure TestUnixProfileBlockHelpers;
    procedure TestUnixProfileBlockEdgeCases;
  end;

implementation

uses
  nik.paths, nik.self.shellpath;

procedure TSelfShellPathTests.TestSameFilePath;
var
  Base: string;
begin
  Base := JoinPath(GetCurrentDir, 'Some');
  AssertTrue('a trailing separator', SameFilePath(Base, IncludeTrailingPathDelimiter(Base)));
  AssertTrue('either separator', SameFilePath(Base + '/a', Base + '\a'));
  AssertTrue('dots', SameFilePath(Base, JoinPath(Base, 'x/..')));
  AssertTrue('blanks around it', SameFilePath(' ' + Base + ' ', Base));
  AssertFalse(SameFilePath(Base, Base + '2'));
  AssertFalse('no path is no place', SameFilePath('', ''));
  AssertFalse(SameFilePath(' ', GetCurrentDir));
  {$IFDEF WINDOWS}
  AssertTrue(SameFilePath(Base, UpperCase(Base)));
  {$ELSE}
  AssertFalse(SameFilePath(Base, JoinPath(GetCurrentDir, 'some')));
  {$ENDIF}
end;

procedure TSelfShellPathTests.TestIsDirInCurrentPathEnv;
var
  Dirs: TStringArray;
  Dir: string;
begin
  Dirs := GetEnvironmentVariable('PATH').Split([PathSeparator]);
  Dir := Trim(Dirs[High(Dirs)]);
  if Dir = '' then
    Dir := Trim(Dirs[0]);
  AssertTrue(Dir, IsDirInCurrentPathEnv(IncludeTrailingPathDelimiter(Dir)));
  AssertFalse(IsDirInCurrentPathEnv(JoinPath(GetCurrentDir, 'not-in-path')));
end;

procedure TSelfShellPathTests.TestWindowsPathListHelpers;
var
  Updated, Again: string;
begin
  AssertTrue(AddEntryToWindowsPathList('C:\Tools;C:\Bin\', 'C:\Users\dev\.nikrun\bin\', Updated));
  AssertEquals('C:\Tools;C:\Bin\;C:\Users\dev\.nikrun\bin', Updated);
  AssertFalse(AddEntryToWindowsPathList(Updated, 'c:/users/dev/.nikrun/bin', Again));

  AssertTrue(RemoveEntryFromWindowsPathList(Updated, 'C:\Users\dev\.nikrun\bin\', Again));
  AssertEquals('C:\Tools;C:\Bin\', Again);
  AssertFalse(RemoveEntryFromWindowsPathList(Again, 'C:\Users\dev\.nikrun\bin', Updated));
end;

procedure TSelfShellPathTests.TestWindowsPathListWithQuotesAndEmptyEntries;
var
  Updated: string;
begin
  AssertTrue(AddEntryToWindowsPathList('', 'C:\nik\bin', Updated));
  AssertEquals('C:\nik\bin', Updated);
  AssertFalse('nothing to add', AddEntryToWindowsPathList('C:\A;;', ' ', Updated));
  AssertEquals('unchanged', 'C:\A;;', Updated);
  AssertFalse('found in quotes', AddEntryToWindowsPathList('C:\A;"C:\nik\bin\"', 'C:\nik\bin', Updated));
  AssertTrue('empty entries are dropped', AddEntryToWindowsPathList('C:\A;; C:\B ;', 'C:\nik\bin', Updated));
  AssertEquals('C:\A;C:\B;C:\nik\bin', Updated);

  AssertTrue('every occurrence', RemoveEntryFromWindowsPathList(
    'c:\NIK\bin;C:\A;"C:\nik\bin";C:\nik\bin2', 'C:\nik\bin', Updated));
  AssertEquals('C:\A;C:\nik\bin2', Updated);
  AssertFalse(RemoveEntryFromWindowsPathList('C:\A;;C:\B', 'C:\nik\bin', Updated));
  AssertEquals('unchanged', 'C:\A;;C:\B', Updated);
  AssertFalse(RemoveEntryFromWindowsPathList('C:\A', '', Updated));
  AssertFalse(RemoveEntryFromWindowsPathList(' ', 'C:\nik\bin', Updated));
end;

procedure TSelfShellPathTests.TestUnixProfileBlockHelpers;
var
  Initial, WithBlock, SecondPass, Cleaned: string;
begin
  Initial := '# existing config'#10'export EDITOR=vim'#10;
  AssertTrue(UpsertUnixProfilePathBlock(Initial, '$HOME/.nikrun/bin', WithBlock));
  AssertTrue(Pos(SelfProfileMarkerStart, WithBlock) > 0);
  AssertTrue(Pos('export PATH="$HOME/.nikrun/bin:$PATH"', WithBlock) > 0);
  AssertFalse(UpsertUnixProfilePathBlock(WithBlock, '$HOME/.nikrun/bin', SecondPass));

  // Unrelated sandbox path must not strip the user's primary $HOME/.nikrun/bin block
  AssertFalse(RemoveUnixProfilePathBlock(WithBlock, Cleaned, '/tmp/sandbox/.nikrun/bin'));
  AssertTrue(RemoveUnixProfilePathBlock(WithBlock, Cleaned, '$HOME/.nikrun/bin'));
  AssertEquals(Initial, Cleaned);
  AssertFalse(RemoveUnixProfilePathBlock(Cleaned, SecondPass));
end;

procedure TSelfShellPathTests.TestUnixProfileBlockEdgeCases;
const
  Block = SelfProfileMarkerStart + #10'export PATH="/nik/bin:$PATH"'#10 + SelfProfileMarkerEnd + #10;
var
  Updated: string;
begin
  AssertTrue('an empty profile', UpsertUnixProfilePathBlock('', '/nik/bin', Updated));
  AssertEquals(Block, Updated);
  AssertTrue('no line break at the end', UpsertUnixProfilePathBlock('a=1', '/nik/bin', Updated));
  AssertEquals('a=1'#10#10 + Block, Updated);
  AssertTrue('Windows line breaks', UpsertUnixProfilePathBlock('a=1'#13#10#13#10'b=2'#13, '/nik/bin', Updated));
  AssertEquals('a=1'#10#10'b=2'#10#10 + Block, Updated);
  AssertTrue('two old blocks become one', UpsertUnixProfilePathBlock(
    SelfProfileMarkerStart + #10'old'#10 + SelfProfileMarkerEnd + #10'a=1'#10 +
    SelfProfileMarkerStart + #10'older'#10 + SelfProfileMarkerEnd + #10, '/nik/bin', Updated));
  AssertEquals(Block + 'a=1'#10, Updated);

  AssertTrue('without a path every block goes', RemoveUnixProfilePathBlock('a=1'#10#10 + Block + 'b=2', Updated));
  AssertEquals('a=1'#10'b=2'#10, Updated);
  AssertFalse('a block without an end stays', RemoveUnixProfilePathBlock(
    'a=1'#13#10 + SelfProfileMarkerStart + #13#10'b=2', Updated));
  AssertEquals('byte for byte', 'a=1'#13#10 + SelfProfileMarkerStart + #13#10'b=2', Updated);
  AssertTrue('nothing else in the profile', RemoveUnixProfilePathBlock(Block, Updated));
  AssertEquals('', Updated);
end;

initialization
  RegisterTest(TSelfShellPathTests);

end.
