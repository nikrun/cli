unit nik.test.coverage.testkit;

{ Instruments a source text for the tests of the coverage, without a project or a file on disk. }

interface

uses
  nik.test.coverage.types;

{ Instruments Source as the unit FilePath with ExtraDefines set. NextProbeId is the first probe and becomes
  the one behind the last. }
procedure InstrumentPascalUnitSource(const FilePath, Source: string;
  const ExtraDefines: array of string; var NextProbeId: Integer;
  out FileReport: TCoverageFileReport; out InstrumentedSource: string; out Modified: Boolean);

implementation

uses
  SysUtils,
  CodeCache, CodeToolManager, LinkScanner, ExprEval, SourceLog,
  nik.types, nik.lsp.workspace, nik.lsp.index, nik.test.coverage.instrument;

type
  TCovExtraDefinesProvider = class
  private
    FOldHandler: TOnGetInitValues;
    FDefines: TStringArray;
    FEval: TExpressionEvaluator;
  public
    constructor Create(OldHandler: TOnGetInitValues; const ExtraDefines: array of string);
    destructor Destroy; override;
    function GetInitValues(Scanner: TLinkScanner; Code: TSourceLog; out ChangeStep: Integer): TExpressionEvaluator;
  end;

constructor TCovExtraDefinesProvider.Create(OldHandler: TOnGetInitValues; const ExtraDefines: array of string);
var
  I: Integer;
begin
  inherited Create;
  FOldHandler := OldHandler;
  FEval := TExpressionEvaluator.Create;
  SetLength(FDefines, Length(ExtraDefines));
  for I := 0 to High(ExtraDefines) do
    FDefines[I] := ExtraDefines[I];
end;

destructor TCovExtraDefinesProvider.Destroy;
begin
  FEval.Free;
  inherited Destroy;
end;

function TCovExtraDefinesProvider.GetInitValues(Scanner: TLinkScanner; Code: TSourceLog;
  out ChangeStep: Integer): TExpressionEvaluator;
var
  Base: TExpressionEvaluator;
  BaseStep, I, EqPos: Integer;
  Entry, DefName, DefVal: string;
begin
  Base := nil;
  BaseStep := 0;
  if Assigned(FOldHandler) then
    Base := FOldHandler(Scanner, Code, BaseStep);
  FEval.Clear;
  if Base <> nil then
    FEval.Assign(Base);
  for I := 0 to High(FDefines) do
  begin
    Entry := Trim(FDefines[I]);
    if Entry = '' then
      Continue;
    EqPos := Pos('=', Entry);
    if EqPos > 1 then
    begin
      DefName := Trim(Copy(Entry, 1, EqPos - 1));
      DefVal := Copy(Entry, EqPos + 1, MaxInt);
    end
    else
    begin
      DefName := Entry;
      DefVal := '1';
    end;
    if DefName <> '' then
      FEval.Variables[DefName] := DefVal;
  end;
  ChangeStep := BaseStep xor $3C3C3C3C;
  Result := FEval;
end;

procedure InstrumentPascalUnitSource(const FilePath, Source: string;
  const ExtraDefines: array of string; var NextProbeId: Integer;
  out FileReport: TCoverageFileReport; out InstrumentedSource: string; out Modified: Boolean);
var
  SymbolIndex: TNikSymbolIndex;
  Context: TNikWorkspaceContext;
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  Scanner: TLinkScanner;
  OldHandler: TOnGetInitValues;
  Provider: TCovExtraDefinesProvider;
  Instrumenter: TCoverageInstrumenter;
begin
  Context := Default(TNikWorkspaceContext);
  SymbolIndex := TNikSymbolIndex.Create;
  try
    SymbolIndex.ConfigureWorkspace(Context, False, ExtractFileDir(ExpandFileName(FilePath)), False);
    Buf := CodeToolBoss.CreateFile(ExpandFileName(FilePath));
    if Buf = nil then
    begin
      FileReport := Default(TCoverageFileReport);
      InstrumentedSource := Source;
      Modified := False;
      Exit;
    end;
    Buf.Source := Source;
    Tool := nil;
    Provider := nil;
    Scanner := nil;
    OldHandler := nil;
    try
      if (Length(ExtraDefines) > 0) and CodeToolBoss.InitCurCodeTool(Buf) and
         (CodeToolBoss.CurCodeTool <> nil) and (CodeToolBoss.CurCodeTool.Scanner <> nil) then
      begin
        Scanner := CodeToolBoss.CurCodeTool.Scanner;
        OldHandler := Scanner.OnGetInitValues;
        Provider := TCovExtraDefinesProvider.Create(OldHandler, ExtraDefines);
        Scanner.OnGetInitValues := @Provider.GetInitValues;
        Scanner.Clear;
        Scanner.ScannedRange := lsrNone;
      end;
      CodeToolBoss.Explore(Buf, Tool, False, False);
      Instrumenter := TCoverageInstrumenter.Create(NextProbeId);
      try
        Modified := Instrumenter.Instrument(Tool, Buf, ExpandFileName(FilePath), FileReport, InstrumentedSource);
        NextProbeId := Instrumenter.NextProbe;
      finally
        Instrumenter.Free;
      end;
    finally
      if Scanner <> nil then
      begin
        Scanner.OnGetInitValues := OldHandler;
        Scanner.Clear;
        Scanner.ScannedRange := lsrNone;
      end;
      Provider.Free;
    end;
  finally
    SymbolIndex.Free;
  end;
end;

end.
