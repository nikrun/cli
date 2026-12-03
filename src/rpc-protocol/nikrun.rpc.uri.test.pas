unit nikrun.rpc.uri.test;

{$mode objfpc}{$H+}

interface

uses
  fpcunit, testregistry;

type
  TRpcUriTests = class(TTestCase)
  published
    procedure TestUriConversion;
  end;

implementation

uses
  nikrun.rpc.uri;

procedure TRpcUriTests.TestUriConversion;
var
  Uri, BackPath: string;
begin
  Uri := FilePathToUri('C:\Dev\my project\src\main.pas');
  TAssert.AssertEquals('Windows path -> URI', 'file:///c:/Dev/my%20project/src/main.pas', Uri);

  TAssert.AssertTrue('VS Code encoded drive URI',
    TryUriToFilePath('file:///c%3A/Dev/my%20project/src/main.pas', BackPath));
  {$IFDEF WINDOWS}
  TAssert.AssertEquals('Decoded Windows path', 'C:\Dev\my project\src\main.pas', BackPath);
  {$ELSE}
  TAssert.AssertEquals('Decoded Windows path on POSIX', 'C:/Dev/my project/src/main.pas', BackPath);
  {$ENDIF}

  TAssert.AssertEquals('POSIX path -> URI', 'file:///home/nik/src/unit1.pas',
    FilePathToUri('/home/nik/src/unit1.pas'));
  TAssert.AssertEquals(
    'Normalized Windows drive URI equality',
    NormalizeDocumentUri('file:///c:/Foo/Bar.pas'),
    NormalizeDocumentUri('file:///C%3A/Foo/Bar.pas')
  );
  TAssert.AssertEquals(
    'Normalized redundant leading slashes in POSIX file URI',
    NormalizeDocumentUri('file:///tmp/test.pas'),
    NormalizeDocumentUri('file:////tmp/test.pas')
  );
end;

initialization
  RegisterTest(TRpcUriTests);
end.
