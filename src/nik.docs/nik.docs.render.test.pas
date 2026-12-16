unit nik.docs.render.test;

{ fpcunit tests for nik.docs.render: TDocRenderer hierarchy (Markdown, PlainText,
  and custom subclasses), TDocRenderOptions helpers, tables, definition lists,
  links, <printshort>, errors, and examples. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.docs.model, nik.docs.store, nik.docs.render;

type
  TNikDocsRenderTests = class(TTestCase)
  private
    FRoot: string;
    FStore: TNikDocsStore;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestMarkdownNodesTablesDefListsAndAngleBracketEscaping;
    procedure TestSymbolMarkdownWithPrintShortExamplesAndErrorFilter;
    procedure TestSymbolPlainTextRenderingAndLinkFormatting;
    procedure TestCustomDocRendererSubclassPolymorphism;
  end;

implementation

uses
  nik.types, nik.paths, nik.fs, nik.testkit;

type
  THeadingUpperRenderer = class(TPlainTextDocRenderer)
  protected
    function FormatSection(const Heading, Body: string;
      InlineHeading: Boolean): string; override;
    function FormatSeeAlsoSection(const Labels: TStringArray): string; override;
  end;

function THeadingUpperRenderer.FormatSection(const Heading, Body: string;
  InlineHeading: Boolean): string;
begin
  Result := '[' + UpperCase(Heading) + '] ' + Trim(Body);
end;

function THeadingUpperRenderer.FormatSeeAlsoSection(const Labels: TStringArray): string;
begin
  Result := '[LINKS] ' + JoinCommaSeparated(Labels);
end;

procedure TNikDocsRenderTests.SetUp;
var
  XmlDir, ExDir: string;
begin
  FRoot := UniqueTempDir('nik-docs-render');
  XmlDir := JoinPath(FRoot, 'xml');
  ExDir := JoinPath(FRoot, 'examples');
  EnsureDirExists(XmlDir);
  EnsureDirExists(JoinPath(ExDir, 'sysex'));

  WriteFileTextUtf8(JoinPath(XmlDir, 'sysutils.xml'),
    '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<fpdoc-descriptions>'#10 +
    '<package name="rtl">'#10 +
    '<module name="sysutils">'#10 +
    '  <element name="TrimLeft"><short>Trim leading whitespace.</short></element>'#10 +
    '  <element name="Format">'#10 +
    '    <short>Formats arguments with <var>Fmt</var> and <b>bold</b> or <i>italic</i>.</short>'#10 +
    '    <descr>'#10 +
    '      <p>Use <link id="#rtl.sysutils.TrimLeft"/> or <url href="https://nikrun.dev">Site</url>. Keep &lt;T&gt; if a &lt; b.</p>'#10 +
    '      <p>Summary of helper: <printshort id="#rtl.sysutils.TrimLeft"/></p>'#10 +
    '      <code>'#10 +
    '        S := Format(''%s'', [Arg]);'#10 +
    '        WriteLn(S);'#10 +
    '      </code>'#10 +
    '      <remark>Check indices.</remark>'#10 +
    '      <dl><dt>%s</dt><dd>String value</dd></dl>'#10 +
    '      <table>'#10 +
    '        <th><td>Code</td><td>Meaning | Hint</td></th>'#10 +
    '        <tr><td>c</td><td>Currency</td></tr>'#10 +
    '      </table>'#10 +
    '    </descr>'#10 +
    '    <errors>None.</errors>'#10 +
    '    <seealso><link id="#rtl.sysutils.TrimLeft"/><link id="FormatBuf"/></seealso>'#10 +
    '    <example file="sysex/ex1"/>'#10 +
    '    <example file="sysex/longex"/>'#10 +
    '  </element>'#10 +
    '  <element name="Format.Fmt"><short>Format pattern.</short></element>'#10 +
    '  <element name="Format.Result"><short>Formatted string.</short></element>'#10 +
    '</module>'#10 +
    '</package>'#10 +
    '</fpdoc-descriptions>');

  WriteFileTextUtf8(JoinPath(ExDir, JoinPath('sysex', 'ex1.pp')),
    'program ex1;'#10'begin'#10'  WriteLn(Format(''%d'', [42]));'#10'end.'#10);
  WriteFileTextUtf8(JoinPath(ExDir, JoinPath('sysex', 'longex.pp')),
    'line1'#10'line2'#10'line3'#10'line4'#10'line5'#10'line6'#10);

  FStore := TNikDocsStore.CreateFromRootDir(FRoot);
  AssertNotNull(FStore);
end;

procedure TNikDocsRenderTests.TearDown;
begin
  FStore.Free;
  DeleteDirectoryRecursive(FRoot);
end;

procedure TNikDocsRenderTests.TestMarkdownNodesTablesDefListsAndAngleBracketEscaping;
var
  Doc: TResolvedSymbolDoc;
  Opts: TDocRenderOptions;
  Md: string;
begin
  Doc := FStore.ResolveSymbol('sysutils', 'Format', [], False);
  AssertTrue(Doc.Found);

  Opts := TDocRenderOptions.ForUnitHover(FStore, 'sysutils');
  Opts.IncludeParams := False;
  Opts.IncludeSeeAlso := False;

  Md := RenderSymbolDocMarkdown(Doc, Opts);
  AssertTrue(Pos('`Fmt`', Md) > 0);
  AssertTrue(Pos('**bold**', Md) > 0);
  AssertTrue(Pos('*italic*', Md) > 0);
  AssertTrue(Pos('`TrimLeft`', Md) > 0);
  AssertTrue(Pos('[Site](https://nikrun.dev)', Md) > 0);
  AssertTrue(Pos('\<T>', Md) > 0);
  AssertTrue(Pos('a < b', Md) > 0);
  AssertTrue(Pos('Summary of helper: Trim leading whitespace.', Md) > 0);
  AssertTrue(Pos('```pascal'#10'S := Format(''%s'', [Arg]);', Md) > 0);
  AssertTrue(Pos('> **Note:** Check indices.', Md) > 0);
  AssertTrue(Pos('- **%s** '#$E2#$80#$94' String value', Md) > 0);
  AssertTrue(Pos('| Code | Meaning \| Hint |', Md) > 0);
  AssertTrue(Pos('| --- | --- |', Md) > 0);
  AssertTrue(Pos('| c | Currency |', Md) > 0);
end;

procedure TNikDocsRenderTests.TestSymbolMarkdownWithPrintShortExamplesAndErrorFilter;
var
  Doc: TResolvedSymbolDoc;
  Opts: TDocRenderOptions;
  Md: string;
begin
  Doc := FStore.ResolveSymbol('sysutils', 'Format', [], True);
  AssertTrue(Doc.Found);

  Opts := TDocRenderOptions.ForLspHover(FStore, 'sysutils');
  Opts.MaxExampleLines := 5; // Includes ex1 (4 lines), excludes longex (6 lines)

  Md := RenderSymbolDocMarkdown(Doc, Opts);
  AssertTrue(Pos('**Parameters**', Md) > 0);
  AssertTrue(Pos('- `Fmt` '#$E2#$80#$94' Format pattern.', Md) > 0);
  AssertTrue(Pos('**Returns:** Formatted string.', Md) > 0);
  // "None." placeholder is skipped when SkipEmptyErrors = True
  AssertEquals(0, Pos('**Errors**', Md));
  AssertTrue(Pos('**Example (sysex/ex1)**', Md) > 0);
  AssertEquals(0, Pos('sysex/longex', Md));
  AssertTrue(Pos('**See also:** `TrimLeft`, `FormatBuf`', Md) > 0);
end;

procedure TNikDocsRenderTests.TestSymbolPlainTextRenderingAndLinkFormatting;
var
  Doc: TResolvedSymbolDoc;
  Opts: TDocRenderOptions;
  Plain: string;
begin
  AssertEquals('TrimLeft', TDocLink.Create('#rtl.sysutils.TrimLeft').DisplayLabel('sysutils'));
  AssertEquals('sysutils.TrimLeft', TDocLink.Create('#rtl.sysutils.TrimLeft').DisplayLabel('classes'));
  AssertEquals('CustomLabel', TDocLink.Create('#rtl.sysutils.TrimLeft', 'CustomLabel').DisplayLabel('classes'));

  Doc := FStore.ResolveSymbol('sysutils', 'Format', [], True);
  Opts := TDocRenderOptions.ForLspHover(FStore, 'sysutils');
  Opts.MaxExampleLines := 5;

  Plain := RenderSymbolDocPlainText(Doc, Opts);
  AssertTrue(Pos('Parameters:', Plain) > 0);
  AssertTrue(Pos('Returns: Formatted string.', Plain) > 0);
  AssertTrue(Pos('Example (sysex/ex1):', Plain) > 0);
  AssertTrue(Pos('See also: TrimLeft, FormatBuf', Plain) > 0);
end;

procedure TNikDocsRenderTests.TestCustomDocRendererSubclassPolymorphism;
var
  Doc: TResolvedSymbolDoc;
  Opts: TDocRenderOptions;
  Renderer: TDocRenderer;
  OutText: string;
begin
  Doc := FStore.ResolveSymbol('sysutils', 'Format', [], True);
  Opts := TDocRenderOptions.ForLspHover(FStore, 'sysutils');
  Opts.MaxExampleLines := 5;

  Renderer := THeadingUpperRenderer.Create;
  try
    OutText := Renderer.RenderSymbol(Doc, Opts);
    AssertTrue(Pos('[RETURNS] Formatted string.', OutText) > 0);
    AssertTrue(Pos('[EXAMPLE (SYSEX/EX1)]', OutText) > 0);
    AssertTrue(Pos('[LINKS] TrimLeft, FormatBuf', OutText) > 0);
  finally
    Renderer.Free;
  end;

  Opts := TDocRenderOptions.ForCompletion(FStore, 'sysutils');
  AssertFalse(Opts.IncludeDescr);
  AssertFalse(Opts.IncludeParams);
  AssertFalse(Opts.IncludeExamples);
  OutText := RenderSymbolDocMarkdown(Doc, Opts);
  AssertTrue(Pos('Formats arguments with `Fmt`', OutText) > 0);
  AssertEquals(0, Pos('**Parameters**', OutText));

  Opts := TDocRenderOptions.ForInspect(FStore, 'sysutils', True);
  AssertTrue(Opts.IncludeDescr);
  AssertTrue(Opts.IncludeParams);
  AssertFalse(Opts.IncludeExamples);
  OutText := RenderSymbolDocPlainText(Doc, Opts);
  AssertTrue(Pos('Parameters:', OutText) > 0);
  AssertEquals(0, Pos('Example (', OutText));
end;

initialization
  RegisterTest(TNikDocsRenderTests);

end.
