unit nik.test.coverage.statements;

{ Reads the statements of a routine or of an initialization section and gives each of them, and each branch,
  a probe. }

interface

uses
  nik.test.coverage.probes;

type
  { A token of the unit. The offsets are 0 when it stands in an include file, where nothing can be inserted. }
  TSourceToken = record
    Text: string;         // in lower case
    IsWord: Boolean;      // an identifier or keyword without '&' and not behind a dot
    StartOffset: Integer;
    EndOffset: Integer;   // behind the last character
    Span: TSourceSpan;
  end;
  TSourceTokenArray = array of TSourceToken;

  { Passes the tokens once and adds probes for what it finds:
    - a statement of a sequence gets the call in front of it: 'NikCovHit(1); X := 1;'
    - a single statement behind 'then', 'else', 'do' or a case label is wrapped together with the call:
      'if A then begin NikCovHit(2); X := 1 end;'
    - a 'begin' that is a branch, and the 'else' of a 'case', get the call behind them.
    No text contains a line break, so every statement stays on its line. }
  TStatementParser = class
  private
    FProbes: TCoverageProbes;
    FSource: string;
    FTokens: TSourceTokenArray;
    FHasLabels: Boolean;
    FPos: Integer;
    FEnd: Integer;
    function IsSymbol(Index: Integer; const Symbol: string): Boolean;
    function AtSymbol(const Symbol: string): Boolean;
    function AtWord(const Keyword: string): Boolean;
    function AtElse: Boolean;
    function AtRoutine: Boolean;
    function AtStatementEnd: Boolean;
    { Passes Keyword; False, and no step, when another token follows. }
    function Accept(const Keyword: string): Boolean;
    function AcceptElse: Boolean;
    function AcceptLabel: Boolean;
    { Counts the bracket at the position; a closing one without its opening one does not count. }
    procedure CountBracket(var Parens, Brackets: Integer);
    procedure SkipHeader(const LastWord: string);
    procedure SkipCaseLabel;
    procedure SkipExpression;
    procedure SkipAsm;
    { Up to behind the 'end' of an anonymous routine, or of a routine it declares. }
    procedure SkipRoutine;
    procedure SkipRoutineBody;
    { At a routine among the declarations of another, not at a procedural type: 'A: procedure;'. }
    function AtNestedRoutine: Boolean;
    procedure ParseSequence;
    procedure ParseSequenceStatement;
    { Parses the statement at the position, whose branches belong to Statement, and returns its last token. }
    function ParseStatement(Statement: Integer): Integer;
    procedure ParseIf(Statement: Integer);
    procedure ParseLoop(Statement: Integer);
    procedure ParseRepeat;
    procedure ParseTry;
    procedure ParseExceptPart;
    procedure ParseCase(Statement: Integer);
    procedure ParseCaseElse(Statement: Integer);
    { The statement behind 'then', 'else', 'do' or a case label: the branch BranchTitle of Statement, or none
      when BranchTitle is empty. }
    procedure ParseSubStatement(Statement: Integer; const BranchTitle: string);
    procedure ParseBlock(Statement: Integer; const BranchTitle: string);
    procedure WrapSubStatement(Statement: Integer; const BranchTitle: string);
  public
    { Source is the text the offsets of Tokens point into; HasLabels tells whether 'name:' may stand in front
      of a statement. }
    constructor Create(Probes: TCoverageProbes; const Source: string; const Tokens: TSourceTokenArray;
      HasLabels: Boolean);
    { Parses the statements from the token First up to the one before EndIndex. }
    procedure Parse(First, EndIndex: Integer);
  end;

{ True when an $IF..., $ELSE... or $END... directive starts between the offsets. }
function HasConditionalDirective(const Source: string; StartOffset, EndOffset: Integer): Boolean;

implementation

uses
  SysUtils, Math, nik.types;

function HasConditionalDirective(const Source: string; StartOffset, EndOffset: Integer): Boolean;
var
  I, Last, NameStart: Integer;
  Name: string;
begin
  Last := Min(EndOffset - 1, Length(Source));
  I := StartOffset;
  while I <= Last do
  begin
    if (Source[I] = '{') and (I < Last) and (Source[I + 1] = '$') then
      NameStart := I + 2
    else if (Source[I] = '(') and (I + 2 <= Last) and (Source[I + 1] = '*') and (Source[I + 2] = '$') then
      NameStart := I + 3
    else
    begin
      Inc(I);
      Continue;
    end;

    I := NameStart;
    while (I <= Last) and IsPascalIdentChar(Source[I]) do
      Inc(I);
    Name := LowerCase(Copy(Source, NameStart, I - NameStart));
    if (Copy(Name, 1, 2) = 'if') or (Copy(Name, 1, 4) = 'else') or (Copy(Name, 1, 3) = 'end') then
      Exit(True);
  end;
  Result := False;
