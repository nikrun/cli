unit nik.lsp.hover.test;

{ fpcunit tests for what a hover shows about a Pascal symbol. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspHoverTests = class(TTestCase)
  published
    procedure TestFormatPascalDeclaration;
    procedure TestDeclarationsOfEachKind;
    procedure TestUnitNameOfABuffer;
    procedure TestUnitHoverWithoutDocs;
    procedure TestNoFpDocWithoutAStore;
    procedure TestSignatureAndDocOfAFile;
  end;

implementation

uses
  CodeToolManager, CodeCache, CodeTree,
  nik.docs.model, nik.paths, nik.fs, nik.testkit, nik.lsp.hover;

const
  DeclSrc =
    'unit hoverdecl;' + LineEnding +                             // 1
    '{$mode objfpc}{$H+}' + LineEnding +                         // 2
    'interface' + LineEnding +                                   // 3
    'type' + LineEnding +                                        // 4
    '  TKind = (kOne, kTwo);' + LineEnding +                     // 5
    '  TBox = class' + LineEnding +                              // 6
    '  private' + LineEnding +                                   // 7
    '    FSize: Integer;' + LineEnding +                         // 8
    '  public' + LineEnding +                                    // 9
    '    property Size: Integer read FSize;' + LineEnding +      // 10
    '  end;' + LineEnding +                                      // 11
    'const' + LineEnding +                                       // 12
    '  Limit = 3;' + LineEnding +                                // 13
    'var' + LineEnding +                                         // 14
    '  Count: Integer;' + LineEnding +                           // 15
    'function Twice(Value: Integer; Extra: Integer=1): Integer;' + LineEnding + // 16
    'implementation' + LineEnding +                              // 17
    'function Twice(Value: Integer; Extra: Integer=1): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := Value * 2 + Extra;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

procedure TLspHoverTests.TestFormatPascalDeclaration;
begin
  AssertEquals('empty', '', FormatPascalDeclaration('   '));
  AssertEquals('default value spaced, no blank before the parenthesis',
    'procedure Run(Count: Integer = 1);', FormatPascalDeclaration('procedure Run(Count: Integer=1 );'));
  AssertEquals('string literal untouched', 'const Sep = ''a=b'';',
    FormatPascalDeclaration('const Sep = ''a=b'' ;'));
end;

procedure TLspHoverTests.TestDeclarationsOfEachKind;
var
  Buf: TCodeBuffer;
  Tool: TCodeTool;
begin
  Buf := CodeToolBoss.CreateFile('hoverdecl.pas');
  Buf.Source := DeclSrc;
  AssertTrue('parsed', CodeToolBoss.Explore(Buf, Tool, False, False));
  AssertEquals('enum value', 'kTwo', FormatSymbolDeclarationFromTool(Tool, Buf, 18, 5));
  AssertEquals('field', 'FSize: Integer;', FormatSymbolDeclarationFromTool(Tool, Buf, 5, 8));
  AssertEquals('property with its type only', 'property Size: Integer',
    FormatSymbolDeclarationFromTool(Tool, Buf, 14, 10));
  AssertEquals('constant', 'const Limit = 3;', FormatSymbolDeclarationFromTool(Tool, Buf, 3, 13));
  AssertEquals('variable', 'Count: Integer;', FormatSymbolDeclarationFromTool(Tool, Buf, 3, 15));
  AssertEquals('function', 'function Twice(Value: Integer; Extra: Integer = 1): Integer;',
    FormatSymbolDeclarationFromTool(Tool, Buf, 10, 16));
  AssertEquals('no tool', '', FormatSymbolDeclarationFromTool(nil, Buf, 10, 16));
end;

procedure TLspHoverTests.TestUnitNameOfABuffer;
var
  Named, Plain: TCodeBuffer;
begin
  Named := CodeToolBoss.CreateFile('hovernamed.pas');
  Named.Source := 'unit HoverNamed;' + LineEnding + 'interface' + LineEnding + 'implementation' +
    LineEnding + 'end.' + LineEnding;
  Plain := CodeToolBoss.CreateFile('hoverplain.inc');
  Plain.Source := 'const X = 1;' + LineEnding;
  AssertEquals('declared name', 'HoverNamed', ResolveUnitNameForCodeBuf(Named, nil));
  AssertEquals('name of the fallback', 'HoverNamed', ResolveUnitNameForCodeBuf(Plain, Named));
  AssertEquals('file name of the fallback', 'hoverplain', ResolveUnitNameForCodeBuf(nil, Plain));
  AssertEquals('nothing', '', ResolveUnitNameForCodeBuf(nil, nil));
end;

procedure TLspHoverTests.TestUnitHoverWithoutDocs;
begin
  AssertEquals('declaration and path',
    '```pascal' + #10 + 'unit Demo;' + #10 + '```' + #10#10 + '`src/demo.pas`',
    FormatUnitHoverWithDocs(nil, 'Demo', 'src/demo.pas'));
  AssertEquals('declaration only', '```pascal' + #10 + 'unit Demo;' + #10 + '```',
    FormatUnitHoverWithDocs(nil, 'Demo', ''));
end;

procedure TLspHoverTests.TestNoFpDocWithoutAStore;
var
  Doc: TResolvedSymbolDoc;
  IsCallable: Boolean;
  ResolvedUnit: string;
begin
  AssertFalse('no store',
    ResolveFpDocForCodeXY(nil, nil, nil, nil, 1, 1, False, Doc, IsCallable, ResolvedUnit));
  AssertFalse('not found', Doc.Found);
  AssertEquals('no summary', '', RenderCompactFpDocSummary(nil, TResolvedSymbolDoc.NotFound, 80));
end;

procedure TLspHoverTests.TestSignatureAndDocOfAFile;
var
  Dir, FilePath, Signature, DocComment: string;
begin
  Dir := UniqueTempDir('nik-lsp-hover-test');
  try
    FilePath := JoinPath(Dir, 'hoverdoc.pas');
    WriteFileTextUtf8(FilePath,
      'unit hoverdoc;' + LineEnding +
      '{$mode objfpc}{$H+}' + LineEnding +
      'interface' + LineEnding +
      '{ Doubles Value. }' + LineEnding +
      'function Twice(Value: Integer): Integer;' + LineEnding +
      'implementation' + LineEnding +
      'function Twice(Value: Integer): Integer;' + LineEnding +
      'begin' + LineEnding +
      '  Result := Value * 2;' + LineEnding +
      'end;' + LineEnding +
      'end.' + LineEnding);
    AssertTrue('signature found', ExtractPascalSymbolSignatureAndDoc(FilePath, FilePath, 5, 10,
      Signature, DocComment));
    AssertEquals('signature', 'function Twice(Value: Integer): Integer;', Signature);
    AssertEquals('doc comment', 'Doubles Value.', DocComment);
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

initialization
  RegisterTest(TLspHoverTests);
end.
