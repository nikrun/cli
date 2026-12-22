unit nik.version.tag.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TVersionTagTests = class(TTestCase)
  published
    procedure TestStableInsiderAndDevTags;
    procedure TestBuildMetadataAndUnknownPreReleases;
    procedure TestExtractCleanVersionAndDetectChannel;
  end;

implementation

uses
  nik.version.tag;

procedure TVersionTagTests.TestStableInsiderAndDevTags;
var
  Tag: TVersionTag;
begin
  AssertTrue(TVersionTag.TryParse('v0.13.0', Tag));
  AssertEquals('0.13.0', Tag.SemVer.CoreString);
  AssertEquals('stable', Tag.Channel);
  AssertFalse(Tag.HasBuildNumber);
  AssertEquals(0, Tag.BuildNumber);

  AssertTrue(TVersionTag.TryParse('0.13.1-insider.42', Tag));
  AssertEquals('0.13.1', Tag.SemVer.CoreString);
  AssertEquals('insider', Tag.Channel);
  AssertTrue(Tag.HasBuildNumber);
  AssertEquals(42, Tag.BuildNumber);

  AssertTrue(TVersionTag.TryParse('V1.2.3-INSIDER.9', Tag));
  AssertEquals('1.2.3', Tag.SemVer.CoreString);
  AssertEquals('insider', Tag.Channel);
  AssertTrue(Tag.HasBuildNumber);
  AssertEquals(9, Tag.BuildNumber);

  AssertTrue(TVersionTag.TryParse('0.18.0-dev.0', Tag));
  AssertEquals('0.18.0', Tag.SemVer.CoreString);
  AssertEquals('dev', Tag.Channel);
  AssertTrue(Tag.HasBuildNumber);
  AssertEquals(0, Tag.BuildNumber);

  AssertTrue(TVersionTag.TryParse('0.18.0-dev', Tag));
  AssertEquals('dev', Tag.Channel);
  AssertFalse(Tag.HasBuildNumber);
end;

procedure TVersionTagTests.TestBuildMetadataAndUnknownPreReleases;
var
  Tag: TVersionTag;
begin
  AssertTrue(TVersionTag.TryParse('1.4.2+build.16', Tag));
  AssertEquals('stable', Tag.Channel);
  AssertTrue(Tag.HasBuildNumber);
  AssertEquals(16, Tag.BuildNumber);

  AssertTrue(TVersionTag.TryParse('0.2.0+SHA.abc.BUILD.7', Tag));
  AssertEquals('stable', Tag.Channel);
  AssertTrue(Tag.HasBuildNumber);
  AssertEquals(7, Tag.BuildNumber);

  AssertTrue(TVersionTag.TryParse('1.4.2+meta.only', Tag));
  AssertEquals('stable', Tag.Channel);
  AssertFalse(Tag.HasBuildNumber);

  AssertTrue(TVersionTag.TryParse('1.0.0-rc.2', Tag));
  AssertEquals('', Tag.Channel);
  AssertFalse(Tag.HasBuildNumber);

  AssertFalse(TVersionTag.TryParse('not-a-semver', Tag));
  AssertFalse(TVersionTag.TryParse('1.2', Tag));
  AssertFalse(TVersionTag.TryParse('', Tag));
end;

procedure TVersionTagTests.TestExtractCleanVersionAndDetectChannel;
begin
  AssertEquals('0.12.0', ExtractCleanVersion('v0.12.0'));
  AssertEquals('0.12.0', ExtractCleanVersion('0.12.0'));
  AssertEquals('1.2.3', ExtractCleanVersion('V1.2.3-insider.9'));
  AssertEquals('1.2.3', ExtractCleanVersion('1.2.3+build.16'));
  AssertEquals('', ExtractCleanVersion('  '));
  AssertEquals('1.2', ExtractCleanVersion('v1.2'));
  AssertEquals('1.2-beta', ExtractCleanVersion('v1.2-beta'));
  AssertEquals('1.2.3.4', ExtractCleanVersion('1.2.3.4'));
  AssertEquals('1..3', ExtractCleanVersion('1..3'));
  AssertEquals('main', ExtractCleanVersion('main'));

  AssertEquals('stable', DetectChannelFromVersion('0.12.0'));
  AssertEquals('stable', DetectChannelFromVersion('v0.12.0+build.42'));
  AssertEquals('insider', DetectChannelFromVersion('0.12.0-insider.99'));
  AssertEquals('insider', DetectChannelFromVersion('V1.2.3-INSIDER.9'));
  AssertEquals('dev', DetectChannelFromVersion('0.18.0-dev.0'));
  AssertEquals('dev', DetectChannelFromVersion('0.18.0-dev'));
  AssertEquals('stable', DetectChannelFromVersion('1.0.0-nightly.1'));
  AssertEquals('stable', DetectChannelFromVersion(''));
end;

initialization
  RegisterTest(TVersionTagTests);

end.
