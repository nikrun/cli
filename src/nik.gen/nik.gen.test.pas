unit nik.gen.test;

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.types, nik.platform, nik.sdk.component.compiler, nik.manifest.types, nik.gen;

type
  TGenTests = class(TTestCase)
  private
    FRoot: string;
    FProjectDir: string;
    FGenDir: string;
    FSdk: TInstalledCompiler;
    function NewManifest: TResolvedManifest;
    function FpcresStubPath: string;
    procedure WriteProjectFile(const ARelPath, AContent: string);
    function ReadGenFile(const AName: string): string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestPackageGeneratesNothing;
    procedure TestProgramWithoutWindowsSectionGetsOnlyTheUnit;
    procedure TestUnitIsRewrittenOnlyWhenItsContentChanges;
    procedure TestWindowsSectionBuildsResourceThroughTheCompiler;
    procedure TestUnchangedInputsSkipTheResourceCompiler;
    procedure TestChangedVersionRecompilesTheResource;
    procedure TestChangedIconRecompilesTheResource;
    procedure TestExtraResourcesAreCompiledAlongside;
    procedure TestFilesNamedInExtraResourcesRecompileTheResource;
    procedure TestChangedResourceListRecompilesTheResource;
    procedure TestFailedResourceCompileIsRetried;
    procedure TestManifestFileIsCopiedUnchanged;
    procedure TestWindowsSectionWithoutManifestEmbedsAsInvoker;
    procedure TestNoDefaultManifestWithExtraResources;
    procedure TestNoDefaultManifestForLibraries;
    procedure TestManifestResourceForGeneratedPrograms;
    procedure TestNoResourceOnNonWindowsTargets;
    procedure TestNoResourceForTestBuilds;
    procedure TestMissingFilesAreReported;
    procedure TestMissingFpcresIsReported;
    procedure TestWarnsWhenNikManifestIsNotUsed;
    procedure TestWarnsWhenTheVersionDoesNotFit;
    procedure TestNoWarningWhenEntryOrSiblingUsesNikManifest;
    procedure TestOnlyAUsesClauseCountsAsUsingNikManifest;
    procedure TestResourceIsCopiedNextToTheUnitCache;
    procedure TestDiscardCompiledNikManifest;
  end;

implementation

uses
  nik.fs, nik.testkit;

var
  GStubCalls: Integer;
  GStubInputs: TStringArray;

procedure StubCompile(const AFpcres, AWorkDir: string; const AInputs: TStringArray;
  const AOutputRes: string);
var
  F: TStringList;
begin
  Inc(GStubCalls);
  GStubInputs := Copy(AInputs);
  F := TStringList.Create;
  try
    F.Add('stub resource ' + IntToStr(GStubCalls));
    F.SaveToFile(IncludeTrailingPathDelimiter(AWorkDir) + AOutputRes);
  finally
    F.Free;
  end;
end;

procedure FailingCompile(const AFpcres, AWorkDir: string; const AInputs: TStringArray;
  const AOutputRes: string);
begin
  raise ENikError.Create('fpcres failed');
end;

