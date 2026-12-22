unit nik.test.coverage.probes;

{ What the instrumentation of one unit collects: its probes, the statements, branches and declarations they
  count, and the text that goes into the source. }

interface

uses
  nik.test.coverage.types;

type
  { A range of the source: lines and columns count from 1, EndColumn stands behind the last character. All
    zero for a range outside of the unit's own file. }
  TSourceSpan = record
    Line: Integer;
    Column: Integer;
    EndLine: Integer;
    EndColumn: Integer;
  end;

  TSourceInsertion = record
    Offset: Integer;
    Text: string;
  end;
  TSourceInsertionArray = array of TSourceInsertion;

  { Texts to insert into a source, collected in any order. Texts at one offset keep the order of Add and
    Reserve. }
  TSourceInsertions = class
  private
    FItems: TSourceInsertionArray;
    FCount: Integer;
    function SortedItems(MaxOffset: Integer): TSourceInsertionArray;
  public
    procedure Add(Offset: Integer; const NewText: string);
    { Keeps the place of a text in the order until Place names it; without Place nothing is inserted. }
    function Reserve: Integer;
    procedure Place(Index, Offset: Integer; const NewText: string);
    { Source with every text in front of the character at its offset, which counts from 1. }
    function ApplyTo(const Source: string): string;
  end;

  { The probes of one unit with what they count. A Statement is an index into Statements; -1 stands for a
    statement that is not recorded, whose branches are not recorded either. }
  TCoverageProbes = class
  private
    FFirstProbe: Integer;
    FNextProbe: Integer;
    FInsertions: TSourceInsertions;
    FStatements: TCoverageStatementInfoArray;
    FDeclarations: TCoverageDeclarationInfoArray;
    function NewProbe: Integer;
    procedure AppendBranch(Statement: Integer; const Branch: TCoverageBranchInfo);
  public
    constructor Create(FirstProbe: Integer);
    destructor Destroy; override;
    { Adds a routine with a new probe, which it returns. }
    function AddDeclaration(const Name: string; const Span: TSourceSpan): Integer;
    { Adds a statement with a new probe and returns the statement. }
    function AddStatement(const Span: TSourceSpan): Integer;
    { Moves the end of Statement to the end of LastToken. }
    procedure EndStatement(Statement: Integer; const LastToken: TSourceSpan);
    { Adds a branch with a new probe, which it returns. }
    function AddBranch(Statement: Integer; const Title: string; const Span: TSourceSpan): Integer;
    { Adds a branch that consists of BranchStatement and shares its probe. }
    procedure AddStatementBranch(Statement: Integer; const Title: string; BranchStatement: Integer);
    { Adds the 'else' an 'if' does not have: it runs when Statement does and its branch ThenBranch does not. }
    procedure AddImplicitElse(Statement, ThenBranch: Integer; const Span: TSourceSpan);
    function BranchCount(Statement: Integer): Integer;
    { Removes Statement with its branches; the statements behind it move up. }
    procedure RemoveStatement(Statement: Integer);
    { Removes the branches of Statement from index Count on. }
    procedure TruncateBranches(Statement, Count: Integer);
    function ProbeOf(Statement: Integer): Integer;
    { True once a probe was added, also when its statement was removed again. }
    function HasProbes: Boolean;
    property NextProbe: Integer read FNextProbe;
    property Statements: TCoverageStatementInfoArray read FStatements;
    property Declarations: TCoverageDeclarationInfoArray read FDeclarations;
    property Insertions: TSourceInsertions read FInsertions;
  end;

{ The call of the coverage unit (src/runner/nikrun_test_coverage.pas) that counts Probe. }
function HitCall(Probe: Integer): string;

implementation

uses
  SysUtils;

function HitCall(Probe: Integer): string;
begin
  Result := 'NikCovHit(' + IntToStr(Probe) + ')';
end;

{ TSourceInsertions }

function TSourceInsertions.Reserve: Integer;
begin
  if FCount = Length(FItems) then
    if FCount = 0 then
      SetLength(FItems, 64)
    else
      SetLength(FItems, FCount * 2);
  Result := FCount;
  Inc(FCount);
end;

procedure TSourceInsertions.Place(Index, Offset: Integer; const NewText: string);
begin
  FItems[Index].Offset := Offset;
  FItems[Index].Text := NewText;
end;

procedure TSourceInsertions.Add(Offset: Integer; const NewText: string);
begin
  Place(Reserve, Offset, NewText);
end;

{ The placed texts by offset, up to MaxOffset. The items come almost sorted, so the insertion sort, which
  keeps the order at one offset, is quick. }
function TSourceInsertions.SortedItems(MaxOffset: Integer): TSourceInsertionArray;
var
  I, J, Count: Integer;
begin
  Result := nil;
  SetLength(Result, FCount);
  Count := 0;
  for I := 0 to FCount - 1 do
  begin
    if (FItems[I].Offset < 1) or (FItems[I].Offset > MaxOffset) or (FItems[I].Text = '') then
      Continue;
    J := Count;
    while (J > 0) and (Result[J - 1].Offset > FItems[I].Offset) do
    begin
      Result[J] := Result[J - 1];
      Dec(J);
    end;
    Result[J] := FItems[I];
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

function TSourceInsertions.ApplyTo(const Source: string): string;
var
  Items: TSourceInsertionArray;
  Item: TSourceInsertion;
  Size, SourcePos, ResultPos: Integer;

  procedure Append(const Chunk: string; Start, Count: Integer);
  begin
    if Count <= 0 then
      Exit;
    Move(Chunk[Start], Result[ResultPos], Count);
    Inc(ResultPos, Count);
  end;

begin
  Items := SortedItems(Length(Source) + 1);
  Size := Length(Source);
  for Item in Items do
    Inc(Size, Length(Item.Text));

  Result := '';
  SetLength(Result, Size);
  SourcePos := 1;
  ResultPos := 1;
  for Item in Items do
  begin
    Append(Source, SourcePos, Item.Offset - SourcePos);
    SourcePos := Item.Offset;
    Append(Item.Text, 1, Length(Item.Text));
  end;
  Append(Source, SourcePos, Length(Source) - SourcePos + 1);
end;

{ TCoverageProbes }

constructor TCoverageProbes.Create(FirstProbe: Integer);
begin
  inherited Create;
  FFirstProbe := FirstProbe;
  FNextProbe := FirstProbe;
  FInsertions := TSourceInsertions.Create;
end;

destructor TCoverageProbes.Destroy;
begin
  FInsertions.Free;
  inherited Destroy;
end;

function TCoverageProbes.NewProbe: Integer;
begin
  Result := FNextProbe;
  Inc(FNextProbe);
end;

function TCoverageProbes.HasProbes: Boolean;
begin
  Result := FNextProbe > FFirstProbe;
end;

function TCoverageProbes.AddDeclaration(const Name: string; const Span: TSourceSpan): Integer;
var
  Declaration: TCoverageDeclarationInfo;
begin
  Result := NewProbe;
  Declaration := Default(TCoverageDeclarationInfo);
  Declaration.ProbeId := Result;
  Declaration.Name := Name;
  Declaration.Line := Span.Line;
  Declaration.Column := Span.Column;
  Declaration.EndLine := Span.EndLine;
  Declaration.EndColumn := Span.EndColumn;
  SetLength(FDeclarations, Length(FDeclarations) + 1);
  FDeclarations[High(FDeclarations)] := Declaration;
end;

function TCoverageProbes.AddStatement(const Span: TSourceSpan): Integer;
begin
  Result := Length(FStatements);
  SetLength(FStatements, Result + 1);
  FStatements[Result] := Default(TCoverageStatementInfo);
  FStatements[Result].ProbeId := NewProbe;
  FStatements[Result].Line := Span.Line;
  FStatements[Result].Column := Span.Column;
  EndStatement(Result, Span);
end;

procedure TCoverageProbes.EndStatement(Statement: Integer; const LastToken: TSourceSpan);
begin
  FStatements[Statement].EndLine := LastToken.EndLine;
  FStatements[Statement].EndColumn := LastToken.EndColumn;
end;

function TCoverageProbes.ProbeOf(Statement: Integer): Integer;
begin
  Result := FStatements[Statement].ProbeId;
end;

procedure TCoverageProbes.AppendBranch(Statement: Integer; const Branch: TCoverageBranchInfo);
var
  N: Integer;
begin
  if Statement < 0 then
    Exit;
  N := Length(FStatements[Statement].Branches);
  SetLength(FStatements[Statement].Branches, N + 1);
  FStatements[Statement].Branches[N] := Branch;
end;

function NewBranch(Probe: Integer; const Title: string; const Span: TSourceSpan): TCoverageBranchInfo;
begin
  Result := Default(TCoverageBranchInfo);
  Result.ProbeId := Probe;
  Result.ImplicitElseOfStmtProbeId := -1;
  Result.LabelText := Title;
  Result.Line := Span.Line;
  Result.Column := Span.Column;
  Result.EndLine := Span.EndLine;
  Result.EndColumn := Span.EndColumn;
end;

function TCoverageProbes.AddBranch(Statement: Integer; const Title: string; const Span: TSourceSpan): Integer;
begin
  Result := NewProbe;
  AppendBranch(Statement, NewBranch(Result, Title, Span));
end;

procedure TCoverageProbes.AddStatementBranch(Statement: Integer; const Title: string; BranchStatement: Integer);
var
  Span: TSourceSpan;
begin
  Span.Line := FStatements[BranchStatement].Line;
  Span.Column := FStatements[BranchStatement].Column;
  Span.EndLine := FStatements[BranchStatement].EndLine;
  Span.EndColumn := FStatements[BranchStatement].EndColumn;
  AppendBranch(Statement, NewBranch(ProbeOf(BranchStatement), Title, Span));
end;

procedure TCoverageProbes.AddImplicitElse(Statement, ThenBranch: Integer; const Span: TSourceSpan);
var
  Branch: TCoverageBranchInfo;
begin
  Branch := NewBranch(FStatements[Statement].Branches[ThenBranch].ProbeId, 'else', Span);
  Branch.ImplicitElseOfStmtProbeId := ProbeOf(Statement);
  AppendBranch(Statement, Branch);
end;

function TCoverageProbes.BranchCount(Statement: Integer): Integer;
begin
  if Statement < 0 then
    Exit(0);
  Result := Length(FStatements[Statement].Branches);
end;

procedure TCoverageProbes.RemoveStatement(Statement: Integer);
begin
  Delete(FStatements, Statement, 1);
end;

procedure TCoverageProbes.TruncateBranches(Statement, Count: Integer);
begin
  if Statement >= 0 then
    SetLength(FStatements[Statement].Branches, Count);
end;

end.
