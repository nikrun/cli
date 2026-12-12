unit nik.crosstools.manifest.test;

{$mode objfpc}{$H+}

interface

uses
  fpcunit, testregistry, SysUtils, nik.types, nik.platform, nik.crosstools.manifest;

type
  TCrossToolsManifestTests = class(TTestCase)
  published
    procedure TestRoundTripAndPrefixLookup;
    procedure TestRejectsUnsafeBinPathAndMismatchedEntry;
  end;

implementation

uses
  nik.fs, nik.paths, nik.testkit;

procedure TCrossToolsManifestTests.TestRoundTripAndPrefixLookup;
var
  Dir, Prefix: string;
  Written, Loaded: TCrossToolsManifest;
  Installed: TInstalledCrossTools;
begin
  Dir := UniqueTempDir('nik-crosstools-manifest-test');
  EnsureDirExists(Dir);
  try
    Written := Default(TCrossToolsManifest);
    Written.SchemaVersion := TOOLS_MANIFEST_SCHEMA_VERSION;
    Written.ToolsId := 'nikrun-cross-tools-linux-2.45.1-aarch64-win64';
    Written.Version := '2.45.1';
    Written.HostOs := 'win64';
    Written.HostCpuArch := 'aarch64';
    Written.HostTriplet := 'aarch64-win64';
    Written.TargetOs := 'linux';
    SetLength(Written.Targets, 2);
    Written.Targets[0] := 'x86_64-linux';
    Written.Targets[1] := 'aarch64-linux';
    Written.BuiltAtUtc := '2026-12-10T10:00:00Z';
    Written.Paths.BinDir := 'bin';
    SetLength(Written.Paths.Prefixes, 2);
    Written.Paths.Prefixes[0].TargetTriplet := 'x86_64-linux';
    Written.Paths.Prefixes[0].Prefix := 'x86_64-linux-';
    Written.Paths.Prefixes[1].TargetTriplet := 'aarch64-linux';
    Written.Paths.Prefixes[1].Prefix := 'aarch64-linux-';

    WriteCrossToolsManifest(Dir, Written);
    Loaded := LoadCrossToolsManifest(Dir);
    AssertEquals(TOOLS_MANIFEST_SCHEMA_VERSION, Loaded.SchemaVersion);
    AssertEquals('aarch64-win64', Loaded.HostTriplet);
    AssertEquals('linux', Loaded.TargetOs);
    AssertEquals(2, Length(Loaded.Targets));

    Installed.Manifest := Loaded;
    Installed.InstallPath := Dir;
    AssertTrue(FindCrossToolsPrefixForTarget(Installed, TPlatform.Create(caX86_64, osLinux), Prefix));
    AssertEquals('x86_64-linux-', Prefix);
    AssertTrue(SupportsCrossToolsTarget(Installed, TPlatform.Create(caAarch64, osLinux)));
    AssertFalse(SupportsCrossToolsTarget(Installed, TPlatform.Create(caX86_64, osDarwin)));

    EnsureDirExists(JoinPath(Dir, 'bin'));
    WriteFileTextUtf8(JoinPath(Dir, 'bin/x86_64-linux-ld.exe'), 'stub');
    WriteFileTextUtf8(JoinPath(Dir, 'bin/x86_64-linux-as.exe'), 'stub');
    WriteFileTextUtf8(JoinPath(Dir, 'bin/aarch64-linux-ld.exe'), 'stub');
    WriteFileTextUtf8(JoinPath(Dir, 'bin/aarch64-linux-as.exe'), 'stub');
    AssertTrue(IsCrossToolsHealthy(Installed));
  finally
    DeleteDirectoryRecursive(Dir);
  end;
end;

procedure TCrossToolsManifestTests.TestRejectsUnsafeBinPathAndMismatchedEntry;
var
  Manifest: TCrossToolsManifest;
  Entry: TRemoteCrossToolsEntry;
  ErrMsg: string;
begin
  ErrMsg := '';
  try
    ParseCrossToolsManifestJson(
      '{"schemaVersion":1,"id":"bad","host":{"os":"linux","cpu":"x86_64","triplet":"x86_64-linux"},' +
      '"targetOs":"linux","paths":{"bin":"../escape"}}');
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue(ErrMsg, Pos('paths.bin', ErrMsg) > 0);

  Entry := Default(TRemoteCrossToolsEntry);
  Entry.ToolsId := 'nikrun-cross-tools-linux-2.45.1-aarch64-win64';
  Entry.HostTriplet := 'aarch64-win64';
  Entry.TargetOs := 'linux';
  Entry.FileName := Entry.ToolsId + '.zip';

  Manifest := Default(TCrossToolsManifest);
  Manifest.ToolsId := Entry.ToolsId;
  Manifest.HostTriplet := 'x86_64-linux';
  Manifest.TargetOs := 'linux';
  ErrMsg := '';
  try
    CheckCrossToolsManifestMatchesEntry(Manifest, Entry);
  except
    on E: ENikError do
      ErrMsg := E.Message;
  end;
  AssertTrue(ErrMsg, Pos('host.triplet', ErrMsg) > 0);
end;

initialization
  RegisterTest(TCrossToolsManifestTests);

end.