function Contains(const AList: TStringArray; const AValue: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(AList) do
    if AList[I] = AValue then
      Exit(True);
  Result := False;
end;

procedure TGenTests.SetUp;
begin
  FRoot := UniqueTempDir('nik-gen-test');
  FProjectDir := FRoot + PathDelim + 'proj';
  FGenDir := FRoot + PathDelim + 'gen';
  ForceDirectories(FProjectDir);
  GStubCalls := 0;
  GStubInputs := nil;

  FSdk := Default(TInstalledCompiler);
  FSdk.InstallPath := FRoot + PathDelim + 'sdk';
  FSdk.Manifest.Id := 'test-sdk';
  FSdk.Manifest.FpcVersion := '3.3.1';
  FSdk.Manifest.HostOs := 'win64';
  FSdk.Manifest.HostCpuArch := 'x86_64';
  FSdk.Manifest.HostTriplet := 'x86_64-win64';
  FSdk.Manifest.Paths.BinDir := 'bin';
  ForceDirectories(FSdk.InstallPath + PathDelim + 'bin');
  // The compiler is stubbed, but the SDK must still contain a file called fpcres.
  with TStringList.Create do
  try
    Add('stub');
    SaveToFile(FpcresStubPath);
  finally
    Free;
  end;
end;

function TGenTests.FpcresStubPath: string;
begin
  Result := FSdk.InstallPath + PathDelim + 'bin' + PathDelim +
    {$IFDEF WINDOWS}'fpcres.exe'{$ELSE}'fpcres'{$ENDIF};
end;

procedure TGenTests.TearDown;
begin
  DeleteDirectoryRecursive(FRoot);
end;

function TGenTests.NewManifest: TResolvedManifest;
begin
  Result := Default(TResolvedManifest);
  Result.Kind := mkProgram;
  Result.ProjectDir := FProjectDir;
  Result.ManifestPath := FProjectDir + PathDelim + 'nik.yaml';
  Result.ProjectName := 'demo';
  Result.ProjectVersion := '1.2.3';
  Result.ProfileName := 'debug';
  Result.Entry := 'src/demo.pas';
  Result.Output := 'bin/demo';
end;

procedure TGenTests.WriteProjectFile(const ARelPath, AContent: string);
var
  Path: string;
  F: TStringList;
begin
  Path := FProjectDir + PathDelim + StringReplace(ARelPath, '/', PathDelim, [rfReplaceAll]);
  ForceDirectories(ExtractFileDir(Path));
  F := TStringList.Create;
  try
    F.Text := AContent;
    F.SaveToFile(Path);
  finally
    F.Free;
  end;
end;

function TGenTests.ReadGenFile(const AName: string): string;
var
  F: TStringList;
begin
  F := TStringList.Create;
  try
    F.LoadFromFile(FGenDir + PathDelim + AName);
    Result := F.Text;
  finally
    F.Free;
  end;
end;

procedure TGenTests.TestPackageGeneratesNothing;
var
  M: TResolvedManifest;
  G: TGeneratedFiles;
begin
  M := NewManifest;
  M.Kind := mkPackage;
  G := GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertFalse(G.Generated);
  AssertFalse(G.HasResource);
  AssertFalse(DirectoryExists(FGenDir));
end;

procedure TGenTests.TestProgramWithoutWindowsSectionGetsOnlyTheUnit;
var
  G: TGeneratedFiles;
  Src: string;
begin
  G := GenerateProjectFiles(NewManifest, FSdk, FGenDir, @StubCompile);
  AssertTrue(G.Generated);
  AssertFalse(G.HasResource);
  AssertTrue(G.UnitChanged);
  AssertEquals(FGenDir, G.Dir);
  AssertEquals(0, GStubCalls);
  AssertTrue(FileExists(FGenDir + PathDelim + 'nikmanifest.pas'));
  AssertFalse(FileExists(FGenDir + PathDelim + 'windows.rc'));
  Src := ReadGenFile('nikmanifest.pas');
  AssertTrue(Pos('ProjectName = ''demo''', Src) > 0);
  AssertTrue(Pos('ProjectVersion = ''1.2.3''', Src) > 0);
  AssertTrue(Pos('BuildTarget = ''x86_64-win64''', Src) > 0);
  AssertEquals(0, Pos('{$R', Src));
end;

procedure TGenTests.TestUnitIsRewrittenOnlyWhenItsContentChanges;
var
  M: TResolvedManifest;
  G: TGeneratedFiles;
begin
  M := NewManifest;
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  G := GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertFalse('same content: nothing to rebuild', G.UnitChanged);
  M.ProjectVersion := '2.0.0';
  G := GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertTrue(G.UnitChanged);
  AssertTrue(Pos('ProjectVersion = ''2.0.0''', ReadGenFile('nikmanifest.pas')) > 0);

  M.ProjectVersion := '   ';
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertTrue('blank version falls back to 0.1.0', Pos('ProjectVersion = ''0.1.0''', ReadGenFile('nikmanifest.pas')) > 0);
end;

procedure TGenTests.TestWindowsSectionBuildsResourceThroughTheCompiler;
var
  M: TResolvedManifest;
  G: TGeneratedFiles;
begin
  WriteProjectFile('assets/demo.ico', 'ICON');
  M := NewManifest;
  M.Windows.Present := True;
  M.Windows.Icon := 'assets/demo.ico';
  M.Windows.HasManifest := True;
  M.Windows.ExecutionLevel := 'requireAdministrator';
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');

  G := GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertTrue(G.HasResource);
  AssertTrue(G.UnitChanged);
  AssertEquals(1, GStubCalls);
  AssertEquals(1, Length(GStubInputs));
  AssertEquals('windows.rc', GStubInputs[0]);
  AssertTrue(FileExists(FGenDir + PathDelim + 'windows.res'));
  AssertTrue(FileExists(FGenDir + PathDelim + 'icon.ico'));
  AssertTrue(Pos('requireAdministrator', ReadGenFile('app.manifest')) > 0);
  AssertTrue(Pos('1 ICON "icon.ico"', ReadGenFile('windows.rc')) > 0);
  AssertTrue(Pos('1 24 "app.manifest"', ReadGenFile('windows.rc')) > 0);
  AssertTrue('the unit names the resource by its bare file name',
    Pos('{$R windows.res}', ReadGenFile('nikmanifest.pas')) > 0);
  AssertEquals(0, Length(G.Warnings));
end;

procedure TGenTests.TestUnchangedInputsSkipTheResourceCompiler;
var
  M: TResolvedManifest;
  G: TGeneratedFiles;
begin
  WriteProjectFile('assets/demo.ico', 'ICON');
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  M.Windows.Icon := 'assets/demo.ico';
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  G := GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals(1, GStubCalls);
  AssertFalse(G.UnitChanged);
  AssertTrue(G.HasResource);
end;

procedure TGenTests.TestChangedVersionRecompilesTheResource;
var
  M: TResolvedManifest;
  G: TGeneratedFiles;
begin
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  M.ProjectVersion := 'v0.2.0-build.16-channel.stable';
  G := GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals(2, GStubCalls);
  AssertTrue(G.UnitChanged);
  AssertTrue(Pos('FILEVERSION 0,2,0,16', ReadGenFile('windows.rc')) > 0);
end;

procedure TGenTests.TestChangedIconRecompilesTheResource;
var
  M: TResolvedManifest;
begin
  WriteProjectFile('assets/demo.ico', 'ICON ONE');
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  M.Windows.Icon := 'assets/demo.ico';
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  WriteProjectFile('assets/demo.ico', 'ICON TWO, longer');
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals(2, GStubCalls);
end;

procedure TGenTests.TestExtraResourcesAreCompiledAlongside;
var
  M: TResolvedManifest;
begin
  WriteProjectFile('assets/extra.rc', '2 RCDATA { "x" }');
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  SetLength(M.Windows.Resources, 1);
  M.Windows.Resources[0] := 'assets/extra.rc';
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals(2, Length(GStubInputs));
  AssertEquals('windows.rc', GStubInputs[0]);
  AssertTrue(Pos('extra.rc', GStubInputs[1]) > 0);
  AssertEquals('extra resources are passed as absolute paths', ExpandFileName(GStubInputs[1]), GStubInputs[1]);
end;

procedure TGenTests.TestFilesNamedInExtraResourcesRecompileTheResource;
var
  M: TResolvedManifest;
  Later: LongInt;
begin
  WriteProjectFile('assets/tray.ico', 'ICON ONE');
  WriteProjectFile('assets/data.bin', 'DATA');
  WriteProjectFile('assets/extra.rc',
    '2 ICON "tray.ico"' + LineEnding + '3 RCDATA data.bin' + LineEnding + '4 RCDATA "not a file.bin"');
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  SetLength(M.Windows.Resources, 1);
  M.Windows.Resources[0] := 'assets/extra.rc';
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals('unchanged', 1, GStubCalls);

  Later := DateTimeToFileDate(Now + 1 / 24);
  FileSetDate(FProjectDir + PathDelim + 'assets' + PathDelim + 'tray.ico', Later);
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals('a quoted file name of the .rc changed', 2, GStubCalls);

  FileSetDate(FProjectDir + PathDelim + 'assets' + PathDelim + 'tray.ico', DateTimeToFileDate(Now - 1));
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals('unchanged again', 2, GStubCalls);

  FileSetDate(FProjectDir + PathDelim + 'assets' + PathDelim + 'data.bin', Later);
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals('a bare file name of the .rc changed', 3, GStubCalls);
end;

procedure TGenTests.TestChangedResourceListRecompilesTheResource;
var
  M: TResolvedManifest;
  Earlier: LongInt;
begin
  WriteProjectFile('assets/a.rc', '2 RCDATA { "a" }');
  WriteProjectFile('assets/b.rc', '2 RCDATA { "b" }');
  Earlier := DateTimeToFileDate(Now - 1);
  FileSetDate(FProjectDir + PathDelim + 'assets' + PathDelim + 'a.rc', Earlier);
  FileSetDate(FProjectDir + PathDelim + 'assets' + PathDelim + 'b.rc', Earlier);
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  SetLength(M.Windows.Resources, 1);
  M.Windows.Resources[0] := 'assets/a.rc';
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  M.Windows.Resources[0] := 'assets/b.rc';
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals('an older file in place of another one', 2, GStubCalls);
  AssertTrue(Pos('b.rc', GStubInputs[1]) > 0);
end;

procedure TGenTests.TestFailedResourceCompileIsRetried;
var
  M: TResolvedManifest;
begin
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  M.ProjectVersion := '2.0.0';
  try
    GenerateProjectFiles(M, FSdk, FGenDir, @FailingCompile);
    Fail('Expected the resource compiler error');
  except
    on E: ENikError do
      AssertEquals('fpcres failed', E.Message);
  end;
  AssertFalse('no outdated resource is left behind', FileExists(FGenDir + PathDelim + 'windows.res'));
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals('the next build compiles it again', 2, GStubCalls);
end;

procedure TGenTests.TestManifestFileIsCopiedUnchanged;
var
  M: TResolvedManifest;
begin
  WriteProjectFile('assets/custom.manifest', '<assembly custom="yes"/>');
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  M.Windows.HasManifest := True;
  M.Windows.ManifestFile := 'assets/custom.manifest';
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertTrue(Pos('<assembly custom="yes"/>', ReadGenFile('app.manifest')) > 0);
  AssertEquals(0, Pos('requestedExecutionLevel', ReadGenFile('app.manifest')));
end;

procedure TGenTests.TestWindowsSectionWithoutManifestEmbedsAsInvoker;
var
  M: TResolvedManifest;
begin
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertTrue(Pos('1 24 "app.manifest"', ReadGenFile('windows.rc')) > 0);
  AssertTrue(Pos('level="asInvoker"', ReadGenFile('app.manifest')) > 0);
  AssertEquals('the default manifest does not declare supported systems', 0,
    Pos('supportedOS', ReadGenFile('app.manifest')));
end;

procedure TGenTests.TestNoDefaultManifestWithExtraResources;
var
  M: TResolvedManifest;
begin
  // An extra resource may carry its own manifest; a second RT_MANIFEST 1 would collide with it
  WriteProjectFile('assets/extra.rc', '1 24 "own.manifest"');
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  SetLength(M.Windows.Resources, 1);
  M.Windows.Resources[0] := 'assets/extra.rc';
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals(0, Pos(' 24 ', ReadGenFile('windows.rc')));
  AssertFalse(FileExists(FGenDir + PathDelim + 'app.manifest'));
end;

procedure TGenTests.TestNoDefaultManifestForLibraries;
var
  M: TResolvedManifest;
begin
  WriteProjectFile('src/demo.pas', 'library demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Kind := mkLibrary;
  M.Windows.Present := True;
  GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals(0, Pos(' 24 ', ReadGenFile('windows.rc')));
end;

procedure TGenTests.TestManifestResourceForGeneratedPrograms;
var
  Dir, Rc, Xml: string;
begin
  Dir := FRoot + PathDelim + 'runner';
  AssertTrue(GenerateManifestResource(FSdk, Dir, 'nik_demo', @StubCompile));
  AssertEquals(1, GStubCalls);
  AssertEquals(1, Length(GStubInputs));
  AssertEquals('nik_demo.rc', GStubInputs[0]);
  AssertTrue(FileExists(Dir + PathDelim + 'nik_demo.res'));
  with TStringList.Create do
  try
    LoadFromFile(Dir + PathDelim + 'nik_demo.rc');
    Rc := Text;
    LoadFromFile(Dir + PathDelim + 'nik_demo.manifest');
    Xml := Text;
  finally
    Free;
  end;
  AssertTrue(Rc, Pos('1 24 "nik_demo.manifest"', Rc) > 0);
  AssertTrue(Xml, Pos('level="asInvoker"', Xml) > 0);
  AssertFalse('unchanged inputs are not compiled again', GenerateManifestResource(FSdk, Dir, 'nik_demo', @StubCompile));
  AssertEquals(1, GStubCalls);
end;

procedure TGenTests.TestNoResourceOnNonWindowsTargets;
var
  M: TResolvedManifest;
  G: TGeneratedFiles;
begin
  M := NewManifest;
  M.Windows.Present := True;
  FSdk.Manifest.HostOs := 'linux';
  FSdk.Manifest.HostTriplet := 'x86_64-linux';
  G := GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertTrue(G.Generated);
  AssertFalse(G.HasResource);
  AssertEquals(0, GStubCalls);
  AssertFalse(FileExists(FGenDir + PathDelim + 'windows.rc'));
  AssertEquals(0, Length(G.Warnings));

  // Cross-compiling from Linux host to Windows target generates the Windows resource
  G := GenerateProjectFiles(M, FSdk, TPlatform.Create(caX86_64, osWin64), FGenDir, @StubCompile);
  AssertTrue(G.Generated);
  AssertTrue(G.HasResource);
  AssertEquals(1, GStubCalls);
  AssertTrue(Pos('BuildTarget = ''x86_64-win64''', ReadGenFile('nikmanifest.pas')) > 0);
end;

procedure TGenTests.TestNoResourceForTestBuilds;
var
  M: TResolvedManifest;
  G: TGeneratedFiles;
begin
  M := NewManifest;
  M.ForTest := True;
  M.Windows.Present := True;
  G := GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertTrue(G.Generated);
  AssertFalse(G.HasResource);
  AssertEquals(0, GStubCalls);
end;

procedure TGenTests.TestMissingFilesAreReported;
var
  M: TResolvedManifest;

  procedure ExpectFailure(const AFragment: string);
  begin
    try
      GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
      Fail('Expected ENikError containing "' + AFragment + '"');
    except
      on E: ENikError do
        AssertTrue(E.Message, Pos(AFragment, E.Message) > 0);
    end;
  end;

begin
  M := NewManifest;
  M.Windows.Present := True;
  M.Windows.Icon := 'assets/missing.ico';
  ExpectFailure('`windows.icon` file not found');

  M.Windows.Icon := '';
  M.Windows.HasManifest := True;
  M.Windows.ManifestFile := 'assets/missing.manifest';
  ExpectFailure('`windows.manifest.file` not found');

  M.Windows.HasManifest := False;
  M.Windows.ManifestFile := '';
  SetLength(M.Windows.Resources, 1);
  M.Windows.Resources[0] := 'assets/missing.rc';
  ExpectFailure('`windows.resources` file not found');
end;

procedure TGenTests.TestMissingFpcresIsReported;
var
  M: TResolvedManifest;
begin
  M := NewManifest;
  M.Windows.Present := True;
  DeleteFile(FpcresStubPath);
  try
    GenerateProjectFiles(M, FSdk, FGenDir);
    Fail('Expected ENikError for a SDK without fpcres');
  except
    on E: ENikError do
      AssertTrue(E.Message, Pos('does not contain `fpcres`', E.Message) > 0);
  end;
end;

procedure TGenTests.TestWarnsWhenNikManifestIsNotUsed;
var
  M: TResolvedManifest;
  G: TGeneratedFiles;
begin
  WriteProjectFile('src/demo.pas', 'program demo; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  G := GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals(1, Length(G.Warnings));
  AssertTrue(G.Warnings[0], Pos('uses nikmanifest', G.Warnings[0]) > 0);
end;

procedure TGenTests.TestWarnsWhenTheVersionDoesNotFit;
var
  M: TResolvedManifest;
  G: TGeneratedFiles;
begin
  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifest; begin end.');
  M := NewManifest;
  M.Windows.Present := True;
  M.ProjectVersion := '1.0.0-build.70000';
  G := GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile);
  AssertEquals(1, Length(G.Warnings));
  AssertTrue(G.Warnings[0], Pos('does not fit a Windows version', G.Warnings[0]) > 0);
end;

procedure TGenTests.TestNoWarningWhenEntryOrSiblingUsesNikManifest;
var
  M: TResolvedManifest;
begin
  M := NewManifest;
  M.Windows.Present := True;

  WriteProjectFile('src/demo.pas', 'program demo; uses NikManifest; begin end.');
  AssertEquals('entry mentions it (case-insensitive)', 0,
    Length(GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile).Warnings));

  WriteProjectFile('src/demo.pas', 'program demo; uses helper; begin end.');
  WriteProjectFile('src/helper.pas', 'unit helper; interface uses nikmanifest; implementation end.');
  AssertEquals('a sibling unit of the entry mentions it', 0,
    Length(GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile).Warnings));

  DeleteFile(FProjectDir + PathDelim + 'src' + PathDelim + 'helper.pas');
  WriteProjectFile('lib/other.pas', 'unit other; interface uses nikmanifest; implementation end.');
  AssertEquals(1, Length(GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile).Warnings));
  SetLength(M.UnitPaths, 1);
  M.UnitPaths[0] := 'lib';
  AssertEquals('a unit path of the manifest mentions it', 0,
    Length(GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile).Warnings));
