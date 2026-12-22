unit nik.self.shellpath.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TSelfShellPathTests = class(TTestCase)
  published
    procedure TestIsDirInCurrentPathEnv;
    procedure TestWindowsPathListHelpers;
    procedure TestWindowsPathListWithQuotesAndEmptyEntries;
    procedure TestUnixProfileBlockHelpers;
    procedure TestUnixProfileBlockEdgeCases;
    procedure TestUnixProfileWithoutAnEndMarker;
    procedure TestUnixProfileWithoutAStartMarker;
    procedure TestUnixProfileLinesInsideABlock;
    procedure TestUnixProfileWithSeveralBlocks;
    procedure TestUnixProfileKeepsItsLineBreaks;
  end;

implementation

uses
  nik.paths, nik.self.shellpath;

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

const
  ExportLine = 'export PATH="/nik/bin:$PATH"'#10;
  Block = SelfProfileMarkerStart + #10 + ExportLine + SelfProfileMarkerEnd + #10;
  OtherBlock = SelfProfileMarkerStart + #10'export PATH="/other/bin:$PATH"'#10 + SelfProfileMarkerEnd + #10;

{ The profile Content after `nik self install` into /nik/bin; a second time changes nothing. }
function Installed(const Content: string): string;
var
  Again: string;
begin
  UpsertUnixProfilePathBlock(Content, '/nik/bin', Result);
  TAssert.AssertFalse('a second time', UpsertUnixProfilePathBlock(Result, '/nik/bin', Again));
  TAssert.AssertEquals('a second time', Result, Again);
end;

{ The profile Content after `nik self uninstall` from /nik/bin. }
function Uninstalled(const Content: string): string;
begin
  if not RemoveUnixProfilePathBlock(Content, Result, '/nik/bin') then
    TAssert.AssertEquals('nothing to remove', Content, Result);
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
  AssertEquals('unchanged', WithBlock, Cleaned);
  AssertTrue(RemoveUnixProfilePathBlock(WithBlock, Cleaned, '$HOME/.nikrun/bin'));
  AssertEquals(Initial, Cleaned);
  AssertFalse(RemoveUnixProfilePathBlock(Cleaned, SecondPass, '$HOME/.nikrun/bin'));
end;

