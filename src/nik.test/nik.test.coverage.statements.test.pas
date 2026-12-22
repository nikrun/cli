unit nik.test.coverage.statements.test;

interface

uses
  SysUtils, fpcunit, testregistry, nik.test.coverage.probes, nik.test.coverage.statements;

type
  { The parser on tokens split at spaces, without CodeTools: the cases CodeTools does not hand on, and code
    that is not complete. What it does with whole units is in nik.test.coverage.instrument.test. }
  TStatementParserTests = class(TTestCase)
  private
    { The instrumented Source. Tokens stand between spaces; one that starts with '~' comes from an include
      file. }
    function Parse(const Source: string; HasLabels: Boolean = False): string;
  published
    procedure TestSequence;
    procedure TestBlocksOfAnonymousRoutines;
    procedure TestDeclarationsOfAnonymousRoutines;
    procedure TestIfExpressions;
    procedure TestLabelsOnlyWhereDeclared;
    procedure TestBracketsInHeadersAndLabels;
    procedure TestTokensOfIncludeFiles;
    procedure TestIncompleteStatements;
    procedure TestStatementsOutsideOfTheRangeStay;
    procedure TestConditionalDirectives;
  end;

implementation

uses
  nik.types;

function SplitTokens(const Source: string): TSourceTokenArray;
var
  I, First: Integer;
  Token: TSourceToken;
begin
  Result := nil;
  I := 1;
  while I <= Length(Source) do
  begin
    if Source[I] = ' ' then
    begin
      Inc(I);
      Continue;
    end;
    First := I;
    while (I <= Length(Source)) and (Source[I] <> ' ') do
      Inc(I);
    Token := Default(TSourceToken);
    Token.Text := LowerCase(Copy(Source, First, I - First));
    if Token.Text[1] = '~' then
      Delete(Token.Text, 1, 1)
    else
    begin
      Token.StartOffset := First;
      Token.EndOffset := I;
    end;
    Token.IsWord := IsPascalIdentStart(Token.Text[1]);
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Token;
  end;
end;

function TStatementParserTests.Parse(const Source: string; HasLabels: Boolean): string;
var
  Probes: TCoverageProbes;
  Parser: TStatementParser;
  Tokens: TSourceTokenArray;
begin
  Tokens := SplitTokens(Source);
  Parser := nil;
  Probes := TCoverageProbes.Create(1);
  try
    Parser := TStatementParser.Create(Probes, Source, Tokens, HasLabels);
    Parser.Parse(0, Length(Tokens));
    Result := StringReplace(Probes.Insertions.ApplyTo(Source), 'NikCovHit', '#', [rfReplaceAll]);
  finally
    Parser.Free;
    Probes.Free;
  end;
end;

procedure TStatementParserTests.TestSequence;
begin
  AssertEquals('', Parse(''));
  AssertEquals('; ;', Parse('; ;'));
  AssertEquals('#(1); A ; #(2); B', Parse('A ; B'));
  AssertEquals('begin #(1); A ; begin #(2); B end end ; #(3); C', Parse('begin A ; begin B end end ; C'));
end;

procedure TStatementParserTests.TestBlocksOfAnonymousRoutines;
begin
  AssertEquals('#(1); F := procedure begin A ; case B of 1 : C end ; try D finally E end end ; #(2); G',
    Parse('F := procedure begin A ; case B of 1 : C end ; try D finally E end end ; G'));
  AssertEquals('#(1); Run ( procedure begin A ; B end , [ C ] ) ; #(2); D',
    Parse('Run ( procedure begin A ; B end , [ C ] ) ; D'));
  AssertEquals('#(1); F := procedure asm nop end ; #(2); G', Parse('F := procedure asm nop end ; G'));
end;