end;

{ TStatementParser }

constructor TStatementParser.Create(Probes: TCoverageProbes; const Source: string;
  const Tokens: TSourceTokenArray; HasLabels: Boolean);
begin
  inherited Create;
  FProbes := Probes;
  FSource := Source;
  FTokens := Tokens;
  FHasLabels := HasLabels;
end;

procedure TStatementParser.Parse(First, EndIndex: Integer);
begin
  FPos := First;
  FEnd := EndIndex;
  ParseSequence;
end;

function TStatementParser.IsSymbol(Index: Integer; const Symbol: string): Boolean;
begin
  Result := (Index < FEnd) and (not FTokens[Index].IsWord) and (FTokens[Index].Text = Symbol);
end;

function TStatementParser.AtSymbol(const Symbol: string): Boolean;
begin
  Result := IsSymbol(FPos, Symbol);
end;

function TStatementParser.AtWord(const Keyword: string): Boolean;
begin
  Result := (FPos < FEnd) and FTokens[FPos].IsWord and (FTokens[FPos].Text = Keyword);
end;

function TStatementParser.AtElse: Boolean;
begin
  Result := AtWord('else') or AtWord('otherwise');
end;

function TStatementParser.AtRoutine: Boolean;
begin
  Result := AtWord('procedure') or AtWord('function');
end;

function TStatementParser.AtStatementEnd: Boolean;
begin
  Result := (FPos >= FEnd) or AtSymbol(';') or AtWord('end') or AtElse or AtWord('until') or
    AtWord('except') or AtWord('finally');
end;

function TStatementParser.Accept(const Keyword: string): Boolean;
begin
  Result := AtWord(Keyword);
  if Result then
    Inc(FPos);
end;

function TStatementParser.AcceptElse: Boolean;
begin
  Result := AtElse;
  if Result then
    Inc(FPos);
end;

function TStatementParser.AcceptLabel: Boolean;
begin
  Result := FHasLabels and IsSymbol(FPos + 1, ':');
  if Result then
    Inc(FPos, 2);
end;

procedure TStatementParser.CountBracket(var Parens, Brackets: Integer);
begin
  if AtSymbol('(') then
    Inc(Parens)
  else if AtSymbol(')') and (Parens > 0) then
    Dec(Parens)
  else if AtSymbol('[') then
    Inc(Brackets)
  else if AtSymbol(']') and (Brackets > 0) then
    Dec(Brackets);
end;

{ Up to LastWord, or up to the end of a statement that lacks it. The 'then' of an if expression in the header
  is not the one of the statement: 'if if A then B else C then'. }
procedure TStatementParser.SkipHeader(const LastWord: string);
var
  Parens, Brackets, IfExpressions: Integer;
begin
  Parens := 0;
  Brackets := 0;
  IfExpressions := 0;
  while FPos < FEnd do
  begin
    if (Parens = 0) and (Brackets = 0) then
      if AtWord('if') then
        Inc(IfExpressions)
      else if AtWord('then') and (IfExpressions > 0) then
        Dec(IfExpressions)
      else if AtWord(LastWord) or AtSymbol(';') or AtWord('end') then
        Break;
    CountBracket(Parens, Brackets);
    Inc(FPos);
  end;
end;

{ Up to the ':' of a case label, or up to the end of a 'case' that lacks it. }
procedure TStatementParser.SkipCaseLabel;
var
  Parens, Brackets: Integer;
begin
  Parens := 0;
  Brackets := 0;
  while FPos < FEnd do
  begin
    if (Parens = 0) and (Brackets = 0) and (AtSymbol(':') or AtWord('end') or AtElse) then
      Break;
    CountBracket(Parens, Brackets);
    Inc(FPos);
  end;
end;

{ An assignment, call or condition. An anonymous routine in it belongs to it as a whole, and so does an if
  expression, whose 'else' cannot be missing: 'N := if A then 1 else 2'. }
procedure TStatementParser.SkipExpression;
var
  Parens, Brackets, Blocks, IfExpressions: Integer;
