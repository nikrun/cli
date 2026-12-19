unit nik.lsp.inactive;

{ The code a document does not compile under its conditional directives ($IFDEF and the like), as ranges for
  the editor to grey out and for semantic tokens and inlay hints to skip. }

interface

uses
  CodeCache, LinkScanner,
  nik.protocol.rpc.lsp.types;

{ The inactive code of Buf as Scanner (the scanner of its code tool) sees it with ExtraDefines and
  ExtraUndefines on top of the defines of the workspace; the defines of the scanner stay as they were. Each
  range covers the code between two directives, without the directives themselves. False when the scanner
  fails. }
function ScanInactiveRegions(Buf: TCodeBuffer; Scanner: TLinkScanner;
  const ExtraDefines, ExtraUndefines: array of string; out Ranges: TLspRangeArray): Boolean;

implementation

uses
  SysUtils, BasicCodeTools, ExprEval, SourceLog,
  nik.protocol.rpc.utf16;

type
  { Wraps CodeTools' scanner init-values callback to overlay test-specific defines/undefines
    on top of the workspace's resolved TExpressionEvaluator without mutating DefineTree. }
  TExtraDefinesInitProvider = class
  private
    FBaseHandler: TOnGetInitValues;
    FEval: TExpressionEvaluator;
    FDefines: TStringArray;
    FUndefines: TStringArray;
  public
    constructor Create(BaseHandler: TOnGetInitValues;
      const Defines, Undefines: array of string);
    destructor Destroy; override;
    function GetInitValues(Scanner: TLinkScanner; Code: TSourceLog;
      out ChangeStep: Integer): TExpressionEvaluator;
  end;

  TMergedCondDirective = record
    SrcPos: Integer;
    Kind: TLSDirectiveKind;
    IsActive: Boolean;
  end;

  TCondFrame = record
    ParentActive: Boolean;
    BranchActive: Boolean;
    InactiveStartAfterDir: Integer;
  end;

constructor TExtraDefinesInitProvider.Create(BaseHandler: TOnGetInitValues;
  const Defines, Undefines: array of string);
var
  I: Integer;
begin
  inherited Create;
  FBaseHandler := BaseHandler;
  FEval := TExpressionEvaluator.Create;
  SetLength(FDefines, Length(Defines));
  for I := 0 to High(Defines) do
    FDefines[I] := Defines[I];
  SetLength(FUndefines, Length(Undefines));
  for I := 0 to High(Undefines) do
    FUndefines[I] := Undefines[I];
end;

destructor TExtraDefinesInitProvider.Destroy;
begin
  FEval.Free;
  inherited Destroy;
end;

function TExtraDefinesInitProvider.GetInitValues(Scanner: TLinkScanner; Code: TSourceLog;
  out ChangeStep: Integer): TExpressionEvaluator;
var
  Base: TExpressionEvaluator;
  BaseStep, I, EqPos: Integer;
  Entry, DefName, DefVal: string;
begin
  BaseStep := 0;
  Base := nil;
  if Assigned(FBaseHandler) then
    Base := FBaseHandler(Scanner, Code, BaseStep);

  FEval.Clear;
  if Base <> nil then
    FEval.Assign(Base);

  for I := 0 to High(FDefines) do
  begin
    Entry := Trim(FDefines[I]);
    if Entry = '' then
      Continue;
    EqPos := Pos('=', Entry);
    if EqPos > 1 then
    begin
      DefName := Trim(Copy(Entry, 1, EqPos - 1));
      DefVal := Copy(Entry, EqPos + 1, MaxInt);
    end
    else
    begin
      DefName := Entry;
      DefVal := '1';
    end;
    if DefName <> '' then
      FEval.Variables[DefName] := DefVal;
  end;

  for I := 0 to High(FUndefines) do
  begin
    DefName := Trim(FUndefines[I]);
    if DefName <> '' then
      FEval.Undefine(DefName);
  end;

  ChangeStep := BaseStep xor $5A5A5A5A;
  Result := FEval;
end;

function TrimInactiveSpanToLspRange(Buf: TCodeBuffer; StartAfterDir, ClosingDirSrcPos: Integer;
  out OutRange: TLspRange): Boolean;
var
  Source, StartLineStr, EndLineStr: string;
  SrcLen, S, E, Scan: Integer;
  StartY, StartX, EndY, EndX: Integer;
  StartCol, EndCol: Integer;
begin
  OutRange := Default(TLspRange);
  if Buf = nil then
    Exit(False);

  Source := Buf.Source;
  SrcLen := Length(Source);
  S := StartAfterDir;
  if S < 1 then
    S := 1;

  // Multi-line blocks start cleanly at column 0 of the line following the directive;
  // inline blocks start immediately after the closing brace of the directive.
  Scan := S;
  while (Scan <= SrcLen) and (Source[Scan] in [' ', #9]) do
    Inc(Scan);
  if (Scan <= SrcLen) and (Source[Scan] in [#13, #10]) then
  begin
    if (Source[Scan] = #13) and (Scan + 1 <= SrcLen) and (Source[Scan + 1] = #10) then
      Inc(Scan, 2)
    else
      Inc(Scan);
    S := Scan;
  end;

  E := ClosingDirSrcPos;
  if E > SrcLen + 1 then
    E := SrcLen + 1;

  // Multi-line blocks end at the end of the last inactive line so the closing directive line stays undimmed.
  Scan := E - 1;
  while (Scan >= 1) and (Source[Scan] in [' ', #9]) do
    Dec(Scan);
  if (Scan >= 1) and (Source[Scan] in [#10, #13]) then
  begin
    if (Source[Scan] = #10) and (Scan > 1) and (Source[Scan - 1] = #13) then
      E := Scan - 1
    else
      E := Scan;
  end;

  if (S < 1) or (E > SrcLen + 1) or (S >= E) then
    Exit(False);

  Buf.AbsoluteToLineCol(S, StartY, StartX);
  Buf.AbsoluteToLineCol(E, EndY, EndX);
  if (StartY < 1) or (EndY < 1) or (StartY - 1 >= Buf.LineCount) or (EndY - 1 >= Buf.LineCount) then
    Exit(False);

  StartLineStr := Buf.GetLine(StartY - 1, False);
  EndLineStr := Buf.GetLine(EndY - 1, False);
  StartCol := ByteIndexToUtf16Col(StartLineStr, StartX);
  EndCol := ByteIndexToUtf16Col(EndLineStr, EndX);

  OutRange := TLspRange.Create(
    TLspPosition.Create(StartY - 1, StartCol),
    TLspPosition.Create(EndY - 1, EndCol)
  );
  Result := True;
end;

function ExtractInactiveRegionsFromScanner(Buf: TCodeBuffer; Scanner: TLinkScanner): TLspRangeArray;
var
  Merged: array of TMergedCondDirective;
  MergedCount, I, Depth, OutCount: Integer;
  Dir: PLSDirective;
  Stack: array of TCondFrame;
  FramePtr: ^TCondFrame;
  Source: string;
  Nested, ParentAct: Boolean;
  Candidate: TLspRange;

  procedure EmitSpan(StartAfterDir, ClosingDirSrcPos: Integer);
  begin
    if TrimInactiveSpanToLspRange(Buf, StartAfterDir, ClosingDirSrcPos, Candidate) then
    begin
      SetLength(Result, OutCount + 1);
      Result[OutCount] := Candidate;
      Inc(OutCount);
    end;
  end;

begin
  Result := nil;
  if (Buf = nil) or (Scanner = nil) or (Scanner.DirectiveCount <= 0) then
    Exit;

  // DirectivesSorted is ordered by (Code, SrcPos); merge repeated entries (multi-included .inc files)
  // so a branch is active if at least one inclusion executed it.
  Merged := nil;
  MergedCount := 0;
  for I := 0 to Scanner.DirectiveCount - 1 do
  begin
    Dir := Scanner.DirectivesSorted[I];
    if (Dir = nil) or (TCodeBuffer(Dir^.Code) <> Buf) then
      Continue;
    if not (Dir^.Kind in (lsdkAllIf + lsdkAllElse + lsdkAllEnd)) then
      Continue;

    if (MergedCount > 0) and (Merged[MergedCount - 1].SrcPos = Dir^.SrcPos) then
    begin
      if Dir^.State = lsdsActive then
        Merged[MergedCount - 1].IsActive := True;
    end
    else
    begin
      SetLength(Merged, MergedCount + 1);
      Merged[MergedCount].SrcPos := Dir^.SrcPos;
      Merged[MergedCount].Kind := Dir^.Kind;
      Merged[MergedCount].IsActive := (Dir^.State = lsdsActive);
      Inc(MergedCount);
    end;
  end;

  if MergedCount = 0 then
    Exit;

  Source := Buf.Source;
  Nested := Scanner.NestedComments;
  Stack := nil;
  Depth := 0;
  OutCount := 0;

  for I := 0 to MergedCount - 1 do
  begin
    if Merged[I].Kind in lsdkAllIf then
    begin
      ParentAct := (Depth = 0) or Stack[Depth - 1].BranchActive;
      if Depth >= Length(Stack) then
        SetLength(Stack, Depth + 8);
      Stack[Depth].ParentActive := ParentAct;
      Stack[Depth].BranchActive := ParentAct and Merged[I].IsActive;
      if ParentAct and (not Merged[I].IsActive) then
        Stack[Depth].InactiveStartAfterDir := FindCommentEnd(Source, Merged[I].SrcPos, Nested)
      else
        Stack[Depth].InactiveStartAfterDir := 0;
      Inc(Depth);
    end
    else if Merged[I].Kind in lsdkAllElse then
    begin
      if Depth = 0 then
        Continue;
      FramePtr := @Stack[Depth - 1];
      if FramePtr^.ParentActive then
      begin
        if FramePtr^.InactiveStartAfterDir > 0 then
        begin
          EmitSpan(FramePtr^.InactiveStartAfterDir, Merged[I].SrcPos);
          FramePtr^.InactiveStartAfterDir := 0;
        end;
        FramePtr^.BranchActive := Merged[I].IsActive;
        if not Merged[I].IsActive then
          FramePtr^.InactiveStartAfterDir := FindCommentEnd(Source, Merged[I].SrcPos, Nested);
      end;
    end
    else if Merged[I].Kind in lsdkAllEnd then
    begin
      if Depth = 0 then
        Continue;
      FramePtr := @Stack[Depth - 1];
      if FramePtr^.InactiveStartAfterDir > 0 then
        EmitSpan(FramePtr^.InactiveStartAfterDir, Merged[I].SrcPos);
      Dec(Depth);
    end;
  end;
end;

function ScanInactiveRegions(Buf: TCodeBuffer; Scanner: TLinkScanner;
  const ExtraDefines, ExtraUndefines: array of string; out Ranges: TLspRangeArray): Boolean;
var
  OldIgnoreMissing, HasExtra: Boolean;
  OldInitHandler: TOnGetInitValues;
  Provider: TExtraDefinesInitProvider;
begin
  Ranges := nil;
  Result := False;
  OldIgnoreMissing := Scanner.IgnoreMissingIncludeFiles;
  OldInitHandler := Scanner.OnGetInitValues;
  HasExtra := (Length(ExtraDefines) > 0) or (Length(ExtraUndefines) > 0);
  Provider := nil;

  try
    Scanner.IgnoreMissingIncludeFiles := True;
    if not Scanner.StoreDirectives then
      Scanner.DemandStoreDirectives;

    if HasExtra then
    begin
      Provider := TExtraDefinesInitProvider.Create(OldInitHandler, ExtraDefines, ExtraUndefines);
      Scanner.OnGetInitValues := @Provider.GetInitValues;
      Scanner.Clear;
      Scanner.ScannedRange := lsrNone;
    end;

    try
      // CheckFilesOnDisk must be False so unsaved open editor buffers in TCodeBuffer are never reverted.
      Scanner.Scan(lsrEnd, False);
    except
      on E: Exception do
        Exit(False);
    end;

    Ranges := ExtractInactiveRegionsFromScanner(Buf, Scanner);
    Result := True;
  finally
    Scanner.IgnoreMissingIncludeFiles := OldIgnoreMissing;
    if HasExtra then
    begin
      Scanner.OnGetInitValues := OldInitHandler;
      Scanner.Clear;
      Scanner.ScannedRange := lsrNone;
      Provider.Free;
    end;
  end;
end;

end.
