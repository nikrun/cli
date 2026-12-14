unit nik.sdk.remote.test;

{ fpcunit tests for nik.sdk.remote: index URL resolution and local URL detection. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.sdk.remote;

type
  TSdkRemoteTests = class(TTestCase)
  published
    procedure TestIndexUrlOverrideAndLocalUrls;
  end;

implementation

{$IFDEF WINDOWS}
uses
  Windows;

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

initialization
  RegisterTest(TSdkRemoteTests);

end.
