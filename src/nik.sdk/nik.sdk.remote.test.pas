unit nik.sdk.remote.test;

{ fpcunit tests for nik.sdk.remote: index URL resolution and local URL detection. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.sdk.remote;

type
  TSdkRemoteTests = class(TTestCase)
  published
    procedure TestIndexUrlOverrideAndLocalUrls;
    procedure TestRemoteIndexIsFetchedOncePerClient;
  end;

implementation

uses
  {$IFDEF WINDOWS}Windows,{$ENDIF} nik.types, nik.paths, nik.fs, nik.http, nik.testkit;

const
  MirrorUrl = 'https://mirror.example/index.json';

function IndexJson(const ReleaseTag: string): string;
begin
  Result := '{"schemaVersion":1,"releaseTag":"' + ReleaseTag + '","compilers":[]}';
end;

{$IFDEF WINDOWS}

procedure SetIndexUrlEnv(const Value: string);
begin
  if Value <> '' then
    SetEnvironmentVariableW(ENV_SDK_INDEX_URL, PWideChar(UnicodeString(Value)))
  else
    SetEnvironmentVariableW(ENV_SDK_INDEX_URL, nil);
end;
{$ENDIF}

procedure TSdkRemoteTests.TestIndexUrlOverrideAndLocalUrls;
{$IFDEF WINDOWS}
var
  Saved: string;
{$ENDIF}
begin
  AssertEquals('an override wins and is trimmed', 'file:///c:/mirror/index.json',
    TSdkRemoteIndex.EffectiveUrl('  file:///c:/mirror/index.json '));
  {$IFDEF WINDOWS}
  Saved := SysUtils.GetEnvironmentVariable(ENV_SDK_INDEX_URL);
  try
    SetIndexUrlEnv(' https://mirror.example/index.json ');
    AssertEquals('NIKRUN_SDK_INDEX_URL without override', 'https://mirror.example/index.json',
      TSdkRemoteIndex.EffectiveUrl(''));
    AssertEquals('an override wins over the variable', 'C:\x.json',
      TSdkRemoteIndex.EffectiveUrl('C:\x.json'));
    SetIndexUrlEnv('');
    AssertEquals('default index', DEFAULT_SDK_INDEX_URL, TSdkRemoteIndex.EffectiveUrl('   '));
  finally
    SetIndexUrlEnv(Saved);
  end;
  {$ENDIF}

  AssertFalse('empty', TSdkRemoteIndex.IsLocalUrl('  '));
  AssertFalse(TSdkRemoteIndex.IsLocalUrl(DEFAULT_SDK_INDEX_URL));
  AssertFalse('case is ignored', TSdkRemoteIndex.IsLocalUrl('HTTP://mirror/index.json'));
  AssertTrue(TSdkRemoteIndex.IsLocalUrl('file:///srv/index.json'));
  AssertTrue(TSdkRemoteIndex.IsLocalUrl('C:\mirror\index.json'));
  AssertTrue(TSdkRemoteIndex.IsLocalUrl('./index.json'));
end;

procedure TSdkRemoteTests.TestRemoteIndexIsFetchedOncePerClient;
var
  First, Second: TFakeHttpClient;
  Dir, LocalIndex: string;
begin
  First := TFakeHttpClient.Create;
  Second := TFakeHttpClient.Create;
  Dir := UniqueTempDir('nik-unit-sdk-index');
  try
    First.AddBody(MirrorUrl, IndexJson('first'));
    Second.AddBody(MirrorUrl, IndexJson('second'));
    SetHttpClient(First);
    AssertEquals('first', TSdkRemoteIndex.Fetch(MirrorUrl).ReleaseTag);
    AssertEquals('first', TSdkRemoteIndex.Fetch(MirrorUrl).ReleaseTag);
    AssertEquals('one request for the same index', 1, Length(First.Urls));

    SetHttpClient(Second);
    AssertEquals('another client fetches again', 'second', TSdkRemoteIndex.Fetch(MirrorUrl).ReleaseTag);

    EnsureDirExists(Dir);
    LocalIndex := JoinPath(Dir, 'index.json');
    WriteFileTextUtf8(LocalIndex, IndexJson('old'));
    AssertEquals('old', TSdkRemoteIndex.Fetch(LocalIndex).ReleaseTag);
    WriteFileTextUtf8(LocalIndex, IndexJson('new'));
    AssertEquals('a local index is read each time', 'new', TSdkRemoteIndex.Fetch(LocalIndex).ReleaseTag);
  finally
    SetHttpClient(nil);
    First.Free;
    Second.Free;
    DeleteDirectoryRecursive(Dir);
  end;
end;

initialization
  RegisterTest(TSdkRemoteTests);

end.