begin
  IfExpressions := 0;
  Parens := 0;
  Brackets := 0;
  Blocks := 0;
  while FPos < FEnd do
  begin
    if (Parens = 0) and (Brackets = 0) then
    begin
      if Blocks = 0 then
        if AtWord('if') then
          Inc(IfExpressions)
        else if AtWord('else') and (IfExpressions > 0) then
          Dec(IfExpressions)
        else if AtStatementEnd then
          Break;
      if AtRoutine then
      begin
        SkipRoutine;
        Continue;
      end;
      if AtWord('try') or AtWord('case') then
        Inc(Blocks)
      else if AtWord('end') and (Blocks > 0) then
        Dec(Blocks);
    end;
    CountBracket(Parens, Brackets);
    Inc(FPos);
  end;
end;

{ 'asm ... end' with the optional list of changed registers: asm ... end ['rax', 'rcx'] }
procedure TStatementParser.SkipAsm;
begin
  Inc(FPos);
  while (FPos < FEnd) and (not AtWord('end')) do
    Inc(FPos);
  Accept('end');
  if not AtSymbol('[') then
    Exit;
  while (FPos < FEnd) and (not AtSymbol(']')) do
    Inc(FPos);
  if AtSymbol(']') then
    Inc(FPos);
end;

procedure TStatementParser.SkipRoutine;
begin
  Inc(FPos);
  while (FPos < FEnd) and (not AtWord('begin')) and (not AtWord('asm')) do
    if AtNestedRoutine then
      SkipRoutine
    else if AtWord('forward') and IsSymbol(FPos + 1, ';') then
    begin
      Inc(FPos);
      Exit;
    end
    else
      Inc(FPos);
  SkipRoutineBody;
end;

function TStatementParser.AtNestedRoutine: Boolean;
begin
  Result := AtRoutine and (not IsSymbol(FPos - 1, ':')) and (not IsSymbol(FPos - 1, '=')) and
    (FTokens[FPos - 1].Text <> 'to') and (FTokens[FPos - 1].Text <> 'of');
end;

procedure TStatementParser.SkipRoutineBody;
var
  Blocks: Integer;
begin
  Blocks := 0;
  while FPos < FEnd do
  begin
    if AtRoutine then
      SkipRoutine
    else if AtWord('asm') then
      SkipAsm
    else
    begin
      if AtWord('begin') or AtWord('try') or AtWord('case') then
        Inc(Blocks)
      else if AtWord('end') then
        Dec(Blocks);
      Inc(FPos);
    end;
    if Blocks = 0 then
      Break;
  end;
end;

{ The statements up to the word that closes their block. }
procedure TStatementParser.ParseSequence;
begin
  while FPos < FEnd do
    if AtWord('end') or AtWord('until') or AtWord('except') or AtWord('finally') then
      Break
    else if AtSymbol(';') then
      Inc(FPos)
    else if AcceptElse or AcceptLabel then
      Continue
    else if AtWord('begin') then
      ParseBlock(-1, '')
    else if AtWord('asm') then
      SkipAsm
    else
      ParseSequenceStatement;
end;

procedure TStatementParser.ParseSequenceStatement;
var
  Statement, Last: Integer;
begin
  if FTokens[FPos].StartOffset <= 0 then
  begin
    ParseStatement(-1);
    Exit;
  end;
  Statement := FProbes.AddStatement(FTokens[FPos].Span);
  FProbes.Insertions.Add(FTokens[FPos].StartOffset, HitCall(FProbes.ProbeOf(Statement)) + '; ');
  Last := ParseStatement(Statement);
  FProbes.EndStatement(Statement, FTokens[Last].Span);
end;

function TStatementParser.ParseStatement(Statement: Integer): Integer;
var
  First: Integer;
begin
  First := FPos;
  if AtWord('if') then
    ParseIf(Statement)
  else if AtWord('while') or AtWord('for') or AtWord('with') then
    ParseLoop(Statement)
  else if AtWord('repeat') then
    ParseRepeat
  else if AtWord('try') then
    ParseTry
  else if AtWord('case') then
    ParseCase(Statement)
  else
    SkipExpression;
  Result := Max(First, FPos - 1);
end;

procedure TStatementParser.ParseIf(Statement: Integer);
var
  First, ThenBranch: Integer;
begin
  First := FPos;
  Inc(FPos);
  SkipHeader('then');
  if not Accept('then') then
    Exit;
  ThenBranch := FProbes.BranchCount(Statement);
  ParseSubStatement(Statement, 'then');
  if Accept('else') then
    ParseSubStatement(Statement, 'else')
  else if FProbes.BranchCount(Statement) > ThenBranch then
    FProbes.AddImplicitElse(Statement, ThenBranch, FTokens[First].Span);
end;

procedure TStatementParser.ParseLoop(Statement: Integer);
begin
  Inc(FPos);
  SkipHeader('do');
  if Accept('do') then
    ParseSubStatement(Statement, '');
end;

