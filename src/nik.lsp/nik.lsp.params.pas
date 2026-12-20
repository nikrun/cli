unit nik.lsp.params;

{ Reads a parameter list from its text, as the code tools give it in a procedure head or a code
  context: the groups between top-level semicolons and, per group, its names, pass mode, type and
  whether a default value follows. Signature help shows one entry per group, parameter name hints
  need one entry per name; both read the text here. }

interface

uses
  SysUtils;

type
  TParameterGroup = record
    Names: TStringArray;
    PassMode: string; // '', 'var', 'out', 'const' or 'constref'
    TypeText: string;
    HasDefault: Boolean;
  end;

{ Position of the first Target outside strings, parentheses, brackets and angle brackets; 0 if
  there is none. }
function TopLevelCharPos(const Text: string; Target: Char): Integer;

{ The groups of a parameter list such as 'const A, B: Integer; var C: string = '';''', trimmed,
  without empty ones. }
function SplitParameterGroups(const Text: string): TStringArray;

{ Names, pass mode, type and default of one group. A group of '...' or '..' has no names. }
function ParseParameterGroup(const GroupText: string): TParameterGroup;

{ Index of the group that the argument with the 0-based ArgIndex belongs to: a group takes one
  argument per name. An argument past the last name yields Length(Groups), which is no group. }
function ParameterGroupOfArgument(const Groups: TStringArray; ArgIndex: Integer): Integer;

implementation

uses
  nik.types;

function TopLevelCharPos(const Text: string; Target: Char): Integer;
var
  I, Len, ParenDepth, BracketDepth, AngleDepth: Integer;
  InStr: Boolean;
begin
  Len := Length(Text);
  ParenDepth := 0;
  BracketDepth := 0;
  AngleDepth := 0;
  InStr := False;

  I := 1;
  while I <= Len do
  begin
    if InStr then
    begin
      if Text[I] = '''' then
      begin
        if (I < Len) and (Text[I + 1] = '''') then
          Inc(I)
        else
          InStr := False;
      end;
      Inc(I);
      Continue;
    end;

    if (Text[I] = Target) and (ParenDepth = 0) and (BracketDepth = 0) and (AngleDepth = 0) then
      Exit(I);

    case Text[I] of
      '''': InStr := True;
      '(': Inc(ParenDepth);
      ')': if ParenDepth > 0 then Dec(ParenDepth);
      '[': Inc(BracketDepth);
      ']': if BracketDepth > 0 then Dec(BracketDepth);
      '<': Inc(AngleDepth);
      '>': if AngleDepth > 0 then Dec(AngleDepth);
    else
      // any other character
    end;
    Inc(I);
  end;
  Result := 0;
end;

procedure AppendGroup(var Groups: TStringArray; const Piece: string);
var
  Group: string;
begin
  Group := Trim(Piece);
  if Group = '' then
    Exit;
  SetLength(Groups, Length(Groups) + 1);
  Groups[High(Groups)] := Group;
end;

function SplitParameterGroups(const Text: string): TStringArray;
var
  Rest: string;
  SemiPos: Integer;
begin
  Result := nil;
  Rest := Text;
  SemiPos := TopLevelCharPos(Rest, ';');
  while SemiPos > 0 do
  begin
    AppendGroup(Result, Copy(Rest, 1, SemiPos - 1));
    Delete(Rest, 1, SemiPos);
    SemiPos := TopLevelCharPos(Rest, ';');
  end;
  AppendGroup(Result, Rest);
end;

procedure StripPassMode(var Text: string; out PassMode: string);
var
  I, Len: Integer;
  WordLower: string;
begin
  PassMode := '';
  Text := Trim(Text);
  Len := Length(Text);
  I := 1;
  while (I <= Len) and IsPascalIdentChar(Text[I]) do
    Inc(I);
  if (I <= Len) and IsSpaceOrTab(Text[I]) then
  begin
    WordLower := LowerCase(Copy(Text, 1, I - 1));
    if (WordLower = 'var') or (WordLower = 'out') or
       (WordLower = 'const') or (WordLower = 'constref') then
    begin
      PassMode := WordLower;
      Text := Trim(Copy(Text, I + 1, MaxInt));
    end;
  end;
end;

function ParseParameterGroup(const GroupText: string): TParameterGroup;
var
  Work, NamesPart, Name: string;
  ColonIdx, EqIdx: Integer;
  NameItems: TStringArray;
  I: Integer;
begin
  Result := Default(TParameterGroup);
  Work := Trim(GroupText);
  if (Work = '') or (Pos('..', Work) = 1) then
    Exit;

  StripPassMode(Work, Result.PassMode);
  if Work = '' then
    Exit;

  ColonIdx := TopLevelCharPos(Work, ':');
  if ColonIdx > 0 then
  begin
    NamesPart := Trim(Copy(Work, 1, ColonIdx - 1));
    Result.TypeText := Trim(Copy(Work, ColonIdx + 1, MaxInt));
    EqIdx := TopLevelCharPos(Result.TypeText, '=');
    if EqIdx > 0 then
    begin
      Result.HasDefault := True;
      Result.TypeText := Trim(Copy(Result.TypeText, 1, EqIdx - 1));
    end;
  end
  else
  begin
    NamesPart := Work;
    EqIdx := TopLevelCharPos(NamesPart, '=');
    if EqIdx > 0 then
    begin
      Result.HasDefault := True;
      NamesPart := Trim(Copy(NamesPart, 1, EqIdx - 1));
    end;
  end;

  NameItems := NamesPart.Split([',']);
  for I := 0 to High(NameItems) do
  begin
    Name := Trim(NameItems[I]);
    if (Length(Name) > 1) and (Name[1] = '&') then
      Delete(Name, 1, 1);
    if Name = '' then
      Continue;
    SetLength(Result.Names, Length(Result.Names) + 1);
    Result.Names[High(Result.Names)] := Name;
  end;
end;

function ParameterGroupOfArgument(const Groups: TStringArray; ArgIndex: Integer): Integer;
var
  I, Names: Integer;
begin
  for I := 0 to High(Groups) do
  begin
    Names := Length(ParseParameterGroup(Groups[I]).Names);
    if Names < 1 then
      Names := 1;
    if ArgIndex < Names then
      Exit(I);
    Dec(ArgIndex, Names);
  end;
  Result := Length(Groups);
end;

end.
