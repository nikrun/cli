unit nik.lsp.lexer;

{ The few lexical rules the language server scans source text with outside the code tools:
  where a comment or a string literal starts and where it ends. Comments end where the compiler
  ends them (FindCommentEnd of the code tools, nesting with NestedComments). }

interface

{ True if a line comment, a brace comment or a parenthesis-star comment starts at Pos; a second
  character past Limit does not count. }
function IsCommentStart(const Source: string; Pos, Limit: Integer): Boolean;

{ True if a comment or a string literal starts at Pos. }
function IsCommentOrStringStart(const Source: string; Pos, Limit: Integer): Boolean;

{ Position after the string literal whose opening quote is at Pos. A doubled quote belongs to the
  literal. An unterminated literal ends at the line break or after Limit. }
function StringLiteralEnd(const Source: string; Pos, Limit: Integer): Integer;

{ Position after the comment or string literal that starts at Pos. }
function CommentOrStringEnd(const Source: string; Pos, Limit: Integer;
  NestedComments: Boolean): Integer;

implementation

uses
  BasicCodeTools;

function IsCommentStart(const Source: string; Pos, Limit: Integer): Boolean;
begin
  case Source[Pos] of
    '{': Result := True;
    '/': Result := (Pos < Limit) and (Source[Pos + 1] = '/');
    '(': Result := (Pos < Limit) and (Source[Pos + 1] = '*');
  else
    Result := False;
  end;
end;

function IsCommentOrStringStart(const Source: string; Pos, Limit: Integer): Boolean;
begin
  Result := (Source[Pos] = '''') or IsCommentStart(Source, Pos, Limit);
end;

function StringLiteralEnd(const Source: string; Pos, Limit: Integer): Integer;
begin
  Result := Pos + 1;
  while Result <= Limit do
  begin
    if Source[Result] = '''' then
    begin
      if (Result < Limit) and (Source[Result + 1] = '''') then
        Inc(Result, 2)
      else
        Exit(Result + 1);
    end
    else if Source[Result] in [#10, #13] then
      Exit
    else
      Inc(Result);
  end;
end;

function CommentOrStringEnd(const Source: string; Pos, Limit: Integer;
  NestedComments: Boolean): Integer;
begin
  if Source[Pos] = '''' then
    Result := StringLiteralEnd(Source, Pos, Limit)
  else
    Result := FindCommentEnd(Source, Pos, NestedComments);
end;

end.
