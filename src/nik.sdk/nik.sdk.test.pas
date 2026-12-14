unit nik.sdk.test;

{ fpcunit tests for nik.sdk: FPC version checks, commit labels, toolchain pins and update items. }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.platform, nik.sdk;

type
  TSdkCoreTests = class(TTestCase)
  published
    procedure TestExactFpcVersions;
    procedure TestCompareFpcVersionDesc;
    procedure TestShortCommit;
    procedure TestSdkPinMethodsAndArrayHelpers;
    procedure TestUpdateItemActionName;
    procedure TestSdkChannelEnumAndParsing;
  end;

implementation

function MakePin(const Triplet, FpcVersion, SdkId, Commit: string): TSdkPin;
begin
  Result := Default(TSdkPin);
  Result.HostTriplet := Triplet;
  Result.FpcVersion := FpcVersion;
  Result.SdkId := SdkId;
  Result.GitCommit := Commit;
end;

procedure TSdkCoreTests.TestExactFpcVersions;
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

procedure TSdkCoreTests.TestCompareFpcVersionDesc;
begin
  AssertTrue('newer major.minor sorts before older', CompareFpcVersionDesc('3.3.1', '3.2.2') < 0);
  AssertTrue('3.10.0 is newer than 3.2.2', CompareFpcVersionDesc('3.10.0', '3.2.2') < 0);
  AssertEquals(0, CompareFpcVersionDesc('3.2.2', '3.2.2'));
  AssertTrue(CompareFpcVersionDesc('3.2.2', '3.3.1') > 0);
end;

procedure TSdkCoreTests.TestShortCommit;
begin
  AssertEquals('0d122c49', ShortCommitOrUnknown(' 0D122C49534B480BE9284C21BD60B53D99904346 '));
  AssertEquals('abc', ShortCommitOrUnknown('abc'));
  AssertEquals('unknown', ShortCommitOrUnknown(''));
end;

procedure TSdkCoreTests.TestSdkPinMethodsAndArrayHelpers;
var
  Pins, Merged: TSdkPinArray;
  Found: TSdkPin;
begin
  Pins := nil;
  Pins := MergeSdkPin(Pins, MakePin('x86_64-linux', '3.3.1', 'sdk-a', 'aaaa'));
  Pins := MergeSdkPin(Pins, MakePin('x86_64-win64', '3.2.2', 'sdk-b', 'bbbb'));
  AssertEquals(2, Length(Pins));

  AssertTrue(Pins[0].HostPlatform = PlatformX86_64Linux);
  AssertTrue(Pins[0].Matches('3.3.1', PlatformX86_64Linux));
  AssertFalse(Pins[0].Matches('3.2.2', PlatformX86_64Linux));
  AssertFalse(Pins[0].Matches('3.3.1', TPlatform.Unknown));

  AssertTrue(Pins[0].SameKey(MakePin('x86_64-linux', '3.3.1', 'other', 'cccc')));
  AssertFalse(Pins[0].SameKey(Pins[1]));

  AssertTrue(FindSdkPin(Pins, '3.2.2', PlatformX86_64Win64, Found));
  AssertEquals('sdk-b', Found.SdkId);
  AssertFalse(FindSdkPin(Pins, '3.2.2', PlatformAarch64Win64, Found));
  AssertFalse(FindSdkPin(Pins, '3.2.2', TPlatform.Unknown, Found));

  // Merge replaces matching (FpcVersion, HostTriplet) and keeps other entries
  Merged := MergeSdkPin(Pins, MakePin('x86_64-linux', '3.3.1', 'sdk-a-new', 'dddd'));
  AssertEquals(2, Length(Merged));
  AssertEquals('sdk-a-new', Merged[0].SdkId);
  AssertEquals('sdk-b', Merged[1].SdkId);

  AssertTrue(CompareSdkPins(Pins[0], Pins[1]) < 0);
end;

procedure TSdkCoreTests.TestUpdateItemActionName;
var
  Item: TCompilerUpdateItem;
begin
  Item := Default(TCompilerUpdateItem);
  Item.Action := cuaUpToDate;
  AssertEquals('up_to_date', Item.ActionName);
  Item.Action := cuaUpdated;
  AssertEquals('updated', Item.ActionName);
end;

procedure TSdkCoreTests.TestSdkChannelEnumAndParsing;
var
  Ch: TSdkChannel;
  Err: string;
begin
  AssertEquals('', SdkChannelName(scUnknown));
  AssertEquals('stable', SdkChannelName(scStable));
  AssertEquals('insider', SdkChannelName(scInsider));

  AssertTrue(TryParseSdkChannel(' stable ', Ch));
  AssertTrue(Ch = scStable);
  AssertTrue(TryParseSdkChannel('INSIDER', Ch));
  AssertTrue(Ch = scInsider);
  AssertFalse(TryParseSdkChannel('nightly', Ch));
  AssertTrue(Ch = scUnknown);

  AssertTrue(ParseSdkChannel('stable', 'component.json') = scStable);
  AssertTrue(ParseSdkChannel('insider', 'component.json') = scInsider);
  RequireKnownSdkChannel(scStable, 'component.json');
  RequireKnownSdkChannel(scInsider, 'component.json');

  Err := '';
  try
    ParseSdkChannel('', 'component.json');
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('missing channel rejected', Pos('Missing channel', Err) > 0);

  Err := '';
  try
    ParseSdkChannel('nightly', 'component.json');
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('invalid channel rejected', Pos('Invalid channel', Err) > 0);

  Err := '';
  try
    RequireKnownSdkChannel(scUnknown, 'component.json');
  except
    on E: ENikError do
      Err := E.Message;
  end;
  AssertTrue('scUnknown rejected by RequireKnownSdkChannel', Pos('Missing channel', Err) > 0);
end;

initialization
  RegisterTest(TSdkCoreTests);

end.