{ Everything up to the 'end' of the body belongs to the statement around the routine. }
procedure TStatementParserTests.TestDeclarationsOfAnonymousRoutines;

  procedure Check(const Routine: string);
  begin
    AssertEquals(Routine, '#(1); F := ' + Routine + ' ; #(2); G', Parse('F := ' + Routine + ' ; G'));
    AssertEquals('in a branch: ' + Routine, '#(1); if A then begin #(2); F := ' + Routine + ' end else begin #(3); G end',
      Parse('if A then F := ' + Routine + ' else G'));
  end;

begin
  Check('procedure var A : T ; B : T ; begin C ; end');
  Check('procedure const A = 1 ; type B = record case T of 1 : ( C : T ) ; end ; begin D end');
  Check('procedure stdcall ; var A : T ; asm nop ; end');
  Check('function : T var A : procedure ; B : function : T ; begin C end');
  Check('procedure type A = procedure ( B : T ) ; C = reference to procedure ; D = array of procedure ; begin E end');
  Check('procedure procedure A ; begin B ; end ; begin A ; end');
  Check('procedure var A : T ; procedure B ; procedure C ; begin D end ; begin C end ; begin B ; end');
  Check('procedure procedure A ; forward ; procedure B ; begin A end ; procedure A ; begin C end ; begin B end');
  Check('procedure var Forward : T ; begin A end');
  Check('procedure begin A := procedure var B : record C : T ; end ; begin D end ; E end');
  Check('procedure begin A := case B of 1 : C ; else D end ; repeat try E finally F end until G end');
  AssertEquals('no body', '#(1); F := procedure var A : T ;', Parse('F := procedure var A : T ;'));
  AssertEquals('no end', '#(1); F := procedure begin A ;', Parse('F := procedure begin A ;'));
end;

{ An 'if' inside of an expression belongs to it with its 'else'; the next 'else' is that of the statement. }
procedure TStatementParserTests.TestIfExpressions;
begin
  AssertEquals('#(1); N := if A then 1 else 2 ; #(2); B', Parse('N := if A then 1 else 2 ; B'));
  AssertEquals('#(1); N := if A then if B then 1 else 2 else 3 ; #(2); C',
    Parse('N := if A then if B then 1 else 2 else 3 ; C'));
  AssertEquals('#(1); N := if A then 1 else if B then 2 else 3 ; #(2); C',
    Parse('N := if A then 1 else if B then 2 else 3 ; C'));
  AssertEquals('in a branch', '#(1); if A then begin #(2); N := if B then 1 else 2 end else begin #(3); C end',
    Parse('if A then N := if B then 1 else 2 else C'));
  AssertEquals('in a condition', '#(1); if if A then B else C then begin #(2); D end else begin #(3); E end',
    Parse('if if A then B else C then D else E'));
  AssertEquals('in the condition of a loop', '#(1); repeat #(2); A until if B then C else D ; #(3); E',
    Parse('repeat A until if B then C else D ; E'));
  AssertEquals('in brackets', '#(1); Run ( if A then 1 else 2 ) ; #(2); B', Parse('Run ( if A then 1 else 2 ) ; B'));
  AssertEquals('around a case expression', '#(1); N := if A then case B of 1 : 2 else 3 end else 4 ; #(2); C',
    Parse('N := if A then case B of 1 : 2 else 3 end else 4 ; C'));
  AssertEquals('before the else of a case', '#(1); case A of 1 : begin #(2); N := if B then 1 else 2 end ; else #(3); #(4); C end',
    Parse('case A of 1 : N := if B then 1 else 2 ; else C end'));
end;

procedure TStatementParserTests.TestLabelsOnlyWhereDeclared;
begin
  AssertEquals('L : #(1); A ; #(2); if B then M : begin #(3); C end',
    Parse('L : A ; if B then M : C', True));
  AssertEquals('#(1); L : A', Parse('L : A'));
end;

procedure TStatementParserTests.TestBracketsInHeadersAndLabels;
begin
  AssertEquals('#(1); while F ( do ; ) and G [ do ] do begin #(2); A end',
    Parse('while F ( do ; ) and G [ do ] do A'));
  AssertEquals('#(1); case A of F ( : ) , [ : ] : begin #(2); B end end',
    Parse('case A of F ( : ) , [ : ] : B end'));
  AssertEquals('a closing bracket alone does not count', '#(1); A ) ] ; #(2); B', Parse('A ) ] ; B'));
