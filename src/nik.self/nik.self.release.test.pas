unit nik.self.release.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TSelfReleaseTests = class(TTestCase)
  published
    procedure TestExtractCleanVersionAndChannelDetection;
    procedure TestIncompleteVersionsAndUnknownChannels;
    procedure TestIsSelfUpdateNeededPrecedence;
    procedure TestResolveReleaseTagAndAssetFromManifests;
    procedure TestReleaseTagOrderAndErrors;
    procedure TestReleaseAssetUrlsAndErrors;
  end;

implementation

uses
  nik.types, nik.sdk, nik.self.release;

procedure TSelfReleaseTests.TestExtractCleanVersionAndChannelDetection;
var
  RaisedInvalid: Boolean;
begin
  AssertEquals('0.12.0', ExtractCleanVersion('v0.12.0-build.42-channel.stable'));
  AssertEquals('0.12.0', ExtractCleanVersion('0.12.0'));
  AssertEquals('1.2.3', ExtractCleanVersion('V1.2.3-insider.9'));
  AssertEquals('stable', DetectChannelFromVersion('v0.12.0-build.42-channel.stable'));
  AssertEquals('insider', DetectChannelFromVersion('v0.12.0-build.99-channel.insider'));
  AssertEquals('dev', DetectChannelFromVersion('v0.18.0-build.0-channel.dev'));
  AssertEquals('dev', DetectChannelFromVersion('0.18.0-dev'));
  AssertEquals('stable', DetectChannelFromVersion('0.12.0'));
  AssertTrue(NormalizeSelfChannel('', 'v0.12.0-build.99-channel.insider') = scInsider);
  AssertTrue(NormalizeSelfChannel('', 'v0.18.0-build.0-channel.dev') = scStable);
  AssertTrue(NormalizeSelfChannel('STABLE', 'v0.12.0-build.99-channel.insider') = scStable);

  RaisedInvalid := False;
  try
    NormalizeSelfChannel('nightly', '0.12.0');
  except
    on E: ENikError do
    begin
      RaisedInvalid := True;
      AssertEquals(2, E.ExitCode);
    end;
  end;
  AssertTrue(RaisedInvalid);

  RaisedInvalid := False;
  try
    NormalizeSelfChannel('dev', 'v0.18.0-build.0-channel.dev');
  except
    on E: ENikError do
    begin
      RaisedInvalid := True;
      AssertEquals(2, E.ExitCode);
    end;
  end;
  AssertTrue(RaisedInvalid);
end;

procedure TSelfReleaseTests.TestIncompleteVersionsAndUnknownChannels;
begin
  AssertEquals('', ExtractCleanVersion('  '));
  AssertEquals('1.2.3', ExtractCleanVersion('1.2.3+meta'));
  // Anything that does not start with MAJOR.MINOR.PATCH stays as it is, without the 'v'
  AssertEquals('1.2', ExtractCleanVersion('v1.2'));
  AssertEquals('1.2-beta', ExtractCleanVersion('v1.2-beta'));
  AssertEquals('1.2.3.4', ExtractCleanVersion('1.2.3.4'));
  AssertEquals('1..3', ExtractCleanVersion('1..3'));
  AssertEquals('main', ExtractCleanVersion('main'));

  AssertEquals('stable', DetectChannelFromVersion('v1.0.0-build.1-channel.nightly'));
  AssertEquals('insider', DetectChannelFromVersion('V1.2.3-INSIDER.9'));
  AssertEquals('stable', DetectChannelFromVersion(''));
  AssertTrue(NormalizeSelfChannel('  ', '1.0.0') = scStable);

  AssertFalse('no candidate', IsSelfUpdateNeeded('1.0.0', '', False));
  AssertTrue('unknown current version', IsSelfUpdateNeeded('', '1.0.0', False));
  AssertTrue('not comparable, but different', IsSelfUpdateNeeded('main', '1.0.0', False));
  AssertFalse('a release without a build number does not replace a build',
    IsSelfUpdateNeeded('v1.0.0-build.2-channel.stable', '1.0.0', False));
end;

