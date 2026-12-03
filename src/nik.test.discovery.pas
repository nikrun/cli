unit nik.test.discovery;

{$mode objfpc}{$H+}

{ Test unit discovery & static scanning for 'nik test' (see internal-notes/specs/nik-test.md).
  A test unit is a unit whose file name ends in _test.pas/_test.pp/.test.pas/.test.pp.
  The scanner is a lightweight tokenizer (comments, strings and directives are skipped) that
  extracts the unit name, TTestCase descendants, their published methods and source lines.
  Ancestors declared outside the test units (support units such as *.testkit.pas) are resolved by
  scanning the units that the test units use, inside the same roots. A test class lists the published
  methods it inherits, because fpcunit runs them for it. Classes named in RegisterTest calls decide what
  runs: an ancestor that is only run through registered descendants is not listed itself, and a class
  that is never registered is listed with a warning (it ends up as 'did not run'). }

interface

uses
  SysUtils, nik.types;

type
  TTestMethodInfo = record
    Name: string;
    DeclLine: Integer;
    ImplLine: Integer;
    { File that declares the method when it is inherited from another unit ('' = the unit's own file). }
    FilePath: string;
  end;
  TTestMethodInfoArray = array of TTestMethodInfo;

  TTestClassInfo = record
    Name: string;
    ParentName: string;
    IsTest: Boolean;
    Line: Integer;
    Methods: TTestMethodInfoArray;
  end;
  TTestClassInfoArray = array of TTestClassInfo;

  TTestUnitInfo = record
    FilePath: string;
    UnitName: string;
    UnitLine: Integer;
    HasRegisterTest: Boolean;
    { Identifiers in the argument lists of RegisterTest, RegisterTests, RegisterTestDecorator and
      RegisterTestInSuite calls, in source order. }
    RegisteredNames: TStringArray;
    { Units named in the uses clauses. }
    UsedUnits: TStringArray;
    Classes: TTestClassInfoArray;
  end;
  TTestUnitInfoArray = array of TTestUnitInfo;

  TTestWarning = record
    FilePath: string;
    Line: Integer;
    Message: string;
  end;
  TTestWarningArray = array of TTestWarning;

  TTestDiscoveryResult = record
    Units: TTestUnitInfoArray;
    { Non-test units that were scanned to resolve test class ancestors (e.g. *.testkit.pas). }
    SupportUnits: TTestUnitInfoArray;
    Warnings: TTestWarningArray;
    { Roots that were scanned, and roots that were not (missing, excluded or outside the project). }
    SearchedDirs: TStringArray;
    SkippedDirs: TStringArray;
  end;

function IsTestUnitFileName(const AFileName: string): Boolean;
function MakeTestId(const AUnitName, AClassName, AMethodName: string): string;

{ Scans one unit source. Classes carry ParentName; IsTest is resolved by ResolveTestClasses. }
function ScanTestUnitSource(const AFilePath, ASource: string): TTestUnitInfo;

{ Marks classes of Units deriving (transitively, across Units and SupportUnits) from TTestCase, drops the
  others and adds the published methods each test class inherits. SupportUnits are only read. }
procedure ResolveTestClasses(var Units: TTestUnitInfoArray; const SupportUnits: TTestUnitInfoArray);

{ Discovery roots: the directory of Entry and the UnitPaths, both resolved against ProjectDir.
  Without either the project directory itself is the root. }
function TestDiscoveryRoots(const ProjectDir, Entry: string; const UnitPaths: TStringArray): TStringArray;

{ Discovers test units in ARoots (non-recursive, only inside AProjectDir). Raises ENikError on
  unit name / file name mismatch and duplicate unit names. }
function DiscoverTestUnits(const AProjectDir: string;
  const ARoots: TStringArray): TTestDiscoveryResult;

{ Case-insensitive; '*' wildcard. Without '*' a filter matches the full id or a prefix at a '.' boundary. }
function TestIdMatchesFilter(const AId, AFilter: string): Boolean;
function TestIdMatchesAnyFilter(const AId: string; const AFilters: TStringArray): Boolean;

{ Message for a run without any discovered test; names the searched and the skipped roots. }
function NoTestsFoundMessage(const ProjectDir: string; const Disc: TTestDiscoveryResult): string;

implementation

uses
  nik.paths, nik.fs;

type
  TTok = record
    Text: string;
    Line: Integer;
    IsIdent: Boolean;
  end;
  TTokArray = array of TTok;

function IsTestUnitFileName(const AFileName: string): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(ExtractFileName(AFileName));
  Result :=
    ((Length(Lower) > Length('_test.pas')) and (Copy(Lower, Length(Lower) - 8, 9) = '_test.pas')) or
    ((Length(Lower) > Length('_test.pp')) and (Copy(Lower, Length(Lower) - 7, 8) = '_test.pp')) or
    ((Length(Lower) > Length('.test.pas')) and (Copy(Lower, Length(Lower) - 8, 9) = '.test.pas')) or
    ((Length(Lower) > Length('.test.pp')) and (Copy(Lower, Length(Lower) - 7, 8) = '.test.pp'));
end;

function MakeTestId(const AUnitName, AClassName, AMethodName: string): string;
begin
  Result := AUnitName + '.' + AClassName + '.' + AMethodName;
end;

function IsIdentStart(Ch: Char): Boolean; inline;
begin
  Result := (Ch in ['A'..'Z', 'a'..'z', '_']);
end;

function IsIdentChar(Ch: Char): Boolean; inline;
begin
  Result := (Ch in ['A'..'Z', 'a'..'z', '_', '0'..'9']);
end;

procedure AddTok(var AToks: TTokArray; var ACount: Integer; const AText: string;
  ALine: Integer; AIsIdent: Boolean);
begin
  if ACount >= Length(AToks) then
    SetLength(AToks, (Length(AToks) * 2) + 256);
  AToks[ACount].Text := AText;
  AToks[ACount].Line := ALine;
  AToks[ACount].IsIdent := AIsIdent;
  Inc(ACount);
end;

function Tokenize(const ASource: string): TTokArray;
var
  I, N, Line, Count, Start: Integer;
  Ch: Char;
begin
  Result := nil;
  Count := 0;
  Line := 1;
  I := 1;
  N := Length(ASource);
  while I <= N do
  begin
    Ch := ASource[I];
    if Ch = #10 then
    begin
      Inc(Line);
      Inc(I);
    end
    else if Ch in [' ', #9, #13] then
      Inc(I)
    else if Ch = '{' then
    begin
      // { comment } or {$directive}
      while (I <= N) and (ASource[I] <> '}') do
      begin
        if ASource[I] = #10 then
          Inc(Line);
        Inc(I);
      end;
      Inc(I);
    end
    else if (Ch = '(') and (I < N) and (ASource[I + 1] = '*') then
    begin
      Inc(I, 2);
      while (I < N) and not ((ASource[I] = '*') and (ASource[I + 1] = ')')) do
      begin
        if ASource[I] = #10 then
          Inc(Line);
        Inc(I);
      end;
      Inc(I, 2);
    end
    else if (Ch = '/') and (I < N) and (ASource[I + 1] = '/') then
    begin
      while (I <= N) and (ASource[I] <> #10) do
        Inc(I);
    end
    else if Ch = '''' then
    begin
      Inc(I);
      while I <= N do
      begin
        if ASource[I] = '''' then
        begin
          if (I < N) and (ASource[I + 1] = '''') then
            Inc(I, 2)
          else
          begin
            Inc(I);
            Break;
          end;
        end
        else
        begin
          if ASource[I] = #10 then
            Inc(Line);
          Inc(I);
        end;
      end;
      AddTok(Result, Count, '''''', Line, False);
    end
    else if IsIdentStart(Ch) then
    begin
      Start := I;
      while (I <= N) and IsIdentChar(ASource[I]) do
        Inc(I);
      AddTok(Result, Count, Copy(ASource, Start, I - Start), Line, True);
    end
    else if Ch = '&' then
      Inc(I)
    else
    begin
      AddTok(Result, Count, Ch, Line, False);
      Inc(I);
    end;
  end;
  SetLength(Result, Count);
end;

function TokIs(const AToks: TTokArray; AIndex: Integer; const AText: string): Boolean;
begin
  Result := (AIndex >= 0) and (AIndex < Length(AToks)) and SameText(AToks[AIndex].Text, AText);
end;

function TokIsIdent(const AToks: TTokArray; AIndex: Integer): Boolean;
begin
  Result := (AIndex >= 0) and (AIndex < Length(AToks)) and AToks[AIndex].IsIdent;
end;

function IsVisibilityKeyword(const AText: string): Boolean;
begin
  Result := SameText(AText, 'published') or SameText(AText, 'public') or
    SameText(AText, 'private') or SameText(AText, 'protected');
end;

procedure AddMethod(var AClass: TTestClassInfo; const AName: string; ALine: Integer);
var
  N, I: Integer;
begin
  for I := 0 to High(AClass.Methods) do
    if SameText(AClass.Methods[I].Name, AName) then
      Exit;
  N := Length(AClass.Methods);
  SetLength(AClass.Methods, N + 1);
  AClass.Methods[N].Name := AName;
  AClass.Methods[N].DeclLine := ALine;
  AClass.Methods[N].ImplLine := 0;
end;

{ True when the 'class', 'interface' or 'object' at Index starts a type with a body that ends in 'end':
  not 'class of T', not a forward declaration 'TFoo = class;' and not the short form 'TFoo = class(TBar);'. }
function OpensTypeBody(const Toks: TTokArray; Index: Integer): Boolean;
var
  J, Depth: Integer;
begin
  J := Index + 1;
  if TokIs(Toks, J, 'of') or TokIs(Toks, J, ';') then
    Exit(False);
  if TokIs(Toks, J, '(') then
  begin
    Depth := 0;
    while J < Length(Toks) do
    begin
      if TokIs(Toks, J, '(') then
        Inc(Depth)
      else if TokIs(Toks, J, ')') then
      begin
        Dec(Depth);
        if Depth = 0 then
          Break;
      end;
      Inc(J);
    end;
    if TokIs(Toks, J + 1, ';') then
      Exit(False);
  end;
  Result := True;
end;

{ True when the token at Index is the type keyword of a type declaration ('= class', '= packed object'). }
function IsTypeKeyword(const Toks: TTokArray; Index: Integer): Boolean;
begin
  Result := (SameText(Toks[Index].Text, 'class') or SameText(Toks[Index].Text, 'interface') or
    SameText(Toks[Index].Text, 'dispinterface') or SameText(Toks[Index].Text, 'object')) and
    (TokIs(Toks, Index - 1, '=') or (TokIs(Toks, Index - 1, 'packed') and TokIs(Toks, Index - 2, '=')));
end;

{ Parses a class body starting after the ')' of the ancestor list; returns the index after the closing 'end'.
  Nested type declarations (records, classes, interfaces) are skipped. }
function ParseClassBody(const AToks: TTokArray; AStart: Integer; var AClass: TTestClassInfo): Integer;
var
  I, Depth: Integer;
  Published: Boolean;
  Tok: string;
begin
  I := AStart;
  Depth := 0;
  // fpcunit declares TTestCase with {$M+}: members without a visibility section are published.
  Published := True;
  while I < Length(AToks) do
  begin
    Tok := AToks[I].Text;
    if AToks[I].IsIdent then
    begin
      if SameText(Tok, 'end') then
      begin
        if Depth = 0 then
          Exit(I + 1);
        Dec(Depth);
      end
      else if SameText(Tok, 'record') then
        Inc(Depth)
      else if IsTypeKeyword(AToks, I) then
      begin
        if OpensTypeBody(AToks, I) then
          Inc(Depth);
      end
      else if SameText(Tok, 'object') and (not TokIs(AToks, I - 1, 'of')) then
        Inc(Depth)
      else if (Depth = 0) and IsVisibilityKeyword(Tok) then
      begin
        Published := SameText(Tok, 'published');
        if TokIs(AToks, I - 1, 'strict') then
          Published := False;
      end
      else if (Depth = 0) and Published and
              (SameText(Tok, 'procedure') or SameText(Tok, 'function')) and
              TokIsIdent(AToks, I + 1) and (not TokIs(AToks, I + 2, '.')) then
      begin
        // Only parameterless procedures are runnable fpcunit tests
        if SameText(Tok, 'procedure') and (not TokIs(AToks, I + 2, '(')) and
           (not TokIs(AToks, I - 1, 'class')) and
           (not SameText(AToks[I + 1].Text, 'SetUp')) and
           (not SameText(AToks[I + 1].Text, 'TearDown')) then
          AddMethod(AClass, AToks[I + 1].Text, AToks[I + 1].Line);
      end;
    end;
    Inc(I);
  end;
  Result := I;
end;

procedure AppendName(var Names: TStringArray; const Name: string);
var
  N: Integer;
begin
  N := Length(Names);
  SetLength(Names, N + 1);
  Names[N] := Name;
end;

function IsRegisterCall(const Text: string): Boolean;
begin
  Result := SameText(Text, 'RegisterTest') or SameText(Text, 'RegisterTests') or
    SameText(Text, 'RegisterTestDecorator') or SameText(Text, 'RegisterTestInSuite');
end;

{ Reads a dotted name (a.b.c) starting at Index; Index ends after the last segment. }
function ReadDottedName(const Toks: TTokArray; var Index: Integer): string;
begin
  Result := Toks[Index].Text;
  Inc(Index);
  while TokIs(Toks, Index, '.') and TokIsIdent(Toks, Index + 1) do
  begin
    Result := Result + '.' + Toks[Index + 1].Text;
    Inc(Index, 2);
  end;
end;

{ Conditional compilation is not evaluated: a class declared in several IFDEF branches is one class with
  the methods of all branches; its first declaration gives its line and ancestor. }
procedure AddOrMergeClass(var Classes: TTestClassInfoArray; const Cls: TTestClassInfo);
var
  C, M, N: Integer;
begin
  for C := 0 to High(Classes) do
    if SameText(Classes[C].Name, Cls.Name) then
    begin
      for M := 0 to High(Cls.Methods) do
        AddMethod(Classes[C], Cls.Methods[M].Name, Cls.Methods[M].DeclLine);
      Exit;
    end;
  N := Length(Classes);
  SetLength(Classes, N + 1);
  Classes[N] := Cls;
end;

function ScanTestUnitSource(const AFilePath, ASource: string): TTestUnitInfo;
var
  Toks: TTokArray;
  I, J, K, M, Depth: Integer;
  Cls: TTestClassInfo;
  ClassIdx: Integer;
begin
  Result := Default(TTestUnitInfo);
  Result.FilePath := AFilePath;
  Toks := Tokenize(ASource);

  // unit <name>;
  for I := 0 to High(Toks) do
    if TokIs(Toks, I, 'unit') and TokIsIdent(Toks, I + 1) then
    begin
      Result.UnitLine := Toks[I].Line;
      Result.UnitName := Toks[I + 1].Text;
      J := I + 2;
      while TokIs(Toks, J, '.') and TokIsIdent(Toks, J + 1) do
      begin
        Result.UnitName := Result.UnitName + '.' + Toks[J + 1].Text;
        Inc(J, 2);
      end;
      Break;
    end;

  // TFoo = class(TBar) ... end;
  I := 0;
  while I < Length(Toks) do
  begin
    if Toks[I].IsIdent and TokIs(Toks, I + 1, '=') and TokIs(Toks, I + 2, 'class') and
       TokIs(Toks, I + 3, '(') and TokIsIdent(Toks, I + 4) then
    begin
      Cls := Default(TTestClassInfo);
      Cls.Name := Toks[I].Text;
      Cls.Line := Toks[I].Line;
      // A unit-qualified ancestor (fpcunit.TTestCase) is named by its last segment
      J := I + 4;
      Cls.ParentName := Toks[J].Text;
      while TokIs(Toks, J + 1, '.') and TokIsIdent(Toks, J + 2) do
      begin
        Cls.ParentName := Toks[J + 2].Text;
        Inc(J, 2);
      end;
      // Skip the rest of the ancestor list (possibly 'TBar, IFoo')
      while (J < Length(Toks)) and (not TokIs(Toks, J, ')')) do
        Inc(J);
      // The short form 'TFoo = class(TBar);' has no body: it runs what it inherits
      if TokIs(Toks, J + 1, ';') then
        I := J + 2
      else
        I := ParseClassBody(Toks, J + 1, Cls);
      AddOrMergeClass(Result.Classes, Cls);
      Continue;
    end;
    Inc(I);
  end;

  // procedure TFoo.TestBar;  -> implementation line
  for I := 0 to High(Toks) - 3 do
    if (TokIs(Toks, I, 'procedure') or TokIs(Toks, I, 'function')) and
       TokIsIdent(Toks, I + 1) and TokIs(Toks, I + 2, '.') and TokIsIdent(Toks, I + 3) then
      for ClassIdx := 0 to High(Result.Classes) do
        if SameText(Result.Classes[ClassIdx].Name, Toks[I + 1].Text) then
          for M := 0 to High(Result.Classes[ClassIdx].Methods) do
            if SameText(Result.Classes[ClassIdx].Methods[M].Name, Toks[I + 3].Text) then
              Result.Classes[ClassIdx].Methods[M].ImplLine := Toks[I + 3].Line;

  // uses a, b.c in 'b.c.pas', d;
  K := 0;
  while K < Length(Toks) do
  begin
    if TokIs(Toks, K, 'uses') then
    begin
      Inc(K);
      while (K < Length(Toks)) and (not TokIs(Toks, K, ';')) do
      begin
        if TokIsIdent(Toks, K) and (not TokIs(Toks, K, 'in')) then
          AppendName(Result.UsedUnits, ReadDottedName(Toks, K))
        else
          Inc(K);
      end;
    end;
    Inc(K);
  end;

  // RegisterTest(...), RegisterTests([...]), RegisterTestDecorator(...), RegisterTestInSuite(...)
  for K := 0 to High(Toks) do
    if Toks[K].IsIdent and IsRegisterCall(Toks[K].Text) then
    begin
      Result.HasRegisterTest := True;
      if not TokIs(Toks, K + 1, '(') then
        Continue;
      Depth := 0;
      J := K + 1;
      while J < Length(Toks) do
      begin
        if TokIs(Toks, J, '(') then
          Inc(Depth)
        else if TokIs(Toks, J, ')') then
        begin
          Dec(Depth);
          if Depth = 0 then
            Break;
        end
        else if Toks[J].IsIdent then
          AppendName(Result.RegisteredNames, Toks[J].Text);
        Inc(J);
      end;
    end;
end;

type
  { A class declared in a test unit or a support unit, with what it inherits from. }
  TClassRef = record
    Name: string;
    ParentName: string;
    FilePath: string;
    IsTest: Boolean;
    Methods: TTestMethodInfoArray;
  end;
  TClassRefArray = array of TClassRef;

const
  MAX_ANCESTOR_DEPTH = 64;

procedure AddClassRefs(var Refs: TClassRefArray; const Units: TTestUnitInfoArray);
var
  U, C, N: Integer;
begin
  for U := 0 to High(Units) do
    for C := 0 to High(Units[U].Classes) do
    begin
      N := Length(Refs);
      SetLength(Refs, N + 1);
      Refs[N].Name := Units[U].Classes[C].Name;
      Refs[N].ParentName := Units[U].Classes[C].ParentName;
      Refs[N].FilePath := Units[U].FilePath;
      Refs[N].IsTest := False;
      Refs[N].Methods := Units[U].Classes[C].Methods;
    end;
end;

function FindClassRef(const Refs: TClassRefArray; const Name: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Refs) do
    if SameText(Refs[I].Name, Name) then
      Exit(I);
  Result := -1;
end;

procedure MarkTestClassRefs(var Refs: TClassRefArray);
var
  I, P: Integer;
  Changed: Boolean;
begin
  repeat
    Changed := False;
    for I := 0 to High(Refs) do
    begin
      if Refs[I].IsTest then
        Continue;
      if SameText(Refs[I].ParentName, 'TTestCase') then
        Refs[I].IsTest := True
      else
      begin
        P := FindClassRef(Refs, Refs[I].ParentName);
        if (P >= 0) and Refs[P].IsTest then
          Refs[I].IsTest := True;
      end;
      Changed := Changed or Refs[I].IsTest;
    end;
  until not Changed;
end;

function HasMethod(const Methods: TTestMethodInfoArray; const Name: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Methods) do
    if SameText(Methods[I].Name, Name) then
      Exit(True);
  Result := False;
end;

{ Appends the published methods of all ancestors that the class does not declare itself (fpcunit runs them too). }
procedure AddInheritedMethods(var Cls: TTestClassInfo; const Refs: TClassRefArray);
var
  P, M, N, Depth: Integer;
  ParentName: string;
  Copied: TTestMethodInfo;
begin
  ParentName := Cls.ParentName;
  Depth := 0;
  while (not SameText(ParentName, 'TTestCase')) and (Depth < MAX_ANCESTOR_DEPTH) do
  begin
    P := FindClassRef(Refs, ParentName);
    if P < 0 then
      Exit;
    for M := 0 to High(Refs[P].Methods) do
      if not HasMethod(Cls.Methods, Refs[P].Methods[M].Name) then
      begin
        Copied := Refs[P].Methods[M];
        if Copied.FilePath = '' then
          Copied.FilePath := Refs[P].FilePath;
        N := Length(Cls.Methods);
        SetLength(Cls.Methods, N + 1);
        Cls.Methods[N] := Copied;
      end;
    ParentName := Refs[P].ParentName;
    Inc(Depth);
  end;
end;

procedure ResolveTestClasses(var Units: TTestUnitInfoArray; const SupportUnits: TTestUnitInfoArray);
var
  Refs: TClassRefArray;
  U, C, K, R: Integer;
  Kept: TTestClassInfoArray;
begin
  Refs := nil;
  AddClassRefs(Refs, Units);
  AddClassRefs(Refs, SupportUnits);
  MarkTestClassRefs(Refs);

  // Refs of the test units come first, in unit/class order
  R := 0;
  for U := 0 to High(Units) do
  begin
    Kept := nil;
    for C := 0 to High(Units[U].Classes) do
    begin
      if Refs[R].IsTest then
      begin
        K := Length(Kept);
        SetLength(Kept, K + 1);
        Kept[K] := Units[U].Classes[C];
        Kept[K].IsTest := True;
        AddInheritedMethods(Kept[K], Refs);
      end;
      Inc(R);
    end;
    Units[U].Classes := Kept;
  end;
end;

function IsPathInside(const ADir, ABase: string): Boolean;
var
  D, B: string;
begin
  D := IncludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(ADir)));
  B := IncludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(ABase)));
  {$IFDEF WINDOWS}
  Result := (Length(D) >= Length(B)) and SameText(Copy(D, 1, Length(B)), B);
  {$ELSE}
  Result := (Length(D) >= Length(B)) and (Copy(D, 1, Length(B)) = B);
  {$ENDIF}
end;

{ True for Dir inside an excluded directory of the project. Only the part below ProjectDir counts, so a project
  that itself lives below e.g. node_modules is still searched. Dir must be inside ProjectDir (IsPathInside). }
function IsExcludedDir(const ProjectDir, Dir: string): Boolean;
var
  Base, Norm: string;
begin
  Base := IncludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(ProjectDir)));
  Norm := IncludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(Dir)));
  Norm := '/' + LowerCase(NormalizeForwardSlashes(Copy(Norm, Length(Base) + 1, MaxInt)));
  Result := (Pos('/.nik/', Norm) > 0) or (Pos('/.git/', Norm) > 0) or
    (Pos('/node_modules/', Norm) > 0);
end;

procedure AddWarning(var AResult: TTestDiscoveryResult; const AFile: string;
  ALine: Integer; const AMsg: string);
var
  N: Integer;
begin
  N := Length(AResult.Warnings);
  SetLength(AResult.Warnings, N + 1);
  AResult.Warnings[N].FilePath := AFile;
  AResult.Warnings[N].Line := ALine;
  AResult.Warnings[N].Message := AMsg;
end;

function IsPascalSourceFileName(const FileName: string): Boolean;
var
  Ext: string;
begin
  Ext := LowerCase(ExtractFileExt(FileName));
  Result := (Ext = '.pas') or (Ext = '.pp');
end;

function NameInList(const Names: TStringArray; const Name: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Names) do
    if SameText(Names[I], Name) then
      Exit(True);
  Result := False;
end;

{ True when a class of the test units does not derive from TTestCase as far as the scanned units tell,
  and its ancestor chain ends in a class that none of them declares (a further support unit may). }
function HasUnresolvedAncestors(const Units, SupportUnits: TTestUnitInfoArray): Boolean;
var
  Refs: TClassRefArray;
  I, P, Depth, TestUnitClassCount: Integer;
  ParentName: string;
begin
  Refs := nil;
  AddClassRefs(Refs, Units);
  TestUnitClassCount := Length(Refs);
  AddClassRefs(Refs, SupportUnits);
  MarkTestClassRefs(Refs);
  for I := 0 to TestUnitClassCount - 1 do
  begin
    if Refs[I].IsTest then
      Continue;
    ParentName := Refs[I].ParentName;
    Depth := 0;
    repeat
      P := FindClassRef(Refs, ParentName);
      if P < 0 then
        Exit(True);
      ParentName := Refs[P].ParentName;
      Inc(Depth);
    until Depth >= MAX_ANCESTOR_DEPTH;
  end;
  Result := False;
end;

{ Scans the units used by the test units (transitively, only files inside the roots) until all test class
  ancestors are known. }
function LoadSupportUnits(const Units: TTestUnitInfoArray; const Candidates: TStringArray): TTestUnitInfoArray;
var
  Pending, Next, Loaded: TStringArray;
  I, U, C, N: Integer;
  Info: TTestUnitInfo;
begin
  Result := nil;
  Loaded := nil;
  Pending := nil;
  for U := 0 to High(Units) do
    for I := 0 to High(Units[U].UsedUnits) do
      AppendName(Pending, Units[U].UsedUnits[I]);

  while (Length(Pending) > 0) and HasUnresolvedAncestors(Units, Result) do
  begin
    Next := nil;
    for I := 0 to High(Pending) do
    begin
      if NameInList(Loaded, Pending[I]) then
        Continue;
      AppendName(Loaded, Pending[I]);
      for C := 0 to High(Candidates) do
        if SameText(ChangeFileExt(ExtractFileName(Candidates[C]), ''), Pending[I]) then
        begin
          Info := ScanTestUnitSource(Candidates[C], ReadFileTextUtf8(Candidates[C]));
          N := Length(Result);
          SetLength(Result, N + 1);
          Result[N] := Info;
          for U := 0 to High(Info.UsedUnits) do
            AppendName(Next, Info.UsedUnits[U]);
          Break;
        end;
    end;
    Pending := Next;
  end;
end;

{ Applies what the RegisterTest calls say: an unregistered class that is an ancestor of a registered one
  only runs through its descendants and is dropped; any other unregistered class stays listed (it will not
  run) and gets a warning. A unit whose registrations name none of the test classes registers them
  dynamically (e.g. through a function building a suite); all its classes count as registered. }
procedure ApplyRegistrations(var Res: TTestDiscoveryResult);
var
  Registered, Ancestors, TestClassNames: TStringArray;
  RegistersDynamically: array of Boolean;
  U, C, K, Depth: Integer;
  ParentName: string;
  Found: Boolean;
  Kept: TTestClassInfoArray;

  function IsRegistered(UnitIdx: Integer; const TestClass: string): Boolean;
  begin
    Result := RegistersDynamically[UnitIdx] or NameInList(Registered, TestClass);
  end;

  function ParentOf(const TestClass: string): string;
  var
    X, Y: Integer;
  begin
    for X := 0 to High(Res.Units) do
      for Y := 0 to High(Res.Units[X].Classes) do
        if SameText(Res.Units[X].Classes[Y].Name, TestClass) then
          Exit(Res.Units[X].Classes[Y].ParentName);
    Result := '';
  end;

begin
  Registered := nil;
  TestClassNames := nil;
  for U := 0 to High(Res.Units) do
  begin
    for K := 0 to High(Res.Units[U].RegisteredNames) do
      AppendName(Registered, Res.Units[U].RegisteredNames[K]);
    for C := 0 to High(Res.Units[U].Classes) do
      AppendName(TestClassNames, Res.Units[U].Classes[C].Name);
  end;
  for U := 0 to High(Res.SupportUnits) do
    for K := 0 to High(Res.SupportUnits[U].RegisteredNames) do
      AppendName(Registered, Res.SupportUnits[U].RegisteredNames[K]);

  SetLength(RegistersDynamically, Length(Res.Units));
  for U := 0 to High(Res.Units) do
  begin
    Found := False;
    for K := 0 to High(Res.Units[U].RegisteredNames) do
      if NameInList(TestClassNames, Res.Units[U].RegisteredNames[K]) then
      begin
        Found := True;
        Break;
      end;
    RegistersDynamically[U] := Res.Units[U].HasRegisterTest and (not Found);
  end;

  Ancestors := nil;
  for U := 0 to High(Res.Units) do
    for C := 0 to High(Res.Units[U].Classes) do
      if IsRegistered(U, Res.Units[U].Classes[C].Name) then
      begin
        ParentName := Res.Units[U].Classes[C].ParentName;
        Depth := 0;
        while (Depth < MAX_ANCESTOR_DEPTH) and NameInList(TestClassNames, ParentName) do
        begin
          if not NameInList(Ancestors, ParentName) then
            AppendName(Ancestors, ParentName);
          ParentName := ParentOf(ParentName);
          Inc(Depth);
        end;
      end;

  for U := 0 to High(Res.Units) do
  begin
    Kept := nil;
    for C := 0 to High(Res.Units[U].Classes) do
    begin
      if not IsRegistered(U, Res.Units[U].Classes[C].Name) then
      begin
        if NameInList(Ancestors, Res.Units[U].Classes[C].Name) then
          Continue;
        if Res.Units[U].HasRegisterTest then
          AddWarning(Res, Res.Units[U].FilePath, Res.Units[U].Classes[C].Line,
            Format('Test class ''%s'' is never registered (RegisterTest) and does not run.',
              [Res.Units[U].Classes[C].Name]));
      end;
      K := Length(Kept);
      SetLength(Kept, K + 1);
      Kept[K] := Res.Units[U].Classes[C];
    end;
    Res.Units[U].Classes := Kept;
  end;
end;

function DiscoverTestUnits(const AProjectDir: string;
  const ARoots: TStringArray): TTestDiscoveryResult;
var
  Seen: array of string;
  R, I, J, N, ClassCount: Integer;
  RootDir, FilePath, Expected: string;
  SR: TSearchRec;
  Info: TTestUnitInfo;
  Files, Candidates: TStringArray;

  function AlreadySeen(const AValue: string): Boolean;
  var
    X: Integer;
  begin
    Result := False;
    for X := 0 to High(Seen) do
    begin
      {$IFDEF WINDOWS}
      if SameText(Seen[X], AValue) then
      {$ELSE}
      if Seen[X] = AValue then
      {$ENDIF}
        Exit(True);
    end;
  end;

begin
  Result := Default(TTestDiscoveryResult);
  Seen := nil;
  Files := nil;
  Candidates := nil;

  for R := 0 to High(ARoots) do
  begin
    RootDir := ExcludeTrailingPathDelimiter(ExpandFileName(NormalizeNativeSeparators(ARoots[R])));
    if (RootDir = '') or AlreadySeen(RootDir) then
      Continue;
    N := Length(Seen);
    SetLength(Seen, N + 1);
    Seen[N] := RootDir;
    if (not DirectoryExists(RootDir)) or (not IsPathInside(RootDir, AProjectDir)) or
       IsExcludedDir(AProjectDir, RootDir) then
    begin
      AppendName(Result.SkippedDirs, RootDir);
      Continue;
    end;
    AppendName(Result.SearchedDirs, RootDir);

    if FindFirst(JoinPath(RootDir, '*'), faAnyFile and (not faDirectory), SR) = 0 then
    begin
      try
        repeat
          if IsTestUnitFileName(SR.Name) then
            AppendName(Files, JoinPath(RootDir, SR.Name))
          else if IsPascalSourceFileName(SR.Name) then
            AppendName(Candidates, JoinPath(RootDir, SR.Name));
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
    end;
  end;

  for I := 0 to High(Files) do
  begin
    FilePath := Files[I];
    Info := ScanTestUnitSource(FilePath, ReadFileTextUtf8(FilePath));
    Expected := ChangeFileExt(ExtractFileName(FilePath), '');
    if Info.UnitName = '' then
      raise ENikError.CreateFmt('%s:1: Test file does not declare a unit.', [FilePath]);
    if not SameText(Info.UnitName, Expected) then
      raise ENikError.CreateFmt('%s:%d: Unit name ''%s'' must match the file name (expected ''%s'').',
        [FilePath, Info.UnitLine, Info.UnitName, Expected]);
    for J := 0 to High(Result.Units) do
      if SameText(Result.Units[J].UnitName, Info.UnitName) then
        raise ENikError.CreateFmt('Duplicate test unit ''%s'': %s and %s',
          [Info.UnitName, Result.Units[J].FilePath, FilePath]);
    N := Length(Result.Units);
    SetLength(Result.Units, N + 1);
    Result.Units[N] := Info;
  end;

  Result.SupportUnits := LoadSupportUnits(Result.Units, Candidates);
  ResolveTestClasses(Result.Units, Result.SupportUnits);

  // Stable order by unit name
  for I := 0 to High(Result.Units) - 1 do
    for J := I + 1 to High(Result.Units) do
      if CompareText(Result.Units[J].UnitName, Result.Units[I].UnitName) < 0 then
      begin
        Info := Result.Units[I];
        Result.Units[I] := Result.Units[J];
        Result.Units[J] := Info;
      end;

  for I := 0 to High(Result.Units) do
  begin
    ClassCount := Length(Result.Units[I].Classes);
    if ClassCount = 0 then
      AddWarning(Result, Result.Units[I].FilePath, Result.Units[I].UnitLine,
        Format('Test unit ''%s'' declares no TTestCase descendants.', [Result.Units[I].UnitName]))
    else if not Result.Units[I].HasRegisterTest then
      AddWarning(Result, Result.Units[I].FilePath, Result.Units[I].UnitLine,
        Format('Test unit ''%s'' declares test classes but never calls RegisterTest in its initialization section.',
          [Result.Units[I].UnitName]));
  end;

  ApplyRegistrations(Result);
end;

procedure AppendUniqueDir(var Dirs: TStringArray; const Dir: string);
var
  I: Integer;
  Clean: string;
begin
  Clean := ExcludeTrailingPathDelimiter(Dir);
  if Clean = '' then
    Exit;
  for I := 0 to High(Dirs) do
    if SameText(Dirs[I], Clean) then
      Exit;
  AppendName(Dirs, Clean);
end;

function TestDiscoveryRoots(const ProjectDir, Entry: string; const UnitPaths: TStringArray): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  if Trim(Entry) <> '' then
    AppendUniqueDir(Result, ExtractFileDir(ResolveRelativePath(ProjectDir, Entry)));
  for I := 0 to High(UnitPaths) do
    AppendUniqueDir(Result, ResolveRelativePath(ProjectDir, UnitPaths[I]));
  if (Trim(Entry) = '') and (Length(UnitPaths) = 0) then
    AppendUniqueDir(Result, ExpandFileName(ProjectDir));
end;

function DisplayDirList(const ProjectDir: string; const Dirs: TStringArray): string;
var
  I: Integer;
  Base, Item: string;
begin
  Result := '';
  Base := ExcludeTrailingPathDelimiter(ExpandFileName(ProjectDir));
  for I := 0 to High(Dirs) do
  begin
    {$IFDEF WINDOWS}
    if SameText(Dirs[I], Base) then
    {$ELSE}
    if Dirs[I] = Base then
    {$ENDIF}
      Item := './'
    else if IsPathInside(Dirs[I], Base) then
      Item := NormalizeForwardSlashes(
        ExtractRelativePath(IncludeTrailingPathDelimiter(Base), IncludeTrailingPathDelimiter(Dirs[I])))
    else
      Item := Dirs[I];
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + Item;
  end;
  if Result = '' then
    Result := 'none';
end;

function NoTestsFoundMessage(const ProjectDir: string; const Disc: TTestDiscoveryResult): string;
begin
  Result := 'No tests found (searched: ' + DisplayDirList(ProjectDir, Disc.SearchedDirs);
  if Length(Disc.SkippedDirs) > 0 then
    Result := Result + '; skipped as missing, excluded or outside the project: ' +
      DisplayDirList(ProjectDir, Disc.SkippedDirs);
  Result := Result + '). Test units end in _test.pas or .test.pas and register TTestCase classes.';
end;

function GlobMatch(const APattern, AText: string): Boolean;
var
  P, T, StarP, StarT: Integer;
begin
  P := 1;
  T := 1;
  StarP := 0;
  StarT := 0;
  while T <= Length(AText) do
  begin
    if (P <= Length(APattern)) and (APattern[P] = '*') then
    begin
      StarP := P;
      StarT := T;
      Inc(P);
    end
    else if (P <= Length(APattern)) and (APattern[P] = AText[T]) then
    begin
      Inc(P);
      Inc(T);
    end
    else if StarP > 0 then
    begin
      P := StarP + 1;
      Inc(StarT);
      T := StarT;
    end
    else
      Exit(False);
  end;
  while (P <= Length(APattern)) and (APattern[P] = '*') do
    Inc(P);
  Result := P > Length(APattern);
end;

function TestIdMatchesFilter(const AId, AFilter: string): Boolean;
var
  Id, Flt: string;
begin
  Id := LowerCase(AId);
  Flt := LowerCase(Trim(AFilter));
  if Flt = '' then
    Exit(True);
  if Pos('*', Flt) > 0 then
    Exit(GlobMatch(Flt, Id));
  Result := (Id = Flt) or ((Length(Id) > Length(Flt)) and (Copy(Id, 1, Length(Flt) + 1) = Flt + '.'));
end;

function TestIdMatchesAnyFilter(const AId: string; const AFilters: TStringArray): Boolean;
var
  I: Integer;
begin
  if Length(AFilters) = 0 then
    Exit(True);
  for I := 0 to High(AFilters) do
    if TestIdMatchesFilter(AId, AFilters[I]) then
      Exit(True);
  Result := False;
end;

end.
