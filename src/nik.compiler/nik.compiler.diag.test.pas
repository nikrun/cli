unit nik.compiler.diag.test;

interface

uses
  fpcunit, testregistry, nik.compiler.diag;

type
  TCompilerDiagTests = class(TTestCase)
  published
    procedure TestLocatedErrorWithLineAndColumn;
    procedure TestLocatedWarningWithoutColumn;
    procedure TestLeadingMessageCodeIsExtracted;
    procedure TestHeadlessFatal;
    procedure TestUnrelatedLineIsIgnored;
    procedure TestCompilerOutputCountsAndLinesCompiled;
    procedure TestStopSummaryIsNotASecondError;
    procedure TestStopSummaryAloneStillCountsAsError;
    procedure TestCrashOfTheCompilerIsRecognized;
    procedure TestCompiledFilesAreListed;
    procedure TestStreamingParserAcrossChunkBoundaries;
    procedure TestLinkerLinesAreDiagnostics;
    procedure TestRelativePathIsReadInTheCompilerDirectory;
    procedure TestLinesInTheAnsiCodePageBecomeUtf8;
    procedure TestMultiLineCompilerOutputToUtf8;
  end;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  SysUtils, nik.fs, nik.paths, nik.testkit;

procedure TCompilerDiagTests.TestLocatedErrorWithLineAndColumn;
var
  D: TCompilerDiagnostic;
begin
  AssertTrue(ParseFpcDiagnosticLine('main.pas(10,5) Error: Identifier not found "Foo"', '', D));
  AssertTrue(D.Severity = dsError);
  AssertEquals(10, D.Line);
  AssertEquals(5, D.Column);
  AssertEquals('Identifier not found "Foo"', D.Message);
end;

procedure TCompilerDiagTests.TestLocatedWarningWithoutColumn;
var
  D: TCompilerDiagnostic;
begin
  AssertTrue(ParseFpcDiagnosticLine('unit1.pas(7) Warning: Unit "x" not used', '', D));
  AssertTrue(D.Severity = dsWarning);
  AssertEquals(7, D.Line);
  AssertEquals(0, D.Column);
end;

procedure TCompilerDiagTests.TestLeadingMessageCodeIsExtracted;
var
  D: TCompilerDiagnostic;
begin
  AssertTrue(ParseFpcDiagnosticLine('a.pas(3,1) Hint: (5024) Parameter "X" not used', '', D));
  AssertTrue(D.Severity = dsHint);
  AssertEquals(5024, D.Code);
  AssertEquals('Parameter "X" not used', D.Message);
end;

procedure TCompilerDiagTests.TestHeadlessFatal;
var
  D: TCompilerDiagnostic;
begin
  AssertTrue(ParseFpcDiagnosticLine('Fatal: Can''t find unit Bar used by Main', '', D));
  AssertTrue(D.Severity = dsFatal);
  AssertEquals('', D.FilePath);
end;

procedure TCompilerDiagTests.TestUnrelatedLineIsIgnored;
var
  D: TCompilerDiagnostic;
begin
  AssertFalse(ParseFpcDiagnosticLine('Compiling main.pas', '', D));
  AssertFalse(ParseFpcDiagnosticLine('', '', D));
  AssertFalse('a program other than a linker', ParseFpcDiagnosticLine('/usr/bin/gold-star: something', '', D));
end;

procedure TCompilerDiagTests.TestLinesInTheAnsiCodePageBecomeUtf8;
const
  Utf8Dir = 'pr'#$C3#$BC'f';
var
  Output: TParsedCompilerOutput;
  {$IFDEF WINDOWS}
  Ansi: RawByteString;
  Line: string;
  {$ENDIF}
