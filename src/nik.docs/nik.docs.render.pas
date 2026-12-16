unit nik.docs.render;

{ Template-method renderer hierarchy (TDocRenderer -> TMarkdownDocRenderer /
  TPlainTextDocRenderer) and configuration options for Free Pascal FPDoc docs. }

interface

uses
  SysUtils, Classes, nik.types, nik.docs.model, nik.docs.store;

type
  TDocRenderOptions = record
    IncludeShort: Boolean;
    IncludeDescr: Boolean;
    IncludeParams: Boolean;
    IncludeErrors: Boolean;
    SkipEmptyErrors: Boolean;
    IncludeSeeAlso: Boolean;
    IncludeExamples: Boolean;
    MaxExampleLines: Integer;
    MaxDescrChars: Integer;
    CurrentUnit: string;
    Store: TNikDocsStore;
    class function Defaults: TDocRenderOptions; static;
    class function ForLspHover(DocsStore: TNikDocsStore;
      const UnitNameStr: string;
      IncludeParamDocs: Boolean = True): TDocRenderOptions; static;
    class function ForUnitHover(DocsStore: TNikDocsStore;
      const UnitNameStr: string): TDocRenderOptions; static;
    class function ForCompletion(DocsStore: TNikDocsStore;
      const UnitNameStr: string): TDocRenderOptions; static;
    class function ForSignatureHelp(DocsStore: TNikDocsStore;
      const UnitNameStr: string): TDocRenderOptions; static;
    class function ForInspect(DocsStore: TNikDocsStore;
      const UnitNameStr: string;
      IncludeParamDocs: Boolean = True): TDocRenderOptions; static;
  end;

  TDocTableRowArray = array of TStringArray;

  { Abstract template-method renderer driving FPDoc AST traversal and symbol
    section orchestration. Subclasses only supply target formatting hooks. }
  TDocRenderer = class
  private
    function RenderPlainNode(Node: TDocNode; const Opts: TDocRenderOptions;
      Depth: Integer): string;
    function RenderNodeInternal(Node: TDocNode; const Opts: TDocRenderOptions;
      Depth: Integer): string;
    function RenderFirstAvailable(Primary, Secondary: TDocNode;
      const Opts: TDocRenderOptions): string;
  protected
    function RenderChildren(Node: TDocNode; const Opts: TDocRenderOptions;
      Depth: Integer): string;
    function FormatText(const TextValue: string): string; virtual;
    function FormatLineBreak: string; virtual;
    function FormatParagraph(const Content: string): string; virtual;
    function FormatCodeBlock(const DedentedCode: string): string; virtual; abstract;
    function FormatRemark(const Content: string): string; virtual; abstract;
    function FormatBold(const Content: string): string; virtual;
    function FormatItalic(const Content: string): string; virtual;
    function FormatInlineCode(const CodeText: string): string; virtual;
    function FormatLink(const LabelText: string): string; virtual;
    function FormatUrl(const TargetUrl, LabelText: string): string; virtual; abstract;
    function FormatPrintShortFallback(const LabelText: string): string; virtual;
    function FormatList(Ordered: Boolean; const Items: TStringArray): string; virtual;
    function FormatDefList(const Terms, Descs: TStringArray): string; virtual; abstract;
    function FormatTable(const CaptionText: string; const HeaderCells: TStringArray;
      const BodyRows: TDocTableRowArray): string; virtual; abstract;
    function FormatSection(const Heading, Body: string;
      InlineHeading: Boolean): string; virtual; abstract;
    function FormatParamItem(const ParamName, Body: string): string; virtual; abstract;
    function FormatParamsSection(const Items: TStringArray): string; virtual; abstract;
    function FormatSeeAlsoSection(const Labels: TStringArray): string; virtual; abstract;
    function NormalizeOutput(const TextValue: string): string; virtual;
  public
    function RenderNode(Node: TDocNode; const Opts: TDocRenderOptions): string;
    function RenderSymbol(const Doc: TResolvedSymbolDoc;
      const Opts: TDocRenderOptions): string;
  end;

  { Renders FPDoc documentation to GitHub-flavored Markdown (LSP hover / VS Code). }
  TMarkdownDocRenderer = class(TDocRenderer)
  protected
    function FormatText(const TextValue: string): string; override;
    function FormatLineBreak: string; override;
    function FormatCodeBlock(const DedentedCode: string): string; override;
    function FormatRemark(const Content: string): string; override;
    function FormatBold(const Content: string): string; override;
    function FormatItalic(const Content: string): string; override;
    function FormatInlineCode(const CodeText: string): string; override;
    function FormatLink(const LabelText: string): string; override;
    function FormatUrl(const TargetUrl, LabelText: string): string; override;
    function FormatDefList(const Terms, Descs: TStringArray): string; override;
    function FormatTable(const CaptionText: string; const HeaderCells: TStringArray;
      const BodyRows: TDocTableRowArray): string; override;
    function FormatSection(const Heading, Body: string;
      InlineHeading: Boolean): string; override;
    function FormatParamItem(const ParamName, Body: string): string; override;
    function FormatParamsSection(const Items: TStringArray): string; override;
    function FormatSeeAlsoSection(const Labels: TStringArray): string; override;
  end;

  { Renders FPDoc documentation to clean plain text (CLI / summaries). }
  TPlainTextDocRenderer = class(TDocRenderer)
  protected
    function FormatCodeBlock(const DedentedCode: string): string; override;
    function FormatRemark(const Content: string): string; override;
    function FormatUrl(const TargetUrl, LabelText: string): string; override;
    function FormatDefList(const Terms, Descs: TStringArray): string; override;
    function FormatTable(const CaptionText: string; const HeaderCells: TStringArray;
      const BodyRows: TDocTableRowArray): string; override;
    function FormatSection(const Heading, Body: string;
      InlineHeading: Boolean): string; override;
    function FormatParamItem(const ParamName, Body: string): string; override;
    function FormatParamsSection(const Items: TStringArray): string; override;
    function FormatSeeAlsoSection(const Labels: TStringArray): string; override;
  end;

