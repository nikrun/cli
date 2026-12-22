unit nik.compiler.args.test;

{ fpcunit tests for the command line of the compiler that nik derives from a compile spec. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TCheckOnlyArgsTests = class(TTestCase)
  published
    procedure TestCheckOnlyKeepsLinkFilesInTheUnitCache;
    procedure TestCheckOnlyWithoutEntryPassesNoEmptyArgument;
  end;

  TCompilerArgsTests = class(TTestCase)
  published
    procedure TestWholeCommandLines;
    procedure TestFixedArgumentsComeFirst;
    procedure TestDialectAndWarnings;
    procedure TestSubsystemOnlyForWindowsExecutables;
    procedure TestPicAndCodeGeneration;
    procedure TestUndefinesBeforeDefines;
    procedure TestDebugInfoVariants;
    procedure TestRuntimeChecks;
    procedure TestOptimizationLinkingAndStripping;
    procedure TestPathsOutputAndEntryOrder;
    procedure TestLinkLibrariesOnlyWhenLinking;
  end;

implementation

uses
  nik.types, nik.platform, nik.compiler.types, nik.compiler.args;

function CheckOnlySpec: TCompileSpec;
begin
  Result := Default(TCompileSpec);
  Result.ArtifactKind := cakCheckOnly;
  Result.UnitOutputDir := 'cache';
  Result.OutputBinaryPath := 'bin/app.exe';
  Result.EntryPath := 'main.pas';
end;

function HasArg(const Args: TStringArray; const Arg: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Args) do
    if Args[I] = Arg then
      Exit(True);
  Result := False;
end;

procedure TCheckOnlyArgsTests.TestCheckOnlyKeepsLinkFilesInTheUnitCache;
var
  Args: TStringArray;
begin
  Args := BuildCompilerArgs(CheckOnlySpec);
  AssertTrue('no linking', HasArg(Args, '-Cn'));
  AssertTrue('link.res and ppas into the cache', HasArg(Args, '-FEcache'));
  AssertFalse('no binary name', HasArg(Args, '-oapp.exe'));
  AssertEquals('main.pas', Args[High(Args)]);
end;

procedure TCheckOnlyArgsTests.TestCheckOnlyWithoutEntryPassesNoEmptyArgument;
var
  Spec: TCompileSpec;
  Args: TStringArray;
begin
  Spec := CheckOnlySpec;
  Spec.EntryPath := '';
  Args := BuildCompilerArgs(Spec);
  AssertFalse('no empty argument', HasArg(Args, ''));
end;

{ TCompilerArgsTests }

function ExeSpec: TCompileSpec;
begin
  Result := Default(TCompileSpec);
  Result.ArtifactKind := cakExecutable;
  Result.Target := TPlatform.Create(caX86_64, osLinux);
  Result.EntryPath := 'main.pas';
  Result.Build.Warnings.Notes := True;
end;

{ The arguments joined by single blanks and framed by blanks, so ' -Sh ' finds exactly one argument. }
function ArgLine(const Spec: TCompileSpec): string;
var
  Args: TStringArray;
  I: Integer;
begin
  Args := BuildCompilerArgs(Spec);
  Result := ' ';
  for I := 0 to High(Args) do
    Result := Result + Args[I] + ' ';
end;

procedure AssertHas(const Msg, Line, Expected: string); overload;
begin
  TAssert.AssertTrue(Msg + ': ''' + Expected + ''' in' + Line, Pos(' ' + Expected + ' ', Line) > 0);
end;

procedure AssertHas(const Line, Expected: string); overload;
begin
  AssertHas('expected', Line, Expected);
end;

procedure AssertHasNot(const Msg, Line, Unexpected: string); overload;
begin
  TAssert.AssertFalse(Msg + ': ''' + Unexpected + ''' not in' + Line, Pos(' ' + Unexpected + ' ', Line) > 0);
end;

procedure AssertHasNot(const Line, Unexpected: string); overload;
begin
  AssertHasNot('unexpected', Line, Unexpected);
end;

procedure AssertBefore(const Msg, Line, First, Second: string); overload;
begin
  AssertHas(Line, First);
  AssertHas(Line, Second);
  TAssert.AssertTrue(Msg + ': ''' + First + ''' before ''' + Second + ''' in' + Line,
    Pos(' ' + First + ' ', Line) < Pos(' ' + Second + ' ', Line));
end;

procedure AssertBefore(const Line, First, Second: string); overload;
begin
  AssertBefore('order', Line, First, Second);
end;

{ Whole command lines: what comes later overrides what comes before, so the order counts as much as the
  arguments. }
procedure TCompilerArgsTests.TestWholeCommandLines;
var
  Spec: TCompileSpec;
begin
  AssertEquals('a program with nothing set', ' -n -vq -viwn -vb -l- -Sh- main.pas ', ArgLine(ExeSpec));

  Spec := ExeSpec;
  Spec.FpcCfgPath := 'sdk/fpc.cfg';
  Spec.Target := TPlatform.Create(caAarch64, osWin64);
  Spec.Build.Mode := 'objfpc';
  Spec.Build.ModeSwitches := TStringArray.Create('advancedrecords', 'typehelpers');
  Spec.Build.LongStrings := True;
  Spec.Build.HasSubsystem := True;
  Spec.Build.Subsystem := csConsole;
  Spec.Build.Defines := TStringArray.Create('DEBUG', 'LCL');
  Spec.Build.DebugInfo := 'dwarf3';
  Spec.Build.Heaptrc := True;
  Spec.Build.HasAssertions := True;
  Spec.Build.Assertions := True;
  Spec.Build.HasExplicitChecks := True;
  Spec.Build.Checks := TStringArray.Create('all');
  Spec.Build.HasOptimization := True;
  Spec.Build.Optimization := 1;
  Spec.UnitPaths := TStringArray.Create('src', 'gen');
  Spec.IncludePaths := TStringArray.Create('src');
  Spec.UnitOutputDir := 'cache/units';
  Spec.OutputBinaryPath := 'bin/app.exe';
  AssertEquals('a debug build on Windows',
    ' -n @sdk/fpc.cfg -vq -viwn -vb -l- -Mobjfpc -Madvancedrecords -Mtypehelpers -Sh -WG- -dDEBUG -dLCL' +
    ' -gl -gw3 -godwarfsets -gh -gl -Sa -Cr -Co -Ci -Ct -CR- -O1 -Fisrc -Fusrc -Fugen -FUcache/units' +
    ' -FEbin -oapp.exe main.pas ', ArgLine(Spec));

  Spec.CleanRebuild := True;
  Spec.EntryPath := 'cache/runner/runner.pas';
  Spec.UnitPaths := TStringArray.Create('cache/runner', 'cache/overlay', 'src', 'gen');
  Spec.ObjectPaths := TStringArray.Create('src');
  Spec.OutputBinaryPath := 'cache/units/app-test-cov.exe';
  Spec.Build.HasSubsystem := False;
  Spec.Build.Heaptrc := False;
  AssertEquals('a clean test build with coverage',
    ' -n @sdk/fpc.cfg -vq -viwn -vb -l- -B -Mobjfpc -Madvancedrecords -Mtypehelpers -Sh -dDEBUG -dLCL' +
    ' -gl -gw3 -godwarfsets -Sa -Cr -Co -Ci -Ct -CR- -O1 -Fisrc -Fucache/runner -Fucache/overlay -Fusrc' +
    ' -Fugen -Fosrc -FUcache/units -FEcache/units -oapp-test-cov.exe cache/runner/runner.pas ', ArgLine(Spec));

  Spec := ExeSpec;
  Spec.FpcCfgPath := 'gen/fpc-cross-aarch64-linux.cfg';
  Spec.Host := TPlatform.Create(caX86_64, osWin64);
  Spec.Target := TPlatform.Create(caAarch64, osLinux);
  Spec.IsCrossBuild := True;
  Spec.CrossToolsId := 'cross-tools';
  Spec.SysrootPath := 'sysroot';
  Spec.Build.LongStrings := True;
  Spec.Build.HasSubsystem := True;
  Spec.Build.Subsystem := csGui;
  Spec.Build.CpuType := 'ARMV8';
  Spec.Build.Undefines := TStringArray.Create('DEBUG');
  Spec.Build.Defines := TStringArray.Create('RELEASE');
  Spec.Build.DebugInfo := 'none';
  Spec.Build.HasAssertions := True;
  Spec.Build.HasExplicitChecks := True;
  Spec.Build.Checks := TStringArray.Create('none');
  Spec.Build.HasOptimization := True;
  Spec.Build.Optimization := 3;
  Spec.Build.HasSmartLink := True;
  Spec.Build.SmartLink := True;
  Spec.Build.HasStripSymbols := True;
  Spec.Build.StripSymbols := True;
  Spec.LibraryPaths := TStringArray.Create('libs');
  Spec.LinkLibraries := TStringArray.Create('ssl', '-lz');
  Spec.Build.LinkerArgs := TStringArray.Create('--as-needed');
  Spec.Build.FpcArgs := TStringArray.Create('-Xm', '-al');
  Spec.UnitOutputDir := 'cache/units';
  Spec.OutputBinaryPath := 'bin/aarch64-linux/app';
  AssertEquals('a release cross build for Linux',
    ' -n @gen/fpc-cross-aarch64-linux.cfg -vq -viwn -vb -l- -Sh -CpARMV8 -uDEBUG -dRELEASE -g- -Sa-' +
    ' -Cr- -Co- -Ci- -Ct- -CR- -O3 -CX -XX -Xs -Fllibs -FUcache/units -FEbin/aarch64-linux -oapp' +
    ' -k-lssl -k-lz -k--as-needed -Xm -al main.pas ', ArgLine(Spec));

  Spec.ArtifactKind := cakSharedLibrary;
  Spec.OutputBinaryPath := 'bin/libapp.so';
  AssertEquals('a library for Linux is position independent',
    ' -n @gen/fpc-cross-aarch64-linux.cfg -vq -viwn -vb -l- -Sh -Cg -CpARMV8 -uDEBUG -dRELEASE -g- -Sa-' +
    ' -Cr- -Co- -Ci- -Ct- -CR- -O3 -CX -XX -Xs -Fllibs -FUcache/units -FEbin -olibapp.so' +
    ' -k-lssl -k-lz -k--as-needed -Xm -al main.pas ', ArgLine(Spec));

  Spec.ArtifactKind := cakCheckOnly;
  AssertEquals('a check of the language server links nothing',
    ' -n @gen/fpc-cross-aarch64-linux.cfg -vq -viwn -vb -l- -Sh -CpARMV8 -uDEBUG -dRELEASE -g- -Sa-' +
    ' -Cr- -Co- -Ci- -Ct- -CR- -O3 -CX -XX -Xs -Fllibs -FUcache/units -Cn -FEcache/units' +
    ' -Xm -al main.pas ', ArgLine(Spec));

  Spec := ExeSpec;
  Spec.CleanRebuild := True;
  Spec.Target.Os := osWin64;
  Spec.Build.Warnings.HasHints := True;
  Spec.Build.Warnings.Notes := False;
  Spec.Build.Warnings.AsErrors := True;
  Spec.Build.Warnings.Suppress := TStringArray.Create('5023', '6058');
  Spec.Build.Mode := 'delphi';
  Spec.Build.HasCOperators := True;
  Spec.Build.COperators := True;
  Spec.Build.HasInline := True;
  Spec.Build.HasSubsystem := True;
  Spec.Build.Subsystem := csGui;
  Spec.Build.Pic := cpmOff;
  Spec.Build.CpuType := 'COREAVX2';
  Spec.Build.FpuType := 'AVX2';
  Spec.Build.StackSize := 65536;
  Spec.Build.DebugInfo := 'external';
  Spec.OutputBinaryPath := 'app.exe';
  AssertEquals('warnings, dialect and code generation',
    ' -n -vq -viwn -vb -l- -vh- -vn- -Sew -vm5023,6058 -B -Mdelphi -Sh- -Sc -Si- -WG -Cg- -CpCOREAVX2' +
    ' -CfAVX2 -Cs65536 -gl -gw2 -godwarfsets -Xg -oapp.exe main.pas ', ArgLine(Spec));
end;

procedure TCompilerArgsTests.TestFixedArgumentsComeFirst;
var
  Spec: TCompileSpec;
  Args: TStringArray;
begin
  Spec := ExeSpec;
  Spec.FpcCfgPath := 'sdk/bin/fpc.cfg';
  Args := BuildCompilerArgs(Spec);
  AssertEquals('no fpc.cfg of the system', '-n', Args[0]);
  AssertEquals('only the SDK configuration', '@sdk/bin/fpc.cfg', Args[1]);
  AssertEquals('-vq', Args[2]);
  AssertEquals('-viwn', Args[3]);
  AssertEquals('-vb', Args[4]);
  AssertEquals('-l-', Args[5]);
  AssertHasNot(ArgLine(ExeSpec), '@');
  AssertHasNot('notes stay on', ArgLine(ExeSpec), '-vn-');
end;

procedure TCompilerArgsTests.TestDialectAndWarnings;
var
  Spec: TCompileSpec;
  Line: string;
begin
  Spec := ExeSpec;
  Line := ArgLine(Spec);
  AssertHas(Line, '-Sh-');
  AssertHasNot('hints follow fpc.cfg unless set', Line, '-vh');
  AssertHasNot(Line, '-Sc');
  AssertHasNot(Line, '-Si');
  AssertHasNot(Line, '-B');

  Spec.Build.Mode := 'objfpc';
  SetLength(Spec.Build.ModeSwitches, 2);
  Spec.Build.ModeSwitches[0] := 'advancedrecords';
  Spec.Build.ModeSwitches[1] := 'typehelpers';
  Spec.Build.LongStrings := True;
  Spec.Build.HasCOperators := True;
  Spec.Build.COperators := True;
  Spec.Build.HasInline := True;
  Spec.Build.Inline := True;
  Spec.CleanRebuild := True;
  Spec.Build.Warnings.HasHints := True;
  Spec.Build.Warnings.Hints := False;
  Spec.Build.Warnings.Notes := False;
  Spec.Build.Warnings.AsErrors := True;
  SetLength(Spec.Build.Warnings.Suppress, 2);
  Spec.Build.Warnings.Suppress[0] := '5023';
  Spec.Build.Warnings.Suppress[1] := '6058';
  Line := ArgLine(Spec);
  AssertBefore(Line, '-Mobjfpc', '-Madvancedrecords');
  AssertBefore(Line, '-Madvancedrecords', '-Mtypehelpers');
  AssertHas(Line, '-Sh');
  AssertHas(Line, '-Sc');
  AssertHas(Line, '-Si');
  AssertHas(Line, '-B');
  AssertHas(Line, '-vh-');
  AssertHas(Line, '-vn-');
  AssertHas(Line, '-Sew');
  AssertHas(Line, '-vm5023,6058');

  Spec.Build.COperators := False;
  Spec.Build.Inline := False;
  Spec.Build.Warnings.Hints := True;
  Line := ArgLine(Spec);
  AssertHas(Line, '-Sc-');
  AssertHas(Line, '-Si-');
  AssertHas(Line, '-vh');
end;

procedure TCompilerArgsTests.TestSubsystemOnlyForWindowsExecutables;
var
  Spec: TCompileSpec;
begin
  Spec := ExeSpec;
  Spec.Build.HasSubsystem := True;
  Spec.Build.Subsystem := csGui;
  AssertHasNot('not on Linux', ArgLine(Spec), '-WG');
  Spec.Target.Os := osWin64;
  AssertHas(ArgLine(Spec), '-WG');
  Spec.Build.Subsystem := csConsole;
  AssertHas(ArgLine(Spec), '-WG-');
  Spec.ArtifactKind := cakSharedLibrary;
  AssertHasNot('not for a library', ArgLine(Spec), '-WG-');
  Spec.ArtifactKind := cakExecutable;
  Spec.Build.HasSubsystem := False;
  AssertHasNot('not unless set', ArgLine(Spec), '-WG-');
end;

procedure TCompilerArgsTests.TestPicAndCodeGeneration;
var
  Spec: TCompileSpec;
  Line: string;
begin
  Spec := ExeSpec;
  AssertHasNot('no PIC for an executable by default', ArgLine(Spec), '-Cg');
  Spec.ArtifactKind := cakSharedLibrary;
  AssertHas('PIC for a library outside Windows', ArgLine(Spec), '-Cg');
  Spec.Target.Os := osWin64;
  AssertHasNot('no PIC for a Windows DLL', ArgLine(Spec), '-Cg');
  Spec.Build.Pic := cpmOn;
  AssertHas(ArgLine(Spec), '-Cg');
  Spec.Build.Pic := cpmOff;
  AssertHas(ArgLine(Spec), '-Cg-');

  Spec := ExeSpec;
  Spec.Build.CpuType := 'native';
  Spec.Build.FpuType := 'default';
  Line := ArgLine(Spec);
  AssertTrue('native and default leave the choice to the compiler: ' + Line,
    (Pos(' -Cp', Line) = 0) and (Pos(' -Cf', Line) = 0) and (Pos(' -Cs', Line) = 0));
  Spec.Build.CpuType := 'ARMV8';
  Spec.Build.FpuType := 'vfpv3';
  Spec.Build.StackSize := 1048576;
  Line := ArgLine(Spec);
  AssertHas(Line, '-CpARMV8');
  AssertHas(Line, '-Cfvfpv3');
  AssertHas(Line, '-Cs1048576');
end;

procedure TCompilerArgsTests.TestUndefinesBeforeDefines;
var
  Spec: TCompileSpec;
  Line: string;
begin
  Spec := ExeSpec;
  SetLength(Spec.Build.Defines, 2);
  Spec.Build.Defines[0] := 'RELEASE';
  Spec.Build.Defines[1] := 'NIK';
  SetLength(Spec.Build.Undefines, 1);
  Spec.Build.Undefines[0] := 'DEBUG';
  Spec.Build.DebugInfo := 'none';
  Line := ArgLine(Spec);
  AssertBefore(Line, '-uDEBUG', '-dRELEASE');
  AssertBefore(Line, '-dRELEASE', '-dNIK');
  AssertBefore('debug info after the defines', Line, '-dNIK', '-g-');
end;

procedure TCompilerArgsTests.TestDebugInfoVariants;

  function DebugArgs(const DebugInfo: string; Heaptrc: Boolean): string;
  var
    Spec: TCompileSpec;
    Line: string;
    Parts: TStringArray;
    I: Integer;
  begin
    Spec := ExeSpec;
    Spec.Build.DebugInfo := DebugInfo;
    Spec.Build.Heaptrc := Heaptrc;
    Line := Trim(ArgLine(Spec));
    Parts := Line.Split([' ']);
    Result := '';
    for I := 0 to High(Parts) do
      if (Copy(Parts[I], 1, 2) = '-g') or (Parts[I] = '-Xg') then
        Result := Result + Parts[I] + ' ';
    Result := Trim(Result);
  end;

begin
  AssertEquals('compiler default', '', DebugArgs('', False));
  AssertEquals('-g-', DebugArgs('none', False));
  AssertEquals('-gl', DebugArgs('lineinfo', False));
  AssertEquals('-gl -gs', DebugArgs('stabs', False));
  AssertEquals('-gl -gw2 -godwarfsets', DebugArgs('dwarf2', False));
  AssertEquals('-gl -gw3 -godwarfsets', DebugArgs('dwarf3', False));
  AssertEquals('-gl -gw2 -godwarfsets -Xg', DebugArgs('external', False));
  AssertEquals('an unknown value adds nothing', '', DebugArgs('dwarf9', False));
  AssertEquals('heaptrc needs line info', '-g- -gh -gl', DebugArgs('none', True));
end;

procedure TCompilerArgsTests.TestRuntimeChecks;

  function ChecksLine(const Checks: array of string): string;
  var
    Spec: TCompileSpec;
    I: Integer;
  begin
    Spec := ExeSpec;
    Spec.Build.HasExplicitChecks := True;
    SetLength(Spec.Build.Checks, Length(Checks));
    for I := 0 to High(Checks) do
      Spec.Build.Checks[I] := Checks[I];
    Result := ArgLine(Spec);
  end;

begin
  AssertHasNot('checks follow fpc.cfg unless set', ArgLine(ExeSpec), '-Cr-');
  AssertTrue(Pos(' -Cr- -Co- -Ci- -Ct- -CR- ', ChecksLine([])) > 0);
  AssertTrue('all is everything but object checks', Pos(' -Cr -Co -Ci -Ct -CR- ', ChecksLine(['All'])) > 0);
  AssertTrue(Pos(' -Cr -Co- -Ci- -Ct- -CR ', ChecksLine(['range', 'OBJECT'])) > 0);
  AssertTrue(Pos(' -Cr- -Co -Ci -Ct -CR- ', ChecksLine(['overflow', 'io', 'stack'])) > 0);
  AssertTrue('none resets what came before', Pos(' -Cr- -Co- -Ci- -Ct- -CR- ', ChecksLine(['all', 'object', 'none'])) > 0);
  AssertTrue('an unknown check is ignored', Pos(' -Cr- -Co- -Ci- -Ct- -CR- ', ChecksLine(['bounds'])) > 0);
end;

procedure TCompilerArgsTests.TestOptimizationLinkingAndStripping;
var
  Spec: TCompileSpec;
  Line: string;
begin
  Line := ArgLine(ExeSpec);
  AssertTrue('nothing unless set: ' + Line,
    (Pos(' -O', Line) = 0) and (Pos(' -CX', Line) = 0) and (Pos(' -Xs', Line) = 0));

  Spec := ExeSpec;
  Spec.Build.HasOptimization := True;
  Spec.Build.Optimization := 0;
  Spec.Build.HasSmartLink := True;
  Spec.Build.SmartLink := False;
  Spec.Build.HasStripSymbols := True;
  Spec.Build.StripSymbols := False;
  Line := ArgLine(Spec);
  AssertHas(Line, '-O-');
  AssertHas(Line, '-CX-');
  AssertHas(Line, '-XX-');
  AssertHas(Line, '-Xs-');

  Spec.Build.Optimization := 3;
  Spec.Build.SmartLink := True;
  Spec.Build.StripSymbols := True;
  Line := ArgLine(Spec);
  AssertHas(Line, '-O3');
  AssertHas(Line, '-CX');
  AssertHas(Line, '-XX');
  AssertHas(Line, '-Xs');
end;

procedure TCompilerArgsTests.TestPathsOutputAndEntryOrder;
var
  Spec: TCompileSpec;
  Args: TStringArray;
  Line: string;
begin
  Spec := ExeSpec;
  SetLength(Spec.IncludePaths, 1);
  Spec.IncludePaths[0] := 'inc';
  SetLength(Spec.UnitPaths, 2);
  Spec.UnitPaths[0] := 'src';
  Spec.UnitPaths[1] := 'lib/units';
  SetLength(Spec.LibraryPaths, 1);
  Spec.LibraryPaths[0] := 'libs';
  SetLength(Spec.ObjectPaths, 1);
  Spec.ObjectPaths[0] := 'obj';
  Spec.UnitOutputDir := '.nik/cache/debug';
  Spec.OutputBinaryPath := '.nik/bin/app';
  SetLength(Spec.Build.FpcArgs, 1);
  Spec.Build.FpcArgs[0] := '-Xi';
  Line := ArgLine(Spec);
  AssertBefore(Line, '-Fiinc', '-Fusrc');
  AssertBefore(Line, '-Fusrc', '-Fulib/units');
  AssertBefore(Line, '-Fulib/units', '-Fllibs');
  AssertBefore(Line, '-Fllibs', '-Foobj');
  AssertBefore(Line, '-Foobj', '-FU.nik/cache/debug');
  AssertBefore(Line, '-FU.nik/cache/debug', '-FE.nik/bin');
  AssertBefore(Line, '-FE.nik/bin', '-oapp');
  AssertBefore('extra arguments come last but one', Line, '-oapp', '-Xi');
  Args := BuildCompilerArgs(Spec);
  AssertEquals('the entry file comes last', 'main.pas', Args[High(Args)]);
  AssertHasNot(Line, '-Cn');

  Spec.OutputBinaryPath := 'app';
  Line := ArgLine(Spec);
  AssertTrue('no -FE without a directory: ' + Line, Pos(' -FE', Line) = 0);
  AssertHas(Line, '-oapp');
end;

procedure TCompilerArgsTests.TestLinkLibrariesOnlyWhenLinking;
var
  Spec: TCompileSpec;
  Line: string;
begin
  Spec := ExeSpec;
  SetLength(Spec.LinkLibraries, 2);
  Spec.LinkLibraries[0] := 'ssl';
  Spec.LinkLibraries[1] := '-lz';
  SetLength(Spec.Build.LinkerArgs, 1);
  Spec.Build.LinkerArgs[0] := '--as-needed';
  Line := ArgLine(Spec);
  AssertBefore(Line, '-k-lssl', '-k-lz');
  AssertBefore(Line, '-k-lz', '-k--as-needed');

  Spec.ArtifactKind := cakCheckOnly;
  Line := ArgLine(Spec);
  AssertTrue('a check-only run links nothing: ' + Line, Pos(' -k', Line) = 0);
end;

initialization
  RegisterTest(TCheckOnlyArgsTests);
  RegisterTest(TCompilerArgsTests);
end.
