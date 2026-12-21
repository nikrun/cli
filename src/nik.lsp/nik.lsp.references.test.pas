unit nik.lsp.references.test;

{ fpcunit tests for references to a Pascal symbol and renaming it across a project with a base unit, a
  unit in a subdirectory, a user of both, an include file, a test unit and a unit outside the project. }

interface

uses
  SysUtils, fpcunit, testregistry,
  nik.lsp.index, nik.lsp.references, nik.protocol.rpc.lsp.documents, nik.protocol.rpc.lsp.types;

type
  TLspReferencesAndRenameTests = class(TTestCase)
  private
    FRoot: string;
    FProj: string;
    FExtDir: string;
    FBasePath: string;
    FSubPath: string;
    FUserPath: string;
    FIncPath: string;
    FTestUnitPath: string;
    FExtUnitPath: string;
    FBaseUri: string;
    FSubUri: string;
    FUserUri: string;
    FIncUri: string;
    FTestUnitUri: string;
    FIndex: TNikSymbolIndex;
    function FindTokenPos(const Source, Token: string; Occurrence: Integer = 1;
      AtEnd: Boolean = False): TLspPosition;
    function ApplyEdits(const Text: string; const Edits: TLspTextEditArray): string;
    function EditsForUri(const Edit: TLspWorkspaceEdit; const TargetUri: string): TLspTextEditArray;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestValidatePascalNewIdentifier;
    procedure TestLocalVariableRenameStaysInProcedureScope;
    procedure TestParameterRenameUpdatesInterfaceAndImplementation;
    procedure TestProcedureRenameAcrossUnitsAndCursorAtEnd;
    procedure TestUnsavedBufferEditsArePreservedAndRenamed;
    procedure TestClassFieldPropertyAndMethodOverrideRename;
    procedure TestRejectsExternalSymbolAndExternalOverrideRename;
    procedure TestRejectsUnitNameUsesCommentsStringsAndKeywords;
    procedure TestIncludeFileRenameHasNoDuplicatesAndUsesIncUri;
    procedure TestTestFileReferencesAndRename;
    procedure TestResolveReferencesIncludeDeclarationToggle;
  end;

implementation

uses
  nik.paths, nik.fs, nik.lsp.workspace, nik.testkit,
  nik.protocol.rpc.uri;

{ TLspReferencesAndRenameTests }

function TLspReferencesAndRenameTests.FindTokenPos(const Source, Token: string;
  Occurrence: Integer; AtEnd: Boolean): TLspPosition;
var
  Doc: TLspDocument;
  StartIdx, SearchFrom, I: Integer;
begin
  Doc := TLspDocument.Create('file:///tmp.pas', 'objectpascal', 1, Source);
  try
    SearchFrom := 1;
    StartIdx := 0;
    for I := 1 to Occurrence do
    begin
      StartIdx := System.Pos(Token, Copy(Source, SearchFrom, MaxInt));
      AssertTrue('token found (' + IntToStr(I) + '): ' + Token, StartIdx > 0);
      StartIdx := SearchFrom + StartIdx - 1;
      SearchFrom := StartIdx + Length(Token);
    end;
    if AtEnd then
      Result := Doc.ByteIndexToPosition(StartIdx + Length(Token))
    else
      Result := Doc.ByteIndexToPosition(StartIdx + 1);
  finally
    Doc.Free;
  end;
end;

function TLspReferencesAndRenameTests.ApplyEdits(const Text: string;
  const Edits: TLspTextEditArray): string;
var
  Doc: TLspDocument;
  Sorted: TLspTextEditArray;
  I, J: Integer;
  KeyEdit: TLspTextEdit;
  Change: TLspTextDocumentContentChangeEvent;
