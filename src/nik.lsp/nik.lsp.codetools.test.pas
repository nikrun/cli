unit nik.lsp.codetools.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TCodeToolsHelperTests = class(TTestCase)
  published
    procedure TestPropertyTypes;
    procedure TestPropertyReadOnly;
    procedure TestTypeShapes;
    procedure TestObtainCodeBuffer;
    procedure TestRefreshFilesFromDisk;
    procedure TestModeOptions;
  end;

implementation

uses
  CodeToolManager, CodeCache, CodeTree, LinkScanner,
  nik.paths, nik.fs, nik.testkit, nik.lsp.codetools;

procedure TCodeToolsHelperTests.TestPropertyTypes;
var
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  Node: TCodeTreeNode;
  Found: string;
begin
  Buf := CodeToolBoss.CreateFile('proptypes.pas');
  Buf.Source :=
    'unit proptypes;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TSample = class(TObject)' + LineEnding +
    '  published' + LineEnding +
    '    property Plain: Integer read FPlain;' + LineEnding +
    '    property Items[Index: Integer]: string read GetItem; default;' + LineEnding +
    '    property AutoSize default True;' + LineEnding +
    '    property Visible;' + LineEnding +
    '    property Tag stored False;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;
  AssertTrue('parsed', CodeToolBoss.Explore(Buf, Tool, False, False));
  Found := '';
  Node := Tool.Tree.Root;
  while Node <> nil do
  begin
    if Node.Desc = ctnProperty then
      Found := Found + Tool.ExtractPropName(Node, False) + '=' + ToolPropertyType(Tool, Node) + ' ';
    Node := Node.Next;
  end;
  AssertEquals('Plain=Integer Items=string AutoSize= Visible= Tag= ', Found);
  AssertEquals('no tool', '', ToolPropertyType(nil, nil));
end;

procedure TCodeToolsHelperTests.TestTypeShapes;
const
  Expected =
    'TPlain=other TCls=class TObj=class TIntf=interface TRec=struct THelp=struct TEnum=enum ' +
    'TList=class TAlias=other ';
  ShapeNames: array[TPascalTypeShape] of string = ('other', 'class', 'interface', 'struct', 'enum');
var
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  Node, Body: TCodeTreeNode;
  Found: string;
  Shape: TPascalTypeShape;
begin
  Buf := CodeToolBoss.CreateFile('typeshapes.pas');
  Buf.Source :=
    'unit typeshapes;' + LineEnding +
    '{$mode objfpc}{$H+}{$modeswitch advancedrecords}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TPlain = Integer;' + LineEnding +
    '  TCls = class end;' + LineEnding +
    '  TObj = object end;' + LineEnding +
    '  TIntf = interface end;' + LineEnding +
    '  TRec = record X: Integer; end;' + LineEnding +
    '  THelp = record helper for TRec end;' + LineEnding +
    '  TEnum = (eOne, eTwo);' + LineEnding +
    '  generic TList<T> = class end;' + LineEnding +
    '  TAlias = TCls;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;
  AssertTrue('parsed', CodeToolBoss.Explore(Buf, Tool, False, False));
  Found := '';
  Node := Tool.Tree.Root;
  while Node <> nil do
  begin
    if Node.Desc in [ctnTypeDefinition, ctnGenericType] then
    begin
      Body := TypeDefinitionBody(Node);
      if Body = nil then
        Shape := ptsOther
      else
        Shape := TypeShapeOfNode(Body.Desc);
      Found := Found + Tool.ExtractDefinitionName(Node) + '=' + ShapeNames[Shape] + ' ';
    end;
    Node := Node.Next;
  end;
  AssertEquals('the generic name is skipped', Expected, Found);
  AssertTrue('no definition', TypeDefinitionBody(nil) = nil);
  AssertTrue('an Objective-C category is a class', TypeShapeOfNode(ctnObjCCategory) = ptsClass);
  AssertTrue('so is a type helper', TypeShapeOfNode(ctnTypeHelper) = ptsClass);
  AssertTrue('a protocol is an interface', TypeShapeOfNode(ctnObjCProtocol) = ptsInterface);
end;

procedure TCodeToolsHelperTests.TestPropertyReadOnly;
var
  Buf: TCodeBuffer;
  Tool: TCodeTool;
  Node: TCodeTreeNode;
  Found: string;
