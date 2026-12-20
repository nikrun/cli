unit nik.docs.fpdoc;

{ FCL XMLRead-based parser for Free Pascal FPDoc XML files (<fpdoc-descriptions>).
  Produces a TFpDocModule AST using only standard Free Pascal units. }

interface

uses
  SysUtils, Classes, nik.docs.model;

type
  TFpDocParser = record
    class function ParseXmlString(const XmlText, SourcePath: string): TFpDocModule; static;
    class function ParseFile(const FilePath: string): TFpDocModule; static;
    class function TryParseFile(const FilePath: string; out Module: TFpDocModule;
      out ErrorMsg: string): Boolean; static;
  end;

implementation

uses
  DOM, XMLRead, nik.types;

function AttrUtf8(Elem: TDOMElement; const AttrName: string): string;
var
  I: Integer;
  Attr: TDOMNode;
  NameStr: string;
begin
  Result := '';
  if (Elem = nil) or (Elem.Attributes = nil) then
    Exit;
  for I := 0 to Elem.Attributes.Length - 1 do
  begin
    Attr := Elem.Attributes.Item[I];
    if Attr <> nil then
    begin
      NameStr := UTF8Encode(Attr.NodeName);
      if SameText(NameStr, AttrName) then
        Exit(UTF8Encode(Attr.NodeValue));
    end;
  end;
end;

function NormalizeLineEndingsLF(const Text: string): string;
var
  I, Len, OutLen: Integer;
