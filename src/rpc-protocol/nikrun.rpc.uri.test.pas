unit nikrun.rpc.uri.test;

{$mode objfpc}{$H+}

interface

uses
  fpcunit, testregistry;

type
  TRpcUriTests = class(TTestCase)
  published
    procedure TestUriConversion;
    procedure TestDocumentKeys;
  end;

implementation

uses
  nikrun.rpc.uri;

procedure TRpcUriTests.TestDocumentKeys;
begin
  TAssert.AssertEquals('an encoded drive letter and its plain form share one key',
    DocumentUriKey('file:///c:/Dev/main.pas'), DocumentUriKey('file:///c%3A/Dev/main.pas'));
  {$IF DEFINED(WINDOWS) or DEFINED(DARWIN)}
  TAssert.AssertEquals('case does not count where file names ignore it',
    DocumentUriKey('file:///home/dev/A.pas'), DocumentUriKey('file:///home/dev/a.pas'));
  {$ELSE}
  TAssert.AssertFalse('case counts where file names keep it',
    DocumentUriKey('file:///home/dev/A.pas') = DocumentUriKey('file:///home/dev/a.pas'));
  {$ENDIF}
end;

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