begin
  Sorted := Copy(Edits);
  for I := 1 to High(Sorted) do
  begin
    KeyEdit := Sorted[I];
    J := I - 1;
    while (J >= 0) and
          ((Sorted[J].Range.StartPos.Line < KeyEdit.Range.StartPos.Line) or
           ((Sorted[J].Range.StartPos.Line = KeyEdit.Range.StartPos.Line) and
            (Sorted[J].Range.StartPos.Character < KeyEdit.Range.StartPos.Character))) do
    begin
      Sorted[J + 1] := Sorted[J];
      Dec(J);
    end;
    Sorted[J + 1] := KeyEdit;
  end;

  Doc := TLspDocument.Create('file:///apply.pas', 'objectpascal', 1, Text);
  try
    for I := 0 to High(Sorted) do
    begin
      Change.HasRange := True;
      Change.Range := Sorted[I].Range;
      Change.Text := Sorted[I].NewText;
      Doc.ApplyChange(Change);
    end;
    Result := Doc.Text;
  finally
    Doc.Free;
  end;
end;

function TLspReferencesAndRenameTests.EditsForUri(const Edit: TLspWorkspaceEdit;
  const TargetUri: string): TLspTextEditArray;
var
  I: Integer;
  TargetKey: string;
begin
  Result := nil;
  TargetKey := DocumentUriKey(TargetUri);
  for I := 0 to High(Edit.Changes) do
    if DocumentUriKey(Edit.Changes[I].Uri) = TargetKey then
      Exit(Edit.Changes[I].Edits);
end;

procedure TLspReferencesAndRenameTests.SetUp;
var
  Home, BaseSrc, SubSrc, UserSrc, IncSrc, TestSrc, ExtSrc: string;
  Ctx: TNikWorkspaceContext;
  Warning: string;
