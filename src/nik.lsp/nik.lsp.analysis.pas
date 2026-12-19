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
    FFilePath: string;
    FBuffer: TCodeBuffer;
    FSource: string;
    FDocument: TLspDocument;
    FOwnsDocument: Boolean;
    FTool: TCodeTool;
    FInactiveSpans: TByteIntervalArray;
    FNestedComments: Boolean;
    constructor CreateLoaded(const FilePath: string; Buffer: TCodeBuffer; Document: TLspDocument;
      OwnsDocument: Boolean);
  public
    { The document at FilePath (else at Uri) as the code tools have it, nil when they have no text for it.
      Doc, the document open in the editor, counts the positions when its text is that of the buffer; the
      inactive code is that of the workspace with ExtraDefines and ExtraUndefines on top. The code tool is
      nil when the code tools cannot parse the document. }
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

constructor TPascalDocumentAnalysis.CreateLoaded(const FilePath: string; Buffer: TCodeBuffer;
  Document: TLspDocument; OwnsDocument: Boolean);
begin
  inherited Create;
  FFilePath := FilePath;
  FBuffer := Buffer;
  FSource := Buffer.Source;
  FDocument := Document;
  FOwnsDocument := OwnsDocument;
  FNestedComments := True;
end;

class function TPascalDocumentAnalysis.Open(SymbolIndex: TNikSymbolIndex; const Uri, FilePath: string;
  Doc: TLspDocument; const ExtraDefines, ExtraUndefines: array of string): TPascalDocumentAnalysis;
var
  ExpPath: string;
  Buf: TCodeBuffer;
  InactiveRanges: TLspRangeArray;
  I, StartByte, EndByte: Integer;
begin
  Result := nil;
  if SymbolIndex = nil then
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

  if (Doc <> nil) and (Doc.Text = Buf.Source) then
    Result := CreateLoaded(ExpPath, Buf, Doc, False)
  else
    Result := CreateLoaded(ExpPath, Buf, TLspDocument.Create(Uri, 'objectpascal', 0, Buf.Source), True);
  try
    if SymbolIndex.CollectInactiveRegions(Uri, FilePath, ExtraDefines, ExtraUndefines, InactiveRanges) then
    begin
      SetLength(Result.FInactiveSpans, Length(InactiveRanges));
      for I := 0 to High(InactiveRanges) do
      begin
        StartByte := Result.FDocument.PositionToByteIndex(InactiveRanges[I].StartPos);
        EndByte := Result.FDocument.PositionToByteIndex(InactiveRanges[I].EndPos);
        if EndByte < StartByte then
          EndByte := StartByte;
        Result.FInactiveSpans[I].StartByte := StartByte;
        Result.FInactiveSpans[I].EndByte := EndByte;
      end;
      SortIntervals(Result.FInactiveSpans);
    end;

    CodeToolBoss.Explore(Buf, Result.FTool, False, False);
    if (Result.FTool <> nil) and (Result.FTool.Scanner <> nil) then
      Result.FNestedComments := Result.FTool.Scanner.NestedComments;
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