procedure TSelfShellPathTests.TestUnixProfileBlockEdgeCases;
begin
  AssertEquals('an empty profile', Block, Installed(''));
  AssertEquals('nothing else in the profile', '', Uninstalled(Block));
  AssertEquals('no line break at the end', 'a=1'#10#10 + Block, Installed('a=1'));
  AssertEquals('in place of an older one', 'a=1'#10 + Block + 'b=2'#10, Installed('a=1'#10 + OtherBlock + 'b=2'#10));
  AssertEquals('in the middle', 'a=1'#10'b=2', Uninstalled('a=1'#10#10 + Block + 'b=2'));
  AssertEquals('only the blank line of nik goes', 'a=1'#10#10, Uninstalled(Installed('a=1'#10#10)));
  AssertEquals('indented', 'a=1'#10, Uninstalled('a=1'#10'  ' + SelfProfileMarkerStart + #10'  ' + ExportLine + '  ' +
    SelfProfileMarkerEnd + ' '#10));

  // A block that ends the profile without a line break
  AssertEquals('a=1'#10 + Block, Installed('a=1'#10 + Copy(Block, 1, Length(Block) - 1)));
  AssertEquals('a=1'#10, Uninstalled('a=1'#10#10 + Copy(Block, 1, Length(Block) - 1)));
end;

procedure TSelfShellPathTests.TestUnixProfileWithoutAnEndMarker;
const
  Open = 'a=1'#10 + SelfProfileMarkerStart + #10 + ExportLine + 'alias b=2'#10;
begin
  AssertEquals('install keeps what follows', Open + #10 + Block, Installed(Open));
  AssertEquals('uninstall changes nothing', Open, Uninstalled(Open));
  AssertEquals('uninstall takes the complete block only', Open, Uninstalled(Installed(Open)));
  AssertEquals('the marker is the last line', SelfProfileMarkerStart + #10#10 + Block, Installed(SelfProfileMarkerStart));
end;

procedure TSelfShellPathTests.TestUnixProfileWithoutAStartMarker;
const
  Open = 'a=1'#10 + ExportLine + SelfProfileMarkerEnd + #10'alias b=2'#10;
begin
  AssertEquals(Open + #10 + Block, Installed(Open));
  AssertEquals(Open, Uninstalled(Open));
  AssertEquals(Open, Uninstalled(Installed(Open)));
  AssertEquals('after a complete block', Block + Open, Installed(OtherBlock + Open));
  AssertEquals(Open, Uninstalled(Block + Open));
end;

procedure TSelfShellPathTests.TestUnixProfileLinesInsideABlock;
const
  Go = 'export PATH="$HOME/go/bin:$PATH"'#10;
begin
  // Someone wrote into the block, or the markers of two blocks were lost: the lines are not of nik
  AssertEquals('a=1'#10 + Block + 'alias b=2'#10 + Go, Installed(
    'a=1'#10 + SelfProfileMarkerStart + #10'export PATH="/other/bin:$PATH"'#10'alias b=2'#10 + Go +
    SelfProfileMarkerEnd + #10));
  AssertEquals('above the line of nik', Block + 'alias b=2'#10 + Go, Installed(
    SelfProfileMarkerStart + #10'alias b=2'#10 + ExportLine + SelfProfileMarkerEnd + #10 + Go));
  AssertEquals('a=1'#10'alias b=2'#10 + Go + 'c=3'#10, Uninstalled(
    'a=1'#10 + SelfProfileMarkerStart + #10 + ExportLine + 'alias b=2'#10 + Go + SelfProfileMarkerEnd + #10'c=3'#10));
  AssertEquals('above the line of nik', 'alias b=2'#10, Uninstalled(
    SelfProfileMarkerStart + #10'alias b=2'#10 + ExportLine + SelfProfileMarkerEnd + #10));
end;

procedure TSelfShellPathTests.TestUnixProfileWithSeveralBlocks;
const
  Open = SelfProfileMarkerStart + #10 + ExportLine + 'alias b=2'#10;
begin
  AssertEquals('two become one', Block + 'a=1'#10, Installed(OtherBlock + 'a=1'#10 + OtherBlock));
  AssertEquals('every block of the directory goes', 'a=1'#10'b=2'#10,
    Uninstalled(Block + 'a=1'#10 + Block + 'b=2'#10 + Block));
  AssertEquals('that of another directory stays', OtherBlock + 'a=1'#10, Uninstalled(OtherBlock + 'a=1'#10 + Block));
  AssertEquals('the first one has no end', Open + Block, Installed(Open + OtherBlock));
  AssertEquals('the first one has no end', Open, Uninstalled(Open + Block));
end;

procedure TSelfShellPathTests.TestUnixProfileKeepsItsLineBreaks;
const
  Windows = 'a=1'#13#10#13#10'b=2'#13#10;
  // zsh and readline take a literal carriage return as a key
  Key = 'bindkey "'#13'" accept-line'#10;
begin
  // The lines of nik end with LF: a shell would take the CR as a part of PATH
  AssertEquals(Windows + #10 + Block, Installed(Windows));
  AssertEquals(Windows, Uninstalled(Installed(Windows)));
  AssertEquals('a block that an editor converted', Windows + Block + 'c=3'#13#10, Installed(
    Windows + Block.Replace(#10, #13#10) + 'c=3'#13#10));
  AssertEquals(Windows + 'c=3'#13#10, Uninstalled(Windows + Block.Replace(#10, #13#10) + 'c=3'#13#10));
  AssertEquals('without an end', Windows + SelfProfileMarkerStart + #13#10'b=2',
    Uninstalled(Windows + SelfProfileMarkerStart + #13#10'b=2'));
  AssertEquals(Key + #10 + Block, Installed(Key));
  AssertEquals(Key, Uninstalled(Key + Block));
end;

initialization
  RegisterTest(TSelfShellPathTests);

end.