begin
  FRoot := UniqueTempDir('nik-lsp-rename-test');
  Home := JoinPath(FRoot, 'home');
  WriteFakeSdk(Home, '3.2.2');
  SetNikrunHomeOverride(Home);

  FProj := JoinPath(FRoot, 'proj');
  FExtDir := JoinPath(FRoot, 'ext');
  EnsureDirExists(JoinPath(FProj, 'src'));
  EnsureDirExists(JoinPath(FProj, 'stubs'));
  EnsureDirExists(JoinPath(FProj, 'tests'));
  EnsureDirExists(FExtDir);

  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'stubs'), 'objpas.pas'),
    'unit objpas;' + #10 + 'interface' + #10 + 'implementation' + #10 + 'end.' + #10);
  WriteFileTextUtf8(JoinPath(JoinPath(FProj, 'stubs'), 'system.pas'),
    'unit system;' + #10 + 'interface' + #10 + 'type' + #10 +
    '  LongInt = -2147483648..2147483647;' + #10 +
    '  Integer = LongInt;' + #10 +
    '  TObject = class' + #10 +
    '  public' + #10 + '    constructor Create;' + #10 + '    destructor Destroy; virtual;' + #10 +
    '  end;' + #10 + 'implementation' + #10 +
    'constructor TObject.Create; begin end;' + #10 +
    'destructor TObject.Destroy; begin end;' + #10 + 'end.' + #10);

  FExtUnitPath := JoinPath(FExtDir, 'ext_unit.pas');
  ExtSrc :=
    'unit ext_unit;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'type' + #10 +
    '  TExtBase = class' + #10 +
    '  public' + #10 +
    '    procedure ExtAction; virtual;' + #10 +
    '  end;' + #10 +
    'procedure ExtHelper;' + #10 +
    'implementation' + #10 +
    'procedure TExtBase.ExtAction;' + #10 +
    'begin' + #10 +
    'end;' + #10 +
    'procedure ExtHelper;' + #10 +
    'begin' + #10 +
    'end;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(FExtUnitPath, ExtSrc);

  FIncPath := JoinPath(JoinPath(FProj, 'src'), 'inc_part.inc');
  IncSrc :=
    'function IncDouble(Value: Integer): Integer;' + #10 +
    'begin' + #10 +
    '  Result := Value * 2;' + #10 +
    'end;' + #10;
  WriteFileTextUtf8(FIncPath, IncSrc);

  FBasePath := JoinPath(JoinPath(FProj, 'src'), 'u_base.pas');
  BaseSrc :=
    'unit u_base;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'uses ext_unit;' + #10 +
    'type' + #10 +
    '  TBaseItem = class(TExtBase)' + #10 +
    '  private' + #10 +
    '    FScore: Integer;' + #10 +
    '  public' + #10 +
    '    procedure Compute(Amount: Integer); virtual;' + #10 +
    '    procedure ExtAction; override;' + #10 +
    '    property Score: Integer read FScore write FScore;' + #10 +
    '  end;' + #10 +
    'function CalcSum(FirstVal: Integer; SecondVal: Integer): Integer;' + #10 +
    'implementation' + #10 +
    '{$I inc_part.inc}' + #10 +
    'procedure TBaseItem.Compute(Amount: Integer);' + #10 +
    'var' + #10 +
    '  LocalVal: Integer;' + #10 +
    'begin' + #10 +
    '  LocalVal := Amount + 1;' + #10 +
    '  FScore := LocalVal;' + #10 +
    'end;' + #10 +
    'procedure TBaseItem.ExtAction;' + #10 +
    'begin' + #10 +
    '  FScore := 0;' + #10 +
    'end;' + #10 +
    'function CalcSum(FirstVal: Integer; SecondVal: Integer): Integer;' + #10 +
    'var' + #10 +
    '  LocalVal: Integer;' + #10 +
    'begin' + #10 +
    '  { LocalVal comment should not rename }' + #10 +
    '  LocalVal := FirstVal + SecondVal;' + #10 +
    '  Result := LocalVal + IncDouble(1);' + #10 +
    'end;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(FBasePath, BaseSrc);

  FSubPath := JoinPath(JoinPath(FProj, 'src'), 'u_sub.pas');
  SubSrc :=
    'unit u_sub;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'uses u_base;' + #10 +
    'type' + #10 +
    '  TSubItem = class(TBaseItem)' + #10 +
    '  public' + #10 +
    '    procedure Compute(Amount: Integer); override;' + #10 +
    '  end;' + #10 +
    'implementation' + #10 +
    'procedure TSubItem.Compute(Amount: Integer);' + #10 +
    'begin' + #10 +
    '  Score := Amount * 2;' + #10 +
    'end;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(FSubPath, SubSrc);

  FUserPath := JoinPath(JoinPath(FProj, 'src'), 'u_user.pas');
  UserSrc :=
    'program u_user;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'uses u_base, u_sub, ext_unit;' + #10 +
    'var' + #10 +
    '  Item: TSubItem;' + #10 +
    '  BaseObj: TBaseItem;' + #10 +
    '  Total: Integer;' + #10 +
    '  LabelStr: string;' + #10 +
    'begin' + #10 +
    '  LabelStr := ''CalcSum'';' + #10 +
    '  Item := TSubItem.Create;' + #10 +
    '  BaseObj := Item;' + #10 +
    '  BaseObj.Compute(3);' + #10 +
    '  Item.Compute(4);' + #10 +
    '  Item.ExtAction;' + #10 +
    '  Total := CalcSum(Item.Score, 5);' + #10 +
    '  ExtHelper;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(FUserPath, UserSrc);

  FTestUnitPath := JoinPath(JoinPath(FProj, 'tests'), 'u_sub.test.pas');
  TestSrc :=
    'unit u_sub.test;' + #10 +
    '{$mode objfpc}{$H+}' + #10 +
    'interface' + #10 +
    'uses u_base;' + #10 +
    'procedure RunChecks;' + #10 +
    'implementation' + #10 +
    'procedure RunChecks;' + #10 +
    'var' + #10 +
    '  SumVal: Integer;' + #10 +
    'begin' + #10 +
    '  SumVal := CalcSum(10, 20);' + #10 +
    'end;' + #10 +
    'end.' + #10;
  WriteFileTextUtf8(FTestUnitPath, TestSrc);

  WriteFileTextUtf8(JoinPath(FProj, 'nik.yaml'),
    'program:' + #10 +
    '  name: app' + #10 +
    '  entry: src/u_user.pas' + #10 +
    '  toolchain:' + #10 +
    '    fpc: 3.2.2' + #10 +
    '  build:' + #10 +
    '    unitPaths: [src, stubs, ../ext]' + #10);

  AssertTrue('workspace resolves', ResolveLspWorkspace(FProj, '', 'debug', Ctx, Warning));
  FIndex := TNikSymbolIndex.Create;
  FIndex.ConfigureWorkspace(Ctx, True, FProj);

  FBaseUri := FilePathToUri(FBasePath);
  FSubUri := FilePathToUri(FSubPath);
  FUserUri := FilePathToUri(FUserPath);
  FIncUri := FilePathToUri(FIncPath);
  FTestUnitUri := FilePathToUri(FTestUnitPath);
end;

procedure TLspReferencesAndRenameTests.TearDown;
begin
  FreeAndNil(FIndex);
  SetNikrunHomeOverride('');
  DeleteDirectoryRecursive(FRoot);
end;

procedure TLspReferencesAndRenameTests.TestValidatePascalNewIdentifier;
var
  Reason: string;
begin
  AssertTrue('simple ident', ValidatePascalNewIdentifier('TotalCount', Reason));
  AssertTrue('underscore ident', ValidatePascalNewIdentifier('_value_1', Reason));
  AssertTrue('escaped keyword', ValidatePascalNewIdentifier('&begin', Reason));
  AssertTrue('escaped type', ValidatePascalNewIdentifier('&type', Reason));

  AssertFalse('empty', ValidatePascalNewIdentifier('', Reason));
  AssertFalse('leading digit', ValidatePascalNewIdentifier('1abc', Reason));
  AssertFalse('spaces', ValidatePascalNewIdentifier('foo bar', Reason));
  AssertFalse('dotted', ValidatePascalNewIdentifier('u.foo', Reason));
  AssertFalse('ampersand only', ValidatePascalNewIdentifier('&', Reason));
  AssertFalse('ampersand digit', ValidatePascalNewIdentifier('&1abc', Reason));
  AssertFalse('reserved begin', ValidatePascalNewIdentifier('begin', Reason));
  AssertFalse('reserved CLASS', ValidatePascalNewIdentifier('CLASS', Reason));
  AssertFalse('reserved file', ValidatePascalNewIdentifier('file', Reason));
end;

procedure TLspReferencesAndRenameTests.TestLocalVariableRenameStaysInProcedureScope;
var
  BaseSrc, RejectReason, Patched: string;
  Doc: TLspDocument;
  Pos: TLspPosition;
  Prep: TLspPrepareRenameResult;
  Edit: TLspWorkspaceEdit;
  Edits: TLspTextEditArray;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  Doc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    // First LocalVal is inside TBaseItem.Compute
    Pos := FindTokenPos(BaseSrc, 'LocalVal', 1);
    Prep := PrepareSymbolRename(FIndex, FBaseUri, FBasePath, Doc, Pos, RejectReason);
    AssertTrue('prepareRename succeeds', Prep.HasValue);
    AssertEquals('LocalVal', Prep.Placeholder);

    Edit := RenameSymbol(FIndex, FBaseUri, FBasePath, Doc, Pos, 'StepVal',
      TStringArray.Create(FBasePath), RejectReason);
    AssertTrue('rename succeeds: ' + RejectReason, Edit.HasChanges);
    AssertEquals('only one file edited', 1, Length(Edit.Changes));
    Edits := EditsForUri(Edit, FBaseUri);
    AssertEquals('3 occurrences in Compute (decl + 2 uses)', 3, Length(Edits));

    Patched := ApplyEdits(BaseSrc, Edits);
    AssertTrue('StepVal present', System.Pos('StepVal', Patched) > 0);
    // CalcSum's own LocalVal must remain untouched
    AssertTrue('CalcSum LocalVal preserved',
      System.Pos('LocalVal := FirstVal + SecondVal;', Patched) > 0);
  finally
    Doc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestParameterRenameUpdatesInterfaceAndImplementation;
var
  BaseSrc, RejectReason, Patched: string;
  Doc: TLspDocument;
  Pos: TLspPosition;
  Edit: TLspWorkspaceEdit;
  Edits: TLspTextEditArray;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  Doc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    // FirstVal in CalcSum implementation
    Pos := FindTokenPos(BaseSrc, 'FirstVal', 2);
    Edit := RenameSymbol(FIndex, FBaseUri, FBasePath, Doc, Pos, 'LeftVal',
      TStringArray.Create(FBasePath), RejectReason);
    AssertTrue('param rename succeeds: ' + RejectReason, Edit.HasChanges);
    Edits := EditsForUri(Edit, FBaseUri);
    AssertEquals('interface decl + impl header + body use', 3, Length(Edits));

    Patched := ApplyEdits(BaseSrc, Edits);
    AssertTrue('interface param updated',
      System.Pos('function CalcSum(LeftVal: Integer; SecondVal: Integer): Integer;', Patched) > 0);
    AssertTrue('body use updated',
      System.Pos('LocalVal := LeftVal + SecondVal;', Patched) > 0);
  finally
    Doc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestProcedureRenameAcrossUnitsAndCursorAtEnd;
var
  BaseSrc, UserSrc, TestSrc, RejectReason: string;
  PatchedBase, PatchedUser, PatchedTest: string;
  Doc: TLspDocument;
  Pos: TLspPosition;
  Prep: TLspPrepareRenameResult;
  Edit: TLspWorkspaceEdit;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  UserSrc := ReadFileTextUtf8(FUserPath);
  TestSrc := ReadFileTextUtf8(FTestUnitPath);

  Doc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    // Cursor positioned right AFTER 'CalcSum' (CalcSum|)
    Pos := FindTokenPos(BaseSrc, 'CalcSum', 1, True);
    Prep := PrepareSymbolRename(FIndex, FBaseUri, FBasePath, Doc, Pos, RejectReason);
    AssertTrue('prepareRename at end of ident succeeds', Prep.HasValue);
    AssertEquals('CalcSum', Prep.Placeholder);

    Edit := RenameSymbol(FIndex, FBaseUri, FBasePath, Doc, Pos, 'AddTwo',
      TStringArray.Create(FBasePath), RejectReason);
    AssertTrue('cross-unit rename succeeds: ' + RejectReason, Edit.HasChanges);
    AssertEquals('3 files edited (u_base, u_user, u_sub.test)', 3, Length(Edit.Changes));

    PatchedBase := ApplyEdits(BaseSrc, EditsForUri(Edit, FBaseUri));
    PatchedUser := ApplyEdits(UserSrc, EditsForUri(Edit, FUserUri));
    PatchedTest := ApplyEdits(TestSrc, EditsForUri(Edit, FTestUnitUri));

    AssertTrue('u_base updated', System.Pos('function AddTwo(', PatchedBase) > 0);
    AssertTrue('u_user call updated', System.Pos('Total := AddTwo(', PatchedUser) > 0);
    AssertTrue('u_user string literal untouched', System.Pos('''CalcSum''', PatchedUser) > 0);
    AssertTrue('u_sub.test updated', System.Pos('SumVal := AddTwo(10, 20);', PatchedTest) > 0);
  finally
    Doc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestUnsavedBufferEditsArePreservedAndRenamed;
var
  UnsavedUserSrc, RejectReason, PatchedUser: string;
  UserDoc: TLspDocument;
  Pos: TLspPosition;
  Edit: TLspWorkspaceEdit;
  UserEdits: TLspTextEditArray;
begin
  UnsavedUserSrc := ReadFileTextUtf8(FUserPath) + '// unsaved comment' + #10;
  UnsavedUserSrc := StringReplace(UnsavedUserSrc, 'Total := CalcSum(Item.Score, 5);',
    'Total := CalcSum(Item.Score, 5) + CalcSum(1, 2);', []);

  UserDoc := TLspDocument.Create(FUserUri, 'objectpascal', 2, UnsavedUserSrc);
  try
    FIndex.SyncOpenDocument(FUserUri, FUserPath, UnsavedUserSrc);
    // Trigger rename from the unsaved second call site of CalcSum
    Pos := FindTokenPos(UnsavedUserSrc, 'CalcSum', 3);
    Edit := RenameSymbol(FIndex, FUserUri, FUserPath, UserDoc, Pos, 'SumPair',
      TStringArray.Create(FUserPath), RejectReason);
    AssertTrue('rename with unsaved buffer succeeds', Edit.HasChanges);
    UserEdits := EditsForUri(Edit, FUserUri);
    AssertEquals('both unsaved call sites found (string literal excluded)', 2, Length(UserEdits));

    PatchedUser := ApplyEdits(UnsavedUserSrc, UserEdits);
    AssertTrue('unsaved second call renamed',
      System.Pos('Total := SumPair(Item.Score, 5) + SumPair(1, 2);', PatchedUser) > 0);
    AssertTrue('unsaved buffer comment preserved',
      System.Pos('// unsaved comment', PatchedUser) > 0);
  finally
    UserDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestClassFieldPropertyAndMethodOverrideRename;
var
  BaseSrc, SubSrc, UserSrc, RejectReason: string;
  PatchedBase, PatchedSub, PatchedUser: string;
  SubDoc, BaseDoc: TLspDocument;
  Pos: TLspPosition;
  Edit: TLspWorkspaceEdit;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  SubSrc := ReadFileTextUtf8(FSubPath);
  UserSrc := ReadFileTextUtf8(FUserPath);

  // Trigger Compute rename starting from the SUBCLASS override in u_sub.pas
  SubDoc := TLspDocument.Create(FSubUri, 'objectpascal', 1, SubSrc);
  try
    FIndex.SyncOpenDocument(FSubUri, FSubPath, SubSrc);
    Pos := FindTokenPos(SubSrc, 'Compute', 1);
    Edit := RenameSymbol(FIndex, FSubUri, FSubPath, SubDoc, Pos, 'Recalculate',
      TStringArray.Create(FSubPath), RejectReason);
    AssertTrue('override rename succeeds: ' + RejectReason, Edit.HasChanges);
    AssertEquals('u_base, u_sub, u_user all edited', 3, Length(Edit.Changes));

    PatchedBase := ApplyEdits(BaseSrc, EditsForUri(Edit, FBaseUri));
    PatchedSub := ApplyEdits(SubSrc, EditsForUri(Edit, FSubUri));
    PatchedUser := ApplyEdits(UserSrc, EditsForUri(Edit, FUserUri));

    AssertTrue('base decl & impl updated',
      (System.Pos('procedure Recalculate(Amount: Integer); virtual;', PatchedBase) > 0) and
      (System.Pos('procedure TBaseItem.Recalculate(Amount: Integer);', PatchedBase) > 0));
    AssertTrue('sub decl & impl updated',
      (System.Pos('procedure Recalculate(Amount: Integer); override;', PatchedSub) > 0) and
      (System.Pos('procedure TSubItem.Recalculate(Amount: Integer);', PatchedSub) > 0));
    AssertTrue('user calls on both base and sub updated',
      (System.Pos('BaseObj.Recalculate(3);', PatchedUser) > 0) and
      (System.Pos('Item.Recalculate(4);', PatchedUser) > 0));
  finally
    SubDoc.Free;
  end;

  // Property rename across units (u_base, u_sub, u_user)
  BaseDoc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    Pos := FindTokenPos(BaseSrc, 'Score: Integer read', 1);
    Edit := RenameSymbol(FIndex, FBaseUri, FBasePath, BaseDoc, Pos, 'Points',
      TStringArray.Create(FBasePath), RejectReason);
    AssertTrue('property rename succeeds: ' + RejectReason, Edit.HasChanges);
    PatchedBase := ApplyEdits(BaseSrc, EditsForUri(Edit, FBaseUri));
    PatchedSub := ApplyEdits(SubSrc, EditsForUri(Edit, FSubUri));
    PatchedUser := ApplyEdits(UserSrc, EditsForUri(Edit, FUserUri));

    AssertTrue('property decl updated while FScore field untouched',
      System.Pos('property Points: Integer read FScore write FScore;', PatchedBase) > 0);
    AssertTrue('sub Score assignment updated', System.Pos('Points := Amount * 2;', PatchedSub) > 0);
    AssertTrue('user Item.Score updated', System.Pos('Item.Points', PatchedUser) > 0);
  finally
    BaseDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestRejectsExternalSymbolAndExternalOverrideRename;
var
  BaseSrc, UserSrc, RejectReason: string;
  BaseDoc, UserDoc: TLspDocument;
  Pos: TLspPosition;
  Prep: TLspPrepareRenameResult;
  Edit: TLspWorkspaceEdit;
begin
  UserSrc := ReadFileTextUtf8(FUserPath);
  UserDoc := TLspDocument.Create(FUserUri, 'objectpascal', 1, UserSrc);
  try
    FIndex.SyncOpenDocument(FUserUri, FUserPath, UserSrc);
    Pos := FindTokenPos(UserSrc, 'ExtHelper', 1);
    Prep := PrepareSymbolRename(FIndex, FUserUri, FUserPath, UserDoc, Pos, RejectReason);
    AssertFalse('external symbol prepareRename rejected', Prep.HasValue);
    AssertTrue('reject reason set: ' + RejectReason,
      System.Pos('outside the current project', RejectReason) > 0);

    Edit := RenameSymbol(FIndex, FUserUri, FUserPath, UserDoc, Pos, 'MyHelper',
      TStringArray.Create(FUserPath), RejectReason);
    AssertFalse('external symbol rename rejected', Edit.HasChanges);
    AssertTrue('reject reason set', RejectReason <> '');
  finally
    UserDoc.Free;
  end;

  BaseSrc := ReadFileTextUtf8(FBasePath);
  BaseDoc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    // TBaseItem.ExtAction overrides TExtBase.ExtAction from external unit ext_unit
    Pos := FindTokenPos(BaseSrc, 'ExtAction', 1);
    Prep := PrepareSymbolRename(FIndex, FBaseUri, FBasePath, BaseDoc, Pos, RejectReason);
    AssertFalse('override of external method rejected', Prep.HasValue);
    AssertTrue('reject reason mentions outside project: ' + RejectReason,
      System.Pos('outside the current project', RejectReason) > 0);
  finally
    BaseDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestRejectsUnitNameUsesCommentsStringsAndKeywords;
var
  BaseSrc, UserSrc, RejectReason: string;
  BaseDoc, UserDoc: TLspDocument;
  Prep: TLspPrepareRenameResult;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  BaseDoc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);

    // unit u_base;
    Prep := PrepareSymbolRename(FIndex, FBaseUri, FBasePath, BaseDoc,
      FindTokenPos(BaseSrc, 'u_base', 1), RejectReason);
    AssertFalse('unit name rejected', Prep.HasValue);
    AssertTrue('unit reject reason set', RejectReason <> '');

    // uses ext_unit;
    Prep := PrepareSymbolRename(FIndex, FBaseUri, FBasePath, BaseDoc,
      FindTokenPos(BaseSrc, 'ext_unit', 1), RejectReason);
    AssertFalse('uses entry rejected', Prep.HasValue);
    AssertTrue('uses reject reason set', RejectReason <> '');

    // comment: { LocalVal comment should not rename }
    Prep := PrepareSymbolRename(FIndex, FBaseUri, FBasePath, BaseDoc,
      FindTokenPos(BaseSrc, 'LocalVal comment', 1), RejectReason);
    AssertFalse('comment rejected', Prep.HasValue);

    // keyword: begin
    Prep := PrepareSymbolRename(FIndex, FBaseUri, FBasePath, BaseDoc,
      FindTokenPos(BaseSrc, 'begin', 1), RejectReason);
    AssertFalse('keyword rejected', Prep.HasValue);

    // whitespace
    Prep := PrepareSymbolRename(FIndex, FBaseUri, FBasePath, BaseDoc,
      TLspPosition.Create(2, 9), RejectReason);
    AssertFalse('whitespace rejected', Prep.HasValue);
  finally
    BaseDoc.Free;
  end;

  UserSrc := ReadFileTextUtf8(FUserPath);
  UserDoc := TLspDocument.Create(FUserUri, 'objectpascal', 1, UserSrc);
  try
    FIndex.SyncOpenDocument(FUserUri, FUserPath, UserSrc);
    // string literal: 'CalcSum'
    Prep := PrepareSymbolRename(FIndex, FUserUri, FUserPath, UserDoc,
      FindTokenPos(UserSrc, 'CalcSum', 1), RejectReason);
    AssertFalse('string literal rejected', Prep.HasValue);
  finally
    UserDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestIncludeFileRenameHasNoDuplicatesAndUsesIncUri;
var
  BaseSrc, IncSrc, RejectReason, PatchedInc, PatchedBase: string;
  BaseDoc, IncDoc: TLspDocument;
  Pos: TLspPosition;
  Edit: TLspWorkspaceEdit;
  IncEdits: TLspTextEditArray;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  IncSrc := ReadFileTextUtf8(FIncPath);

  // Ensure u_base is explored so CodeTools knows inc_part.inc belongs to u_base
  BaseDoc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  IncDoc := TLspDocument.Create(FIncUri, 'objectpascal', 1, IncSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    FIndex.SyncOpenDocument(FIncUri, FIncPath, IncSrc);
    Pos := FindTokenPos(IncSrc, 'IncDouble', 1);
    Edit := RenameSymbol(FIndex, FIncUri, FIncPath, IncDoc, Pos, 'DoubleIt',
      TStringArray.Create(FBasePath, FIncPath), RejectReason);
    AssertTrue('include rename succeeds: ' + RejectReason, Edit.HasChanges);
    IncEdits := EditsForUri(Edit, FIncUri);
    AssertEquals('1 edit in inc_part.inc (no duplicates)', 1, Length(IncEdits));

    PatchedInc := ApplyEdits(IncSrc, IncEdits);
    PatchedBase := ApplyEdits(BaseSrc, EditsForUri(Edit, FBaseUri));
    AssertTrue('inc file updated', System.Pos('function DoubleIt(', PatchedInc) > 0);
    AssertTrue('u_base call updated', System.Pos('DoubleIt(1)', PatchedBase) > 0);
  finally
    IncDoc.Free;
    BaseDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestTestFileReferencesAndRename;
var
  TestSrc, RejectReason: string;
  TestDoc: TLspDocument;
  Pos: TLspPosition;
  Refs: TLspLocationArray;
  Edit: TLspWorkspaceEdit;
begin
  TestSrc := ReadFileTextUtf8(FTestUnitPath);
  TestDoc := TLspDocument.Create(FTestUnitUri, 'objectpascal', 1, TestSrc);
  try
    FIndex.SyncOpenDocument(FTestUnitUri, FTestUnitPath, TestSrc);
    // RunChecks is only in tests/u_sub.test.pas
    Pos := FindTokenPos(TestSrc, 'RunChecks', 1);
    Refs := FindSymbolReferences(FIndex, FTestUnitUri, FTestUnitPath, TestDoc, Pos, True,
      TStringArray.Create(FTestUnitPath));
    AssertEquals('decl + impl header in test unit', 2, Length(Refs));

    Edit := RenameSymbol(FIndex, FTestUnitUri, FTestUnitPath, TestDoc, Pos, 'ExecuteChecks',
      TStringArray.Create(FTestUnitPath), RejectReason);
    AssertTrue('test unit rename succeeds', Edit.HasChanges);
    AssertEquals(2, Length(EditsForUri(Edit, FTestUnitUri)));
  finally
    TestDoc.Free;
  end;
end;

procedure TLspReferencesAndRenameTests.TestResolveReferencesIncludeDeclarationToggle;
var
  BaseSrc: string;
  BaseDoc: TLspDocument;
  Pos: TLspPosition;
  RefsWithDecl, RefsNoDecl: TLspLocationArray;
begin
  BaseSrc := ReadFileTextUtf8(FBasePath);
  BaseDoc := TLspDocument.Create(FBaseUri, 'objectpascal', 1, BaseSrc);
  try
    FIndex.SyncOpenDocument(FBaseUri, FBasePath, BaseSrc);
    Pos := FindTokenPos(BaseSrc, 'CalcSum', 1);
    RefsWithDecl := FindSymbolReferences(FIndex, FBaseUri, FBasePath, BaseDoc, Pos, True,
      TStringArray.Create(FBasePath));
    RefsNoDecl := FindSymbolReferences(FIndex, FBaseUri, FBasePath, BaseDoc, Pos, False,
      TStringArray.Create(FBasePath));
    // CalcSum appears at: u_base interface decl, u_base impl header, u_user call, u_sub.test call
    AssertEquals('with declaration = 4', 4, Length(RefsWithDecl));
    AssertEquals('without declaration = 3', 3, Length(RefsNoDecl));
  finally
    BaseDoc.Free;
  end;
end;

initialization
  RegisterTest(TLspReferencesAndRenameTests);
end.
