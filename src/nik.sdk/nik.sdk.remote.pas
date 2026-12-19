unit nik.sdk.remote;

{ Remote Free Pascal SDK index fetching, URL configuration, and local index caching. }

interface

uses
  SysUtils, nik.sdk.remote.index;

const
  DEFAULT_SDK_INDEX_URL = 'https://github.com/nikrun/sdk/releases/download/latest/index.json';
  ENV_SDK_INDEX_URL     = 'NIKRUN_SDK_INDEX_URL';

type
  TSdkRemoteIndex = record
    class function EffectiveUrl(const OverrideUrl: string = ''): string; static;
    class function IsLocalUrl(const Url: string): Boolean; static;
    { The index at OverrideUrl (else EffectiveUrl); a remote one is downloaded once per process. }
    class function Fetch(const OverrideUrl: string = ''): TSdkIndex; static;
    { The SDK index without network access: the index file when the index URL is a local path,
      else the copy cached by the last remote lookup. NeedsBackgroundRefresh is True when that
      copy is missing or older than an hour. }
    class function TryLoadCached(out Index: TSdkIndex;
      out NeedsBackgroundRefresh: Boolean): Boolean; static;
  end;

implementation

uses
  nik.paths, nik.fs, nik.http;

procedure BestEffortSaveSdkIndexCache(const JsonText: string);
var
  CacheFile, TmpFile: string;
begin
  try
    CacheFile := GetNikrunSdkIndexCacheFile;
    EnsureDirExists(ExtractFileDir(CacheFile));
    TmpFile := Format('%s.tmp.%d.%d', [CacheFile, GetProcessID, GetTickCount64]);
    WriteFileTextUtf8(TmpFile, JsonText);
    if FileExists(CacheFile) then
      SysUtils.DeleteFile(CacheFile);
    if not RenameFile(TmpFile, CacheFile) then
    begin
      WriteFileTextUtf8(CacheFile, JsonText);
      SysUtils.DeleteFile(TmpFile);
    end;
  except
    // Ignore cache write errors (e.g. read-only NIKRUN_HOME)
  end;
end;

{ TSdkRemoteIndex }

class function TSdkRemoteIndex.EffectiveUrl(const OverrideUrl: string): string;
var
  EnvUrl: string;
begin
  if Trim(OverrideUrl) <> '' then
    Exit(Trim(OverrideUrl));

  EnvUrl := Trim(GetEnvironmentVariable(ENV_SDK_INDEX_URL));
  if EnvUrl <> '' then
    Exit(EnvUrl);

  Result := DEFAULT_SDK_INDEX_URL;
end;

class function TSdkRemoteIndex.IsLocalUrl(const Url: string): Boolean;
var
  Trimmed: string;
begin
  Trimmed := Trim(Url);
  if Trimmed = '' then
    Exit(False);
  Result := (not ((Length(Trimmed) >= 7) and SameText(Copy(Trimmed, 1, 7), 'http://'))) and
            (not ((Length(Trimmed) >= 8) and SameText(Copy(Trimmed, 1, 8), 'https://')));
end;

class function TSdkRemoteIndex.Fetch(const OverrideUrl: string): TSdkIndex;
var
  Url, JsonText: string;
begin
  Url := EffectiveUrl(OverrideUrl);
  JsonText := HttpGetTextOnce(Url);
  Result := TSdkIndex.ParseJson(JsonText);
  if Trim(OverrideUrl) = '' then
    BestEffortSaveSdkIndexCache(JsonText);
end;

class function TSdkRemoteIndex.TryLoadCached(out Index: TSdkIndex;
  out NeedsBackgroundRefresh: Boolean): Boolean;
const
  SDK_INDEX_CACHE_TTL_DAYS = 1.0 / 24.0; // 60 minutes
var
  EffUrl, CacheFile: string;
  FileDt: TDateTime;
begin
  Result := False;
  Index := Default(TSdkIndex);
  NeedsBackgroundRefresh := False;

  EffUrl := EffectiveUrl('');

  // Fast-path: local file or file:// index URL requires zero network I/O
  if IsLocalUrl(EffUrl) then
  begin
    try
      Index := Fetch('');
      NeedsBackgroundRefresh := False;
      Exit(True);
    except
      // Fall through to cached index if local mirror path is temporarily unavailable
    end;
  end;

  CacheFile := GetNikrunSdkIndexCacheFile;
  if not FileExists(CacheFile) then
  begin
    NeedsBackgroundRefresh := not IsLocalUrl(EffUrl);
    Exit(False);
  end;

  try
    Index := TSdkIndex.ParseJson(ReadFileTextUtf8(CacheFile));
    Result := True;
    if (not IsLocalUrl(EffUrl)) and FileAge(CacheFile, FileDt) then
      NeedsBackgroundRefresh := (Now - FileDt) > SDK_INDEX_CACHE_TTL_DAYS;
  except
    NeedsBackgroundRefresh := not IsLocalUrl(EffUrl);
    Result := False;
  end;
end;

end.
