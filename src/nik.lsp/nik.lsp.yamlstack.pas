unit nik.lsp.yamlstack;

{ The keys above a line of a YAML document, read line by line from the top by their indentation. }

interface

type
  { True when the value of Key is a list: its items may stand at the indentation of the key itself. }
  TYamlKeyHoldsList = function(const Key: string): Boolean;

  TYamlStackEntry = record
    Indent: Integer;
    KeyName: string;
    LineIndex: Integer;
  end;

  { The open mapping keys, outermost first. }
  TYamlParentStack = record
  private
    FEntries: array of TYamlStackEntry;
    FCount: Integer;
  public
    procedure Clear;
    { Closes the keys that a key at Indent ends: those at Indent or deeper. }
    procedure CloseForKey(Indent: Integer);
    { Closes the keys that a list item at Indent ends: those deeper than Indent and those at Indent whose
      value is no list. }
    procedure CloseForSeqItem(Indent: Integer; HoldsList: TYamlKeyHoldsList);
    procedure Push(Indent: Integer; const KeyName: string; LineIndex: Integer);
    { The open keys joined by dots, '' when none is open. }
    function Path: string;
    { The line of the innermost open key, -1 when none is open. }
    function ParentLine: Integer;
    property Count: Integer read FCount;
  end;

implementation

procedure TYamlParentStack.Clear;
begin
  FEntries := nil;
  FCount := 0;
end;

procedure TYamlParentStack.CloseForKey(Indent: Integer);
begin
  while (FCount > 0) and (FEntries[FCount - 1].Indent >= Indent) do
    Dec(FCount);
end;

procedure TYamlParentStack.CloseForSeqItem(Indent: Integer; HoldsList: TYamlKeyHoldsList);
begin
  while (FCount > 0) and
        ((FEntries[FCount - 1].Indent > Indent) or
         ((FEntries[FCount - 1].Indent = Indent) and not HoldsList(FEntries[FCount - 1].KeyName))) do
    Dec(FCount);
end;

procedure TYamlParentStack.Push(Indent: Integer; const KeyName: string; LineIndex: Integer);
begin
  if FCount >= Length(FEntries) then
    SetLength(FEntries, FCount + 8);
  FEntries[FCount].Indent := Indent;
  FEntries[FCount].KeyName := KeyName;
  FEntries[FCount].LineIndex := LineIndex;
  Inc(FCount);
end;

function TYamlParentStack.Path: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to FCount - 1 do
  begin
    if I > 0 then
      Result := Result + '.';
    Result := Result + FEntries[I].KeyName;
  end;
end;

function TYamlParentStack.ParentLine: Integer;
begin
  if FCount > 0 then
    Result := FEntries[FCount - 1].LineIndex
  else
    Result := -1;
end;

end.
