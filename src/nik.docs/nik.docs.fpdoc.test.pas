unit nik.docs.fpdoc.test;

{ fpcunit tests for nik.docs.fpdoc: parsing FPDoc XML modules, encodings, tags,
  elements, topics, and direct child lookup. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.docs.model, nik.docs.fpdoc;

type
  TNikDocsFpDocTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestParsesElementsTopicsTagsAndDirectChildren;
    procedure TestDecodesIso88591AndHandlesCommentHeader;
    procedure TestRejectsDocprojectAndModulelessXmlCleanly;
  end;

implementation

uses
  nik.paths, nik.fs, nik.testkit;

procedure TNikDocsFpDocTests.SetUp;
begin
  FDir := UniqueTempDir('nik-docs-fpdoc');
  EnsureDirExists(FDir);
end;

procedure TNikDocsFpDocTests.TearDown;
begin
  DeleteDirectoryRecursive(FDir);
end;

procedure TNikDocsFpDocTests.TestParsesElementsTopicsTagsAndDirectChildren;
const
  XmlSample =
    '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<fpdoc-descriptions>'#10 +
    '<package name="rtl">'#10 +
    '<module name="demo">'#10 +
    '  <short>Demo unit summary.</short>'#10 +
    '  <descr><p>Overview of <file>demo</file>.</p></descr>'#10 +
    '  <topic name="Intro">'#10 +
    '    <short>Topic summary.</short>'#10 +
    '    <descr><p>See <link id="Format"/> and <url href="https://nikrun.dev">Nikrun</url>.</p></descr>'#10 +
    '  </topic>'#10 +
    '  <element name="Format">'#10 +
    '    <short>Format text with <b>bold</b> and <var>Args</var>.</short>'#10 +
    '    <descr>'#10 +
    '      <p>Paragraph one.</p>'#10 +
    '      <code>'#10 +
    '        S := Format(''%s'', [Name]);'#10 +
    '      </code>'#10 +
    '      <remark>Watch indices.</remark>'#10 +
    '      <ul><li>One</li><li>Two</li></ul>'#10 +
    '      <dl><dt>Fmt</dt><dd>Pattern</dd></dl>'#10 +
    '      <table>'#10 +
    '        <th><td>ColA</td><td>ColB</td></th>'#10 +
    '        <tr><td>1</td><td>2</td></tr>'#10 +
    '      </table>'#10 +
    '    </descr>'#10 +
    '    <errors>Raises <link id="EConvertError"/>.</errors>'#10 +
    '    <seealso>'#10 +
    '      <link id="Trim"/>'#10 +
    '      <link id="#rtl.classes.TStrings">Strings</link>'#10 +
    '    </seealso>'#10 +
    '    <example file="demoex/ex01"/>'#10 +
    '  </element>'#10 +
    '  <element name="Format.Fmt"><short>Format pattern.</short></element>'#10 +
    '  <element name="Format.Args"><short>Open array of args.</short></element>'#10 +
    '  <element name="Format.Result"><short>Formatted result string.</short></element>'#10 +
    '  <element name="Format.Args.Nested"><short>Grandchild should stay excluded.</short></element>'#10 +
    '  <element name="TFoo.Reset" link="TBaseFoo.Reset"/>'#10 +
    '</module>'#10 +
    '</package>'#10 +
    '</fpdoc-descriptions>';
var
  ModObj: TFpDocModule;
  Elem, LinkElem: TFpDocElement;
  Topic: TFpDocTopic;
  Children: TFpDocElementArray;
begin
  ModObj := TFpDocParser.ParseXmlString(XmlSample, 'demo.xml');
  try
    AssertTrue(ModObj is TFpDocEntry);
    AssertEquals('rtl', ModObj.PackageName);
    AssertEquals('demo', ModObj.ModuleName);
    AssertTrue(ModObj.HasOwnContent);
    AssertTrue(ModObj.Short.HasVisibleContent);
    AssertTrue(ModObj.Descr.HasVisibleContent);

    Topic := ModObj.FindTopic('intro');
    AssertNotNull(Topic);
    AssertTrue(Topic is TFpDocEntry);
    AssertEquals('Intro', Topic.Name);
    AssertTrue(Topic.Short.HasVisibleContent);

    Elem := ModObj.FindElement('format');
    AssertNotNull(Elem);
    AssertTrue(Elem is TFpDocEntry);
    AssertEquals('Format', Elem.Name);
    AssertTrue(Elem.HasOwnContent);
    AssertTrue(Elem.Short.HasVisibleContent);
    AssertTrue(Elem.Descr.HasVisibleContent);
    AssertTrue(Elem.Errors.HasVisibleContent);
    AssertEquals(2, Length(Elem.SeeAlso));
    AssertEquals('Trim', Elem.SeeAlso[0].Id);
    AssertEquals('#rtl.classes.TStrings', Elem.SeeAlso[1].Id);
    AssertEquals('Strings', Elem.SeeAlso[1].LabelText);
    AssertEquals(1, Length(Elem.ExampleRefs));
    AssertEquals('demoex/ex01', Elem.ExampleRefs[0]);

    Children := ModObj.CollectDirectChildren('Format');
    AssertEquals(3, Length(Children));

    LinkElem := ModObj.FindElement('tfoo.reset');
    AssertNotNull(LinkElem);
    AssertEquals('TBaseFoo.Reset', LinkElem.LinkTarget);
    AssertFalse(LinkElem.HasOwnContent);
  finally
    ModObj.Free;
  end;
end;

procedure TNikDocsFpDocTests.TestDecodesIso88591AndHandlesCommentHeader;
var
  XmlPath: string;
  RawBytes: RawByteString;
  Stream: TFileStream;
  ModObj: TFpDocModule;
  Elem: TFpDocElement;
  ErrMsg: string;
begin
  XmlPath := JoinPath(FDir, 'iso.xml');
  // Mimic sysutils.xml's stray comment close and ISO8859-1 umlauts (a-umlaut $E4, o-umlaut $F6, u-umlaut $FC)
  RawBytes :=
    '<?xml version="1.0" encoding="ISO-8859-1"?>'#10 +
    '<fpdoc-descriptions>'#10 +
    '<!-- Header comment. --> Stray license text -->'#10 +
    '<package name="rtl">'#10 +
    '<module name="iso">'#10 +
    '<element name="UmlautProc">'#10 +
    '<short>Gr' + #$FC + #$DF + 'e f' + #$FC + 'r ' + #$E4 + #$F6 + '.</short>'#10 +
    '</element>'#10 +
    '</module>'#10 +
    '</package>'#10 +
    '</fpdoc-descriptions>';

  Stream := TFileStream.Create(XmlPath, fmCreate);
  try
    if Length(RawBytes) > 0 then
      Stream.WriteBuffer(RawBytes[1], Length(RawBytes));
  finally
    Stream.Free;
  end;

  ModObj := nil;
  AssertTrue(ErrMsg, TFpDocParser.TryParseFile(XmlPath, ModObj, ErrMsg));
  try
    AssertNotNull(ModObj);
    Elem := ModObj.FindElement('UmlautProc');
    AssertNotNull(Elem);
    AssertTrue(Elem.Short.ChildCount > 0);
    AssertEquals('Gr'#$C3#$BC#$C3#$9F'e f'#$C3#$BC'r '#$C3#$A4#$C3#$B6'.', Elem.Short.ChildAt(0).Text);
  finally
    ModObj.Free;
  end;
end;

procedure TNikDocsFpDocTests.TestRejectsDocprojectAndModulelessXmlCleanly;
var
  ProjPath, EmptyModPath, ErrMsg: string;
  ModObj: TFpDocModule;
begin
  ProjPath := JoinPath(FDir, 'rtl-project.xml');
  WriteFileTextUtf8(ProjPath, '<docproject><options/></docproject>');
  ModObj := nil;
  AssertFalse(TFpDocParser.TryParseFile(ProjPath, ModObj, ErrMsg));
  AssertNull(ModObj);
  AssertTrue(Pos('docproject', ErrMsg) > 0);

  EmptyModPath := JoinPath(FDir, 'rtl.xml');
  WriteFileTextUtf8(EmptyModPath,
    '<fpdoc-descriptions><package name="rtl"><description/></package></fpdoc-descriptions>');
  AssertFalse(TFpDocParser.TryParseFile(EmptyModPath, ModObj, ErrMsg));
  AssertNull(ModObj);
  AssertTrue(Pos('<module>', ErrMsg) > 0);
end;

initialization
  RegisterTest(TNikDocsFpDocTests);

end.
