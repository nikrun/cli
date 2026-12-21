unit nik.lsp.interfaceunit.test;

{ fpcunit tests for the interface of a unit as a table of symbols. }

interface

uses
  fpcunit, testregistry;

type
  TLspInterfaceUnitTests = class(TTestCase)
  published
    procedure TestSymbolsOfAnInterface;
    procedure TestTheFirstOfANameStays;
    procedure TestNothingToRead;
    procedure TestSimpleTypeNames;
  end;

implementation

uses
  SysUtils, CodeToolManager, CodeCache, nik.lsp.interfaceunit;

const
  KindNames: array[TPasInterfaceSymbolKind] of string = ('type', 'class', 'interface', 'struct', 'enum',
    'enum member', 'constant', 'variable', 'field', 'property', 'function', 'method');

function SymbolText(const Sym: TPasInterfaceSymbol): string;
begin
  Result := Sym.NameLower + ' ' + KindNames[Sym.Kind] + ' [' + Sym.TypeNameLower + ']';
  if Sym.IsReadOnly then
    Result := Result + ' readonly';
  if Sym.IsStatic then
    Result := Result + ' static';
  if Sym.IsDeprecated then
    Result := Result + ' deprecated';
end;

{ The names in Names (Type.Member or a top symbol), a line each: what Iface knows of them. }
function Describe(Iface: TPasInterfaceUnit; const Names: array of string): string;
var
  I, DotPos: Integer;
  Sym: TPasInterfaceSymbol;
  Known: Boolean;
  Owner: TPasInterfaceType;
begin
  Result := '';
  for I := Low(Names) to High(Names) do
  begin
    DotPos := Pos('.', Names[I]);
    if DotPos = 0 then
      Known := Iface.FindTopSymbol(Names[I], Sym)
    else
    begin
      Owner := Iface.FindType(Copy(Names[I], 1, DotPos - 1));
      Known := (Owner <> nil) and Owner.FindMember(Copy(Names[I], DotPos + 1, MaxInt), Sym);
    end;
    if I > Low(Names) then
      Result := Result + LineEnding;
    if Known then
      Result := Result + SymbolText(Sym)
    else
      Result := Result + Names[I] + ' unknown';
  end;
end;

function ReadInterface(const FileName, Source: string): TPasInterfaceUnit;
var
  Buf: TCodeBuffer;
begin
  Buf := CodeToolBoss.CreateFile(FileName);
  Buf.Source := Source;
  Result := TPasInterfaceUnit.Create(ChangeFileExt(FileName, ''), FileName);
  ExtractInterfaceUnitFromBuffer(Buf, Result);
end;

procedure TLspInterfaceUnitTests.TestSymbolsOfAnInterface;
var
  Iface: TPasInterfaceUnit;
begin
  Iface := ReadInterface('members.pas',
    'unit Members;' + LineEnding +
    '{$mode objfpc}{$H+}{$modeswitch advancedrecords}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TColor = (clRed, clBlue);' + LineEnding +
    '  TAlias = Integer deprecated;' + LineEnding +
    '  TShape = class;' + LineEnding +
    '  IShape = interface(IUnknown)' + LineEnding +
    '    procedure Draw;' + LineEnding +
    '  end;' + LineEnding +
    '  TPoint = record' + LineEnding +
    '    X: Integer;' + LineEnding +
    '    case Byte of' + LineEnding +
    '      0: (Z: Byte);' + LineEnding +
    '  end;' + LineEnding +
    '  TShape = class(TBase, IShape)' + LineEnding +
    '  private' + LineEnding +
    '    FSize: Integer;' + LineEnding +
    '  public' + LineEnding +
    '    type TInner = (iOne);' + LineEnding +
    '    const Limit: Byte = 2;' + LineEnding +
    '    class var Shared: string;' + LineEnding +
    '    constructor Create;' + LineEnding +
    '    class function Make: TShape; static;' + LineEnding +
    '    procedure Old; deprecated;' + LineEnding +
    '    property Size: Integer read FSize;' + LineEnding +
    '    property Color: TColor read FColor write FColor;' + LineEnding +
    '  end;' + LineEnding +
    'const' + LineEnding +
    '  Three = 3;' + LineEnding +
    'var' + LineEnding +
    '  Shapes: array of TShape;' + LineEnding +
    '  Current: TShape;' + LineEnding +
    'function Find(const Name: string): TShape;' + LineEnding +
    'procedure Run;' + LineEnding +
    'implementation' + LineEnding +
    'var Hidden: Integer;' + LineEnding +
    'end.' + LineEnding);
  try
    AssertEquals(
      'tcolor enum [tcolor]' + LineEnding +
      'clred enum member [tcolor] readonly' + LineEnding +
      'clblue enum member [tcolor] readonly' + LineEnding +
      'talias type [talias] deprecated' + LineEnding +
      'tshape class [tshape]' + LineEnding +
      'ishape interface [ishape]' + LineEnding +
      'draw method []' + LineEnding +
      'tpoint struct [tpoint]' + LineEnding +
      'x field [integer]' + LineEnding +
      'z field [byte]' + LineEnding +
      'fsize field [integer]' + LineEnding +
      'tinner enum [tinner]' + LineEnding +
      'tinner unknown' + LineEnding +
      'ione enum member [tinner] readonly' + LineEnding +
      'limit constant [byte] readonly static' + LineEnding +
      'shared field [string] static' + LineEnding +
      'create method [tshape]' + LineEnding +
      'make method [tshape] static' + LineEnding +
      'old method [] deprecated' + LineEnding +
      'size property [integer] readonly' + LineEnding +
      'color property [tcolor]' + LineEnding +
      'three constant [] readonly' + LineEnding +
      'shapes variable []' + LineEnding +
      'current variable [tshape]' + LineEnding +
      'find function [tshape]' + LineEnding +
      'run function []' + LineEnding +
      'hidden unknown',
      Describe(Iface, ['tcolor', 'clred', 'tcolor.clblue', 'talias', 'tshape', 'ishape', 'ishape.draw', 'tpoint',
        'tpoint.x', 'tpoint.z', 'tshape.fsize', 'tshape.tinner', 'tinner', 'ione', 'tshape.limit', 'tshape.shared',
        'tshape.create', 'tshape.make', 'tshape.old', 'tshape.size', 'tshape.color', 'three', 'shapes', 'current',
        'find', 'run', 'hidden']));
    AssertEquals('the class behind its forward declaration', 'tbase', Iface.FindType('tshape').ParentNameLower);
    AssertTrue('keeps its kind', Iface.FindType('tshape').Kind = piskClass);
    AssertEquals('iunknown', Iface.FindType('ishape').ParentNameLower);
    AssertNotNull('an enumeration has members', Iface.FindType('tcolor'));
    AssertNull('an alias has none', Iface.FindType('talias'));
  finally
    Iface.Free;
  end;