begin
  Buf := CodeToolBoss.CreateFile('propreadonly.pas');
  Buf.Source :=
    'unit propreadonly;' + LineEnding +
    '{$mode objfpc}{$H+}' + LineEnding +
    'interface' + LineEnding +
    'type' + LineEnding +
    '  TSample = class(TObject)' + LineEnding +
    '  public' + LineEnding +
    '    property Plain: Integer read FPlain;' + LineEnding +
    '    property Both: Integer read FBoth write FBoth;' + LineEnding +
    '    property Write: Boolean read FWrite;' + LineEnding +
    '    property Read: Boolean write FRead;' + LineEnding +
    '    property Items[Write: Integer]: string read GetItem;' + LineEnding +
    '  end;' + LineEnding +
    'implementation' + LineEnding +
    'end.' + LineEnding;
  AssertTrue('parsed', CodeToolBoss.Explore(Buf, Tool, False, False));
  Found := '';
  Node := Tool.Tree.Root;
  while Node <> nil do
  begin
    if Node.Desc = ctnProperty then
      Found := Found + Tool.ExtractPropName(Node, False) + '=' +
        BoolToStr(ToolPropertyIsReadOnly(Tool, Node), True) + ' ';
    Node := Node.Next;
  end;
  AssertEquals('the name and the index parameters of a property are no specifiers',
    'Plain=True Both=False Write=True Read=False Items=True ', Found);
  AssertFalse('no tool', ToolPropertyIsReadOnly(nil, nil));
end;

procedure TCodeToolsHelperTests.TestObtainCodeBuffer;
var
  Dir, OnDisk, Missing: string;
  Buf: TCodeBuffer;
begin
  Dir := UniqueTempDir('nik-lsp-obtain-buffer');
  try
    OnDisk := JoinPath(Dir, 'ondisk.pas');
    WriteFileTextUtf8(OnDisk, 'unit ondisk;' + LineEnding + 'end.' + LineEnding);
    Missing := JoinPath(Dir, 'missing.pas');

    AssertNull('no path', ObtainCodeBuffer('', True));
    AssertNull('missing file is not loaded', ObtainCodeBuffer(Missing, True));
    Buf := ObtainCodeBuffer(OnDisk, True);
    AssertNotNull('file from disk', Buf);
    AssertTrue('its source', Pos('unit ondisk;', Buf.Source) = 1);
    AssertSame('loaded once', Buf, ObtainCodeBuffer(OnDisk, False));
    Buf := ObtainCodeBuffer(Missing, False);
    AssertNotNull('new buffer without disk', Buf);
    AssertEquals('empty', '', Buf.Source);
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TCodeToolsHelperTests.TestRefreshFilesFromDisk;
var
  Dir, OldPath, RecentPath, OpenPath, NewPath: string;
  Old, Recent, Open: TCodeBuffer;
  LastWeek, MinuteLater, Soon: LongInt;

  procedure WriteWithAge(const Path, Text: string; Age: LongInt);
  begin
    WriteFileTextUtf8(Path, Text);
    AssertEquals('age of ' + Path, 0, FileSetDate(Path, Age));
  end;

  function Load(const Path: string): TCodeBuffer;
  begin
    Result := CodeToolBoss.LoadFile(Path, True, False);
    AssertNotNull(Path, Result);
    NoteLoadedFile(Path);
  end;

