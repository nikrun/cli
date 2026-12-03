unit nik.source.test;

{$mode objfpc}{$H+}

{ fpcunit tests for SOURCE handling of 'nik run' / 'nik build' (classification, program names,
  synthetic manifest, trust store). Network-free; the URL parsing is tested in nik.source.url.test. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry, nik.types, nik.source;

type
  TSourceTests = class(TTestCase)
  published
    procedure TestClassifyUrl;
    procedure TestClassifyFileAndDirectory;
    procedure TestClassifyRejectsUnknown;
    procedure TestSanitizeProgramName;
    procedure TestSyntheticManifest;
    procedure TestTrustStoreRemembersSeveralVersions;
  end;

implementation

uses
  nik.paths, nik.fs;

procedure TSourceTests.TestClassifyUrl;
begin
  AssertTrue(ClassifySource('https://github.com/o/r') = skUrl);
  try
    ClassifySource('http://github.com/o/r');
    Fail('http:// must be rejected');
  except
    on E: ENikError do;
  end;
  try
    ClassifySource('ftp://host/x.pas');
    Fail('ftp:// must be rejected');
  except
    on E: ENikError do;
  end;
end;

procedure TSourceTests.TestClassifyFileAndDirectory;
var
  Dir, PasFile, YamlFile, TxtFile: string;
  L: TStringList;
begin
  Dir := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'niksource_test_' + IntToStr(GetProcessID);
  ForceDirectories(Dir);
  PasFile := Dir + PathDelim + 'a.pas';
  YamlFile := Dir + PathDelim + 'nik.yaml';
  TxtFile := Dir + PathDelim + 'a.txt';
  L := TStringList.Create;
  try
    L.Text := 'x';
    L.SaveToFile(PasFile);
    L.SaveToFile(YamlFile);
    L.SaveToFile(TxtFile);
    try
      AssertTrue(ClassifySource(Dir) = skProject);
      AssertTrue(ClassifySource(YamlFile) = skProject);
      AssertTrue(ClassifySource(PasFile) = skFile);
      try
        ClassifySource(TxtFile);
        Fail('.txt must be rejected');
      except
        on E: ENikError do;
      end;
    finally
      DeleteFile(PasFile);
      DeleteFile(YamlFile);
      DeleteFile(TxtFile);
      RemoveDir(Dir);
    end;
  finally
    L.Free;
  end;
end;

procedure TSourceTests.TestClassifyRejectsUnknown;
begin
  try
    ClassifySource('definitely/not/here.pas');
    Fail('missing path must be rejected');
  except
    on E: ENikError do;
  end;
end;

procedure TSourceTests.TestSanitizeProgramName;
begin
  AssertEquals('my-app_1', SanitizeProgramName('my-app_1'));
  AssertEquals('my_app', SanitizeProgramName('my app'));
  AssertEquals('app', SanitizeProgramName(''));
  AssertEquals('app', SanitizeProgramName('...'));
end;

procedure TSourceTests.TestSyntheticManifest;
var
  Text: string;
begin
  Text := BuildSyntheticManifestText('hello', 'C:\x\hello.pas', '3.2.2', ['C:\x', 'C:\x\repo']);
  AssertTrue(Pos('name: hello', Text) > 0);
  AssertTrue(Pos('entry: "C:/x/hello.pas"', Text) > 0);
  AssertTrue(Pos('fpc: 3.2.2', Text) > 0);
  AssertTrue(Pos('- "C:/x/repo"', Text) > 0);
end;

procedure TSourceTests.TestTrustStoreRemembersSeveralVersions;
var
  Home, StoreFile: string;
  Other: Boolean;
begin
  Home := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'niktrust_test_' + IntToStr(GetProcessID);
  ForceDirectories(Home);
  SetNikrunHomeOverride(Home);
  StoreFile := GetTrustStoreFile;
  try
    AssertFalse(IsSourceTrusted('https://github.com/o/r', 'sha256-aaa', Other));
    AssertFalse(Other);

    RememberTrustedSource('https://github.com/o/r', 'sha256-aaa', 'c1');
    RememberTrustedSource('https://github.com/o/r', 'sha256-bbb', 'c2');
    RememberTrustedSource('https://github.com/o/r', 'sha256-bbb', 'c2'); // idempotent

    AssertTrue(IsSourceTrusted('https://github.com/o/r', 'sha256-aaa', Other));
    AssertTrue(IsSourceTrusted('https://github.com/o/r', 'sha256-bbb', Other));
    AssertFalse(IsSourceTrusted('https://github.com/o/r', 'sha256-ccc', Other));
    AssertTrue('a changed tree of a known repository is reported as such', Other);
    AssertFalse(IsSourceTrusted('https://github.com/o/other', 'sha256-aaa', Other));
    AssertFalse(Other);
  finally
    SetNikrunHomeOverride('');
    DeleteFile(StoreFile);
    RemoveDir(Home);
  end;
end;

initialization
  RegisterTest(TSourceTests);
end.