end;

procedure TLspInterfaceUnitTests.TestTheFirstOfANameStays;
var
  Iface: TPasInterfaceUnit;
  Sym: TPasInterfaceSymbol;
  Known: TPasInterfaceType;
begin
  Iface := ReadInterface('overloads.pas',
    'unit Overloads;' + LineEnding +
    'interface' + LineEnding +
    'function Pick(A: Integer): Integer; overload;' + LineEnding +
    'function Pick(A: string): string; overload;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding);
  try
    AssertTrue(Iface.FindTopSymbol('pick', Sym));
    AssertEquals('integer', Sym.TypeNameLower);
    AssertNull('no name, no type', Iface.FindOrCreateType('', piskClass));
    AssertNull(Iface.FindType(''));
    Known := Iface.FindOrCreateType('tany', piskType);
    AssertSame('the type is known', Known, Iface.FindOrCreateType('tany', piskClass));
    AssertTrue('its kind becomes the more exact one', Known.Kind = piskClass);
    AssertSame(Known, Iface.FindOrCreateType('tany', piskStruct));
    AssertTrue('and stays', Known.Kind = piskClass);
  finally
    Iface.Free;
  end;
end;

procedure TLspInterfaceUnitTests.TestNothingToRead;
var
  Iface: TPasInterfaceUnit;
  Sym: TPasInterfaceSymbol;
begin
  // Neither raises
  ExtractInterfaceUnitFromBuffer(CodeToolBoss.CreateFile('unread.pas'), nil);
  Iface := TPasInterfaceUnit.Create('none', 'none.pas');
  try
    ExtractInterfaceUnitFromBuffer(nil, Iface);
    AssertFalse(Iface.FindTopSymbol('none', Sym));
    AssertEquals('nothing found', '', Sym.NameLower);
  finally
    Iface.Free;
  end;
end;

procedure TLspInterfaceUnitTests.TestSimpleTypeNames;
begin
  AssertEquals('integer', ExtractSimpleTypeNameLower(': Integer'));
  AssertEquals('without the unit', 'tlist', ExtractSimpleTypeNameLower('Classes.TList'));
  AssertEquals('without the parameter modifier', 'string', ExtractSimpleTypeNameLower('const string'));
  AssertEquals('tlist', ExtractSimpleTypeNameLower('specialize TList<Integer>'));
  AssertEquals('string', ExtractSimpleTypeNameLower('string[20]'));
  AssertEquals('an array has no name', '', ExtractSimpleTypeNameLower('array of Integer'));
  AssertEquals('nor a procedural type', '', ExtractSimpleTypeNameLower('procedure(A: Integer) of object'));
  AssertEquals('', ExtractSimpleTypeNameLower(''));
  AssertEquals('a number is no name', '', ExtractSimpleTypeNameLower('1..5'));
end;

initialization
  RegisterTest(TLspInterfaceUnitTests);
end.
