unit nik.fpc.cfg.test;

{ fpcunit tests for writing fpc.cfg in the code page the compiler reads. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TFpcCfgFileTests = class(TTestCase)
  private
    FDir: string;
    FSavedCodePage: TSystemCodePage;
    procedure WriteLines(const CfgPath: string; const Lines: array of string);
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestReadablePathStaysAsItIs;
    procedure TestPathOutsideTheCodePageGetsItsShortName;
    procedure TestPathWithoutAShortNameIsAnError;
    procedure TestFileIsInTheCodePageOfTheCompiler;
    procedure TestUnchangedFileIsKept;
    procedure TestEmptyFile;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.fpc.cfg, nik.testkit;

const
  Umlaut = 'pr'#$C3#$BC'f';
  // Polish, Cyrillic and Greek letters: no ANSI code page has them all, only UTF-8
  Mixed = #$C5#$81#$D0#$96#$CE#$A9;

procedure TFpcCfgFileTests.SetUp;
begin
  // As nik runs: strings hold UTF-8
  FSavedCodePage := DefaultSystemCodePage;
  SetMultiByteConversionCodePage(CP_UTF8);
  FDir := UniqueTempDir('nik-fpc-cfg');
  EnsureDirExists(FDir);
end;

procedure TFpcCfgFileTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
  SetMultiByteConversionCodePage(FSavedCodePage);
end;

procedure TFpcCfgFileTests.WriteLines(const CfgPath: string; const Lines: array of string);
var
  List: TStringList;
  Line: string;
begin
  List := TStringList.Create;
  try
    for Line in Lines do
      List.Add(Line);
    WriteFpcCfg(CfgPath, List);
  finally
    List.Free;
  end;
end;

procedure TFpcCfgFileTests.TestReadablePathStaysAsItIs;
var
  CompilerText: string;
begin
  AssertEquals('', CompilerReadablePath(''));
  AssertEquals('it need not exist', 'C:/home/missing', CompilerReadablePath('C:/home/missing'));
  if TryCompilerText(Umlaut, CompilerText) then
    AssertEquals('no short name without need', 'C:/' + Umlaut, CompilerReadablePath('C:/' + Umlaut));
end;

procedure TFpcCfgFileTests.TestPathOutsideTheCodePageGetsItsShortName;
var
  Dir, Readable, CompilerText: string;
begin
  Dir := JoinPath(FDir, Mixed);
  EnsureDirExists(Dir);
  if TryCompilerText(Dir, CompilerText) then
  begin
    AssertEquals('the compiler reads UTF-8 here', Dir, CompilerReadablePath(Dir));
    Exit;
  end;
  Readable := '';
  try
    Readable := CompilerReadablePath(Dir);
  except
    on E: ENikError do
      Ignore('the volume of the temp folder keeps no short names');
  end;
  AssertTrue('in the code page: ' + Readable, TryCompilerText(Readable, CompilerText));
  WriteFileTextUtf8(JoinPath(Dir, 'here.txt'), 'x');
  AssertTrue('the same folder: ' + Readable, FileExists(JoinPath(Readable, 'here.txt')));
end;

procedure TFpcCfgFileTests.TestPathWithoutAShortNameIsAnError;
var
  Missing, CompilerText, Msg: string;
begin
  // Only what exists has a short name
  Missing := JoinPath(FDir, Mixed);
  if TryCompilerText(Missing, CompilerText) then
    Ignore('the compiler reads UTF-8 here');
  Msg := '';
  try
    CompilerReadablePath(Missing);
  except
    on E: ENikError do
      Msg := E.Message;
  end;
  AssertTrue('names the path: ' + Msg, Pos(Missing, Msg) > 0);
  AssertTrue('names the way out: ' + Msg, Pos('NIKRUN_HOME', Msg) > 0);
end;

procedure TFpcCfgFileTests.TestFileIsInTheCodePageOfTheCompiler;
var
  CfgPath, CompilerText: string;
begin
  if not TryCompilerText('-FuC:/' + Umlaut + '/units', CompilerText) then
    Ignore('the code page of this system has no umlauts');
  CfgPath := JoinPath(FDir, 'gen/fpc.cfg');
  WriteLines(CfgPath, ['# units', '-FuC:/' + Umlaut + '/units']);
  AssertEquals('# units' + LineEnding + CompilerText + LineEnding, ReadFileTextUtf8(CfgPath));
end;

procedure TFpcCfgFileTests.TestUnchangedFileIsKept;
var
  CfgPath: string;
  OldAge: LongInt;
begin
  CfgPath := JoinPath(FDir, 'fpc.cfg');
  OldAge := DateTimeToFileDate(EncodeDate(2001, 1, 1));
  WriteLines(CfgPath, ['-FuC:/' + Umlaut]);
  AssertEquals('set the age of the file', 0, FileSetDate(CfgPath, OldAge));
  WriteLines(CfgPath, ['-FuC:/' + Umlaut]);
  AssertEquals('the same lines', OldAge, FileAge(CfgPath));
  WriteLines(CfgPath, ['-FuC:/other']);
  AssertEquals('other lines', '-FuC:/other' + LineEnding, ReadFileTextUtf8(CfgPath));
end;

procedure TFpcCfgFileTests.TestEmptyFile;
begin
  WriteLines(JoinPath(FDir, 'fpc.cfg'), []);
  AssertEquals('', ReadFileTextUtf8(JoinPath(FDir, 'fpc.cfg')));
end;

initialization
  RegisterTest(TFpcCfgFileTests);

end.