function RenderDocNodeMarkdown(Node: TDocNode; const Opts: TDocRenderOptions): string;
function RenderSymbolDocMarkdown(const Doc: TResolvedSymbolDoc;
  const Opts: TDocRenderOptions): string;

function RenderDocNodePlainText(Node: TDocNode; const Opts: TDocRenderOptions): string;
function RenderSymbolDocPlainText(const Doc: TResolvedSymbolDoc;
  const Opts: TDocRenderOptions): string;

implementation

const
  MAX_PRINTSHORT_DEPTH = 2;

{ Text formatting utilities }

function CollapseBlankLines(const TextValue: string): string;
var
  I, Len, NewlineCount: Integer;
  Ch: Char;
begin
  Result := '';
  Len := Length(TextValue);
  NewlineCount := 0;
  for I := 1 to Len do
  begin
    Ch := TextValue[I];
    if Ch = #10 then
    begin
      Inc(NewlineCount);
      if NewlineCount <= 2 then
        Result := Result + Ch;
    end
    else
    begin
      NewlineCount := 0;
      Result := Result + Ch;
    end;
  end;
  Result := Trim(Result);
end;

function TruncateUtf8Bytes(const TextValue: string; MaxBytes: Integer): string;
var
  Cut: Integer;
begin
  if (MaxBytes <= 0) or (Length(TextValue) <= MaxBytes) then
    Exit(TextValue);
  Cut := MaxBytes;
  while (Cut > 0) and ((Ord(TextValue[Cut + 1]) and $C0) = $80) do
    Dec(Cut);
  if Cut <= 0 then
    Exit('...');
  Result := TrimRight(Copy(TextValue, 1, Cut)) + '...';
end;

function IsEmptyErrorsPlaceholder(const PlainErrors: string): Boolean;
var
  T: string;
begin
  T := Trim(PlainErrors);
  Result := (T = '') or SameText(T, 'None') or SameText(T, 'None.');
end;

function EscapeMarkdownTagAngles(const TextValue: string): string;
var
  I, Len: Integer;
  NextCh: Char;
begin
  Len := Length(TextValue);
  if Len = 0 then
    Exit('');
  Result := '';
  for I := 1 to Len do
  begin
    if (TextValue[I] = '<') and (I < Len) then
    begin
      NextCh := TextValue[I + 1];
      if IsAsciiLetter(NextCh) or (NextCh = '/') then
      begin
        Result := Result + '\<';
        Continue;
      end;
    end;
    Result := Result + TextValue[I];
  end;
end;

