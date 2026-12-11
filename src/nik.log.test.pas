unit nik.log.test;

{$mode objfpc}{$H+}

{ fpcunit tests for nik.log: messages reach the installed handlers, byte sizes. TLayerTests reads the
  uses clauses of src/nik.*.pas: domain units stay off the terminal and the commands, and commands do not
  use each other. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLogTests = class(TTestCase)
  private
    FWriter: Pointer;
    FProgress: Pointer;
    FProgressDone: Pointer;
    FPhaseStep: Pointer;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestMessagesReachTheWriter;
    procedure TestPhaseStepsReachHandlerOrFallbackToStep;
    procedure TestLogPhaseNames;
    procedure TestProgressReachesItsHandlers;
    procedure TestNilHandlersKeepThePlainDefault;
    procedure TestByteSizes;
    procedure TestByteSizesIgnoreTheLocale;
  end;

  TLayerTests = class(TTestCase)
  published
    procedure TestDomainUnitsUseNoTerminalAndNoCommands;
    procedure TestCommandsDoNotUseEachOther;
  end;

implementation

uses
  nik.types, nik.fs, nik.log, nik.test.discovery;

var
  GRecorded: string;

procedure RecordMessage(Kind: TLogKind; const Message: string);
begin
  GRecorded := GRecorded + IntToStr(Ord(Kind)) + ':' + Message + ';';
end;

procedure RecordProgress(const Title: string; BytesRead, TotalBytes: Int64);
begin
  GRecorded := GRecorded + Format('%s %d/%d;', [Title, BytesRead, TotalBytes]);
end;

procedure RecordProgressDone;
begin
  GRecorded := GRecorded + 'done;';
end;

procedure RecordPhaseStep(Phase: TLogPhase; const Message: string);
begin
  GRecorded := GRecorded + LogPhaseToString(Phase) + ':' + Message + ';';
end;

procedure TLogTests.SetUp;
var
  Writer: TLogWriter;
  Progress: TLogProgress;
  ProgressDone: TLogProgressDone;
begin
  GetLogHandlers(Writer, Progress, ProgressDone);
  FWriter := Pointer(Writer);
  FProgress := Pointer(Progress);
  FProgressDone := Pointer(ProgressDone);
  FPhaseStep := Pointer(GetLogPhaseStepHandler);
  GRecorded := '';
end;

procedure TLogTests.TearDown;
begin
  SetLogHandlers(TLogWriter(FWriter), TLogProgress(FProgress), TLogProgressDone(FProgressDone));
  SetLogPhaseStepHandler(TLogPhaseStep(FPhaseStep));
end;

procedure TLogTests.TestMessagesReachTheWriter;
begin
  SetLogHandlers(@RecordMessage, nil, nil);
  LogStep('a');
  LogInfo('b');
  LogSuccess('c');
  LogWarn('d');
  LogNote('e');
  AssertEquals(Format('%d:a;%d:b;%d:c;%d:d;%d:e;', [Ord(lkStep), Ord(lkInfo), Ord(lkSuccess), Ord(lkWarn), Ord(lkNote)]),
    GRecorded);
end;

procedure TLogTests.TestPhaseStepsReachHandlerOrFallbackToStep;
begin
  SetLogHandlers(@RecordMessage, nil, nil);
  SetLogPhaseStepHandler(nil);
  LogPhaseStep(lpDownload, 'dl');
  SetLogPhaseStepHandler(@RecordPhaseStep);
  LogPhaseStep(lpVerify, 'chk');
  AssertEquals(Format('%d:dl;verify:chk;', [Ord(lkStep)]), GRecorded);
end;

procedure TLogTests.TestLogPhaseNames;
begin
  AssertEquals('general', LogPhaseToString(lpGeneral));
  AssertEquals('index', LogPhaseToString(lpIndex));
  AssertEquals('resolve', LogPhaseToString(lpResolve));
  AssertEquals('fetch', LogPhaseToString(lpFetch));
  AssertEquals('download', LogPhaseToString(lpDownload));
  AssertEquals('verify', LogPhaseToString(lpVerify));
  AssertEquals('extract', LogPhaseToString(lpExtract));
  AssertEquals('configure', LogPhaseToString(lpConfigure));
  AssertEquals('cleanup', LogPhaseToString(lpCleanup));
end;

procedure TLogTests.TestProgressReachesItsHandlers;
begin
  SetLogHandlers(@RecordMessage, @RecordProgress, @RecordProgressDone);
  LogProgress('Downloading', 10, 100);
  LogProgressDone;
  AssertEquals('Downloading 10/100;done;', GRecorded);
end;

procedure TLogTests.TestNilHandlersKeepThePlainDefault;
var
  Writer: TLogWriter;
  Progress: TLogProgress;
  ProgressDone: TLogProgressDone;
begin
  SetLogHandlers(@RecordMessage, @RecordProgress, @RecordProgressDone);
  SetLogHandlers(nil, nil, nil);
  GetLogHandlers(Writer, Progress, ProgressDone);
  AssertTrue(Assigned(Writer) and Assigned(Progress) and Assigned(ProgressDone));
  AssertTrue('the recorder is gone', Writer <> @RecordMessage);
  // The plain progress shows nothing without a terminal.
  LogProgress('Downloading', 1, 2);
  LogProgressDone;
  AssertEquals('', GRecorded);
end;

procedure TLogTests.TestByteSizes;
begin
  AssertEquals('0 B', FormatByteSize(0));
  AssertEquals('1023 B', FormatByteSize(1023));
  AssertEquals('1.0 KB', FormatByteSize(1024));
  AssertEquals('1.5 KB', FormatByteSize(1536));
  AssertEquals('1.0 MB', FormatByteSize(1024 * 1024));
  AssertEquals('17.2 MB', FormatByteSize(Round(17.2 * 1024 * 1024)));
  AssertEquals('1.00 GB', FormatByteSize(Int64(1024) * 1024 * 1024));
  AssertEquals('5.50 GB', FormatByteSize(Int64(5632) * 1024 * 1024));
  AssertEquals('rounding up to 1024 switches the unit', '1.0 MB', FormatByteSize(1048575));
  AssertEquals('1023.9 KB', FormatByteSize(1048524));
  AssertEquals('1.00 GB', FormatByteSize(Int64(1024) * 1024 * 1024 - 1));
end;

procedure TLogTests.TestByteSizesIgnoreTheLocale;
var
  Saved: Char;
begin
  Saved := DefaultFormatSettings.DecimalSeparator;
  DefaultFormatSettings.DecimalSeparator := ',';
  try
    AssertEquals('1.5 KB', FormatByteSize(1536));
  finally
    DefaultFormatSettings.DecimalSeparator := Saved;
  end;
end;

const
  SourceDir = 'src';
  { Units of the command layer besides the commands: they may write to the terminal. }
  PresentationUnits: array[0..7] of string = ('nik.cli', 'nik.cmd', 'nik.cmd.server', 'nik.term',
    'nik.logo', 'nik.build.pipeline', 'nik.testkit', 'nik.stream');
  { Units below nik.cmd that are base classes shared by commands, not commands. }
  SharedCommandUnits: array[0..0] of string = ('nik.cmd.server');

function IsCommandUnit(const Name: string): Boolean;
var
  I: Integer;
begin
  for I := Low(SharedCommandUnits) to High(SharedCommandUnits) do
    if SameText(Name, SharedCommandUnits[I]) then
      Exit(False);
  Result := SameText(Copy(Name, 1, 8), 'nik.cmd.');
end;

function IsPresentationUnit(const Name: string): Boolean;
var
  I: Integer;
begin
  if IsCommandUnit(Name) then
    Exit(True);
  for I := Low(PresentationUnits) to High(PresentationUnits) do
    if SameText(Name, PresentationUnits[I]) then
      Exit(True);
  Result := False;
end;

{ The units of SourceDir (without tests and the program), with the units they use. }
function ScanSourceUnits: TTestUnitInfoArray;
var
  Search: TSearchRec;
  Path: string;
begin
  Result := nil;
  TAssert.AssertTrue('the sources are found from ' + GetCurrentDir, DirectoryExists(SourceDir));
  if FindFirst(SourceDir + PathDelim + 'nik.*.pas', faAnyFile, Search) = 0 then
  try
    repeat
      if SameText(Copy(Search.Name, Length(Search.Name) - 8, 9), '.test.pas') then
        Continue;
      Path := SourceDir + PathDelim + Search.Name;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := ScanTestUnitSource(Path, ReadFileTextUtf8(Path));
      TAssert.AssertEquals('unit name of ' + Search.Name, ChangeFileExt(Search.Name, ''),
        Result[High(Result)].UnitName);
    until FindNext(Search) <> 0;
  finally
    FindClose(Search);
  end;
end;

function UsesUnit(const Info: TTestUnitInfo; const Name: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Info.UsedUnits) do
    if SameText(Info.UsedUnits[I], Name) then
      Exit(True);
  Result := False;
end;

procedure TLayerTests.TestDomainUnitsUseNoTerminalAndNoCommands;
var
  Units: TTestUnitInfoArray;
  I, J, DomainCount: Integer;
  Violations: string;
begin
  Units := ScanSourceUnits;
  Violations := '';
  DomainCount := 0;
  for I := 0 to High(Units) do
  begin
    if IsPresentationUnit(Units[I].UnitName) then
      Continue;
    Inc(DomainCount);
    for J := 0 to High(Units[I].UsedUnits) do
      if IsPresentationUnit(Units[I].UsedUnits[J]) then
        Violations := Violations + Units[I].UnitName + ' uses ' + Units[I].UsedUnits[J] + '; ';
  end;
  AssertTrue('domain units scanned: ' + IntToStr(DomainCount), DomainCount >= 30);
  AssertEquals('', Violations);
end;

procedure TLayerTests.TestCommandsDoNotUseEachOther;
var
  Units: TTestUnitInfoArray;
  I, J, CommandCount: Integer;
  Violations: string;
  SawPipeline: Boolean;
begin
  Units := ScanSourceUnits;
  Violations := '';
  CommandCount := 0;
  SawPipeline := False;
  for I := 0 to High(Units) do
  begin
    if not IsCommandUnit(Units[I].UnitName) then
      Continue;
    Inc(CommandCount);
    if SameText(Units[I].UnitName, 'nik.cmd.run') then
      SawPipeline := UsesUnit(Units[I], 'nik.build.pipeline');
    for J := 0 to High(Units[I].UsedUnits) do
      if IsCommandUnit(Units[I].UsedUnits[J]) then
        Violations := Violations + Units[I].UnitName + ' uses ' + Units[I].UsedUnits[J] + '; ';
  end;
  AssertTrue('command units scanned: ' + IntToStr(CommandCount), CommandCount >= 7);
  AssertTrue('the scan sees the uses of the implementation part', SawPipeline);
  AssertEquals('', Violations);
end;

initialization
  RegisterTest(TLogTests);
  RegisterTest(TLayerTests);
end.
