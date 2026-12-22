unit nik.self.release.test;

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TSelfReleaseTests = class(TTestCase)
  published
    procedure TestNormalizeSelfChannel;
    procedure TestIsSelfUpdateNeededPrecedenceAndChannelSwitch;
    procedure TestResolveReleaseTagAndAssetFromManifests;
    procedure TestReleaseTagOrderAndErrors;
    procedure TestReleaseAssetUrlsAndErrors;
  end;

implementation

uses
  nik.types, nik.sdk, nik.self.release;

procedure TSelfReleaseTests.TestNormalizeSelfChannel;
var
  RaisedInvalid: Boolean;
begin
  AssertTrue(NormalizeSelfChannel('', '0.12.0-insider.99') = scInsider);
  AssertTrue(NormalizeSelfChannel('', '0.18.0-dev.0') = scStable);
  AssertTrue(NormalizeSelfChannel('', '0.12.0') = scStable);
  AssertTrue(NormalizeSelfChannel('  ', '1.0.0') = scStable);
  AssertTrue(NormalizeSelfChannel('STABLE', '0.12.0-insider.99') = scStable);
  AssertTrue(NormalizeSelfChannel('insider', '0.12.0') = scInsider);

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
    NormalizeSelfChannel('dev', '0.18.0-dev.0');
  except
    on E: ENikError do
    begin
      RaisedInvalid := True;
      AssertEquals(2, E.ExitCode);
    end;
  end;
  AssertTrue(RaisedInvalid);
end;

procedure TSelfReleaseTests.TestIsSelfUpdateNeededPrecedenceAndChannelSwitch;
begin
  AssertFalse('no candidate', IsSelfUpdateNeeded('1.0.0', '', False));
  AssertTrue('unknown current version', IsSelfUpdateNeeded('', 'v1.0.0', False));
  AssertTrue('not comparable, but different', IsSelfUpdateNeeded('main', 'v1.0.0', False));

  // Stable and Insider SemVer 2.0.0 comparisons (including numeric pre-release ordering 42 < 100)
  AssertFalse(IsSelfUpdateNeeded('0.12.0', 'v0.12.0', False));
  AssertTrue(IsSelfUpdateNeeded('0.12.0', 'v0.13.0', False));
  AssertFalse(IsSelfUpdateNeeded('0.13.0', 'v0.12.0', False));
  AssertTrue(IsSelfUpdateNeeded('0.13.0-insider.42', 'v0.13.0-insider.43', False));
  AssertTrue(IsSelfUpdateNeeded('0.13.0-insider.42', 'v0.13.0-insider.100', False));
  AssertFalse(IsSelfUpdateNeeded('0.13.0-insider.100', 'v0.13.0-insider.42', False));

  // Local dev build upgrades to official release of same X.Y.Z, but never implicitly downgrades to older X.Y.Z
  AssertTrue(IsSelfUpdateNeeded('0.18.0-dev.0', 'v0.18.0', False));
  AssertFalse(IsSelfUpdateNeeded('0.18.0-dev.0', 'v0.17.0', False));
  // Explicit --channel from a dev build intentionally switches (and downgrades) to the requested channel
  AssertTrue(IsSelfUpdateNeeded('0.18.0-dev.0', 'v0.17.0', False, True));

  // Channel switch between insider and stable always updates, including downgrading from next insider to current stable
  AssertTrue(IsSelfUpdateNeeded('0.13.1-insider.10', 'v0.13.0', False, True));
  AssertTrue(IsSelfUpdateNeeded('0.13.1-insider.10', 'v0.13.0', False, False));
  AssertTrue(IsSelfUpdateNeeded('0.13.0', 'v0.13.0-insider.40', False, True));
  AssertTrue(IsSelfUpdateNeeded('0.13.0', 'v0.13.1-insider.1', False, True));

  // Explicit --version allows intentional downgrade/pinning unless already identical
  AssertTrue(IsSelfUpdateNeeded('0.13.0', 'v0.12.0', True));
  AssertFalse(IsSelfUpdateNeeded('0.12.0-insider.42', 'v0.12.0-insider.42', True));
end;

procedure TSelfReleaseTests.TestResolveReleaseTagAndAssetFromManifests;
const
  SampleIndex =
    '{' +
    '  "schemaVersion": 1,' +
    '  "channels": {' +
    '    "stable": "v0.12.0",' +
    '    "insider": "v0.13.0-insider.55"' +
    '  },' +
    '  "releases": [' +
    '    {"tag": "v0.13.0-insider.55", "version": "0.13.0-insider.55", "channel": "insider"},' +
    '    {"tag": "v0.12.0", "version": "0.12.0", "channel": "stable"},' +
    '    {"tag": "v0.11.0", "version": "0.11.0", "channel": "stable"}' +
    '  ]' +
    '}';
  SampleSha = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
  SampleManifest =
    '{' +
    '  "nikrun-cli": {' +
    '    "downloads": {' +
    '      "x86_64-win64": {' +
    '        "url": "nikrun-cli-v0.12.0-x86_64-win64.zip",' +
    '        "size": 123456,' +
    '        "sha256": "' + SampleSha + '"' +
    '      }' +
    '    }' +
    '  }' +
    '}';
var
  Asset: TSelfReleaseAsset;
begin
  AssertEquals('v0.12.0', ResolveSelfReleaseTag(SampleIndex, scStable, ''));
  AssertEquals('v0.13.0-insider.55', ResolveSelfReleaseTag(SampleIndex, scInsider, ''));
  AssertEquals('v0.11.0', ResolveSelfReleaseTag(SampleIndex, scStable, '0.11.0'));
  AssertEquals('v0.13.0-insider.55', ResolveSelfReleaseTag(SampleIndex, scStable, 'v0.13.0'));

  Asset := ResolveSelfReleaseAsset(
    SampleManifest,
    'https://github.com/nikrun/cli/releases/download',
    'v0.12.0',
    'x86_64-win64');
  AssertEquals(
    'https://github.com/nikrun/cli/releases/download/v0.12.0/' +
    'nikrun-cli-v0.12.0-x86_64-win64.zip',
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
    '{"channels": {"stable": "v1.0.0"}, "releases": [' +
    '{"tag": "v1.0.0-insider.3", "version": "1.0.0-insider.3", "channel": "insider"},' +
    '{"tag": "v1.0.0", "version": "1.0.0", "channel": "stable"},' +
    '{"tag": "v0.9.0-insider.1", "version": "0.9.0-insider.1", "channel": "insider"}]}';
begin
  AssertEquals('the wanted channel wins', 'v1.0.0',
    ResolveSelfReleaseTag(Index, scStable, '1.0.0'));
  AssertEquals('an exact tag wins over the channel', 'v1.0.0-insider.3',
    ResolveSelfReleaseTag(Index, scStable, 'v1.0.0-insider.3'));
  AssertEquals('any channel is better than none', 'v0.9.0-insider.1',
    ResolveSelfReleaseTag(Index, scStable, '0.9.0'));
  AssertEquals('version without v matches insider tag', 'v1.0.0-insider.3',
    ResolveSelfReleaseTag(Index, scInsider, '1.0.0-insider.3'));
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