end;

procedure TGenTests.TestOnlyAUsesClauseCountsAsUsingNikManifest;
var
  M: TResolvedManifest;

  function WarningCount: Integer;
  begin
    Result := Length(GenerateProjectFiles(M, FSdk, FGenDir, @StubCompile).Warnings);
  end;

begin
  M := NewManifest;
  M.Windows.Present := True;

  WriteProjectFile('src/demo.pas',
    'program demo; { uses nikmanifest; } (* nikmanifest *)' + LineEnding +
    '// uses nikmanifest;' + LineEnding +
    'begin WriteLn(''nikmanifest''); end.');
  AssertEquals('comments and strings do not use the unit', 1, WarningCount);

  WriteProjectFile('src/demo.pas', 'program demo; uses nikmanifestx; begin end.');
  AssertEquals('a longer name is another unit', 1, WarningCount);

  WriteProjectFile('src/demo.pas', 'program demo; var nikmanifest: Integer; begin end.');
  AssertEquals('an identifier outside a uses clause', 1, WarningCount);

  WriteProjectFile('src/demo.pas',
    'program demo;' + LineEnding +
    'uses SysUtils, { the resource } (* unit *) NikManifest in ''gen/nikmanifest.pas'';' + LineEnding +
    'begin end.');
  AssertEquals('a uses clause with comments and in', 0, WarningCount);

  WriteProjectFile('src/demo.pas', 'program demo; uses helper; begin end.');
  WriteProjectFile('src/helper.pp', 'unit helper; interface implementation uses nikmanifest; end.');
  AssertEquals('a .pp unit next to the entry', 0, WarningCount);
  DeleteFile(FProjectDir + PathDelim + 'src' + PathDelim + 'helper.pp');

  WriteProjectFile('src/demo.pas', 'program demo; {$I uses.inc} begin end.');
  WriteProjectFile('src/uses.inc', 'uses nikmanifest;');
  AssertEquals('an include file next to the entry', 0, WarningCount);
