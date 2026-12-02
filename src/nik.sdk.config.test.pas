unit nik.sdk.config.test;

{$mode objfpc}{$H+}

{ fpcunit tests for FPC version checks, short commits and the check of an SDK archive against its
  index entry. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.sdk.config;

type
  TSdkConfigTests = class(TTestCase)
  private
    function MatchingManifest(const Entry: TRemoteSdkEntry): TSdkManifest;
    procedure AssertMismatch(const Manifest: TSdkManifest; const Entry: TRemoteSdkEntry; const Field: string);
  published
    procedure TestExactFpcVersions;
    procedure TestShortCommit;
    procedure TestArchiveMatchingItsIndexEntryPasses;
    procedure TestArchiveForAnotherSdkIsRejected;
  end;

implementation

function SampleEntry: TRemoteSdkEntry;
begin
  Result := Default(TRemoteSdkEntry);
  Result.SdkId := 'nikrun-fpc-sdk-3.2.2-0d122c49-x86_64-win64';
  Result.FpcVersion := '3.2.2';
  Result.GitCommit := '0d122c49534b480be9284c21bd60b53d99904346';
  Result.TargetOs := 'win64';
  Result.TargetCpu := 'x86_64';
  Result.TargetTriplet := 'x86_64-win64';
  Result.FileName := Result.SdkId + '.zip';
end;

function TSdkConfigTests.MatchingManifest(const Entry: TRemoteSdkEntry): TSdkManifest;
begin
  Result := Default(TSdkManifest);
  Result.SdkId := Entry.SdkId;
  Result.FpcVersion := Entry.FpcVersion;
  Result.GitCommit := Entry.GitCommit;
  Result.TargetOs := Entry.TargetOs;
  Result.TargetCpu := Entry.TargetCpu;
  Result.TargetTriplet := Entry.TargetTriplet;
end;

procedure TSdkConfigTests.AssertMismatch(const Manifest: TSdkManifest; const Entry: TRemoteSdkEntry;
  const Field: string);
begin
  try
    CheckSdkManifestMatchesEntry(Manifest, Entry);
    Fail('an archive with another ' + Field + ' must be rejected');
  except
    on E: ENikError do
    begin
      AssertTrue(E.Message, Pos('does not match the SDK index', E.Message) > 0);
      AssertTrue(E.Message, Pos(Field, E.Message) > 0);
    end;
  end;
end;

procedure TSdkConfigTests.TestExactFpcVersions;
var
  Major, Minor, Patch: Integer;
begin
  AssertTrue(IsExactFpcVersion('3.2.2'));
  AssertTrue(IsExactFpcVersion(' 3.3.1 '));
  AssertFalse(IsExactFpcVersion('3.2'));
  AssertFalse(IsExactFpcVersion('^3.2.2'));
  AssertFalse(IsExactFpcVersion('3.2.2.1'));
  AssertFalse(IsExactFpcVersion('main'));
  AssertFalse(IsExactFpcVersion('nikrun-fpc-sdk-3.2.2-x86_64-win64'));
  AssertTrue(TryParseExactVersionParts('3.10.4', Major, Minor, Patch));
  AssertEquals(3, Major);
  AssertEquals(10, Minor);
  AssertEquals(4, Patch);
end;

procedure TSdkConfigTests.TestShortCommit;
begin
  AssertEquals('0d122c49', ShortCommitOrUnknown(' 0D122C49534B480BE9284C21BD60B53D99904346 '));
  AssertEquals('abc', ShortCommitOrUnknown('abc'));
  AssertEquals('unknown', ShortCommitOrUnknown(''));
end;

procedure TSdkConfigTests.TestArchiveMatchingItsIndexEntryPasses;
var
  Entry: TRemoteSdkEntry;
  Manifest: TSdkManifest;
begin
  Entry := SampleEntry;
  CheckSdkManifestMatchesEntry(MatchingManifest(Entry), Entry);
  // An SDK built without Git information (legacy manifest) is not compared by commit.
  Manifest := MatchingManifest(Entry);
  Manifest.GitCommit := '';
  CheckSdkManifestMatchesEntry(Manifest, Entry);
end;

procedure TSdkConfigTests.TestArchiveForAnotherSdkIsRejected;
var
  Entry: TRemoteSdkEntry;
  Manifest: TSdkManifest;
begin
  Entry := SampleEntry;

  Manifest := MatchingManifest(Entry);
  Manifest.SdkId := 'nikrun-fpc-sdk-3.2.2-11112222-x86_64-win64';
  AssertMismatch(Manifest, Entry, 'sdkId');

  Manifest := MatchingManifest(Entry);
  Manifest.FpcVersion := '3.2.4';
  AssertMismatch(Manifest, Entry, 'fpcVersion');

  Manifest := MatchingManifest(Entry);
  Manifest.TargetTriplet := 'aarch64-win64';
  AssertMismatch(Manifest, Entry, 'targetTriplet');

  Manifest := MatchingManifest(Entry);
  Manifest.GitCommit := '1111222233334444555566667777888899990000';
  AssertMismatch(Manifest, Entry, 'gitCommit');
end;

initialization
  RegisterTest(TSdkConfigTests);

end.
