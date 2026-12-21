unit nik.lsp.outline.test;

{ fpcunit tests for the outline of a Pascal source. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspOutlineTests = class(TTestCase)
  published
    procedure TestSymbolsOfAUnit;
    procedure TestKindsOfDeclarations;
    procedure TestASourceWithoutNameOrDeclarations;
    procedure TestDeclarationsOfAnIncludeFile;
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

const
  // By the ordinal value: an enum with assigned values cannot be an array index
  KindNames: array[Ord(lskFile)..Ord(lskTypeParameter)] of string = (
    'file',
    'module',
    'namespace',
    'package',
    'class',
    'method',
    'property',
    'field',
    'constructor',
    'enum',
    'interface',
    'function',
    'variable',
    'constant',
    'string',
    'number',
    'boolean',
    'array',
    'object',
    'key',
    'null',
    'enummember',
    'struct',
    'event',
    'operator',
    'typeparameter');

{ The symbols of Source: indentation by depth, name, kind, detail and the name's position. }
function OutlineOf(const FileName, Source: string): string;
var
  Buf: TCodeBuffer;
  DocSymbols: TLspDocumentSymbolArray;
  WorkspaceSymbols: TPasWorkspaceSymbolArray;
  ModuleName: string;
  UsedUnits: TRpcStringArray;
  I: Integer;
begin
  Buf := CodeToolBoss.CreateFile(FileName);
  Buf.Source := Source;
  ExtractDocumentSymbolsFromBuffer(Buf, DocSymbols, WorkspaceSymbols, ModuleName, UsedUnits);
  Result := ModuleName + ':';
  for I := 0 to High(DocSymbols) do
    Result := Result + LineEnding + IntToStr(DocSymbols[I].ParentIndex) + ' ' + WorkspaceSymbols[I].ContainerName + '/' +
      DocSymbols[I].Name + ' ' + KindNames[Ord(DocSymbols[I].Kind)] + ' [' + DocSymbols[I].Detail + '] ' +
      IntToStr(DocSymbols[I].SelectionRange.StartPos.Line) + ':' +
      IntToStr(DocSymbols[I].SelectionRange.StartPos.Character) + '-' +
      IntToStr(DocSymbols[I].SelectionRange.EndPos.Character) + ' ' +
      IntToStr(DocSymbols[I].Range.StartPos.Line) + '-' + IntToStr(DocSymbols[I].Range.EndPos.Line);
end;

procedure TLspOutlineTests.TestKindsOfDeclarations;
begin
  AssertEquals(
    'Kinds:' + LineEnding +
    '-1 /TLater class [forward] 4:2-8 4-4' + LineEnding +
    '-1 /ILater interface [interface] 5:2-8 5-7' + LineEnding +
    '1 ILater/Go method [] 6:14-16 6-6' + LineEnding +
    '-1 /TPoint struct [record] 8:2-8 8-12' + LineEnding +
    '3 TPoint/X field [Integer] 9:4-5 9-9' + LineEnding +
    '3 TPoint/Y field [Integer] 9:7-8 9-9' + LineEnding +
    '3 TPoint/Kind field [Byte] 10:9-13 10-10' + LineEnding +
    '3 TPoint/Z field [Byte] 11:10-11 11-11' + LineEnding +
    '-1 /TAlias class [Integer] 13:2-8 13-13' + LineEnding +
    '-1 /PPoint class [type] 14:2-8 14-14' + LineEnding +
    '-1 /TList class [class] 15:10-15 15-17' + LineEnding +
    '10 TList/Item field [T] 16:4-8 16-16' + LineEnding +
    '-1 /TLater class [class] 18:2-8 18-26' + LineEnding +
    '12 TLater/TInner enum [enum] 20:9-15 20-20' + LineEnding +
    '13 TInner/iOne enummember [TInner] 20:19-23 20-20' + LineEnding +
    '12 TLater/Size constant [const] 21:10-14 21-21' + LineEnding +
    '12 TLater/Shared field [string] 22:14-20 22-22' + LineEnding +
    '12 TLater/Create constructor [] 23:16-22 23-23' + LineEnding +
    '12 TLater/Destroy method [] 24:15-22 24-24' + LineEnding +
    '12 TLater/Make method [TLater] 25:19-23 25-25' + LineEnding +
    '-1 /SText constant [const] 28:2-7 28-28' + LineEnding +
    '-1 /Global property [Integer] 29:9-15 29-29' + LineEnding +
    '-1 TLater/TLater.Create constructor [] 31:12-18 31-31',
    OutlineOf('kinds.pas',
    'unit Kinds;' + LineEnding +
    '{$mode objfpc}{$H+}{$modeswitch advancedrecords}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TLater = class;' + LineEnding +
    '  ILater = interface' + LineEnding +
    '    procedure Go;' + LineEnding +
    '  end;' + LineEnding +
    '  TPoint = record' + LineEnding +
    '    X, Y: Integer;' + LineEnding +
    '    case Kind: Byte of' + LineEnding +
    '      0: (Z: Byte);' + LineEnding +
    '  end;' + LineEnding +
    '  TAlias = Integer;' + LineEnding +
    '  PPoint = ^TPoint;' + LineEnding +
    '  generic TList<T> = class' + LineEnding +
    '    Item: T;' + LineEnding +
    '  end;' + LineEnding +
    '  TLater = class' + LineEnding +
    '  public' + LineEnding +
    '    type TInner = (iOne);' + LineEnding +
    '    const Size = 2;' + LineEnding +
    '    class var Shared: string;' + LineEnding +
    '    constructor Create;' + LineEnding +
    '    destructor Destroy; override;' + LineEnding +
    '    class function Make: TLater; static;' + LineEnding +
    '  end;' + LineEnding +
    'resourcestring' + LineEnding +
    '  SText = ''text'';' + LineEnding +
    'property Global: Integer read GetGlobal;' + LineEnding +
    'implementation' + LineEnding +
    'constructor TLater.Create; begin end;' + LineEnding +
    'end.' + LineEnding));
end;

procedure TLspOutlineTests.TestASourceWithoutNameOrDeclarations;
begin
  AssertEquals('the name of the file', 'nameless:', OutlineOf('nameless.pas', 'begin' + LineEnding + 'end.' + LineEnding));
  AssertEquals('an empty source', 'nothing:', OutlineOf('nothing.pas', ''));
end;

procedure TLspOutlineTests.TestDeclarationsOfAnIncludeFile;
begin
  CodeToolBoss.CreateFile('outlined_part.inc').Source := 'const Included = 1;' + LineEnding;
  AssertEquals('only what the unit itself declares',
    'Including:' + LineEnding +
    '-1 /Own constant [const] 3:6-9 3-3',
    OutlineOf('including.pas',
    'unit Including;' + LineEnding +
    'interface' + LineEnding +
    '{$I outlined_part.inc}' + LineEnding +
    'const Own = 1;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding));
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