end;

procedure TGenTests.TestResourceIsCopiedNextToTheUnitCache;
var
  CacheDir: string;
begin
  CacheDir := FRoot + PathDelim + 'cache';
  CopyResourceToUnitCache(FGenDir, CacheDir);
  AssertFalse('nothing to copy before the resource exists', FileExists(CacheDir + PathDelim + 'windows.res'));

  ForceDirectories(FGenDir);
  with TStringList.Create do
  try
    Add('first');
    SaveToFile(FGenDir + PathDelim + 'windows.res');
  finally
    Free;
  end;
  CopyResourceToUnitCache(FGenDir, CacheDir);
  AssertTrue(FileExists(CacheDir + PathDelim + 'windows.res'));

  with TStringList.Create do
  try
    Add('second, longer');
    SaveToFile(FGenDir + PathDelim + 'windows.res');
  finally
    Free;
  end;
  CopyResourceToUnitCache(FGenDir, CacheDir);
  with TStringList.Create do
  try
    LoadFromFile(CacheDir + PathDelim + 'windows.res');
    AssertEquals('a changed resource is copied again', 'second, longer', Strings[0]);
  finally
    Free;
  end;
end;

procedure TGenTests.TestDiscardCompiledNikManifest;
var
  F: TStringList;
begin
  ForceDirectories(FGenDir);
  F := TStringList.Create;
  try
    F.Add('x');
    F.SaveToFile(FGenDir + PathDelim + 'nikmanifest.ppu');
    F.SaveToFile(FGenDir + PathDelim + 'nikmanifest.o');
    F.SaveToFile(FGenDir + PathDelim + 'other.ppu');
  finally
    F.Free;
  end;
  DiscardCompiledNikManifest(FGenDir);
  AssertFalse(FileExists(FGenDir + PathDelim + 'nikmanifest.ppu'));
  AssertFalse(FileExists(FGenDir + PathDelim + 'nikmanifest.o'));
  AssertTrue('other units stay', FileExists(FGenDir + PathDelim + 'other.ppu'));
  DiscardCompiledNikManifest(FGenDir + PathDelim + 'does-not-exist');
end;

initialization
  RegisterTest(TGenTests);
end.
