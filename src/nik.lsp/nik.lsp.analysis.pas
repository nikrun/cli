unit nik.lsp.analysis;

{ One Pascal document as the semantic tokens and the inlay hints read it: its code buffer and source, the
  document its positions are counted in, the code tool that parsed it and its inactive conditional code. }

interface

uses
  CodeToolManager, CodeCache, CodeTree,
  nik.lsp.index, nik.lsp.intervals,
  nik.protocol.rpc.lsp.documents;

type
  TPascalDocumentAnalysis = class
  private
    FUri: string;
    FFilePath: string;
    FBuffer: TCodeBuffer;
    FSource: string;
    FDocument: TLspDocument;
    FOwnsDocument: Boolean;
    FTool: TCodeTool;
    FInactiveSpans: TByteIntervalArray;
    FNestedComments: Boolean;
  public
    { Reads the document at FilePath (else at Uri) as the code tools have it; False when they have no text
      for it (and nothing is read). Doc, the document open in the editor, counts the positions when its text
      is that of the buffer; the inactive code is that of the workspace with ExtraDefines and ExtraUndefines
      on top. The code tool is nil when the code tools cannot parse the document. Called once. }
    function Load(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string; Doc: TLspDocument;
      const ExtraDefines, ExtraUndefines: array of string): Boolean;
    { A loaded analysis of the document, nil when Load finds no text for it. }
    class function Open(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string; Doc: TLspDocument;
      const ExtraDefines, ExtraUndefines: array of string): TPascalDocumentAnalysis;
    destructor Destroy; override;
    { The byte index in Source of a caret of the code tools, 0 when it lies in another file or outside. }
    function CaretToByteIndex(const Caret: TCodeXYPosition): Integer;
    { The bytes of Node in Source; EndByte is past the end of Source when the node ends in another file or
      has no end. False when the node does not start in this document. }
    function CleanNodeByteSpan(Node: TCodeTreeNode; out StartByte, EndByte: Integer): Boolean;
    { True when the tool parsed the document into a tree. }
    function HasTree: Boolean;
    property Uri: string read FUri;
    { The expanded path of the document. }
    property FilePath: string read FFilePath;
    property Buffer: TCodeBuffer read FBuffer;
    property Source: string read FSource;
    property Document: TLspDocument read FDocument;
    property Tool: TCodeTool read FTool;
    { Sorted by start. }
    property InactiveSpans: TByteIntervalArray read FInactiveSpans;
    { Whether comments nest in the mode of the document (True when there is no tool). }
    property NestedComments: Boolean read FNestedComments;
  end;

implementation

uses
  SysUtils,
  nik.paths, nik.protocol.rpc.lsp.types, nik.protocol.rpc.uri, nik.protocol.rpc.utf16;

function TPascalDocumentAnalysis.Load(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string;
  Doc: TLspDocument; const ExtraDefines, ExtraUndefines: array of string): Boolean;
var
  ExpPath: string;
  Buf: TCodeBuffer;
  InactiveRanges: TLspRangeArray;
  I, StartByte, EndByte: Integer;
begin
  Result := False;
  if (SymbolIndex = nil) or (FBuffer <> nil) then
    Exit;
  SymbolIndex.EnsureCodeToolsReady;
  if Trim(FilePath) <> '' then
    ExpPath := ExpandFileName(NormalizeNativeSeparators(FilePath))
  else
    ExpPath := ExpandFileName(NormalizeNativeSeparators(UriToFilePath(Uri)));
  if ExpPath = '' then
    Exit;

  Buf := CodeToolBoss.FindFile(ExpPath);
  if ((Buf = nil) or Buf.IsDeleted) and FileExists(ExpPath) then
    Buf := CodeToolBoss.LoadFile(ExpPath, False, False);
  if (Buf = nil) or Buf.IsDeleted or (Buf.Source = '') then
    Exit;

  FUri := Uri;
  FFilePath := ExpPath;
  FBuffer := Buf;
  FSource := Buf.Source;
  FNestedComments := True;
  if (Doc <> nil) and (Doc.Text = FSource) then
    FDocument := Doc
  else
  begin
    FDocument := TLspDocument.Create(Uri, 'objectpascal', 0, FSource);
    FOwnsDocument := True;
  end;

  if SymbolIndex.CollectInactiveRegions(Uri, FilePath, ExtraDefines, ExtraUndefines, InactiveRanges) then
  begin
    SetLength(FInactiveSpans, Length(InactiveRanges));
    for I := 0 to High(InactiveRanges) do
    begin
      StartByte := FDocument.PositionToByteIndex(InactiveRanges[I].StartPos);
      EndByte := FDocument.PositionToByteIndex(InactiveRanges[I].EndPos);
      if EndByte < StartByte then
        EndByte := StartByte;
      FInactiveSpans[I].StartByte := StartByte;
      FInactiveSpans[I].EndByte := EndByte;
    end;
    SortIntervals(FInactiveSpans);
  end;

  CodeToolBoss.Explore(Buf, FTool, False, False);
  if (FTool <> nil) and (FTool.Scanner <> nil) then
    FNestedComments := FTool.Scanner.NestedComments;
  Result := True;
end;

class function TPascalDocumentAnalysis.Open(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string;
  Doc: TLspDocument; const ExtraDefines, ExtraUndefines: array of string): TPascalDocumentAnalysis;
begin
  Result := TPascalDocumentAnalysis.Create;
  try
    if not Result.Load(SymbolIndex, Uri, FilePath, Doc, ExtraDefines, ExtraUndefines) then
      FreeAndNil(Result);
  except
    Result.Free;
    raise;
  end;
end;

destructor TPascalDocumentAnalysis.Destroy;
begin
  if FOwnsDocument then
    FDocument.Free;
  inherited Destroy;
end;

function TPascalDocumentAnalysis.HasTree: Boolean;
begin
  Result := (FTool <> nil) and (FTool.Tree <> nil) and (FTool.Tree.Root <> nil);
end;

function TPascalDocumentAnalysis.CaretToByteIndex(const Caret: TCodeXYPosition): Integer;
var
  Utf16Col: Integer;
begin
  if (Caret.Code <> FBuffer) or (Caret.Y < 1) or (Caret.Y - 1 >= FDocument.LineCount) then
    Exit(0);
  Utf16Col := ByteIndexToUtf16Col(FDocument.GetLineText(Caret.Y - 1), Caret.X);
  Result := FDocument.PositionToByteIndex(TLspPosition.Create(Caret.Y - 1, Utf16Col));
end;

function TPascalDocumentAnalysis.CleanNodeByteSpan(Node: TCodeTreeNode; out StartByte,
  EndByte: Integer): Boolean;
var
  StartCaret, EndCaret: TCodeXYPosition;
begin
  StartByte := 0;
  EndByte := 0;
  if (Node = nil) or (FTool = nil) or (not FTool.CleanPosToCaret(Node.StartPos, StartCaret)) then
    Exit(False);
  if StartCaret.Code <> FBuffer then
    Exit(False);
  StartByte := CaretToByteIndex(StartCaret);
  if StartByte < 1 then
    Exit(False);

  if (Node.EndPos > Node.StartPos) and FTool.CleanPosToCaret(Node.EndPos, EndCaret) and
     (EndCaret.Code = FBuffer) then
  begin
    EndByte := CaretToByteIndex(EndCaret);
    if EndByte <= StartByte then
      EndByte := Length(FSource) + 1;
  end
  else
    EndByte := Length(FSource) + 1;
  Result := True;
end;

end.
