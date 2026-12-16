unit nik.docs.model;

{ Pure data model for parsed Free Pascal FPDoc documentation modules, elements,
  topics, rich-text AST nodes, and resolved symbol documentation records. }

interface

uses
  SysUtils, Classes, nik.types;

type
  TDocNodeKind = (
    dnkFragment,
    dnkText,
    dnkParagraph,
    dnkCodeBlock,
    dnkRemark,
    dnkLineBreak,
    dnkBold,
    dnkItalic,
    dnkInlineCode,
    dnkLink,
    dnkUrl,
    dnkPrintShort,
    dnkBulletList,
    dnkOrderedList,
    dnkListItem,
    dnkDefList,
    dnkDefTerm,
    dnkDefDesc,
    dnkTable,
    dnkTableCaption,
    dnkTableHeader,
    dnkTableRow,
    dnkTableCell
  );

  { Structured documentation AST node. Owns all child TDocNode instances. }
  TDocNode = class
  private
    FKind: TDocNodeKind;
    FText: string;
    FTarget: string;
    FChildren: TFPList;
  public
    constructor Create(NodeKind: TDocNodeKind = dnkFragment);
    constructor CreateText(const TextValue: string);
    constructor CreateTarget(NodeKind: TDocNodeKind; const TargetValue: string);
    destructor Destroy; override;

    { Takes ownership of Child and appends it to this node's child list. }
    function AddChild(Child: TDocNode): TDocNode;
    function ChildCount: Integer;
    function ChildAt(Index: Integer): TDocNode;
    function HasVisibleContent: Boolean;

    property Kind: TDocNodeKind read FKind write FKind;
    property Text: string read FText write FText;
    property Target: string read FTarget write FTarget;
  end;

  TDocLink = record
    Id: string;
    LabelText: string;
    class function Create(const LinkId: string; const DisplayText: string = ''): TDocLink; static;
    function IsEmpty: Boolean;
    function IsCrossPackage: Boolean;
    { Formats Id (or explicit LabelText) into a readable label, stripping the
      package prefix and redundant CurrentUnit prefix when unlabeled. }
    function DisplayLabel(const CurrentUnit: string = ''): string;
    { Splits Id (#pkg.unit.Symbol, #pkg.unit, unit:Symbol, or Symbol) relative to CurrentUnit. }
    function TryResolveTarget(const CurrentUnit: string;
      out TargetUnit, TargetSymbol: string): Boolean;
  end;
  TDocLinkArray = array of TDocLink;

  TDocExample = record
    RefPath: string;
    ResolvedPath: string;
    Code: string;
    function IsEmpty: Boolean;
    function LineCount: Integer;
    function FitsLineLimit(MaxLines: Integer): Boolean;
    function DedentedCode: string;
  end;
  TDocExampleArray = array of TDocExample;

  { Shared base class for FPDoc entries carrying Name, Short, and Descr ASTs. }
  TFpDocEntry = class
  private
    FName: string;
    FShort: TDocNode;
    FDescr: TDocNode;
  public
    constructor Create(const EntryName: string);
    destructor Destroy; override;
    function HasOwnContent: Boolean; virtual;

    property Name: string read FName write FName;
    property Short: TDocNode read FShort;
    property Descr: TDocNode read FDescr;
  end;

  { FPDoc <topic name="..."> documentation block. }
  TFpDocTopic = class(TFpDocEntry)
  end;

  { FPDoc <element name="..."> documentation entry. }
  TFpDocElement = class(TFpDocEntry)
  private
    FLinkTarget: string;
    FErrors: TDocNode;
    FSeeAlso: TDocLinkArray;
    FExampleRefs: TStringArray;
  public
    constructor Create(const EntryName: string);
    destructor Destroy; override;

    procedure AddSeeAlso(const LinkId, DisplayText: string);
    procedure AddExampleRef(const RefPath: string);
    function HasOwnContent: Boolean; override;

    property LinkTarget: string read FLinkTarget write FLinkTarget;
    property Errors: TDocNode read FErrors;
    property SeeAlso: TDocLinkArray read FSeeAlso;
    property ExampleRefs: TStringArray read FExampleRefs;
  end;
  TFpDocElementArray = array of TFpDocElement;

  TFpDocParamDoc = record
    Name: string;
    Element: TFpDocElement;
    function PrimaryDocNode: TDocNode;
  end;
  TFpDocParamDocArray = array of TFpDocParamDoc;

  { Parsed FPDoc <module> unit documentation. Owns all topics and elements. }
  TFpDocModule = class(TFpDocEntry)
  private
    FPackageName: string;
    FSourcePath: string;
    FElements: TFPList;
    FElementMap: TStringList;
    FTopics: TFPList;
    FTopicMap: TStringList;
  public
    constructor Create(const PkgName, ModName, SrcPath: string);
    destructor Destroy; override;

    { Registers Element under its lowercased name and takes ownership (replacing
      an earlier empty placeholder if needed, or freeing a duplicate without content). }
    procedure AddElement(Element: TFpDocElement);
    { Registers Topic under its lowercased name and takes ownership. }
    procedure AddTopic(Topic: TFpDocTopic);

    function FindElement(const ElementName: string): TFpDocElement;
    function FindTopic(const TopicName: string): TFpDocTopic;
    { Returns direct dot-children of ParentName (e.g. parameters and Result for a
      procedure, or members for a type) without pulling deeper nested descendants. }
    function CollectDirectChildren(const ParentName: string): TFpDocElementArray;

    function ElementCount: Integer;
    function ElementAt(Index: Integer): TFpDocElement;
    function TopicCount: Integer;
    function TopicAt(Index: Integer): TFpDocTopic;

    property PackageName: string read FPackageName write FPackageName;
    property ModuleName: string read FName write FName;
    property SourcePath: string read FSourcePath write FSourcePath;
  end;

  { Lookup result produced by TNikDocsStore. Borrowed object references remain
    owned by the store/module; do not free Module, Element, Params, or ResultDoc. }
  TResolvedSymbolDoc = record
    Found: Boolean;
    IsModuleDoc: Boolean;
    PackageName: string;
    ModuleName: string;
    ElementName: string;
    ResolvedFromLink: string;
    Module: TFpDocModule;
    Element: TFpDocElement;
    Params: TFpDocParamDocArray;
    ResultDoc: TFpDocElement;
    Examples: TDocExampleArray;
    class function NotFound: TResolvedSymbolDoc; static;
    function ActiveEntry: TFpDocEntry;
    function ShortNode: TDocNode;
    function DescrNode: TDocNode;
    function ErrorsNode: TDocNode;
    function HasParams: Boolean;
    function HasExamples: Boolean;
    function HasSeeAlso: Boolean;
    function FindParam(const ParamName: string; out FoundParam: TFpDocParamDoc): Boolean;
    function EffectiveUnit: string;
  end;

  TDocSearchHit = record
    UnitName: string;
    ElementName: string;
    ShortText: string;
    function QualifiedName: string;
  end;
  TDocSearchHitArray = array of TDocSearchHit;

{ Trims leading/trailing empty lines and removes common leading indentation. }
function DedentTextLines(const RawText: string): string;

implementation

function CreateCaseInsensitiveMap: TStringList;
begin
  Result := TStringList.Create;
  Result.CaseSensitive := True;
  Result.UseLocale := False;
  Result.Sorted := True;
  Result.Duplicates := dupIgnore;
end;

function DedentTextLines(const RawText: string): string;
var
  SL: TStringList;
  I, FirstNonEmpty, LastNonEmpty, MinIndent, Indent, J: Integer;
  LineStr: string;
begin
  Result := '';
  if RawText = '' then
    Exit;

  SL := TStringList.Create;
  try
    SL.Text := RawText;
    FirstNonEmpty := -1;
    LastNonEmpty := -1;
    for I := 0 to SL.Count - 1 do
    begin
      if Trim(SL[I]) <> '' then
      begin
        if FirstNonEmpty < 0 then
          FirstNonEmpty := I;
        LastNonEmpty := I;
      end;
    end;
    if FirstNonEmpty < 0 then
      Exit('');

    MinIndent := MaxInt;
    for I := FirstNonEmpty to LastNonEmpty do
    begin
      LineStr := SL[I];
      if Trim(LineStr) = '' then
        Continue;
      Indent := 0;
      while (Indent + 1 <= Length(LineStr)) and (LineStr[Indent + 1] in [' ', #9]) do
        Inc(Indent);
      if Indent < MinIndent then
        MinIndent := Indent;
    end;
    if MinIndent = MaxInt then
      MinIndent := 0;

    for I := FirstNonEmpty to LastNonEmpty do
    begin
      LineStr := SL[I];
      for J := 1 to MinIndent do
      begin
        if (Length(LineStr) > 0) and (LineStr[1] in [' ', #9]) then
          Delete(LineStr, 1, 1)
        else
          Break;
      end;
      if I > FirstNonEmpty then
        Result := Result + #10;
      Result := Result + LineStr;
    end;
  finally
    SL.Free;
  end;
end;

{ TDocNode }

constructor TDocNode.Create(NodeKind: TDocNodeKind);
begin
  inherited Create;
  FKind := NodeKind;
  FText := '';
  FTarget := '';
  FChildren := TFPList.Create;
end;

constructor TDocNode.CreateText(const TextValue: string);
begin
  Create(dnkText);
  FText := TextValue;
end;

constructor TDocNode.CreateTarget(NodeKind: TDocNodeKind; const TargetValue: string);
begin
  Create(NodeKind);
  FTarget := TargetValue;
end;

destructor TDocNode.Destroy;
var
  I: Integer;
begin
  for I := 0 to FChildren.Count - 1 do
    TDocNode(FChildren[I]).Free;
  FChildren.Free;
  inherited Destroy;
end;

function TDocNode.AddChild(Child: TDocNode): TDocNode;
begin
  Result := Child;
  if Child <> nil then
    FChildren.Add(Child);
end;

function TDocNode.ChildCount: Integer;
begin
  Result := FChildren.Count;
end;

function TDocNode.ChildAt(Index: Integer): TDocNode;
begin
  Result := TDocNode(FChildren[Index]);
end;

{$push}{$warn 6018 off}
function TDocNode.HasVisibleContent: Boolean;
var
  I: Integer;
begin
  case FKind of
    dnkText:
      Result := Trim(FText) <> '';
    dnkLink, dnkUrl, dnkPrintShort:
      begin
        if Trim(FTarget) <> '' then
          Exit(True);
        for I := 0 to FChildren.Count - 1 do
          if TDocNode(FChildren[I]).HasVisibleContent then
            Exit(True);
        Result := False;
      end;
    dnkLineBreak:
      Result := False;
    dnkFragment, dnkParagraph, dnkCodeBlock, dnkRemark, dnkBold, dnkItalic,
    dnkInlineCode, dnkBulletList, dnkOrderedList, dnkListItem, dnkDefList,
    dnkDefTerm, dnkDefDesc, dnkTable, dnkTableCaption, dnkTableHeader,
    dnkTableRow, dnkTableCell:
      begin
        for I := 0 to FChildren.Count - 1 do
          if TDocNode(FChildren[I]).HasVisibleContent then
            Exit(True);
        Result := False;
      end;
  else
    raise ENikError.CreateFmt('Unhandled TDocNodeKind ordinal %d', [Ord(FKind)]);
  end;
end;
{$pop}

{ TDocLink }

class function TDocLink.Create(const LinkId: string; const DisplayText: string): TDocLink;
begin
  Result.Id := Trim(LinkId);
  Result.LabelText := Trim(DisplayText);
end;

function TDocLink.IsEmpty: Boolean;
begin
  Result := (Trim(Id) = '') and (Trim(LabelText) = '');
end;

function TDocLink.IsCrossPackage: Boolean;
var
  S: string;
begin
  S := Trim(Id);
  Result := (Length(S) > 1) and (S[1] = '#');
end;

function TDocLink.DisplayLabel(const CurrentUnit: string): string;
var
  S, Rest, UnitPfx: string;
  Dot1: Integer;
begin
  Result := Trim(LabelText);
  if Result <> '' then
    Exit;

  S := Trim(Id);
  if S = '' then
    Exit('');

  if S[1] = '#' then
  begin
    Rest := Copy(S, 2, MaxInt);
    Dot1 := Pos('.', Rest);
    if (Dot1 > 1) and (Dot1 < Length(Rest)) then
      S := Copy(Rest, Dot1 + 1, MaxInt)
    else
      S := Rest;
  end;

  if Trim(CurrentUnit) <> '' then
  begin
    UnitPfx := Trim(CurrentUnit) + '.';
    if StartsWithIgnoreCase(S, UnitPfx) and (Length(S) > Length(UnitPfx)) then
      S := Copy(S, Length(UnitPfx) + 1, MaxInt);
  end;

  Result := S;
end;

function TDocLink.TryResolveTarget(const CurrentUnit: string;
  out TargetUnit, TargetSymbol: string): Boolean;
var
  Trimmed, Rest: string;
  Dot1, Dot2, ColonPos: Integer;
begin
  TargetUnit := '';
  TargetSymbol := '';
  Trimmed := Trim(Id);
  if Trimmed = '' then
    Exit(False);

  if Trimmed[1] = '#' then
  begin
    Rest := Copy(Trimmed, 2, MaxInt);
    Dot1 := Pos('.', Rest);
    if (Dot1 <= 1) or (Dot1 >= Length(Rest)) then
      Exit(False);
    // Strip package prefix (#rtl.classes.TStrings -> classes.TStrings)
    Rest := Copy(Rest, Dot1 + 1, MaxInt);
    Dot2 := Pos('.', Rest);
    if Dot2 = 0 then
    begin
      TargetUnit := Rest;
      TargetSymbol := '';
      Exit(TargetUnit <> '');
    end;
    TargetUnit := Copy(Rest, 1, Dot2 - 1);
    TargetSymbol := Copy(Rest, Dot2 + 1, MaxInt);
    Exit((TargetUnit <> '') and (TargetSymbol <> ''));
  end;

  ColonPos := Pos(':', Trimmed);
  if ColonPos > 1 then
  begin
    TargetUnit := Trim(Copy(Trimmed, 1, ColonPos - 1));
    TargetSymbol := Trim(Copy(Trimmed, ColonPos + 1, MaxInt));
    Exit((TargetUnit <> '') and (TargetSymbol <> ''));
  end;

  TargetUnit := Trim(CurrentUnit);
  TargetSymbol := Trimmed;
  Result := (TargetUnit <> '') and (TargetSymbol <> '');
end;

{ TDocExample }

function TDocExample.IsEmpty: Boolean;
begin
  Result := Trim(Code) = '';
end;

function TDocExample.LineCount: Integer;
var
  I: Integer;
  Trimmed: string;
begin
  Trimmed := Trim(Code);
  if Trimmed = '' then
    Exit(0);
  Result := 1;
  for I := 1 to Length(Trimmed) do
    if Trimmed[I] = #10 then
      Inc(Result);
end;

function TDocExample.FitsLineLimit(MaxLines: Integer): Boolean;
var
  Lines: Integer;
begin
  Lines := LineCount;
  Result := (Lines > 0) and ((MaxLines <= 0) or (Lines <= MaxLines));
end;

function TDocExample.DedentedCode: string;
begin
  Result := DedentTextLines(Code);
end;

{ TFpDocEntry }

constructor TFpDocEntry.Create(const EntryName: string);
begin
  inherited Create;
  FName := EntryName;
  FShort := TDocNode.Create(dnkFragment);
  FDescr := TDocNode.Create(dnkFragment);
end;

destructor TFpDocEntry.Destroy;
begin
  FShort.Free;
  FDescr.Free;
  inherited Destroy;
end;

function TFpDocEntry.HasOwnContent: Boolean;
begin
  Result := FShort.HasVisibleContent or FDescr.HasVisibleContent;
end;

{ TFpDocElement }

constructor TFpDocElement.Create(const EntryName: string);
begin
  inherited Create(EntryName);
  FLinkTarget := '';
  FErrors := TDocNode.Create(dnkFragment);
  FSeeAlso := nil;
  FExampleRefs := nil;
end;

destructor TFpDocElement.Destroy;
begin
  FErrors.Free;
  inherited Destroy;
end;

procedure TFpDocElement.AddSeeAlso(const LinkId, DisplayText: string);
var
  Link: TDocLink;
  Idx: Integer;
begin
  Link := TDocLink.Create(LinkId, DisplayText);
  if Link.IsEmpty then
    Exit;
  Idx := Length(FSeeAlso);
  SetLength(FSeeAlso, Idx + 1);
  FSeeAlso[Idx] := Link;
end;

procedure TFpDocElement.AddExampleRef(const RefPath: string);
begin
  AppendUniqueString(FExampleRefs, Trim(RefPath), True);
end;

function TFpDocElement.HasOwnContent: Boolean;
begin
  Result := inherited HasOwnContent or
    FErrors.HasVisibleContent or
    (Length(FSeeAlso) > 0) or
    (Length(FExampleRefs) > 0);
end;

{ TFpDocParamDoc }

function TFpDocParamDoc.PrimaryDocNode: TDocNode;
begin
  Result := nil;
  if Element = nil then
    Exit;
  if Element.Short.HasVisibleContent then
    Result := Element.Short
  else if Element.Descr.HasVisibleContent then
    Result := Element.Descr;
end;

{ TFpDocModule }

constructor TFpDocModule.Create(const PkgName, ModName, SrcPath: string);
begin
  inherited Create(ModName);
  FPackageName := PkgName;
  FSourcePath := SrcPath;
  FElements := TFPList.Create;
  FElementMap := CreateCaseInsensitiveMap;
  FTopics := TFPList.Create;
  FTopicMap := CreateCaseInsensitiveMap;
end;

destructor TFpDocModule.Destroy;
var
  I: Integer;
begin
  FElementMap.Free;
  for I := 0 to FElements.Count - 1 do
    TFpDocElement(FElements[I]).Free;
  FElements.Free;

  FTopicMap.Free;
  for I := 0 to FTopics.Count - 1 do
    TFpDocTopic(FTopics[I]).Free;
  FTopics.Free;

  inherited Destroy;
end;

procedure TFpDocModule.AddElement(Element: TFpDocElement);
var
  Key: string;
  MapIdx, ListIdx: Integer;
  Existing: TFpDocElement;
  ShouldReplace: Boolean;
begin
  if Element = nil then
    Exit;
  Key := LowerCase(Trim(Element.Name));
  if Key = '' then
  begin
    Element.Free;
    Exit;
  end;

  if FElementMap.Find(Key, MapIdx) then
  begin
    Existing := TFpDocElement(FElementMap.Objects[MapIdx]);
    ShouldReplace := (not Existing.HasOwnContent) and
      (Element.HasOwnContent or ((Existing.LinkTarget = '') and (Element.LinkTarget <> '')));
    if ShouldReplace then
    begin
      ListIdx := FElements.IndexOf(Existing);
      if ListIdx >= 0 then
        FElements[ListIdx] := Element
      else
        FElements.Add(Element);
      FElementMap.Objects[MapIdx] := Element;
      Existing.Free;
    end
    else
      Element.Free;
    Exit;
  end;

  FElements.Add(Element);
  FElementMap.AddObject(Key, Element);
end;

procedure TFpDocModule.AddTopic(Topic: TFpDocTopic);
var
  Key: string;
  MapIdx, ListIdx: Integer;
  Existing: TFpDocTopic;
begin
  if Topic = nil then
    Exit;
  Key := LowerCase(Trim(Topic.Name));
  if Key = '' then
  begin
    Topic.Free;
    Exit;
  end;

  if FTopicMap.Find(Key, MapIdx) then
  begin
    Existing := TFpDocTopic(FTopicMap.Objects[MapIdx]);
    if (not Existing.HasOwnContent) and Topic.HasOwnContent then
    begin
      ListIdx := FTopics.IndexOf(Existing);
      if ListIdx >= 0 then
        FTopics[ListIdx] := Topic
      else
        FTopics.Add(Topic);
      FTopicMap.Objects[MapIdx] := Topic;
      Existing.Free;
    end
    else
      Topic.Free;
    Exit;
  end;

  FTopics.Add(Topic);
  FTopicMap.AddObject(Key, Topic);
end;

function TFpDocModule.FindElement(const ElementName: string): TFpDocElement;
var
  Key: string;
  Idx: Integer;
begin
  Result := nil;
  Key := LowerCase(Trim(ElementName));
  if (Key <> '') and FElementMap.Find(Key, Idx) then
    Result := TFpDocElement(FElementMap.Objects[Idx]);
end;

function TFpDocModule.FindTopic(const TopicName: string): TFpDocTopic;
var
  Key: string;
  Idx: Integer;
begin
  Result := nil;
  Key := LowerCase(Trim(TopicName));
  if (Key <> '') and FTopicMap.Find(Key, Idx) then
    Result := TFpDocTopic(FTopicMap.Objects[Idx]);
end;

function TFpDocModule.CollectDirectChildren(const ParentName: string): TFpDocElementArray;
var
  Prefix, Remainder: string;
  I, PrefixLen, OutLen: Integer;
  Elem: TFpDocElement;
begin
  Result := nil;
  Prefix := Trim(ParentName);
  if Prefix = '' then
    Exit;
  Prefix := Prefix + '.';
  PrefixLen := Length(Prefix);

  for I := 0 to FElements.Count - 1 do
  begin
    Elem := TFpDocElement(FElements[I]);
    if StartsWithIgnoreCase(Elem.Name, Prefix) then
    begin
      Remainder := Copy(Elem.Name, PrefixLen + 1, MaxInt);
      if (Remainder <> '') and (Pos('.', Remainder) = 0) then
      begin
        OutLen := Length(Result);
        SetLength(Result, OutLen + 1);
        Result[OutLen] := Elem;
      end;
    end;
  end;
end;

function TFpDocModule.ElementCount: Integer;
begin
  Result := FElements.Count;
end;

function TFpDocModule.ElementAt(Index: Integer): TFpDocElement;
begin
  Result := TFpDocElement(FElements[Index]);
end;

function TFpDocModule.TopicCount: Integer;
begin
  Result := FTopics.Count;
end;

function TFpDocModule.TopicAt(Index: Integer): TFpDocTopic;
begin
  Result := TFpDocTopic(FTopics[Index]);
end;

{ TResolvedSymbolDoc }

class function TResolvedSymbolDoc.NotFound: TResolvedSymbolDoc;
begin
  Result := Default(TResolvedSymbolDoc);
end;

function TResolvedSymbolDoc.ActiveEntry: TFpDocEntry;
begin
  if IsModuleDoc then
    Result := Module
  else
    Result := Element;
end;

function TResolvedSymbolDoc.ShortNode: TDocNode;
var
  Entry: TFpDocEntry;
begin
  Entry := ActiveEntry;
  if Entry <> nil then
    Result := Entry.Short
  else
    Result := nil;
end;

function TResolvedSymbolDoc.DescrNode: TDocNode;
var
  Entry: TFpDocEntry;
begin
  Entry := ActiveEntry;
  if Entry <> nil then
    Result := Entry.Descr
  else
    Result := nil;
end;

function TResolvedSymbolDoc.ErrorsNode: TDocNode;
begin
  if (not IsModuleDoc) and (Element <> nil) then
    Result := Element.Errors
  else
    Result := nil;
end;

function TResolvedSymbolDoc.HasParams: Boolean;
begin
  Result := (not IsModuleDoc) and (Length(Params) > 0);
end;

function TResolvedSymbolDoc.HasExamples: Boolean;
begin
  Result := (not IsModuleDoc) and (Length(Examples) > 0);
end;

function TResolvedSymbolDoc.HasSeeAlso: Boolean;
begin
  Result := (not IsModuleDoc) and (Element <> nil) and (Length(Element.SeeAlso) > 0);
end;

function TResolvedSymbolDoc.FindParam(const ParamName: string;
  out FoundParam: TFpDocParamDoc): Boolean;
var
  TrimmedName: string;
  I: Integer;
begin
  FoundParam := Default(TFpDocParamDoc);
  TrimmedName := Trim(ParamName);
  if (not Found) or IsModuleDoc or (TrimmedName = '') then
    Exit(False);
  for I := 0 to High(Params) do
  begin
    if SameText(Params[I].Name, TrimmedName) then
    begin
      FoundParam := Params[I];
      Exit(True);
    end;
  end;
  Result := False;
end;

function TResolvedSymbolDoc.EffectiveUnit: string;
begin
  if ModuleName <> '' then
    Result := ModuleName
  else if Module <> nil then
    Result := Module.ModuleName
  else
    Result := '';
end;

{ TDocSearchHit }

function TDocSearchHit.QualifiedName: string;
begin
  if UnitName = '' then
    Result := ElementName
  else if ElementName = '' then
    Result := UnitName
  else
    Result := UnitName + '.' + ElementName;
end;

end.