begin
  LastWeek := DateTimeToFileDate(Now - 7);
  // Not LastWeek + 60: on Windows a file date is a packed DOS time, and the sum can be one with 60 seconds
  MinuteLater := DateTimeToFileDate(Now - 7 + 1 / MinsPerDay);
  // The files get the same time again when they change; a time a little ahead counts as recent on a slow machine
  Soon := DateTimeToFileDate(Now + 10 / SecsPerDay);
  Dir := UniqueTempDir('nik-lsp-refresh-files');
  try
    OldPath := JoinPath(Dir, 'old.pas');
    RecentPath := JoinPath(Dir, 'recent.pas');
    OpenPath := JoinPath(Dir, 'open.pas');
    NewPath := JoinPath(Dir, 'new.pas');
    WriteWithAge(OldPath, 'one', LastWeek);
    WriteWithAge(RecentPath, 'one', Soon);
    WriteWithAge(OpenPath, 'one', Soon);
    Old := Load(OldPath);
    Recent := Load(RecentPath);
    Open := Load(OpenPath);
    Open.Source := 'editor';
    Open.Modified := True;

    RefreshFilesFromDisk;
    AssertTrue('an old file is not read again', Old.LoadDateValid);
    AssertFalse('its time could hide a change', Recent.LoadDateValid);
    AssertNull('not there yet', CodeToolBoss.LoadFile(NewPath, True, False));

    WriteWithAge(OldPath, 'two', MinuteLater);
    WriteWithAge(RecentPath, 'two', Soon);
    WriteWithAge(OpenPath, 'two', Soon);
    WriteFileTextUtf8(NewPath, 'two');
    AssertNull('not known yet', CodeToolBoss.LoadFile(NewPath, True, False));
    RefreshFilesFromDisk;
    AssertEquals('changed', 'two', Load(OldPath).Source);
    AssertEquals('changed at the same time', 'two', Load(RecentPath).Source);
    AssertEquals('open in the editor', 'editor', Load(OpenPath).Source);
    AssertEquals('new', 'two', Load(NewPath).Source);

    AssertTrue(DeleteFile(OldPath));
    RefreshFilesFromDisk;
    AssertNull('deleted', CodeToolBoss.LoadFile(OldPath, True, False));
  finally
    Open := CodeToolBoss.FindFile(OpenPath);
    if Open <> nil then
      Open.Modified := False;
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TCodeToolsHelperTests.TestModeOptions;
var
  Untouched: array[TCompilerMode] of TCompilerModeSwitches;

  { The mode of Options and what they change in its mode switches: '+' added, '-' removed. }
  function Changes(const Options: array of string): string;
  var
    Mode, Other: TCompilerMode;
    Switch: TCompilerModeSwitch;
  begin
    Mode := UseModeOptions(Options);
    Result := CompilerModeNames[Mode];
    for Switch in DefaultCompilerModeSwitches[Mode] - Untouched[Mode] do
      Result := Result + ' +' + CompilerModeSwitchNames[Switch];
    for Switch in Untouched[Mode] - DefaultCompilerModeSwitches[Mode] do
      Result := Result + ' -' + CompilerModeSwitchNames[Switch];
    for Other := Low(TCompilerMode) to High(TCompilerMode) do
      if Other <> Mode then
        AssertTrue('unchanged: ' + CompilerModeNames[Other], DefaultCompilerModeSwitches[Other] = Untouched[Other]);
  end;

begin
  UseModeOptions([]);
  Untouched := DefaultCompilerModeSwitches;
  try
    AssertEquals('FPC', Changes([]));
    AssertEquals('', ModeSwitchesInUse);
    AssertEquals('no mode', 'FPC +ADVANCEDRECORDS', Changes(['-MadvancedRecords']));
    AssertEquals('OBJFPC +ADVANCEDRECORDS +TYPEHELPERS',
      Changes(['-Mobjfpc', '-Sh', '-MadvancedRecords', '-dTP', '-MTypeHelpers']));
    AssertTrue('in use: ' + ModeSwitchesInUse, (Pos('OBJFPC:', ModeSwitchesInUse) = 1) and
      (Pos('ADVANCEDRECORDS', ModeSwitchesInUse) > 0));
    AssertEquals('nothing of the call before stays', 'OBJFPC', Changes(['-Mobjfpc']));
    AssertEquals('', ModeSwitchesInUse);
    AssertEquals('off', 'DELPHI -ADVANCEDRECORDS', Changes(['-Mdelphi', '-Madvancedrecords-']));
    AssertEquals('on and off', 'OBJFPC', Changes(['-Mobjfpc', '-Madvancedrecords', '-Madvancedrecords-']));
    AssertEquals('a mode drops the switches before it', 'DELPHI +TYPEHELPERS',
      Changes(['-Mobjfpc', '-Mmultihelpers', '-Mdelphi', '-Mtypehelpers']));
    AssertEquals('not known', 'ISO', Changes(['-Miso', '-Mnothing', '-M', '-M-']));
  finally
    UseModeOptions([]);
  end;
end;

initialization
  RegisterTest(TCodeToolsHelperTests);
end.
