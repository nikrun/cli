unit nik.compiler.output.test;

{ fpcunit tests for the path of the binary a build writes. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TOutputPathTests = class(TTestCase)
  published
    procedure TestOutputPathExtensions;
  end;

implementation

uses
  nik.platform, nik.compiler.types, nik.compiler.output;

procedure TOutputPathTests.TestOutputPathExtensions;
var
  Dir: string;

  function OutName(const Raw: string; Os: TOs; Kind: TCompileArtifactKind): string;
  begin
    Result := ExtractFileName(ResolveOutputBinaryPath(Dir, Raw, Os, Kind));
  end;

begin
  Dir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'nik-unit-output';

  AssertEquals('plain executable name gets .exe on Windows', 'app.exe', OutName('bin/app', osWin64, cakExecutable));
  AssertEquals('an explicit .exe stays', 'app.exe', OutName('bin/app.exe', osWin64, cakExecutable));
  AssertEquals('a dot inside the name is not an extension (executable)', 'Acme.Tools.exe', OutName('bin/Acme.Tools', osWin64, cakExecutable));
  AssertEquals('executables on Linux keep their name', 'Acme.Tools', OutName('bin/Acme.Tools', osLinux, cakExecutable));
  AssertEquals('a known artifact extension stays', 'tool.bin', OutName('bin/tool.bin', osLinux, cakExecutable));

  AssertEquals('library on Windows', 'foo.dll', OutName('bin/foo', osWin64, cakSharedLibrary));
  AssertEquals('a dot inside a library name is not an extension', 'foo.bar.dll', OutName('bin/foo.bar', osWin64, cakSharedLibrary));
  AssertEquals('library on Linux gets prefix and suffix', 'libfoo.so', OutName('bin/foo', osLinux, cakSharedLibrary));
  AssertEquals('dotted library name on Linux', 'libfoo.bar.so', OutName('bin/foo.bar', osLinux, cakSharedLibrary));
  AssertEquals('an explicit .so stays', 'libfoo.so', OutName('bin/libfoo.so', osLinux, cakSharedLibrary));
  AssertEquals('library on macOS', 'libfoo.dylib', OutName('bin/foo', osDarwin, cakSharedLibrary));

  AssertEquals('check-only without output has no file', '', ResolveOutputBinaryPath(Dir, '', osWin64, cakCheckOnly));
end;

initialization
  RegisterTest(TOutputPathTests);
end.
