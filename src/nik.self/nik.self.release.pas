unit nik.self.release;

{ Channels, update decisions, and release files of the nik CLI: whether another release is an
  update, and where the channel index, the release manifest and the archive of a platform are.
  Reads no files and no network. }

interface

uses
  SysUtils, nik.sdk;

const
  DefaultSelfReleaseBaseUrl = 'https://github.com/nikrun/cli/releases/download';

type
  TSelfReleaseAsset = record
    Url: string;
    Sha256: string;
    SizeBytes: Int64;
  end;

{ The release channel to track: RawChannel ('stable' or 'insider', anything else raises), or when it is empty
  the one of CurrentTag (insider for insider builds, stable for stable or local dev builds). }
function NormalizeSelfChannel(const RawChannel, CurrentTag: string): TSdkChannel;
{ True when CandidateTag represents an update over CurrentTag (or switches to a requested version/channel,
  including downgrading when switching between channels). }
function IsSelfUpdateNeeded(const CurrentTag, CandidateTag: string;
  ExplicitVersion: Boolean; ExplicitChannel: Boolean = False): Boolean;

{ The URL of channels/index.json below BaseUrl. }
function SelfChannelIndexUrl(const BaseUrl: string): string;
{ The URL of the manifest.json of the release ReleaseTag. }
function SelfReleaseManifestUrl(const BaseUrl, ReleaseTag: string): string;
{ Resolves the target release tag from channels/index.json content. }
function ResolveSelfReleaseTag(const IndexJsonText: string; Channel: TSdkChannel;
  const RequestedVersion: string): string;
{ Resolves the platform download asset (URL, 64-hex SHA-256, size) from a release manifest.json. }
function ResolveSelfReleaseAsset(const ManifestJsonText, BaseUrl, ReleaseTag, Triplet: string): TSelfReleaseAsset;

implementation

uses
  fpjson, jsonparser, nik.types, nik.fs, nik.semver, nik.version.tag, nik.json, nik.sha256;

function NormalizeSelfChannel(const RawChannel, CurrentTag: string): TSdkChannel;
begin
  if Trim(RawChannel) = '' then
  begin
    if DetectChannelFromVersion(CurrentTag) = SDK_CHANNEL_INSIDER then
      Exit(scInsider);
    Exit(scStable);
  end;
  if not TryParseSdkChannel(RawChannel, Result) then
    raise ENikError.CreateWithCodeFmt(
      'Invalid channel `%s` (expected `stable` or `insider`).', [Trim(RawChannel)], 2);
end;

function IsSelfUpdateNeeded(const CurrentTag, CandidateTag: string;
  ExplicitVersion: Boolean; ExplicitChannel: Boolean): Boolean;
var
  NormCur, NormCand: string;
  CurTag, CandTag: TVersionTag;
begin
  NormCur := StripLeadingV(CurrentTag);
  NormCand := StripLeadingV(CandidateTag);
  if NormCand = '' then
    Exit(False);
  if SameText(NormCur, NormCand) then
    Exit(False);
  if ExplicitVersion or (NormCur = '') then
    Exit(True);

  if TVersionTag.TryParse(NormCur, CurTag) and TVersionTag.TryParse(NormCand, CandTag) then
  begin
    // Switching between known channels (e.g. insider -> stable downgrade, stable -> insider,
    // or dev -> stable/insider when --channel was explicitly passed) always updates.
    if (CurTag.Channel <> CandTag.Channel) and
       (CurTag.Channel <> '') and (CandTag.Channel <> '') and
       (ExplicitChannel or (CurTag.Channel <> VersionChannelDev)) then
      Exit(True);

    Exit(CandTag.SemVer > CurTag.SemVer);
  end;

  Result := not SameText(NormCur, NormCand);
end;

function ParseJsonRootObject(const JsonText, SourceLabel: string): TJSONObject;
var
  Data: TJSONData;
begin
  Data := nil;
  try
    Data := GetJSON(StripUtf8Bom(JsonText));
  except
    on E: Exception do
      raise ENikError.CreateFmt('Invalid JSON in %s: %s', [SourceLabel, E.Message]);
  end;
  if not (Data is TJSONObject) then
  begin
    Data.Free;
    raise ENikError.CreateFmt('Expected JSON object at root of %s.', [SourceLabel]);
  end;
  Result := TJSONObject(Data);
end;

function JoinUrlSegment(const BaseUrl, Segment: string): string;
var
  CleanBase, CleanSeg: string;
begin
  CleanBase := Trim(BaseUrl);
  while (CleanBase <> '') and (CleanBase[Length(CleanBase)] = '/') do
    Delete(CleanBase, Length(CleanBase), 1);
  CleanSeg := Trim(Segment);
  while (CleanSeg <> '') and (CleanSeg[1] = '/') do
    Delete(CleanSeg, 1, 1);
  if CleanBase = '' then
    Result := CleanSeg
  else if CleanSeg = '' then
    Result := CleanBase
  else
    Result := CleanBase + '/' + CleanSeg;
end;

function SelfChannelIndexUrl(const BaseUrl: string): string;
begin
  Result := JoinUrlSegment(JoinUrlSegment(BaseUrl, 'channels'), 'index.json');