procedure TSelfReleaseTests.TestIsSelfUpdateNeededPrecedence;
begin
  AssertFalse(IsSelfUpdateNeeded('v0.12.0-build.42-channel.stable', 'v0.12.0-build.42-channel.stable', False));
  AssertTrue(IsSelfUpdateNeeded('v0.12.0-build.42-channel.stable', 'v0.12.0-build.43-channel.stable', False));
  AssertFalse(IsSelfUpdateNeeded('v0.12.0-build.43-channel.stable', 'v0.12.0-build.42-channel.stable', False));
  AssertTrue(IsSelfUpdateNeeded('v0.12.0-build.43-channel.stable', 'v0.13.0-build.1-channel.stable', False));
  AssertFalse(IsSelfUpdateNeeded('v0.13.0-build.1-channel.stable', 'v0.12.0-build.99-channel.stable', False));
  // Local dev build upgrades to official release of same X.Y.Z, but never downgrades to older X.Y.Z
  AssertTrue(IsSelfUpdateNeeded('0.12.0', 'v0.12.0-build.42-channel.stable', False));
  AssertFalse(IsSelfUpdateNeeded('v0.18.0-build.0-channel.dev', 'v0.17.0-build.95-channel.stable', False));
  AssertTrue(IsSelfUpdateNeeded('v0.18.0-build.0-channel.dev', 'v0.18.0-build.100-channel.stable', False));
  // Channel switch on same base version triggers update
  AssertTrue(IsSelfUpdateNeeded('v0.12.0-build.42-channel.stable', 'v0.12.0-build.40-channel.insider', False));
  // Explicit --version allows intentional downgrade/pinning unless already identical
  AssertTrue(IsSelfUpdateNeeded('v0.13.0-build.50-channel.stable', 'v0.12.0-build.42-channel.stable', True));
  AssertFalse(IsSelfUpdateNeeded('v0.12.0-build.42-channel.stable', '0.12.0-build.42-channel.stable', True));
end;

procedure TSelfReleaseTests.TestResolveReleaseTagAndAssetFromManifests;
const
  SampleIndex =
    '{' +
    '  "schemaVersion": 1,' +
    '  "channels": {' +
    '    "stable": "v0.12.0-build.42-channel.stable",' +
    '    "insider": "v0.13.0-build.55-channel.insider"' +
    '  },' +
    '  "releases": [' +
    '    {"tag": "v0.13.0-build.55-channel.insider", "version": "0.13.0", "channel": "insider"},' +
    '    {"tag": "v0.12.0-build.42-channel.stable", "version": "0.12.0", "channel": "stable"},' +
    '    {"tag": "v0.11.0-build.30-channel.stable", "version": "0.11.0", "channel": "stable"}' +
    '  ]' +
    '}';
  SampleSha = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
  SampleManifest =
    '{' +
    '  "nikrun-cli": {' +
    '    "downloads": {' +
    '      "x86_64-win64": {' +
    '        "url": "nikrun-cli-v0.12.0-build.42-channel.stable-x86_64-win64.zip",' +
    '        "size": 123456,' +
    '        "sha256": "' + SampleSha + '"' +
    '      }' +
    '    }' +
    '  }' +
    '}';
var
  Asset: TSelfReleaseAsset;
begin
  AssertEquals('v0.12.0-build.42-channel.stable', ResolveSelfReleaseTag(SampleIndex, scStable, ''));
  AssertEquals('v0.13.0-build.55-channel.insider', ResolveSelfReleaseTag(SampleIndex, scInsider, ''));
  AssertEquals('v0.11.0-build.30-channel.stable', ResolveSelfReleaseTag(SampleIndex, scStable, '0.11.0'));
  AssertEquals('v0.13.0-build.55-channel.insider', ResolveSelfReleaseTag(SampleIndex, scStable, 'v0.13.0'));

  Asset := ResolveSelfReleaseAsset(
    SampleManifest,
    'https://github.com/nikrun/cli/releases/download',
    'v0.12.0-build.42-channel.stable',
    'x86_64-win64');
  AssertEquals(
    'https://github.com/nikrun/cli/releases/download/v0.12.0-build.42-channel.stable/' +
    'nikrun-cli-v0.12.0-build.42-channel.stable-x86_64-win64.zip',
    Asset.Url);
  AssertEquals(SampleSha, Asset.Sha256);
  AssertEquals(123456, Asset.SizeBytes);
end;

{ The message ResolveSelfReleaseTag fails with; '' when it finds a tag. }
function ReleaseTagError(const IndexJson: string; Channel: TSdkChannel; const Version: string): string;
begin
  Result := '';
  try
    ResolveSelfReleaseTag(IndexJson, Channel, Version);
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

