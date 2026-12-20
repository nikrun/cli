unit nik.lsp.outline.test;

{ fpcunit tests for the outline of a Pascal source. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspOutlineTests = class(TTestCase)
  published
    procedure TestSymbolsOfAUnit;
    procedure TestNoBuffer;
  end;

implementation

uses
  CodeToolManager, CodeCache,
  nik.protocol.rpc.lsp.types, nik.protocol.rpc.types, nik.lsp.outline;

procedure TLspOutlineTests.TestSymbolsOfAUnit;
var
  Buf: TCodeBuffer;
  DocSymbols: TLspDocumentSymbolArray;
  WorkspaceSymbols: TPasWorkspaceSymbolArray;
  ModuleName, Outline: string;
  UsedUnits: TRpcStringArray;
  I: Integer;
begin
  Buf := CodeToolBoss.CreateFile('outlined.pas');
  Buf.Source :=
    'unit Outlined;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'uses SysUtils;' + LineEnding +
    'type' + LineEnding +
    '  TColor = (clRed, clBlue);' + LineEnding +
    '  TShape = class' + LineEnding +
    '  private' + LineEnding +
    '    FSize: Integer;' + LineEnding +
    '  public' + LineEnding +
    '    procedure Draw;' + LineEnding +
    '    property Size: Integer read FSize;' + LineEnding +
    '  end;' + LineEnding +
    'const' + LineEnding +
    '  Limit = 3;' + LineEnding +
    'var' + LineEnding +
    '  Count: Integer;' + LineEnding +
    'function Run: Integer;' + LineEnding +
    'implementation' + LineEnding +
    'uses Classes, SysUtils;' + LineEnding +
    'procedure TShape.Draw;' + LineEnding +
    'begin' + LineEnding +
    'end;' + LineEnding +
    'function Run: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := Limit;' + LineEnding +
    'end;' + LineEnding +
    'end.' + LineEnding;

  ExtractDocumentSymbolsFromBuffer(Buf, DocSymbols, WorkspaceSymbols, ModuleName, UsedUnits);

  AssertEquals('module name', 'Outlined', ModuleName);
  AssertEquals('used units', 2, Length(UsedUnits));
  AssertEquals('interface unit', 'SysUtils', UsedUnits[0]);
  AssertEquals('implementation unit', 'Classes', UsedUnits[1]);

  Outline := '';
  for I := 0 to High(DocSymbols) do
    Outline := Outline + DocSymbols[I].Name + '(' + DocSymbols[I].Detail + ')@' +
      IntToStr(DocSymbols[I].ParentIndex) + '; ';
  AssertEquals('outline',
    'TColor(enum)@-1; clRed(TColor)@0; clBlue(TColor)@0; TShape(class)@-1; FSize(Integer)@3; ' +
    'Draw()@3; Size(Integer)@3; Limit(const)@-1; Count(Integer)@-1; Run(Integer)@-1; ' +
    'TShape.Draw()@-1; Run(Integer)@-1; ', Outline);
  AssertTrue('enum', DocSymbols[0].Kind = lskEnum);
  AssertTrue('enum member', DocSymbols[1].Kind = lskEnumMember);
  AssertTrue('class', DocSymbols[3].Kind = lskClass);
  AssertTrue('field', DocSymbols[4].Kind = lskField);
  AssertTrue('method', DocSymbols[5].Kind = lskMethod);
  AssertTrue('property', DocSymbols[6].Kind = lskProperty);
  AssertTrue('constant', DocSymbols[7].Kind = lskConstant);
  AssertTrue('variable', DocSymbols[8].Kind = lskVariable);
  AssertTrue('function', DocSymbols[9].Kind = lskFunction);
  AssertTrue('method body', DocSymbols[10].Kind = lskMethod);
  AssertEquals('name of TShape', 6, DocSymbols[3].SelectionRange.StartPos.Line);
  AssertEquals('name column of TShape', 2, DocSymbols[3].SelectionRange.StartPos.Character);
  AssertEquals('class spans its end', 12, DocSymbols[3].Range.EndPos.Line);

  AssertEquals('one workspace symbol per document symbol', Length(DocSymbols), Length(WorkspaceSymbols));
  AssertEquals('field container', 'TShape', WorkspaceSymbols[4].ContainerName);
  AssertEquals('lowercase name', 'fsize', WorkspaceSymbols[4].NameLower);
  AssertEquals('method body container', 'TShape', WorkspaceSymbols[10].ContainerName);
end;

procedure TLspOutlineTests.TestNoBuffer;
var
  DocSymbols: TLspDocumentSymbolArray;
  WorkspaceSymbols: TPasWorkspaceSymbolArray;
  ModuleName: string;
  UsedUnits: TRpcStringArray;
begin
  ExtractDocumentSymbolsFromBuffer(nil, DocSymbols, WorkspaceSymbols, ModuleName, UsedUnits);
  AssertEquals('no symbols', 0, Length(DocSymbols));
  AssertEquals('no module', '', ModuleName);
end;

initialization
  RegisterTest(TLspOutlineTests);
end.
