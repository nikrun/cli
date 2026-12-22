unit nik.test.coverage.instrument;

{ Instruments the units of a coverage run: finds the routines and the initialization sections in the CodeTools
  tree of a unit, which follows the active conditional defines, and puts the probes into a copy of its source.
  The copy has the same lines as the source. }

interface

uses
  CodeCache, CodeTree, CodeToolManager,
  nik.test.coverage.types, nik.test.coverage.probes, nik.test.coverage.statements;

type
  { One instance numbers the probes of all units of a run. }
  TCoverageInstrumenter = class
  private
    FNextProbe: Integer;
    FTool: TCodeTool;
    FBuffer: TCodeBuffer;
    FProbes: TCoverageProbes;
    { Leads a range of the code CodeTools has read back to the unit's own file. False when it starts or ends
      in an include file. }
    function LocateRange(CleanStart, CleanEnd: Integer; out StartOffset, EndOffset: Integer;
      out Span: TSourceSpan): Boolean;
    function ReadTokens(CleanStart, CleanEnd: Integer): TSourceTokenArray;
    { The directives of a routine stand between its head and its first section or block. }
    function HasPureDirective(ProcNode, HeadNode: TCodeTreeNode): Boolean;
    procedure ParseStatements(const Tokens: TSourceTokenArray; First, EndIndex: Integer; HasLabels: Boolean);
    procedure InstrumentRoutines(FirstNode: TCodeTreeNode);
    procedure InstrumentRoutine(ProcNode: TCodeTreeNode);
    procedure InstrumentSection(SectionNode: TCodeTreeNode; const Keyword: string);
    function HasCoverageUnit(UsesNode: TCodeTreeNode): Boolean;
    { Lets the interface use the coverage unit; False when its uses clause is not in the unit's own file. }
    function AddCoverageUnit(InterfaceNode: TCodeTreeNode): Boolean;
    function InsertBehindKeyword(Node: TCodeTreeNode; CleanEnd: Integer; const Keyword, NewText: string): Boolean;
    function InstrumentUnit(RootNode: TCodeTreeNode): Boolean;
  public
    constructor Create(FirstProbe: Integer);
    { Instruments the unit in Buffer that Tool has explored. False, and Instrumented is the source as it is,
      when it is no unit or has nothing to count. }
    function Instrument(Tool: TCodeTool; Buffer: TCodeBuffer; const FilePath: string;
      out Report: TCoverageFileReport; out Instrumented: string): Boolean;
    property NextProbe: Integer read FNextProbe;
  end;

implementation

uses
  SysUtils, nik.types;

const
  COVERAGE_UNIT = 'nikrun_test_coverage';

constructor TCoverageInstrumenter.Create(FirstProbe: Integer);
begin
  inherited Create;
  FNextProbe := FirstProbe;
end;

function TCoverageInstrumenter.Instrument(Tool: TCodeTool; Buffer: TCodeBuffer; const FilePath: string;
  out Report: TCoverageFileReport; out Instrumented: string): Boolean;
begin
  Report := Default(TCoverageFileReport);
  Report.FilePath := FilePath;
  Report.UnitName := ChangeFileExt(ExtractFileName(FilePath), '');
  Instrumented := Buffer.Source;
  if (Tool = nil) or (Tool.Tree = nil) or (Tool.Tree.Root = nil) or (Tool.Tree.Root.Desc <> ctnUnit) then
    Exit(False);
  if Trim(Tool.GetSourceName(False)) <> '' then
    Report.UnitName := Trim(Tool.GetSourceName(False));

  FTool := Tool;
  FBuffer := Buffer;
  FProbes := TCoverageProbes.Create(FNextProbe);
  try
    Result := InstrumentUnit(Tool.Tree.Root);
    FNextProbe := FProbes.NextProbe;
    if not Result then
      Exit;
    Report.Statements := FProbes.Statements;
    Report.Declarations := FProbes.Declarations;
    Instrumented := FProbes.Insertions.ApplyTo(Buffer.Source);
  finally
    FreeAndNil(FProbes);
  end;
end;

function TCoverageInstrumenter.InstrumentUnit(RootNode: TCodeTreeNode): Boolean;
var
  Node, InterfaceNode, ImplementationNode, InitializationNode, FinalizationNode: TCodeTreeNode;
begin
  InterfaceNode := nil;
  ImplementationNode := nil;
  InitializationNode := nil;
  FinalizationNode := nil;
  Node := RootNode;
  while Node <> nil do
  begin
    case Node.Desc of
      ctnInterface:      InterfaceNode := Node;
      ctnImplementation: ImplementationNode := Node;
      ctnInitialization: InitializationNode := Node;
      ctnFinalization:   FinalizationNode := Node;
    else
      // The unit itself and its end
    end;
    Node := Node.NextBrother;
  end;
  if InterfaceNode = nil then
    Exit(False);

  if ImplementationNode <> nil then
    InstrumentRoutines(ImplementationNode.FirstChild);
  InstrumentSection(InitializationNode, 'initialization');
  InstrumentSection(FinalizationNode, 'finalization');
  Result := FProbes.HasProbes and AddCoverageUnit(InterfaceNode);
end;

function TCoverageInstrumenter.LocateRange(CleanStart, CleanEnd: Integer; out StartOffset, EndOffset: Integer;
  out Span: TSourceSpan): Boolean;
var
  First, Last: TCodePosition;
begin
  StartOffset := 0;
  EndOffset := 0;
  Span := Default(TSourceSpan);
  Result := (CleanStart > 0) and (CleanEnd > CleanStart) and
    FTool.CleanPosToCodePos(CleanStart, First) and (First.Code = FBuffer) and
    FTool.CleanPosToCodePos(CleanEnd - 1, Last) and (Last.Code = FBuffer) and (Last.P >= First.P);
  if not Result then
    Exit;
  StartOffset := First.P;
  EndOffset := Last.P + 1;
  FBuffer.AbsoluteToLineCol(StartOffset, Span.Line, Span.Column);
  FBuffer.AbsoluteToLineCol(EndOffset, Span.EndLine, Span.EndColumn);
end;

function TCoverageInstrumenter.ReadTokens(CleanStart, CleanEnd: Integer): TSourceTokenArray;
var
  Count: Integer;
  Token: TSourceToken;
  BehindDot: Boolean;
begin
  Result := nil;
  if (CleanStart <= 0) or (CleanEnd <= CleanStart) then
    Exit;
  Count := 0;
  BehindDot := False;
  FTool.MoveCursorToCleanPos(CleanStart);
  FTool.ReadNextAtom;
  while (FTool.CurPos.StartPos > 0) and (FTool.CurPos.StartPos < CleanEnd) do
  begin
    Token := Default(TSourceToken);
    Token.Text := LowerCase(FTool.GetAtom);
    Token.IsWord := (Token.Text <> '') and IsPascalIdentStart(Token.Text[1]) and (not BehindDot);
    LocateRange(FTool.CurPos.StartPos, FTool.CurPos.EndPos, Token.StartOffset, Token.EndOffset, Token.Span);
    BehindDot := Token.Text = '.';

    if Count = Length(Result) then
      SetLength(Result, Count * 2 + 64);
    Result[Count] := Token;
    Inc(Count);
    FTool.ReadNextAtom;
  end;
  SetLength(Result, Count);
end;

procedure TCoverageInstrumenter.ParseStatements(const Tokens: TSourceTokenArray; First, EndIndex: Integer;
  HasLabels: Boolean);
var
  Parser: TStatementParser;
begin
  Parser := TStatementParser.Create(FProbes, FBuffer.Source, Tokens, HasLabels);
  try
    Parser.Parse(First, EndIndex);
  finally
    Parser.Free;
  end;
end;

procedure TCoverageInstrumenter.InstrumentRoutines(FirstNode: TCodeTreeNode);
var
  Node: TCodeTreeNode;
begin
  Node := FirstNode;
  while Node <> nil do
  begin
    if Node.Desc = ctnProcedure then
      InstrumentRoutine(Node);
    Node := Node.NextBrother;
  end;
end;

procedure TCoverageInstrumenter.InstrumentRoutine(ProcNode: TCodeTreeNode);
var
  Node, HeadNode, BlockNode: TCodeTreeNode;
  HasLabels: Boolean;
  Tokens: TSourceTokenArray;
  StartOffset, EndOffset: Integer;
  Span: TSourceSpan;
  Name: string;
begin
  // The nested routines come first
  InstrumentRoutines(ProcNode.FirstChild);

  HeadNode := nil;
  BlockNode := nil;
  HasLabels := False;
  Node := ProcNode.FirstChild;
  while Node <> nil do
  begin
    case Node.Desc of
      ctnProcedureHead: HeadNode := Node;
      ctnBeginBlock:    BlockNode := Node;
      ctnLabelSection:  HasLabels := True;
    else
      // The other sections have no statements
    end;
    Node := Node.NextBrother;
  end;
  // Counting would be a side effect, which a pure function must not have
  if (BlockNode = nil) or HasPureDirective(ProcNode, HeadNode) then
    Exit;

  Tokens := ReadTokens(BlockNode.StartPos, BlockNode.EndPos);
  if (Length(Tokens) < 2) or (Tokens[0].Text <> 'begin') then
    Exit;
  if (Tokens[0].EndOffset > 0) and
     LocateRange(ProcNode.StartPos, BlockNode.EndPos, StartOffset, EndOffset, Span) then
  begin
    Name := Trim(FTool.ExtractProcName(ProcNode, []));
    if Name = '' then
      Name := '<procedure>';
    FProbes.Insertions.Add(Tokens[0].EndOffset, ' ' + HitCall(FProbes.AddDeclaration(Name, Span)) + ';');
  end;
  // Between 'begin' and 'end'
  ParseStatements(Tokens, 1, High(Tokens), HasLabels);
end;

function TCoverageInstrumenter.HasPureDirective(ProcNode, HeadNode: TCodeTreeNode): Boolean;
var
  Node: TCodeTreeNode;
  EndPos: Integer;
begin
  Result := False;
  if (HeadNode = nil) or (HeadNode.EndPos <= 0) then
    Exit;
  Node := HeadNode.NextBrother;
  while (Node <> nil) and
        not (Node.Desc in [ctnVarSection, ctnConstSection, ctnTypeSection, ctnLabelSection, ctnResStrSection,
                           ctnProcedure, ctnBeginBlock, ctnAsmBlock]) do
    Node := Node.NextBrother;
  EndPos := ProcNode.EndPos;
  if Node <> nil then
    EndPos := Node.StartPos;
  if EndPos <= HeadNode.EndPos then
    Exit;

  FTool.MoveCursorToCleanPos(HeadNode.EndPos);
  FTool.ReadNextAtom;
  while (FTool.CurPos.StartPos > 0) and (FTool.CurPos.StartPos < EndPos) do
  begin
    if FTool.AtomIs('pure') then
      Exit(True);
    FTool.ReadNextAtom;
  end;
end;

procedure TCoverageInstrumenter.InstrumentSection(SectionNode: TCodeTreeNode; const Keyword: string);
var
  Tokens: TSourceTokenArray;
  First, CleanEnd: Integer;
begin
  if SectionNode = nil then
    Exit;
  // CodeTools ends an initialization section behind the word 'finalization', where the next section starts
  CleanEnd := SectionNode.EndPos;
  if (SectionNode.NextBrother <> nil) and (SectionNode.NextBrother.StartPos < CleanEnd) then
    CleanEnd := SectionNode.NextBrother.StartPos;
  Tokens := ReadTokens(SectionNode.StartPos, CleanEnd);
  First := 0;
  if (Length(Tokens) > 0) and (Tokens[0].Text = Keyword) then
    First := 1;
  ParseStatements(Tokens, First, Length(Tokens), False);
end;

function TCoverageInstrumenter.HasCoverageUnit(UsesNode: TCodeTreeNode): Boolean;
var
  Node: TCodeTreeNode;
begin
  Node := UsesNode.FirstChild;
  while Node <> nil do
  begin
    if (Node.Desc = ctnUseUnit) and SameText(Trim(FTool.ExtractNode(Node, [])), COVERAGE_UNIT) then
      Exit(True);
    Node := Node.NextBrother;
  end;
  Result := False;
end;

function TCoverageInstrumenter.AddCoverageUnit(InterfaceNode: TCodeTreeNode): Boolean;
var
  Node: TCodeTreeNode;
begin
  Node := InterfaceNode.FirstChild;
  while (Node <> nil) and (Node.Desc <> ctnUsesSection) do
    Node := Node.NextBrother;
  if Node = nil then
    Result := InsertBehindKeyword(InterfaceNode, InterfaceNode.StartPos + Length('interface'), 'interface',
      ' uses ' + COVERAGE_UNIT + ';')
  else
    Result := HasCoverageUnit(Node) or
      InsertBehindKeyword(Node, Node.EndPos, 'uses', ' ' + COVERAGE_UNIT + ',');
end;

function TCoverageInstrumenter.InsertBehindKeyword(Node: TCodeTreeNode; CleanEnd: Integer;
  const Keyword, NewText: string): Boolean;
var
  Tokens: TSourceTokenArray;
begin
  Tokens := ReadTokens(Node.StartPos, CleanEnd);
  Result := (Length(Tokens) > 0) and (Tokens[0].Text = Keyword) and (Tokens[0].EndOffset > 0);
  if Result then
    FProbes.Insertions.Add(Tokens[0].EndOffset, NewText);
end;

end.
