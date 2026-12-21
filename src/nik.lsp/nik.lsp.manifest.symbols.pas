unit nik.lsp.manifest.symbols;

{ The outline of nik.yaml: its keys with their values. }

interface

uses
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

function BuildManifestDocumentSymbols(Source: TLspDocument): TLspDocumentSymbolArray;

implementation

uses
  SysUtils, nik.yaml.lexer, nik.lsp.manifest.document;

procedure DescribeValue(const Line: TManifestLine; out Detail: string; out Kind: TLspSymbolKind);
var
  Scalar: TYamlScalar;
begin
  Kind := lskProperty;
  if Line.HasFlowValue then
  begin
    Detail := Line.Tokens.Value.TextIn(Line.Text);
    if Detail[1] = '[' then
      Kind := lskArray;
    Exit;
  end;
  Scalar := DecodeYamlScalar(Line.Text, Line.Tokens.Value);
  Detail := Scalar.Text;
  if (Scalar.Quoting = yqNone) and (SameText(Detail, 'true') or SameText(Detail, 'false')) then
    Kind := lskBoolean;
end;

{ The kind of a key whose value is on the lines below it. }
function ContainerKind(const Line: TManifestLine): TLspSymbolKind;
begin
  if (Line.ParentLine < 0) and MatchesAny(Line.KeyName, ['program', 'library', 'package']) then
    Result := lskPackage
  else if IsListKey(Line.KeyName) then
    Result := lskArray
  else
    Result := lskNamespace;
end;

function BuildManifestDocumentSymbols(Source: TLspDocument): TLspDocumentSymbolArray;
var
  Doc: TManifestDocument;
  Line: TManifestLine;
  Symbol: TLspDocumentSymbol;
  SymbolOfLine: array of Integer;
  I, Parent, Count: Integer;
begin
  Result := nil;
  Doc := TManifestDocument.Create(Source, '');
  try
    SymbolOfLine := nil;
    SetLength(SymbolOfLine, Doc.LineCount);
    SetLength(Result, Doc.LineCount);
    Count := 0;
    for I := 0 to Doc.LineCount - 1 do
    begin
      Line := Doc[I];
      if not Line.IsEntry then
        Continue;
      Symbol := Default(TLspDocumentSymbol);
      Symbol.Name := Line.KeyName;
      if Line.Tokens.Value.IsEmpty then
        Symbol.Kind := ContainerKind(Line)
      else
        DescribeValue(Line, Symbol.Detail, Symbol.Kind);
      Symbol.SelectionRange := Line.RangeOf(Line.Tokens.Key);
      Symbol.Range := Line.RangeOf(Line.Tokens.Content);
      Symbol.ParentIndex := -1;
      if Line.ParentLine >= 0 then
        Symbol.ParentIndex := SymbolOfLine[Line.ParentLine];
      SymbolOfLine[I] := Count;
      Result[Count] := Symbol;
      Inc(Count);
      // A key reaches to the end of the last one below it
      Parent := Symbol.ParentIndex;
      while Parent >= 0 do
      begin
        Result[Parent].Range.EndPos := Symbol.Range.EndPos;
        Parent := Result[Parent].ParentIndex;
      end;
    end;
    SetLength(Result, Count);
  finally
    Doc.Free;
  end;
end;

end.