function EscapeMarkdownTableCell(const TextValue: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(TextValue) do
  begin
    if TextValue[I] = '|' then
      Result := Result + '\|'
    else if (TextValue[I] = #10) or (TextValue[I] = #13) then
      Result := Result + ' '
    else
      Result := Result + TextValue[I];
  end;
  Result := Trim(Result);
end;

function WrapInlineBackticks(const CodeText: string): string;
var
  Trimmed, Fence: string;
  FenceLen, I, Run: Integer;
begin
  Trimmed := Trim(CodeText);
  if Trimmed = '' then
    Exit('');
  FenceLen := 1;
  Run := 0;
  for I := 1 to Length(Trimmed) do
  begin
    if Trimmed[I] = '`' then
    begin
      Inc(Run);
      if Run >= FenceLen then
        FenceLen := Run + 1;
    end
    else
      Run := 0;
  end;
  Fence := StringOfChar('`', FenceLen);
  if (FenceLen > 1) or (Trimmed[1] = '`') or (Trimmed[Length(Trimmed)] = '`') then
    Result := Fence + ' ' + Trimmed + ' ' + Fence
  else
    Result := Fence + Trimmed + Fence;
end;

{ TDocRenderOptions }

class function TDocRenderOptions.Defaults: TDocRenderOptions;
begin
  Result := Default(TDocRenderOptions);
  Result.IncludeShort := True;
  Result.IncludeDescr := True;
  Result.IncludeParams := True;
  Result.IncludeErrors := True;
  Result.SkipEmptyErrors := True;
  Result.IncludeSeeAlso := True;
  Result.IncludeExamples := False;
  Result.MaxExampleLines := 25;
  Result.MaxDescrChars := 0;
  Result.CurrentUnit := '';
  Result.Store := nil;
end;

class function TDocRenderOptions.ForLspHover(DocsStore: TNikDocsStore;
  const UnitNameStr: string; IncludeParamDocs: Boolean): TDocRenderOptions;
begin
  Result := Defaults;
  Result.Store := DocsStore;
  Result.CurrentUnit := UnitNameStr;
  Result.IncludeParams := IncludeParamDocs;
  Result.IncludeExamples := True;
  Result.MaxExampleLines := 25;
end;

class function TDocRenderOptions.ForUnitHover(DocsStore: TNikDocsStore;
  const UnitNameStr: string): TDocRenderOptions;
begin
  Result := Defaults;
  Result.Store := DocsStore;
  Result.CurrentUnit := UnitNameStr;
  Result.IncludeExamples := False;
end;

class function TDocRenderOptions.ForCompletion(DocsStore: TNikDocsStore;
  const UnitNameStr: string): TDocRenderOptions;
begin
  Result := Defaults;
  Result.Store := DocsStore;
  Result.CurrentUnit := UnitNameStr;
  Result.IncludeDescr := False;
  Result.IncludeParams := False;
  Result.IncludeErrors := False;
  Result.IncludeSeeAlso := False;
  Result.IncludeExamples := False;
end;

class function TDocRenderOptions.ForSignatureHelp(DocsStore: TNikDocsStore;
  const UnitNameStr: string): TDocRenderOptions;
begin
  Result := ForCompletion(DocsStore, UnitNameStr);
end;

class function TDocRenderOptions.ForInspect(DocsStore: TNikDocsStore;
  const UnitNameStr: string; IncludeParamDocs: Boolean): TDocRenderOptions;
begin
  Result := Defaults;
  Result.Store := DocsStore;
  Result.CurrentUnit := UnitNameStr;
  Result.IncludeParams := IncludeParamDocs;
  Result.IncludeExamples := False;
end;

{ TDocRenderer }

function TDocRenderer.FormatText(const TextValue: string): string;
begin
  Result := TextValue;
end;

function TDocRenderer.FormatLineBreak: string;
begin
  Result := #10;
end;

function TDocRenderer.FormatParagraph(const Content: string): string;
var
  Cleaned: string;
begin
  Cleaned := NormalizeOutput(Content);
  if Cleaned <> '' then
    Result := #10#10 + Cleaned + #10#10
  else
    Result := '';
end;

function TDocRenderer.FormatBold(const Content: string): string;
begin
  Result := Trim(Content);
end;

function TDocRenderer.FormatItalic(const Content: string): string;
begin
  Result := Trim(Content);
end;

function TDocRenderer.FormatInlineCode(const CodeText: string): string;
begin
  Result := Trim(CodeText);
end;

function TDocRenderer.FormatLink(const LabelText: string): string;
begin
  Result := FormatInlineCode(LabelText);
end;

function TDocRenderer.FormatPrintShortFallback(const LabelText: string): string;
begin
  Result := FormatLink(LabelText);
end;

function TDocRenderer.FormatList(Ordered: Boolean; const Items: TStringArray): string;
var
  I: Integer;
  Prefix: string;
begin
  Result := '';
  for I := 0 to High(Items) do
  begin
    if Trim(Items[I]) = '' then
      Continue;
    if Ordered then
      Prefix := IntToStr(I + 1) + '. '
    else
      Prefix := '- ';
    Result := Result + Prefix + Items[I] + #10;
  end;
  if Result <> '' then
    Result := #10#10 + Result + #10;
end;

function TDocRenderer.NormalizeOutput(const TextValue: string): string;
begin
  Result := CollapseBlankLines(TextValue);
end;

function TDocRenderer.RenderChildren(Node: TDocNode; const Opts: TDocRenderOptions;
  Depth: Integer): string;
var
  I: Integer;
begin
  Result := '';
  if Node = nil then
    Exit;
  for I := 0 to Node.ChildCount - 1 do
    Result := Result + RenderNodeInternal(Node.ChildAt(I), Opts, Depth);
end;

{$push}{$warn 6018 off}
function TDocRenderer.RenderPlainNode(Node: TDocNode; const Opts: TDocRenderOptions;
  Depth: Integer): string;
var
  I, NumIdx: Integer;
  ChildOut, LabelText, Prefix, LineBuf: string;
  SL: TStringList;
  ShortNode: TDocNode;
begin
  Result := '';
  if Node = nil then
    Exit;

  case Node.Kind of
    dnkText:
      Result := Node.Text;
    dnkLineBreak:
      Result := #10;
    dnkFragment, dnkBold, dnkItalic, dnkInlineCode:
      begin
        for I := 0 to Node.ChildCount - 1 do
          Result := Result + RenderPlainNode(Node.ChildAt(I), Opts, Depth);
      end;
    dnkParagraph, dnkRemark, dnkTableCaption:
      begin
        for I := 0 to Node.ChildCount - 1 do
          Result := Result + RenderPlainNode(Node.ChildAt(I), Opts, Depth);
        Result := Trim(Result);
        if Result <> '' then
          Result := #10#10 + Result + #10#10;
      end;
    dnkCodeBlock:
      begin
        for I := 0 to Node.ChildCount - 1 do
          Result := Result + RenderPlainNode(Node.ChildAt(I), Opts, Depth);
        Result := DedentTextLines(Result);
        if Result <> '' then
          Result := #10#10 + Result + #10#10;
      end;
    dnkLink:
      begin
        ChildOut := '';
        for I := 0 to Node.ChildCount - 1 do
          ChildOut := ChildOut + RenderPlainNode(Node.ChildAt(I), Opts, Depth);
        Result := TDocLink.Create(Node.Target, ChildOut).DisplayLabel(Opts.CurrentUnit);
      end;
    dnkUrl:
      begin
        ChildOut := '';
        for I := 0 to Node.ChildCount - 1 do
          ChildOut := ChildOut + RenderPlainNode(Node.ChildAt(I), Opts, Depth);
        LabelText := Trim(ChildOut);
        if LabelText <> '' then
          Result := LabelText + ' (' + Node.Target + ')'
        else
          Result := Node.Target;
      end;
    dnkPrintShort:
      begin
        if (Opts.Store <> nil) and (Depth < MAX_PRINTSHORT_DEPTH) then
        begin
          ShortNode := Opts.Store.ResolveShortNode(Opts.CurrentUnit, Node.Target);
          if ShortNode <> nil then
            Exit(Trim(RenderPlainNode(ShortNode, Opts, Depth + 1)));
        end;
        Result := TDocLink.Create(Node.Target).DisplayLabel(Opts.CurrentUnit);
      end;
    dnkBulletList, dnkOrderedList:
      begin
        NumIdx := 0;
        for I := 0 to Node.ChildCount - 1 do
        begin
          if Node.ChildAt(I).Kind = dnkListItem then
          begin
            Inc(NumIdx);
            if Node.Kind = dnkOrderedList then
              Prefix := IntToStr(NumIdx) + '. '
            else
              Prefix := '- ';
            ChildOut := Trim(RenderPlainNode(Node.ChildAt(I), Opts, Depth));
            if ChildOut <> '' then
              Result := Result + Prefix + ChildOut + #10;
          end;
        end;
        if Result <> '' then
          Result := #10#10 + Result + #10;
      end;
    dnkListItem, dnkDefTerm, dnkDefDesc, dnkTableCell:
      begin
        for I := 0 to Node.ChildCount - 1 do
          Result := Result + RenderPlainNode(Node.ChildAt(I), Opts, Depth);
        Result := Trim(Result);
      end;
    dnkDefList:
      begin
        I := 0;
        while I < Node.ChildCount do
        begin
          if Node.ChildAt(I).Kind = dnkDefTerm then
          begin
            ChildOut := Trim(RenderPlainNode(Node.ChildAt(I), Opts, Depth));
            LabelText := '';
            if (I + 1 < Node.ChildCount) and (Node.ChildAt(I + 1).Kind = dnkDefDesc) then
            begin
              LabelText := Trim(RenderPlainNode(Node.ChildAt(I + 1), Opts, Depth));
              Inc(I);
            end;
            if LabelText <> '' then
              Result := Result + '- ' + ChildOut + ': ' + LabelText + #10
            else if ChildOut <> '' then
              Result := Result + '- ' + ChildOut + #10;
          end
          else if Node.ChildAt(I).Kind = dnkDefDesc then
          begin
            LabelText := Trim(RenderPlainNode(Node.ChildAt(I), Opts, Depth));
            if LabelText <> '' then
              Result := Result + '  ' + LabelText + #10;
          end;
          Inc(I);
        end;
        if Result <> '' then
          Result := #10#10 + Result + #10;
      end;
    dnkTable:
      begin
        SL := TStringList.Create;
        try
          for I := 0 to Node.ChildCount - 1 do
          begin
            ChildOut := Trim(RenderPlainNode(Node.ChildAt(I), Opts, Depth));
            if ChildOut <> '' then
              SL.Add(ChildOut);
          end;
          if SL.Count > 0 then
          begin
            LineBuf := '';
            for I := 0 to SL.Count - 1 do
            begin
              if I > 0 then
                LineBuf := LineBuf + #10;
              LineBuf := LineBuf + SL[I];
            end;
            Result := #10#10 + LineBuf + #10#10;
          end;
        finally
          SL.Free;
        end;
      end;
    dnkTableHeader, dnkTableRow:
      begin
        LineBuf := '';
        for I := 0 to Node.ChildCount - 1 do
        begin
          ChildOut := Trim(RenderPlainNode(Node.ChildAt(I), Opts, Depth));
          if LineBuf <> '' then
            LineBuf := LineBuf + ' | ';
          LineBuf := LineBuf + ChildOut;
        end;
        Result := Trim(LineBuf);
      end;
  else
    raise ENikError.CreateFmt('Unhandled TDocNodeKind ordinal %d', [Ord(Node.Kind)]);
  end;
end;
{$pop}

{$push}{$warn 6018 off}
function TDocRenderer.RenderNodeInternal(Node: TDocNode; const Opts: TDocRenderOptions;
  Depth: Integer): string;
var
  I, K, RowCount: Integer;
  ChildOut, LabelText, CaptionText: string;
  ShortNode, ChildNode: TDocNode;
  Items, Terms, Descs, HeaderCells, RowCells: TStringArray;
  BodyRows: TDocTableRowArray;
begin
  Result := '';
  if Node = nil then
    Exit;

  case Node.Kind of
    dnkText:
      Result := FormatText(Node.Text);
    dnkLineBreak:
      Result := FormatLineBreak;
    dnkFragment:
      Result := RenderChildren(Node, Opts, Depth);
    dnkParagraph:
      Result := FormatParagraph(RenderChildren(Node, Opts, Depth));
    dnkCodeBlock:
      begin
        ChildOut := '';
        for I := 0 to Node.ChildCount - 1 do
          ChildOut := ChildOut + RenderPlainNode(Node.ChildAt(I), Opts, Depth);
        Result := FormatCodeBlock(DedentTextLines(ChildOut));
      end;
    dnkRemark:
      Result := FormatRemark(NormalizeOutput(RenderChildren(Node, Opts, Depth)));
    dnkBold:
      Result := FormatBold(RenderChildren(Node, Opts, Depth));
    dnkItalic:
      Result := FormatItalic(RenderChildren(Node, Opts, Depth));
    dnkInlineCode:
      begin
        ChildOut := '';
        for I := 0 to Node.ChildCount - 1 do
          ChildOut := ChildOut + RenderPlainNode(Node.ChildAt(I), Opts, Depth);
        Result := FormatInlineCode(ChildOut);
      end;
    dnkLink:
      begin
        ChildOut := '';
        for I := 0 to Node.ChildCount - 1 do
          ChildOut := ChildOut + RenderPlainNode(Node.ChildAt(I), Opts, Depth);
        LabelText := TDocLink.Create(Node.Target, ChildOut).DisplayLabel(Opts.CurrentUnit);
        Result := FormatLink(LabelText);
      end;
    dnkUrl:
      begin
        ChildOut := '';
        for I := 0 to Node.ChildCount - 1 do
          ChildOut := ChildOut + RenderPlainNode(Node.ChildAt(I), Opts, Depth);
        Result := FormatUrl(Node.Target, Trim(ChildOut));
      end;
    dnkPrintShort:
      begin
        if (Opts.Store <> nil) and (Depth < MAX_PRINTSHORT_DEPTH) then
        begin
          ShortNode := Opts.Store.ResolveShortNode(Opts.CurrentUnit, Node.Target);
          if ShortNode <> nil then
            Exit(NormalizeOutput(RenderNodeInternal(ShortNode, Opts, Depth + 1)));
        end;
        Result := FormatPrintShortFallback(
          TDocLink.Create(Node.Target).DisplayLabel(Opts.CurrentUnit));
      end;
    dnkBulletList, dnkOrderedList:
      begin
        Items := nil;
        for I := 0 to Node.ChildCount - 1 do
        begin
          if Node.ChildAt(I).Kind = dnkListItem then
          begin
            ChildOut := NormalizeOutput(RenderNodeInternal(Node.ChildAt(I), Opts, Depth));
            if ChildOut <> '' then
              AppendString(Items, ChildOut);
          end;
        end;
        Result := FormatList(Node.Kind = dnkOrderedList, Items);
      end;
    dnkListItem, dnkDefTerm, dnkDefDesc, dnkTableCaption, dnkTableCell:
      Result := NormalizeOutput(RenderChildren(Node, Opts, Depth));
    dnkDefList:
      begin
        Terms := nil;
        Descs := nil;
        I := 0;
        while I < Node.ChildCount do
        begin
          if Node.ChildAt(I).Kind = dnkDefTerm then
          begin
            ChildOut := NormalizeOutput(RenderNodeInternal(Node.ChildAt(I), Opts, Depth));
            LabelText := '';
            if (I + 1 < Node.ChildCount) and (Node.ChildAt(I + 1).Kind = dnkDefDesc) then
            begin
              LabelText := NormalizeOutput(RenderNodeInternal(Node.ChildAt(I + 1), Opts, Depth));
              Inc(I);
            end;
            if (ChildOut <> '') or (LabelText <> '') then
            begin
              AppendString(Terms, ChildOut);
              AppendString(Descs, LabelText);
            end;
          end
          else if Node.ChildAt(I).Kind = dnkDefDesc then
          begin
            LabelText := NormalizeOutput(RenderNodeInternal(Node.ChildAt(I), Opts, Depth));
            if LabelText <> '' then
            begin
              AppendString(Terms, '');
              AppendString(Descs, LabelText);
            end;
          end;
          Inc(I);
        end;
        Result := FormatDefList(Terms, Descs);
      end;
    dnkTable:
      begin
        HeaderCells := nil;
        BodyRows := nil;
        CaptionText := '';
        for I := 0 to Node.ChildCount - 1 do
        begin
          ChildNode := Node.ChildAt(I);
          if ChildNode.Kind = dnkTableCaption then
            CaptionText := NormalizeOutput(RenderNodeInternal(ChildNode, Opts, Depth))
          else if ChildNode.Kind in [dnkTableHeader, dnkTableRow] then
          begin
            RowCells := nil;
            for K := 0 to ChildNode.ChildCount - 1 do
              if ChildNode.ChildAt(K).Kind = dnkTableCell then
                AppendString(RowCells,
                  NormalizeOutput(RenderNodeInternal(ChildNode.ChildAt(K), Opts, Depth)));
            if ChildNode.Kind = dnkTableHeader then
            begin
              if Length(HeaderCells) = 0 then
                HeaderCells := RowCells;
            end
            else
            begin
              RowCount := Length(BodyRows);
              SetLength(BodyRows, RowCount + 1);
              BodyRows[RowCount] := RowCells;
            end;
          end;
        end;
        Result := FormatTable(CaptionText, HeaderCells, BodyRows);
      end;
    dnkTableHeader, dnkTableRow:
      begin
        RowCells := nil;
        for I := 0 to Node.ChildCount - 1 do
          if Node.ChildAt(I).Kind = dnkTableCell then
            AppendString(RowCells,
              NormalizeOutput(RenderNodeInternal(Node.ChildAt(I), Opts, Depth)));
        Result := FormatTable('', RowCells, nil);
      end;
  else
    raise ENikError.CreateFmt('Unhandled TDocNodeKind ordinal %d', [Ord(Node.Kind)]);
  end;
end;
{$pop}

function TDocRenderer.RenderFirstAvailable(Primary, Secondary: TDocNode;
  const Opts: TDocRenderOptions): string;
begin
  Result := RenderNode(Primary, Opts);
  if Result = '' then
    Result := RenderNode(Secondary, Opts);
end;

function TDocRenderer.RenderNode(Node: TDocNode; const Opts: TDocRenderOptions): string;
begin
  Result := NormalizeOutput(RenderNodeInternal(Node, Opts, 0));
end;

function TDocRenderer.RenderSymbol(const Doc: TResolvedSymbolDoc;
  const Opts: TDocRenderOptions): string;
var
  EffOpts: TDocRenderOptions;
  Parts, ParamItems, SeeAlsoLabels: TStringArray;
  ShortOut, DescrOut, ReturnOut, ErrorsPlain, ErrorsOut: string;
  ParamItemBody, HeadingText, DedentedEx, LabelText: string;
  I: Integer;

  procedure AddPart(const Part: string);
  begin
    if Trim(Part) <> '' then
      AppendString(Parts, Trim(Part));
  end;

begin
  Result := '';
  if (not Doc.Found) or (Doc.ActiveEntry = nil) then
    Exit;

  EffOpts := Opts;
  if EffOpts.CurrentUnit = '' then
    EffOpts.CurrentUnit := Doc.EffectiveUnit;
  Parts := nil;

  ShortOut := '';
  if EffOpts.IncludeShort then
  begin
    ShortOut := RenderNode(Doc.ShortNode, EffOpts);
    AddPart(ShortOut);
  end;

  if EffOpts.IncludeDescr then
  begin
    DescrOut := RenderNode(Doc.DescrNode, EffOpts);
    if (DescrOut <> '') and (DescrOut <> ShortOut) then
    begin
      if (EffOpts.MaxDescrChars > 0) and (Length(DescrOut) > EffOpts.MaxDescrChars) then
        DescrOut := TruncateUtf8Bytes(DescrOut, EffOpts.MaxDescrChars);
      AddPart(DescrOut);
    end;
  end;

  if EffOpts.IncludeParams and (not Doc.IsModuleDoc) then
  begin
    if Doc.HasParams then
    begin
      ParamItems := nil;
      for I := 0 to High(Doc.Params) do
      begin
        ParamItemBody := RenderFirstAvailable(
          Doc.Params[I].PrimaryDocNode, nil, EffOpts);
        AppendString(ParamItems, FormatParamItem(Doc.Params[I].Name, ParamItemBody));
      end;
      AddPart(FormatParamsSection(ParamItems));
    end;

    if Doc.ResultDoc <> nil then
    begin
      ReturnOut := RenderFirstAvailable(
        Doc.ResultDoc.Short, Doc.ResultDoc.Descr, EffOpts);
      if ReturnOut <> '' then
        AddPart(FormatSection('Returns', ReturnOut, True));
    end;
  end;

  if EffOpts.IncludeErrors and (Doc.ErrorsNode <> nil) then
  begin
    ErrorsPlain := CollapseBlankLines(RenderPlainNode(Doc.ErrorsNode, EffOpts, 0));
    if not (EffOpts.SkipEmptyErrors and IsEmptyErrorsPlaceholder(ErrorsPlain)) then
    begin
      ErrorsOut := RenderNode(Doc.ErrorsNode, EffOpts);
      if ErrorsOut <> '' then
        AddPart(FormatSection('Errors', ErrorsOut, False));
    end;
  end;

  if EffOpts.IncludeExamples and Doc.HasExamples then
  begin
    for I := 0 to High(Doc.Examples) do
    begin
      if Doc.Examples[I].FitsLineLimit(EffOpts.MaxExampleLines) then
      begin
        DedentedEx := Doc.Examples[I].DedentedCode;
        if DedentedEx <> '' then
        begin
          if Length(Doc.Examples) = 1 then
            HeadingText := 'Example'
          else
            HeadingText := 'Example (' + Doc.Examples[I].RefPath + ')';
          AddPart(FormatSection(HeadingText, Trim(FormatCodeBlock(DedentedEx)), False));
        end;
      end;
    end;
  end;

  if EffOpts.IncludeSeeAlso and Doc.HasSeeAlso then
  begin
    SeeAlsoLabels := nil;
    for I := 0 to High(Doc.Element.SeeAlso) do
    begin
      LabelText := Doc.Element.SeeAlso[I].DisplayLabel(EffOpts.CurrentUnit);
      if LabelText <> '' then
        AppendUniqueString(SeeAlsoLabels, LabelText, True);
    end;
    if Length(SeeAlsoLabels) > 0 then
      AddPart(FormatSeeAlsoSection(SeeAlsoLabels));
  end;

  for I := 0 to High(Parts) do
  begin
    if I > 0 then
      Result := Result + #10#10;
    Result := Result + Parts[I];
  end;
end;

{ TMarkdownDocRenderer }

function TMarkdownDocRenderer.FormatText(const TextValue: string): string;
begin
  Result := EscapeMarkdownTagAngles(TextValue);
end;

function TMarkdownDocRenderer.FormatLineBreak: string;
begin
  Result := '  '#10;
end;

function TMarkdownDocRenderer.FormatCodeBlock(const DedentedCode: string): string;
var
  Fence: string;
begin
  if DedentedCode = '' then
    Exit('');
  if Pos('```', DedentedCode) > 0 then
    Fence := '````'
  else
    Fence := '```';
  Result := #10#10 + Fence + 'pascal' + #10 + DedentedCode + #10 + Fence + #10#10;
end;

function TMarkdownDocRenderer.FormatRemark(const Content: string): string;
var
  SL: TStringList;
  K: Integer;
begin
  Result := '';
  if Trim(Content) = '' then
    Exit;
  SL := TStringList.Create;
  try
    SL.Text := Content;
    for K := 0 to SL.Count - 1 do
    begin
      if K > 0 then
        Result := Result + #10;
      if K = 0 then
        Result := Result + '> **Note:** ' + SL[K]
      else if Trim(SL[K]) = '' then
        Result := Result + '>'
      else
        Result := Result + '> ' + SL[K];
    end;
    if Result <> '' then
      Result := #10#10 + Result + #10#10;
  finally
    SL.Free;
  end;
end;

function TMarkdownDocRenderer.FormatBold(const Content: string): string;
var
  Cleaned: string;
begin
  Cleaned := Trim(Content);
  if Cleaned <> '' then
    Result := '**' + Cleaned + '**'
  else
    Result := '';
end;

function TMarkdownDocRenderer.FormatItalic(const Content: string): string;
var
  Cleaned: string;
begin
  Cleaned := Trim(Content);
  if Cleaned <> '' then
    Result := '*' + Cleaned + '*'
  else
    Result := '';
end;

function TMarkdownDocRenderer.FormatInlineCode(const CodeText: string): string;
begin
  Result := WrapInlineBackticks(CodeText);
end;

function TMarkdownDocRenderer.FormatLink(const LabelText: string): string;
begin
  Result := WrapInlineBackticks(LabelText);
end;

function TMarkdownDocRenderer.FormatUrl(const TargetUrl, LabelText: string): string;
var
  EffLabel: string;
begin
  EffLabel := Trim(LabelText);
  if EffLabel = '' then
    EffLabel := TargetUrl;
  if TargetUrl <> '' then
    Result := '[' + EscapeMarkdownTagAngles(EffLabel) + '](' + TargetUrl + ')'
  else
    Result := EscapeMarkdownTagAngles(EffLabel);
end;

function TMarkdownDocRenderer.FormatDefList(const Terms, Descs: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Terms) do
  begin
    if (Terms[I] <> '') and (Descs[I] <> '') then
      Result := Result + '- **' + Terms[I] + '** '#$E2#$80#$94' ' + Descs[I] + #10
    else if Terms[I] <> '' then
      Result := Result + '- **' + Terms[I] + '**' + #10
    else if Descs[I] <> '' then
      Result := Result + '  ' + Descs[I] + #10;
  end;
  if Result <> '' then
    Result := #10#10 + Result + #10;
end;

function TMarkdownDocRenderer.FormatTable(const CaptionText: string;
  const HeaderCells: TStringArray; const BodyRows: TDocTableRowArray): string;
var
  ColCount, I, ColIdx: Integer;
  RowLine: string;

  function FormatRowLine(const Cells: TStringArray; TotalCols: Integer): string;
  var
    K: Integer;
  begin
    Result := '|';
    for K := 0 to TotalCols - 1 do
    begin
      if K < Length(Cells) then
        Result := Result + ' ' + EscapeMarkdownTableCell(Cells[K]) + ' |'
      else
        Result := Result + '   |';
    end;
  end;

begin
  Result := '';
  ColCount := Length(HeaderCells);
  for I := 0 to High(BodyRows) do
    if Length(BodyRows[I]) > ColCount then
      ColCount := Length(BodyRows[I]);
  if ColCount = 0 then
    Exit;

  if CaptionText <> '' then
    Result := '**' + CaptionText + '**'#10#10;
  Result := Result + FormatRowLine(HeaderCells, ColCount) + #10;
  RowLine := '|';
  for ColIdx := 0 to ColCount - 1 do
    RowLine := RowLine + ' --- |';
  Result := Result + RowLine + #10;
  for I := 0 to High(BodyRows) do
    Result := Result + FormatRowLine(BodyRows[I], ColCount) + #10;
  Result := #10#10 + Result + #10;
end;

function TMarkdownDocRenderer.FormatSection(const Heading, Body: string;
  InlineHeading: Boolean): string;
begin
  if Trim(Body) = '' then
    Exit('');
  if InlineHeading then
    Result := '**' + Heading + ':** ' + Trim(Body)
  else
    Result := '**' + Heading + '**'#10#10 + Trim(Body);
end;

function TMarkdownDocRenderer.FormatParamItem(const ParamName, Body: string): string;
begin
  if Trim(Body) <> '' then
    Result := '- ' + WrapInlineBackticks(ParamName) + ' '#$E2#$80#$94' ' + Trim(Body)
  else
    Result := '- ' + WrapInlineBackticks(ParamName);
end;

function TMarkdownDocRenderer.FormatParamsSection(const Items: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  if Length(Items) = 0 then
    Exit;
  Result := '**Parameters**';
  for I := 0 to High(Items) do
    Result := Result + #10 + Items[I];
end;

function TMarkdownDocRenderer.FormatSeeAlsoSection(const Labels: TStringArray): string;
var
  Backticked: TStringArray;
  I: Integer;
begin
  Result := '';
  if Length(Labels) = 0 then
    Exit;
  SetLength(Backticked, Length(Labels));
  for I := 0 to High(Labels) do
    Backticked[I] := WrapInlineBackticks(Labels[I]);
  Result := '**See also:** ' + JoinCommaSeparated(Backticked);
end;

{ TPlainTextDocRenderer }

function TPlainTextDocRenderer.FormatCodeBlock(const DedentedCode: string): string;
begin
  if DedentedCode <> '' then
    Result := #10#10 + DedentedCode + #10#10
  else
    Result := '';
end;

function TPlainTextDocRenderer.FormatRemark(const Content: string): string;
begin
  if Trim(Content) <> '' then
    Result := #10#10'Note: ' + Trim(Content) + #10#10
  else
    Result := '';
end;

function TPlainTextDocRenderer.FormatUrl(const TargetUrl, LabelText: string): string;
var
  EffLabel: string;
begin
  EffLabel := Trim(LabelText);
  if EffLabel <> '' then
    Result := EffLabel + ' (' + TargetUrl + ')'
  else
    Result := TargetUrl;
end;

function TPlainTextDocRenderer.FormatDefList(const Terms, Descs: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Terms) do
  begin
    if (Terms[I] <> '') and (Descs[I] <> '') then
      Result := Result + '- ' + Terms[I] + ': ' + Descs[I] + #10
    else if Terms[I] <> '' then
      Result := Result + '- ' + Terms[I] + #10
    else if Descs[I] <> '' then
      Result := Result + '  ' + Descs[I] + #10;
  end;
  if Result <> '' then
    Result := #10#10 + Result + #10;
end;

function TPlainTextDocRenderer.FormatTable(const CaptionText: string;
  const HeaderCells: TStringArray; const BodyRows: TDocTableRowArray): string;
var
  I: Integer;

  function JoinCells(const Cells: TStringArray): string;
  var
    K: Integer;
  begin
    Result := '';
    for K := 0 to High(Cells) do
    begin
      if Result <> '' then
        Result := Result + ' | ';
      Result := Result + Cells[K];
    end;
  end;

begin
  Result := '';
  if CaptionText <> '' then
    Result := CaptionText + #10;
  if Length(HeaderCells) > 0 then
    Result := Result + JoinCells(HeaderCells) + #10;
  for I := 0 to High(BodyRows) do
    Result := Result + JoinCells(BodyRows[I]) + #10;
  if Result <> '' then
    Result := #10#10 + Result + #10;
end;

function TPlainTextDocRenderer.FormatSection(const Heading, Body: string;
  InlineHeading: Boolean): string;
begin
  if Trim(Body) = '' then
    Exit('');
  if InlineHeading then
    Result := Heading + ': ' + Trim(Body)
  else
    Result := Heading + ':'#10 + Trim(Body);
end;

function TPlainTextDocRenderer.FormatParamItem(const ParamName, Body: string): string;
begin
  if Trim(Body) <> '' then
    Result := '  ' + ParamName + ': ' + Trim(Body)
  else
    Result := '  ' + ParamName;
end;

function TPlainTextDocRenderer.FormatParamsSection(const Items: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  if Length(Items) = 0 then
    Exit;
  Result := 'Parameters:';
  for I := 0 to High(Items) do
    Result := Result + #10 + Items[I];
end;

function TPlainTextDocRenderer.FormatSeeAlsoSection(const Labels: TStringArray): string;
begin
  if Length(Labels) = 0 then
    Exit('');
  Result := 'See also: ' + JoinCommaSeparated(Labels);
end;

{ Convenience wrappers }

function RenderDocNodeMarkdown(Node: TDocNode; const Opts: TDocRenderOptions): string;
var
  Renderer: TMarkdownDocRenderer;
begin
  Renderer := TMarkdownDocRenderer.Create;
  try
    Result := Renderer.RenderNode(Node, Opts);
  finally
    Renderer.Free;
  end;
end;

function RenderSymbolDocMarkdown(const Doc: TResolvedSymbolDoc;
  const Opts: TDocRenderOptions): string;
var
  Renderer: TMarkdownDocRenderer;
begin
  Renderer := TMarkdownDocRenderer.Create;
  try
    Result := Renderer.RenderSymbol(Doc, Opts);
  finally
    Renderer.Free;
  end;
end;

function RenderDocNodePlainText(Node: TDocNode; const Opts: TDocRenderOptions): string;
var
  Renderer: TPlainTextDocRenderer;
begin
  Renderer := TPlainTextDocRenderer.Create;
  try
    Result := Renderer.RenderNode(Node, Opts);
  finally
    Renderer.Free;
  end;
end;

function RenderSymbolDocPlainText(const Doc: TResolvedSymbolDoc;
  const Opts: TDocRenderOptions): string;
var
  Renderer: TPlainTextDocRenderer;
begin
  Renderer := TPlainTextDocRenderer.Create;
  try
    Result := Renderer.RenderSymbol(Doc, Opts);
  finally
    Renderer.Free;
  end;
end;

end.