procedure TStatementParser.ParseRepeat;
begin
  Inc(FPos);
  ParseSequence;
  if Accept('until') then
    SkipExpression;
end;

procedure TStatementParser.ParseTry;
begin
  Inc(FPos);
  ParseSequence;
  if Accept('finally') then
    ParseSequence
  else if Accept('except') then
    ParseExceptPart;
  Accept('end');
end;

procedure TStatementParser.ParseExceptPart;
begin
  if not AtWord('on') then
  begin
    ParseSequence;
    Exit;
  end;
  while Accept('on') do
  begin
    SkipHeader('do');
    if Accept('do') then
      ParseSubStatement(-1, '');
    while AtSymbol(';') do
      Inc(FPos);
  end;
  if AcceptElse then
    ParseSequence;
end;

procedure TStatementParser.ParseCase(Statement: Integer);
begin
  Inc(FPos);
  SkipHeader('of');
  if Accept('of') then
  begin
    while (FPos < FEnd) and (not AtWord('end')) and (not AtElse) do
    begin
      if AtSymbol(';') then
      begin
        Inc(FPos);
        Continue;
      end;
      SkipCaseLabel;
      if not AtSymbol(':') then
        Break;
      Inc(FPos);
      ParseSubStatement(Statement, 'case');
    end;
    if AtElse then
      ParseCaseElse(Statement);
  end;
  Accept('end');
end;

procedure TStatementParser.ParseCaseElse(Statement: Integer);
var
  Probe: Integer;
begin
  if FTokens[FPos].EndOffset > 0 then
  begin
    Probe := FProbes.AddBranch(Statement, 'else', FTokens[FPos].Span);
    FProbes.Insertions.Add(FTokens[FPos].EndOffset, ' ' + HitCall(Probe) + ';');
  end;
  Inc(FPos);
  ParseSequence;
end;

procedure TStatementParser.ParseSubStatement(Statement: Integer; const BranchTitle: string);
var
  Probe: Integer;
begin
  AcceptLabel;
  if AtStatementEnd then
  begin
    // An empty branch such as '1: ;' or 'if A then else B': the call becomes its statement
    if (BranchTitle <> '') and (FTokens[FPos - 1].EndOffset > 0) then
    begin
      Probe := FProbes.AddBranch(Statement, BranchTitle, FTokens[FPos - 1].Span);
      FProbes.Insertions.Add(FTokens[FPos - 1].EndOffset, ' ' + HitCall(Probe));
    end;
  end
  else if AtWord('begin') then
    ParseBlock(Statement, BranchTitle)
  else if AtWord('asm') then
    SkipAsm
  else
    WrapSubStatement(Statement, BranchTitle);
end;

procedure TStatementParser.ParseBlock(Statement: Integer; const BranchTitle: string);
var
  Probe: Integer;
begin
  if (BranchTitle <> '') and (FTokens[FPos].EndOffset > 0) then
  begin
    Probe := FProbes.AddBranch(Statement, BranchTitle, FTokens[FPos].Span);
    FProbes.Insertions.Add(FTokens[FPos].EndOffset, ' ' + HitCall(Probe) + ';');
  end;
  Inc(FPos);
  ParseSequence;
  Accept('end');
end;

procedure TStatementParser.WrapSubStatement(Statement: Integer; const BranchTitle: string);
var
  First, Last, Opening, SubStatement, BranchesBefore: Integer;
begin
  First := FPos;
  BranchesBefore := FProbes.BranchCount(Statement);
  Opening := FProbes.Insertions.Reserve;
  SubStatement := FProbes.AddStatement(FTokens[First].Span);
  if BranchTitle <> '' then
    FProbes.AddStatementBranch(Statement, BranchTitle, SubStatement);

  Last := ParseStatement(SubStatement);
  FProbes.EndStatement(SubStatement, FTokens[Last].Span);

  if (FTokens[First].StartOffset > 0) and (FTokens[Last].EndOffset >= FTokens[First].StartOffset) and
     (not HasConditionalDirective(FSource, FTokens[First].StartOffset, FTokens[Last].EndOffset)) then
  begin
    FProbes.Insertions.Place(Opening, FTokens[First].StartOffset,
      'begin ' + HitCall(FProbes.ProbeOf(SubStatement)) + '; ');
    FProbes.Insertions.Add(FTokens[Last].EndOffset, ' end');
  end
  else
  begin
    // 'begin' and 'end' could land in different branches of the directive: this statement gets no probe and
    // would always count as not run. The statements inside of it keep theirs.
    FProbes.TruncateBranches(Statement, BranchesBefore);
    FProbes.RemoveStatement(SubStatement);
  end;
end;

end.