begin
  // UTF-8 stays as it is, on every platform
  Output := ParseFpcCompilerOutput('C:\' + Utf8Dir + '\p.pas(3,3) Error: Identifier not found "x"', '');
  AssertEquals(1, Length(Output.Diagnostics));
  AssertTrue('UTF-8 path kept: ' + Output.Diagnostics[0].FilePath, Pos(Utf8Dir, Output.Diagnostics[0].FilePath) > 0);
  {$IFDEF WINDOWS}
  // What Free Pascal writes on Windows: the path in the ANSI code page ($FC for the u with umlaut in 1252)
  Ansi := UTF8Decode(Utf8Dir);
  SetCodePage(Ansi, Windows.GetACP, True);
  if (Windows.GetACP = CP_UTF8) or (Pos('?', Ansi) > 0) then
    Exit; // the code page of this system has no such character or is UTF-8 already
  Line := '';
  SetLength(Line, Length(Ansi));
  Move(Ansi[1], Line[1], Length(Ansi));
  Output := ParseFpcCompilerOutput('C:\' + Line + '\p.pas(3,3) Error: Identifier not found "x"', '');
  AssertEquals(1, Length(Output.Diagnostics));
  AssertTrue('the path as UTF-8: ' + Output.Diagnostics[0].FilePath, Pos(Utf8Dir, Output.Diagnostics[0].FilePath) > 0);
  AssertEquals('Identifier not found "x"', Output.Diagnostics[0].Message);
  // The raw output, as nik build prints it when no error was recognised
  AssertEquals('each line on its own, line ends kept',
    'Compiling C:\' + Utf8Dir + '\p.pas'#13#10'ok '#$C3#$A4#10,
    CompilerOutputToUtf8('Compiling C:\' + Line + '\p.pas'#13#10'ok '#$C3#$A4#10));
  {$ENDIF}
  AssertEquals('UTF-8 stays', 'a'#$C3#$BC#10'b', CompilerOutputToUtf8('a'#$C3#$BC#10'b'));
end;

procedure TCompilerDiagTests.TestRelativePathIsReadInTheCompilerDirectory;
var
  Root, Here, Base, OldDir: string;
  D: TCompilerDiagnostic;
begin
  Root := UniqueTempDir('nik-diag-relative');
  OldDir := GetCurrentDir;
  try
    Here := JoinPath(Root, 'here');
    Base := JoinPath(Root, 'base');
    EnsureDirExists(JoinPath(Here, 'src'));
    EnsureDirExists(JoinPath(Base, 'src'));
    WriteFileTextUtf8(JoinPath(JoinPath(Here, 'src'), 'u.pas'), 'unit u;');
    WriteFileTextUtf8(JoinPath(JoinPath(Base, 'src'), 'u.pas'), 'unit u;');
    WriteFileTextUtf8(JoinPath(Here, 'only.pas'), 'unit only;');
    // nik runs elsewhere than the compiler, whose directory is the base
    SetCurrentDir(Here);
    AssertTrue(ParseFpcDiagnosticLine('src/u.pas(1,6) Error: (5000) Identifier not found "x"', Base, D));
    AssertEquals('the file of the compiler''s directory, not of nik''s',
      JoinPath(JoinPath(Base, 'src'), 'u.pas'), D.FilePath);
    AssertTrue(ParseFpcDiagnosticLine('only.pas(1,6) Error: (5000) Identifier not found "x"', Base, D));
    AssertEquals('a file only nik''s directory has is not the one the compiler read', 'only.pas', D.FilePath);
    AssertTrue(ParseFpcDiagnosticLine('only.pas(1,6) Error: (5000) Identifier not found "x"', '', D));
    // GetCurrentDir resolves /var -> /private/var on macOS after SetCurrentDir(Here).
    AssertEquals('without a base the current directory is the compiler''s', JoinPath(GetCurrentDir, 'only.pas'), D.FilePath);
  finally
    SetCurrentDir(OldDir);
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TCompilerDiagTests.TestLinkerLinesAreDiagnostics;
var
  Dir: string;
  D: TCompilerDiagnostic;
  Out: TParsedCompilerOutput;
begin
  Dir := UniqueTempDir('nik-diag-linker');
  EnsureDirExists(Dir);
  try
    WriteFileTextUtf8(JoinPath(Dir, 'linkfail.pas'), 'program linkfail;');
    // As GNU ld of the Free Pascal 3.2.2 SDK writes them (-Xe), with Windows paths
    AssertTrue('a missing library', ParseFpcDiagnosticLine(
      'C:\sdk\bin\x86_64-win64\ld.exe: cannot find -lnikmissinglib', Dir, D));
    AssertTrue(D.Severity = dsError);
    AssertEquals('cannot find -lnikmissinglib', D.Message);
    AssertEquals('', D.FilePath);

    AssertTrue('a missing symbol', ParseFpcDiagnosticLine(
      'C:\proj\lib\linkfail.o:linkfail.pas:(.text.n_main+0xf): undefined reference to `nik_missing_symbol''', Dir, D));
    AssertTrue(D.Severity = dsError);
    AssertEquals('undefined reference to `nik_missing_symbol''', D.Message);
    AssertEquals('the source file of the reference', ExpandFileName(JoinPath(Dir, 'linkfail.pas')), D.FilePath);

    // Linux and macOS spellings
    AssertTrue(ParseFpcDiagnosticLine('/usr/bin/ld: cannot find -lfoo: No such file or directory', '', D));
    AssertEquals('cannot find -lfoo: No such file or directory', D.Message);
    AssertTrue(ParseFpcDiagnosticLine('/usr/bin/x86_64-linux-gnu-ld.bfd: warning: libbar.so, needed by x, not found', '', D));
    AssertTrue('a linker warning', D.Severity = dsWarning);
    AssertEquals('libbar.so, needed by x, not found', D.Message);
    AssertTrue(ParseFpcDiagnosticLine(
      '/sdk/bin/x86_64-linux/ld: /sdk/units/x86_64-linux/rtl/system.o: warning: relocation against `THREADVARLIST_$SYSTEM'' in read-only section', '', D));
    AssertTrue('an object-scoped linker warning is a warning, not an error', D.Severity = dsWarning);
    AssertTrue(ParseFpcDiagnosticLine('/usr/bin/ld: main.o: note: expanded from macro', '', D));
    AssertTrue('an object-scoped linker note is a note', D.Severity = dsNote);
    AssertTrue(ParseFpcDiagnosticLine('/usr/bin/ld: main.o: in function `PASCALMAIN'':', '', D));
    AssertTrue('the line naming the function of the next error is a note', D.Severity = dsNote);
    AssertTrue(ParseFpcDiagnosticLine('ld: library not found for -lfoo', '', D));
    AssertTrue(ParseFpcDiagnosticLine('ld.lld: error: undefined symbol: foo', '', D));
    AssertEquals('undefined symbol: foo', D.Message);
    AssertTrue(ParseFpcDiagnosticLine('main.o:main.pas:(.text+0x1c): multiple definition of `Foo''', '', D));
    AssertEquals('multiple definition of `Foo''', D.Message);
    AssertEquals('main.pas', D.FilePath);

    Out := ParseFpcCompilerOutput(
      'Linking C:\proj\linkfail.exe' + LineEnding +
      'C:\proj\lib\linkfail.o:linkfail.pas:(.text.n_main+0xf): undefined reference to `nik_missing_symbol''' + LineEnding +
      'linkfail.pas(6,1) Error: (9013) Error while linking' + LineEnding +
      'linkfail.pas(6,1) Fatal: (10026) There were 1 errors compiling module, stopping' + LineEnding, Dir);
    AssertEquals('the reason and the summary of the linker', 2, Out.ErrorCount);
    AssertEquals('undefined reference to `nik_missing_symbol''', Out.Diagnostics[0].Message);
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TCompilerDiagTests.TestCompilerOutputCountsAndLinesCompiled;
var
  Out: TParsedCompilerOutput;
begin
  Out := ParseFpcCompilerOutput(
    'a.pas(1,1) Error: first' + LineEnding +
    'a.pas(2,1) Warning: second' + LineEnding +
    'a.pas(3,1) Note: third' + LineEnding +
    '120 lines compiled, 0.1 sec' + LineEnding, '');
  AssertEquals(1, Out.ErrorCount);
  AssertEquals(1, Out.WarningCount);
  AssertEquals(1, Out.NoteCount);
  AssertEquals(3, Length(Out.Diagnostics));
  AssertEquals(120, Out.LinesCompiled);
end;

procedure TCompilerDiagTests.TestStopSummaryIsNotASecondError;
var
  Out: TParsedCompilerOutput;
begin
  Out := ParseFpcCompilerOutput(
    'a.pas(4,3) Error: (5000) Identifier not found "Foo"' + LineEnding +
    'a.pas(6) Fatal: (10026) There were 1 errors compiling module, stopping' + LineEnding +
    'Fatal: (1018) Compilation aborted' + LineEnding, '');
  AssertEquals('one real error', 1, Out.ErrorCount);
  AssertEquals(1, Length(Out.Diagnostics));
  AssertEquals(5000, Out.Diagnostics[0].Code);
end;

procedure TCompilerDiagTests.TestStopSummaryAloneStillCountsAsError;
var
  Out: TParsedCompilerOutput;
begin
  // With warnings as errors (-Sew) the warning stays a warning and only the summary says the build failed
  Out := ParseFpcCompilerOutput(
    'a.pas(4,3) Warning: (5025) Local variable "x" not used' + LineEnding +
    'a.pas(6) Fatal: (10026) There were 1 errors compiling module, stopping' + LineEnding, '');
  AssertEquals(1, Out.ErrorCount);
  AssertEquals(1, Out.WarningCount);
  AssertEquals(2, Length(Out.Diagnostics));
  AssertEquals(10026, Out.Diagnostics[1].Code);
end;

procedure TCompilerDiagTests.TestCrashOfTheCompilerIsRecognized;
const
  Crashes: array[0..2] of string = (
    'Error: (1026) Compilation raised exception internally',
    'Fatal: Internal error 2016090204: Cannot build:TCFileStream',
    'main.pas(3,5) Fatal: (10026) Internal error 200309041');
  Others: array[0..3] of string = (
    // An error of the source comes first: that one is to be fixed
    'main.pas(3,5) Error: (5000) Identifier not found "X"' + #10 +
      'Error: (1026) Compilation raised exception internally',
    'main.pas(3,5) Error: (5000) Identifier not found "Internal error 1"',
    'Fatal: (1018) Compilation aborted',
    'main.pas(3,5) Warning: (5000) Internal error 200309041');
var
  I: Integer;
begin
  for I := 0 to High(Crashes) do
    AssertTrue(Crashes[I], ParseFpcCompilerOutput(Crashes[I] + LineEnding, '').Crashed);
  for I := 0 to High(Others) do
    AssertFalse(Others[I], ParseFpcCompilerOutput(Others[I] + LineEnding, '').Crashed);
end;

procedure TCompilerDiagTests.TestCompiledFilesAreListed;
var
  Out: TParsedCompilerOutput;
  Dir: string;
begin
  Dir := UniqueTempDir('nik-diag-compiled');
  ForceDirectories(Dir);
  try
    WriteFileTextUtf8(Dir + PathDelim + 'u.pas', 'unit u;');
    // With -vq the message number comes first; the path is resolved against the base directory like the
    // paths of diagnostics, and the line is no diagnostic
    Out := ParseFpcCompilerOutput(
      '(3104) Compiling m.pas' + LineEnding +
      'Compiling u.pas' + LineEnding +
      'u.pas(6,5) Note: (5025) Local variable "x" not used' + LineEnding +
      '(9009) Assembling u' + LineEnding, Dir);
    AssertEquals(2, Length(Out.CompiledFiles));
    AssertEquals('a missing file keeps its name', 'm.pas', Out.CompiledFiles[0]);
    AssertEquals(ExpandFileName(Dir + PathDelim + 'u.pas'), Out.CompiledFiles[1]);
    AssertEquals(1, Length(Out.Diagnostics));
    AssertEquals(0, Out.ErrorCount);
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

type
  TCompilerEventRecorder = class
  public
    Events: array of TCompilerEvent;
    procedure OnEvent(const Event: TCompilerEvent);
  end;

procedure TCompilerEventRecorder.OnEvent(const Event: TCompilerEvent);
var
  N: Integer;
begin
  N := Length(Events);
  SetLength(Events, N + 1);
  Events[N] := Event;
end;

procedure TCompilerDiagTests.TestStreamingParserAcrossChunkBoundaries;
var
  Dir, RawOutput: string;
  Parser: TCompilerOutputParser;
  Recorder: TCompilerEventRecorder;
  BatchOut, StreamOut: TParsedCompilerOutput;
begin
  Dir := UniqueTempDir('nik-diag-stream');
  ForceDirectories(Dir);
  try
    WriteFileTextUtf8(Dir + PathDelim + 'u.pas', 'unit u;');
    RawOutput :=
      '(11030) Start of reading config file fpc.cfg' + LineEnding +
      '(3104) Compiling u.pas' + #13#10 +
      'u.pas(2,3) Warning: (5025) Unused local' + #10 +
      '(9009) Assembling u' + #13#10 +
      '(9022) Compiling resource app.res' + #13#10 +
      '(9015) Linking app.exe' + #13#10 +
      'u.pas(4,1) Error: (5000) Bad symbol' + #13#10 +
      'u.pas(5) Fatal: (10026) There were 1 errors compiling module, stopping' + #13#10 +
      'Fatal: (1018) Compilation aborted' + #13#10 +
      '(1008) 42 lines compiled, 0.2 sec';

    BatchOut := ParseFpcCompilerOutput(RawOutput, Dir);
    Recorder := TCompilerEventRecorder.Create;
    Parser := TCompilerOutputParser.Create(Dir, @Recorder.OnEvent);
    try
      // Split across CRLF and mid-line boundaries
      Parser.FeedChunk('(11030) Start of reading ');
      Parser.FeedChunk('config file fpc.cfg' + LineEnding + '(3104) Com');
      Parser.FeedChunk('piling u.pas' + #13);
      Parser.FeedChunk(#10 + 'u.pas(2,3) Warning: (5025) Unused local' + #10);
      Parser.FeedChunk('(9009) Assembling u' + #13#10 + '(9022) Compiling resource app.res' + #13#10);
      Parser.FeedChunk('(9015) Linking app.exe' + #13#10);
      Parser.FeedChunk('u.pas(4,1) Error: (5000) Bad symbol' + #13#10);
      Parser.FeedChunk('u.pas(5) Fatal: (10026) There were 1 errors compiling module, stopping' + #13#10);
      Parser.FeedChunk('Fatal: (1018) Compilation aborted' + #13#10 + '(1008) 42 lines compiled, 0.2 sec');
      Parser.Finish;
      StreamOut := Parser.Output;

      AssertEquals(Length(BatchOut.Diagnostics), Length(StreamOut.Diagnostics));
      AssertEquals(BatchOut.ErrorCount, StreamOut.ErrorCount);
      AssertEquals(BatchOut.WarningCount, StreamOut.WarningCount);
      AssertEquals(BatchOut.LinesCompiled, StreamOut.LinesCompiled);
      AssertEquals(1, Length(StreamOut.CompiledFiles));
      AssertEquals(ExpandFileName(Dir + PathDelim + 'u.pas'), StreamOut.CompiledFiles[0]);

      // Events: compiling u.pas, warning, assembling u, resource app.res, linking app.exe, error
      AssertEquals(6, Length(Recorder.Events));
      AssertTrue(Recorder.Events[0].Kind = cekCompiling);
      AssertEquals(ExpandFileName(Dir + PathDelim + 'u.pas'), Recorder.Events[0].Target);
      AssertTrue(Recorder.Events[1].Kind = cekDiagnostic);
      AssertTrue(Recorder.Events[1].Diagnostic.Severity = dsWarning);
      AssertTrue(Recorder.Events[2].Kind = cekAssembling);
      AssertEquals('u', Recorder.Events[2].Target);
      AssertTrue(Recorder.Events[3].Kind = cekResource);
      AssertEquals('app.res', Recorder.Events[3].Target);
      AssertTrue(Recorder.Events[4].Kind = cekLinking);
      AssertEquals('app.exe', Recorder.Events[4].Target);
      AssertTrue(Recorder.Events[5].Kind = cekDiagnostic);
      AssertTrue(Recorder.Events[5].Diagnostic.Severity = dsError);
    finally
      Parser.Free;
      Recorder.Free;
    end;
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TCompilerDiagTests.TestMultiLineCompilerOutputToUtf8;
const
  Utf8Dir = 'pr'#$C3#$BC'f';
var
  I: Integer;
  PureInput, ExpectedPure: string;
  {$IFDEF WINDOWS}
  Ansi: RawByteString;
  AnsiWord, MixedInput, ExpectedMixed: string;
  {$ENDIF}
begin
  AssertEquals('', CompilerOutputToUtf8(''));
  PureInput := '';
  for I := 1 to 500 do
    PureInput := PureInput + '(3104) Compiling C:\' + Utf8Dir + '\unit' + IntToStr(I) + '.pas'#13#10;
  PureInput := PureInput + '(1008) 12500 lines compiled, 1.2 sec';
  ExpectedPure := PureInput;
  AssertEquals('large well-formed UTF-8 output is preserved verbatim',
    ExpectedPure, CompilerOutputToUtf8(PureInput));

  {$IFDEF WINDOWS}
  Ansi := UTF8Decode(Utf8Dir);
  SetCodePage(Ansi, Windows.GetACP, True);
  if (Windows.GetACP = CP_UTF8) or (Pos('?', Ansi) > 0) then
    Exit;
  AnsiWord := '';
  SetLength(AnsiWord, Length(Ansi));
  Move(Ansi[1], AnsiWord[1], Length(Ansi));

  MixedInput := '';
  ExpectedMixed := '';
  for I := 1 to 300 do
    if (I mod 10) = 0 then
    begin
      MixedInput := MixedInput + 'C:\' + AnsiWord + '\u.pas(1,1) Note: (1) ok'#13#10;
      ExpectedMixed := ExpectedMixed + 'C:\' + Utf8Dir + '\u.pas(1,1) Note: (1) ok'#13#10;
    end
    else
    begin
      MixedInput := MixedInput + 'C:\' + Utf8Dir + '\u.pas(1,1) Note: (1) ok'#10;
      ExpectedMixed := ExpectedMixed + 'C:\' + Utf8Dir + '\u.pas(1,1) Note: (1) ok'#10;
    end;
  MixedInput := MixedInput + 'tail ' + AnsiWord;
  ExpectedMixed := ExpectedMixed + 'tail ' + Utf8Dir;
  AssertEquals('mixed ANSI and UTF-8 lines convert linearly while keeping line endings',
    ExpectedMixed, CompilerOutputToUtf8(MixedInput));
  {$ENDIF}
end;

initialization
  RegisterTest(TCompilerDiagTests);
end.