end;

function SelfReleaseManifestUrl(const BaseUrl, ReleaseTag: string): string;
begin
  Result := JoinUrlSegment(JoinUrlSegment(BaseUrl, ReleaseTag), 'manifest.json');
end;

{ The tag of the first release in Releases that is Version (without 'v') or a pre-release of it;
  in every channel when Channel is ''. '' when there is none. }
function FindReleaseOfVersion(Releases: TJSONArray; const Version, Channel: string): string;
var
  Release: TJSONObject;
  Tag: string;
  I: Integer;
begin
  for I := 0 to Releases.Count - 1 do
    if Releases.Items[I] is TJSONObject then
    begin
      Release := TJSONObject(Releases.Items[I]);
      if (Channel <> '') and (LowerCase(Trim(JsonGetStr(Release, 'channel'))) <> Channel) then
        Continue;
      Tag := Trim(JsonGetStr(Release, 'tag'));
      if (Tag = 'v' + Version) or (Trim(JsonGetStr(Release, 'version')) = Version) or
         StartsWithIgnoreCase(Tag, 'v' + Version + '-') then
        Exit(Tag);
    end;
  Result := '';
end;

{ True when a release in Releases has exactly this Tag. }
function HasReleaseTag(Releases: TJSONArray; const Tag: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to Releases.Count - 1 do
    if (Releases.Items[I] is TJSONObject) and
       (Trim(JsonGetStr(TJSONObject(Releases.Items[I]), 'tag')) = Tag) then
      Exit(True);
  Result := False;
end;

function ResolveSelfReleaseTag(const IndexJsonText: string; Channel: TSdkChannel;
  const RequestedVersion: string): string;
var
  Root: TJSONObject;
  Releases: TJSONArray;
  Wanted: string;
begin
  Root := ParseJsonRootObject(IndexJsonText, 'channel index');
  try
    Wanted := Trim(RequestedVersion);
    if Wanted = '' then
    begin
      Result := Trim(JsonGetStr(JsonGetObj(Root, 'channels'), SdkChannelName(Channel)));
      if Result = '' then
        raise ENikError.CreateFmt('No release found for `%s` channel.', [SdkChannelName(Channel)]);
      Exit;
    end;

    // The exact tag first, then the version in the tracked channel, then in any channel
    Releases := JsonGetArr(Root, 'releases');
    if Releases <> nil then
    begin
      if HasReleaseTag(Releases, Wanted) then
        Exit(Wanted);
      Result := FindReleaseOfVersion(Releases, StripLeadingV(Wanted), SdkChannelName(Channel));
      if Result = '' then
        Result := FindReleaseOfVersion(Releases, StripLeadingV(Wanted), '');
      if Result <> '' then
        Exit;
    end;

    // The index may not list every release: the tag is tried as given, unless it would leave the release folder
    if (Pos('/', Wanted) > 0) or (Pos('\', Wanted) > 0) then
      raise ENikError.CreateFmt('Release version `%s` was not found in channel index.', [RequestedVersion]);
    Result := Wanted;
  finally
    Root.Free;
  end;
end;

function ResolveSelfReleaseAsset(const ManifestJsonText, BaseUrl, ReleaseTag, Triplet: string): TSelfReleaseAsset;
var
  Root, ProductObj, DownloadsObj, TargetObj: TJSONObject;
  AssetName, RawSha, NormSha: string;
begin
  Result := Default(TSelfReleaseAsset);
  Root := ParseJsonRootObject(ManifestJsonText, Format('release `%s` manifest.json', [ReleaseTag]));
  try
    ProductObj := JsonGetObj(Root, 'nikrun-cli');
    DownloadsObj := JsonGetObj(ProductObj, 'downloads');
    TargetObj := JsonGetObj(DownloadsObj, Triplet);
    if TargetObj = nil then
      raise ENikError.CreateFmt(
        'Release `%s` does not provide a download archive for target `%s`.',
        [ReleaseTag, Triplet]);

    AssetName := Trim(JsonGetStr(TargetObj, 'url'));
    if AssetName = '' then
      AssetName := Format('nikrun-cli-%s-%s.zip', [ReleaseTag, Triplet]);

    RawSha := Trim(JsonGetStr(TargetObj, 'sha256'));
    if not TryNormalizeSha256Hex(RawSha, NormSha) then
      raise ENikError.CreateFmt(
        'Missing or invalid SHA-256 checksum for target `%s` in release `%s` manifest.json.',
        [Triplet, ReleaseTag]);

    if StartsWithIgnoreCase(AssetName, 'https://') or
       StartsWithIgnoreCase(AssetName, 'http://') or
       StartsWithIgnoreCase(AssetName, 'file://') then
      Result.Url := AssetName
    else
      Result.Url := JoinUrlSegment(JoinUrlSegment(BaseUrl, ReleaseTag), AssetName);

    Result.Sha256 := NormSha;
    Result.SizeBytes := JsonGetInt64(TargetObj, 'size', 0);
  finally
    Root.Free;
  end;
end;

end.