end;

{ The parser follows statements of an include file, so that the ones behind it keep their probes. }
procedure TStatementParserTests.TestTokensOfIncludeFiles;
begin
  AssertEquals('~A ~; #(1); B', Parse('~A ~; B'));
  AssertEquals('~if ~A ~then ~begin #(1); B ~end ~else ~; #(2); C', Parse('~if ~A ~then ~begin B ~end ~else ~; C'));
  AssertEquals('~case ~A ~of ~1 ~: ~; ~else ~B ~end ~; #(1); C', Parse('~case ~A ~of ~1 ~: ~; ~else ~B ~end ~; C'));
  AssertEquals('#(1); if A then ~B ; #(3); C', Parse('if A then ~B ; C'));
end;

{ Code in the middle of an edit, or that CodeTools has cut off, must neither hang nor raise. }
procedure TStatementParserTests.TestIncompleteStatements;
begin
  AssertEquals('#(1); if', Parse('if'));
  AssertEquals('#(1); if A ; #(2); B', Parse('if A ; B'));
  AssertEquals('#(1); if A then #(2)', Parse('if A then'));
  AssertEquals('#(1); while A', Parse('while A'));
  AssertEquals('#(1); while A do', Parse('while A do'));
  AssertEquals('#(1); repeat #(2); A', Parse('repeat A'));
  AssertEquals('#(1); try #(2); A except on E', Parse('try A except on E'));
  AssertEquals('#(1); case A', Parse('case A'));
  AssertEquals('#(1); case A of 1 , 2', Parse('case A of 1 , 2'));
  AssertEquals('#(1); case A of 1 end ; #(2); B', Parse('case A of 1 end ; B'));
  AssertEquals('asm nop', Parse('asm nop'));
  AssertEquals('asm nop end [ rax', Parse('asm nop end [ rax'));
  AssertEquals('begin', Parse('begin'));
  AssertEquals('else #(1); A', Parse('else A'));
  AssertEquals('#(1); A end B', Parse('A end B'));
end;

procedure TStatementParserTests.TestStatementsOutsideOfTheRangeStay;
const
  Source = 'begin A ; B end';
var
  Probes: TCoverageProbes;
  Parser: TStatementParser;
begin
  Parser := nil;
  Probes := TCoverageProbes.Create(0);
  try
    Parser := TStatementParser.Create(Probes, Source, SplitTokens(Source), False);
    Parser.Parse(1, 2);
    AssertEquals('begin NikCovHit(0); A ; B end', Probes.Insertions.ApplyTo(Source));
    AssertEquals(1, Length(Probes.Statements));
  finally
    Parser.Free;
    Probes.Free;
  end;
end;

procedure TStatementParserTests.TestConditionalDirectives;

  procedure Check(Expected: Boolean; const Source: string);
  begin
    AssertEquals(Source, Expected, HasConditionalDirective(Source, 1, Length(Source) + 1));
  end;

begin
  Check(True, 'A {$IFDEF X} B');
  Check(True, 'A {$if X} B');
  Check(True, '{$ELSEIF X}');
  Check(True, '{$ENDIF}');
  Check(True, '(*$ifndef X*)');
  Check(True, '{$R+}{$ENDIF}');
  Check(False, 'A {$R+} B');
  Check(False, 'A { $IFDEF X} B');
  Check(False, 'A (* IFDEF *) {$}');
  Check(False, '');
  AssertFalse('behind the range', HasConditionalDirective('A {$IFDEF X}', 1, 3));
  AssertFalse('in front of the range', HasConditionalDirective('{$IFDEF X} A', 11, 13));
  AssertFalse('a range past the end', HasConditionalDirective('A', 1, 9));
end;

initialization
  RegisterTest(TStatementParserTests);
end.