{ The message ResolveSelfReleaseAsset fails with for x86_64-linux; '' when it finds the archive. }
function ReleaseAssetError(const ManifestJson: string): string;
begin
  Result := '';
  try
    ResolveSelfReleaseAsset(ManifestJson, 'https://base', 'v1.0.0', 'x86_64-linux');
  except
    on E: ENikError do
      Result := E.Message;
  end;
end;

procedure TSelfReleaseTests.TestReleaseTagOrderAndErrors;
const
  Index =
    '{"channels": {"stable": "v1.0.0-build.2-channel.stable"}, "releases": [' +
    '{"tag": "v1.0.0-build.3-channel.insider", "version": "1.0.0", "channel": "insider"},' +
    '{"tag": "v1.0.0-build.2-channel.stable", "version": "1.0.0", "channel": "stable"},' +
    '{"tag": "v0.9.0-build.1-channel.insider", "version": "0.9.0", "channel": "insider"}]}';
begin
  AssertEquals('the wanted channel wins', 'v1.0.0-build.2-channel.stable',
    ResolveSelfReleaseTag(Index, scStable, '1.0.0'));
  AssertEquals('an exact tag wins over the channel', 'v1.0.0-build.3-channel.insider',
    ResolveSelfReleaseTag(Index, scStable, 'v1.0.0-build.3-channel.insider'));
  AssertEquals('any channel is better than none', 'v0.9.0-build.1-channel.insider',
    ResolveSelfReleaseTag(Index, scStable, '0.9.0'));
  AssertEquals('the beginning of a tag', 'v1.0.0-build.3-channel.insider',
    ResolveSelfReleaseTag(Index, scInsider, '1.0.0-build.3'));
  AssertEquals('an unlisted tag is tried as given', 'v0.1.0-old',
    ResolveSelfReleaseTag(Index, scStable, ' v0.1.0-old '));

  AssertEquals('Release version `../1.0` was not found in channel index.',
    ReleaseTagError(Index, scStable, '../1.0'));
  AssertEquals('Release version `a\b` was not found in channel index.', ReleaseTagError(Index, scStable, 'a\b'));
  AssertEquals('No release found for `insider` channel.', ReleaseTagError(Index, scInsider, ''));
  AssertEquals('Expected JSON object at root of channel index.', ReleaseTagError('[]', scStable, ''));
  AssertTrue(Pos('Invalid JSON in channel index: ', ReleaseTagError('{', scStable, '')) = 1);
end;

procedure TSelfReleaseTests.TestReleaseAssetUrlsAndErrors;
const
  Sha = '0123456789ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef';

  function Manifest(const Url: string): string;
  begin
    Result := Format('{"nikrun-cli": {"downloads": {"x86_64-linux": {"url": "%s", "sha256": "%s"}}}}', [Url, Sha]);
  end;

  function UrlFor(const Url, BaseUrl: string): string;
  begin
    Result := ResolveSelfReleaseAsset(Manifest(Url), BaseUrl, 'v1.0.0', 'x86_64-linux').Url;
  end;

begin
  AssertEquals('https://base/v1.0.0/nik.zip', UrlFor('nik.zip', 'https://base//'));
  AssertEquals('https://base/v1.0.0/nik.zip', UrlFor('/nik.zip', 'https://base'));
  AssertEquals('https://elsewhere/nik.zip', UrlFor('https://elsewhere/nik.zip', 'https://base'));
  AssertEquals('file:///feed/nik.zip', UrlFor('file:///feed/nik.zip', 'https://base'));
  AssertEquals('https://base/v1.0.0/nikrun-cli-v1.0.0-x86_64-linux.zip', UrlFor('', 'https://base'));
  AssertEquals('https://base/channels/index.json', SelfChannelIndexUrl('https://base/'));
  AssertEquals('https://base/v1.0.0/manifest.json', SelfReleaseManifestUrl('https://base', 'v1.0.0'));
  AssertEquals(LowerCase(Sha),
    ResolveSelfReleaseAsset(Manifest(''), 'https://base', 'v1.0.0', 'x86_64-linux').Sha256);

  AssertEquals('Release `v1.0.0` does not provide a download archive for target `x86_64-linux`.',
    ReleaseAssetError('{}'));
  AssertEquals('Missing or invalid SHA-256 checksum for target `x86_64-linux` in release `v1.0.0` manifest.json.',
    ReleaseAssetError('{"nikrun-cli": {"downloads": {"x86_64-linux": {"url": "a.zip", "sha256": "12"}}}}'));
end;

initialization
  RegisterTest(TSelfReleaseTests);

end.