begin
  Len := Length(Text);
  if Len = 0 then
    Exit('');
  SetLength(Result, Len);
  OutLen := 0;
  I := 1;
  while I <= Len do
  begin
    if Text[I] = #13 then
    begin
      Inc(OutLen);
      Result[OutLen] := #10;
      if (I < Len) and (Text[I + 1] = #10) then
        Inc(I);
    end
    else
    begin
      Inc(OutLen);
      Result[OutLen] := Text[I];
    end;
    Inc(I);
  end;
  SetLength(Result, OutLen);
end;

function CollapseWhitespace(const Text: string): string;
var
  I, Len, OutLen: Integer;
  InWs: Boolean;
  Ch: Char;
begin
  Len := Length(Text);
  if Len = 0 then
    Exit('');
  SetLength(Result, Len);
  OutLen := 0;
  InWs := False;
  for I := 1 to Len do
  begin
    Ch := Text[I];
    if Ch in [' ', #9, #10, #13] then
    begin
      if not InWs then
      begin
        Inc(OutLen);
        Result[OutLen] := ' ';
        InWs := True;
      end;
    end
    else
    begin
      Inc(OutLen);
      Result[OutLen] := Ch;
      InWs := False;
    end;
  end;
  SetLength(Result, OutLen);
end;

function TrimLeftSpaces(const Text: string): string;
var
  I, Len: Integer;
begin
  I := 1;
  Len := Length(Text);
  while (I <= Len) and (Text[I] = ' ') do
    Inc(I);
  if I = 1 then
    Result := Text
  else
    Result := Copy(Text, I, MaxInt);
end;

function TrimRightSpaces(const Text: string): string;
var
  Len: Integer;
begin
  Len := Length(Text);
  while (Len >= 1) and (Text[Len] = ' ') do
    Dec(Len);
  if Len = Length(Text) then
    Result := Text
  else
    Result := Copy(Text, 1, Len);
end;

function IsContainerOnlyTag(const TagLower: string): Boolean;
begin
  Result := (TagLower = 'ul') or (TagLower = 'ol') or (TagLower = 'dl') or
    (TagLower = 'table') or (TagLower = 'tr') or (TagLower = 'th') or
    (TagLower = 'seealso');
end;

function IsBlockTag(const TagLower: string): Boolean;
begin
  Result := (TagLower = 'p') or (TagLower = 'code') or (TagLower = 'pre') or
    (TagLower = 'remark') or (TagLower = 'note') or (TagLower = 'br') or
    (TagLower = 'ul') or (TagLower = 'ol') or (TagLower = 'dl') or
    (TagLower = 'table');
end;

function NextSignificantSiblingIsBlock(Node: TDOMNode): Boolean;
var
  Sib: TDOMNode;
  TagLower: string;
begin
  Sib := Node.NextSibling;
  while Sib <> nil do
  begin
    if Sib.NodeType = ELEMENT_NODE then
    begin
      TagLower := LowerCase(UTF8Encode(Sib.NodeName));
      Exit(IsBlockTag(TagLower));
    end;
    if (Sib.NodeType = TEXT_NODE) or (Sib.NodeType = CDATA_SECTION_NODE) then
    begin
      if CollapseWhitespace(UTF8Encode(Sib.NodeValue)) <> ' ' then
        Exit(False);
    end;
    Sib := Sib.NextSibling;
  end;
  Result := True; // End of container acts like a block boundary
end;

function MapTagToNodeKind(const TagLower: string; out Kind: TDocNodeKind): Boolean;
begin
  Result := True;
  if TagLower = 'p' then Kind := dnkParagraph
  else if (TagLower = 'code') or (TagLower = 'pre') then Kind := dnkCodeBlock
  else if (TagLower = 'remark') or (TagLower = 'note') then Kind := dnkRemark
  else if TagLower = 'br' then Kind := dnkLineBreak
  else if (TagLower = 'b') or (TagLower = 'em') then Kind := dnkBold
  else if TagLower = 'i' then Kind := dnkItalic
  else if (TagLower = 'var') or (TagLower = 'file') then Kind := dnkInlineCode
  else if TagLower = 'link' then Kind := dnkLink
  else if TagLower = 'url' then Kind := dnkUrl
  else if TagLower = 'printshort' then Kind := dnkPrintShort
  else if TagLower = 'ul' then Kind := dnkBulletList
  else if TagLower = 'ol' then Kind := dnkOrderedList
  else if TagLower = 'li' then Kind := dnkListItem
  else if TagLower = 'dl' then Kind := dnkDefList
  else if TagLower = 'dt' then Kind := dnkDefTerm
  else if TagLower = 'dd' then Kind := dnkDefDesc
  else if TagLower = 'table' then Kind := dnkTable
  else if TagLower = 'caption' then Kind := dnkTableCaption
  else if TagLower = 'th' then Kind := dnkTableHeader
  else if TagLower = 'tr' then Kind := dnkTableRow
  else if TagLower = 'td' then Kind := dnkTableCell
  else Result := False;
end;

procedure ParseRichChildren(XmlParent: TDOMNode; Target: TDocNode;
  PreserveWs: Boolean);
var
  Child: TDOMNode;
  ParentTag, TagLower, TextVal: string;
  ContainerOnly, AtLineStart, ChildPreserveWs: Boolean;
  ChildKind: TDocNodeKind;
  DocChild: TDocNode;
  Elem: TDOMElement;
begin
  if (XmlParent = nil) or (Target = nil) then
    Exit;

  ParentTag := LowerCase(UTF8Encode(XmlParent.NodeName));
  ContainerOnly := IsContainerOnlyTag(ParentTag);
  AtLineStart := True;

  Child := XmlParent.FirstChild;
  while Child <> nil do
  begin
    case Child.NodeType of
      TEXT_NODE, CDATA_SECTION_NODE:
        begin
          TextVal := UTF8Encode(Child.NodeValue);
          if PreserveWs then
          begin
            TextVal := NormalizeLineEndingsLF(TextVal);
            if TextVal <> '' then
            begin
              Target.AddChild(TDocNode.CreateText(TextVal));
              AtLineStart := False;
            end;
          end
          else if not ContainerOnly then
          begin
            TextVal := CollapseWhitespace(TextVal);
            if AtLineStart then
              TextVal := TrimLeftSpaces(TextVal);
            if NextSignificantSiblingIsBlock(Child) then
              TextVal := TrimRightSpaces(TextVal);
            if TextVal <> '' then
            begin
              Target.AddChild(TDocNode.CreateText(TextVal));
              AtLineStart := False;
            end;
          end;
        end;
      ELEMENT_NODE:
        begin
          Elem := TDOMElement(Child);
          TagLower := LowerCase(UTF8Encode(Elem.NodeName));
          if MapTagToNodeKind(TagLower, ChildKind) then
          begin
            DocChild := TDocNode.Create(ChildKind);
            if ChildKind = dnkLink then
              DocChild.Target := Trim(AttrUtf8(Elem, 'id'))
            else if ChildKind = dnkUrl then
              DocChild.Target := Trim(AttrUtf8(Elem, 'href'))
            else if ChildKind = dnkPrintShort then
              DocChild.Target := Trim(AttrUtf8(Elem, 'id'));

            ChildPreserveWs := PreserveWs or (ChildKind = dnkCodeBlock);
            ParseRichChildren(Elem, DocChild, ChildPreserveWs);
            Target.AddChild(DocChild);
            AtLineStart := IsBlockTag(TagLower);
          end
          else
          begin
            // Unknown inline/wrapper tags (e.g. <option>, <notes>) preserve inner text
            ParseRichChildren(Elem, Target, PreserveWs);
          end;
        end;
    else
      ; // Ignore comments, processing instructions, and entity nodes
    end;
    Child := Child.NextSibling;
  end;
end;

procedure ExtractSeeAlsoLinks(SeeAlsoNode: TDOMNode; Element: TFpDocElement);
var
  Child: TDOMNode;
  Elem: TDOMElement;
  TagLower, LinkId, LabelText: string;
begin
  if (SeeAlsoNode = nil) or (Element = nil) then
    Exit;
  Child := SeeAlsoNode.FirstChild;
  while Child <> nil do
  begin
    if Child.NodeType = ELEMENT_NODE then
    begin
      Elem := TDOMElement(Child);
      TagLower := LowerCase(UTF8Encode(Elem.NodeName));
      if TagLower = 'link' then
      begin
        LinkId := Trim(AttrUtf8(Elem, 'id'));
        LabelText := CollapseWhitespace(UTF8Encode(Elem.TextContent));
        Element.AddSeeAlso(LinkId, Trim(LabelText));
      end;
    end;
    Child := Child.NextSibling;
  end;
end;

procedure ParseTopicNode(TopicNode: TDOMElement; Module: TFpDocModule);
var
  Topic: TFpDocTopic;
  TopicName, TagLower: string;
  Child: TDOMNode;
begin
  TopicName := Trim(AttrUtf8(TopicNode, 'name'));
  if TopicName = '' then
    Exit;

  Topic := TFpDocTopic.Create(TopicName);
  Child := TopicNode.FirstChild;
  while Child <> nil do
  begin
    if Child.NodeType = ELEMENT_NODE then
    begin
      TagLower := LowerCase(UTF8Encode(Child.NodeName));
      if TagLower = 'short' then
        ParseRichChildren(Child, Topic.Short, False)
      else if TagLower = 'descr' then
        ParseRichChildren(Child, Topic.Descr, False);
    end;
    Child := Child.NextSibling;
  end;
  Module.AddTopic(Topic);
end;

procedure ParseElementNode(ElemNode: TDOMElement; Module: TFpDocModule);
var
  DocElem: TFpDocElement;
  ElemName, TagLower, ExFile: string;
  Child, NoteChild: TDOMNode;
  RemarkNode: TDocNode;
begin
  ElemName := Trim(AttrUtf8(ElemNode, 'name'));
  if ElemName = '' then
    Exit;

  DocElem := TFpDocElement.Create(ElemName);
  DocElem.LinkTarget := Trim(AttrUtf8(ElemNode, 'link'));

  Child := ElemNode.FirstChild;
  while Child <> nil do
  begin
    if Child.NodeType = ELEMENT_NODE then
    begin
      TagLower := LowerCase(UTF8Encode(Child.NodeName));
      if TagLower = 'short' then
        ParseRichChildren(Child, DocElem.Short, False)
      else if TagLower = 'descr' then
        ParseRichChildren(Child, DocElem.Descr, False)
      else if TagLower = 'errors' then
        ParseRichChildren(Child, DocElem.Errors, False)
      else if TagLower = 'seealso' then
        ExtractSeeAlsoLinks(Child, DocElem)
      else if TagLower = 'example' then
      begin
        ExFile := Trim(AttrUtf8(TDOMElement(Child), 'file'));
        if ExFile <> '' then
          DocElem.AddExampleRef(ExFile);
      end
      else if TagLower = 'notes' then
      begin
        NoteChild := Child.FirstChild;
        while NoteChild <> nil do
        begin
          if (NoteChild.NodeType = ELEMENT_NODE) and
             SameText(UTF8Encode(NoteChild.NodeName), 'note') then
          begin
            RemarkNode := TDocNode.Create(dnkRemark);
            ParseRichChildren(NoteChild, RemarkNode, False);
            DocElem.Descr.AddChild(RemarkNode);
          end;
          NoteChild := NoteChild.NextSibling;
        end;
      end;
    end;
    Child := Child.NextSibling;
  end;

  Module.AddElement(DocElem);
end;

procedure PopulateModuleNode(ModNode: TDOMElement; Module: TFpDocModule);
var
  Child: TDOMNode;
  TagLower: string;
begin
  Child := ModNode.FirstChild;
  while Child <> nil do
  begin
    if Child.NodeType = ELEMENT_NODE then
    begin
      TagLower := LowerCase(UTF8Encode(Child.NodeName));
      if TagLower = 'short' then
        ParseRichChildren(Child, Module.Short, False)
      else if TagLower = 'descr' then
        ParseRichChildren(Child, Module.Descr, False)
      else if TagLower = 'topic' then
        ParseTopicNode(TDOMElement(Child), Module)
      else if TagLower = 'element' then
        ParseElementNode(TDOMElement(Child), Module);
    end;
    Child := Child.NextSibling;
  end;
end;

function FindFirstModuleNode(Root: TDOMElement; out PackageName: string;
  out ModNode: TDOMElement): Boolean;
var
  Child, SubChild: TDOMNode;
  TagLower, SubTag: string;
begin
  Result := False;
  PackageName := '';
  ModNode := nil;

  Child := Root.FirstChild;
  while Child <> nil do
  begin
    if Child.NodeType = ELEMENT_NODE then
    begin
      TagLower := LowerCase(UTF8Encode(Child.NodeName));
      if TagLower = 'package' then
      begin
        SubChild := Child.FirstChild;
        while SubChild <> nil do
        begin
          if SubChild.NodeType = ELEMENT_NODE then
          begin
            SubTag := LowerCase(UTF8Encode(SubChild.NodeName));
            if SubTag = 'module' then
            begin
              PackageName := Trim(AttrUtf8(TDOMElement(Child), 'name'));
              ModNode := TDOMElement(SubChild);
              Exit(True);
            end;
          end;
          SubChild := SubChild.NextSibling;
        end;
      end
      else if TagLower = 'module' then
      begin
        PackageName := '';
        ModNode := TDOMElement(Child);
        Exit(True);
      end;
    end;
    Child := Child.NextSibling;
  end;
end;

function ParseFpDocStream(Stream: TStream; const SourcePath: string): TFpDocModule;
var
  XmlDoc: TXMLDocument;
  Root, ModNode: TDOMElement;
  RootName, PkgName, ModName: string;
begin
  Result := nil;
  XmlDoc := nil;
  try
    ReadXMLFile(XmlDoc, Stream);
    if XmlDoc = nil then
      raise ENikError.CreateFmt('Failed to parse XML document: `%s`', [SourcePath]);

    Root := XmlDoc.DocumentElement;
    if Root = nil then
      raise ENikError.CreateFmt('XML document has no root element: `%s`', [SourcePath]);

    RootName := UTF8Encode(Root.NodeName);
    if not SameText(RootName, 'fpdoc-descriptions') then
      raise ENikError.CreateFmt('Unsupported FPDoc root element `<%s>` in `%s`', [RootName, SourcePath]);

    if not FindFirstModuleNode(Root, PkgName, ModNode) then
      raise ENikError.CreateFmt('No `<module>` element found in `%s`', [SourcePath]);

    ModName := Trim(AttrUtf8(ModNode, 'name'));
    if (ModName = '') and (SourcePath <> '') then
      ModName := ChangeFileExt(ExtractFileName(SourcePath), '');

    Result := TFpDocModule.Create(PkgName, ModName, SourcePath);
    try
      PopulateModuleNode(ModNode, Result);
    except
      Result.Free;
      raise;
    end;
  finally
    XmlDoc.Free;
  end;
end;

class function TFpDocParser.ParseXmlString(const XmlText, SourcePath: string): TFpDocModule;
var
  Stream: TStringStream;
begin
  Stream := TStringStream.Create(XmlText);
  try
    Result := ParseFpDocStream(Stream, SourcePath);
  finally
    Stream.Free;
  end;
end;

class function TFpDocParser.ParseFile(const FilePath: string): TFpDocModule;
var
  Stream: TFileStream;
begin
  if not FileExists(FilePath) then
    raise ENikError.CreateFmt('FPDoc XML file not found: `%s`', [FilePath]);

  Stream := TFileStream.Create(FilePath, fmOpenRead or fmShareDenyNone);
  try
    Result := ParseFpDocStream(Stream, FilePath);
  finally
    Stream.Free;
  end;
end;

class function TFpDocParser.TryParseFile(const FilePath: string; out Module: TFpDocModule;
  out ErrorMsg: string): Boolean;
begin
  Module := nil;
  ErrorMsg := '';
  try
    Module := ParseFile(FilePath);
    Result := Module <> nil;
  except
    on E: Exception do
    begin
      FreeAndNil(Module);
      ErrorMsg := E.Message;
      Result := False;
    end;
  end;
end;

end.
