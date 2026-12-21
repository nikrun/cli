unit nik.pkg.resolve.session;

{ What the resolutions of one command share: the nik.lock entries they may reuse and everything that is asked,
  downloaded or reported only once. }

interface

uses
  SysUtils, nik.pkg.types, nik.git.repository;

type
  TRepoInspectionCacheEntry = record
    NormUrl: string;
    Info: TGitRepoInspection;
  end;
  TRepoInspectionCache = array of TRepoInspectionCacheEntry;

  TDownloadedArchive = record
    Url: string;
    Sha256: string;
    CacheDir: string;
  end;
  TDownloadedArchiveArray = array of TDownloadedArchive;

  { State shared by the resolutions of one command (several targets, profiles and rounds). }
  TResolveSession = class
  private
    FQuiet: Boolean;
    FLockView: TLockedPackageArray;
    FUpdateIds: TStringArray;
    FInspections: TRepoInspectionCache;
    FArchives: TDownloadedArchiveArray;
    FWarned: TStringArray;
  public
    { Logs Message as a warning unless Quiet, once per command for the same Message. }
    procedure WarnOnce(const Message: string);
    { The inspection of the repository at NormUrl, asked once per command. }
    function Inspect(const NormUrl: string): TGitRepoInspection;
    { An archive URL downloaded without a known SHA-256 earlier in this command. }
    function FindDownloadedArchive(const Url: string; out Sha256, CacheDir: string): Boolean;
    procedure RememberDownloadedArchive(const Url, Sha256, CacheDir: string);
    { Whether 'nik pkg update' asks for a new version of PkgId. }
    function ShouldUpdate(const Options: TPackageResolveOptions; const PkgId: string): Boolean;
    property Quiet: Boolean read FQuiet write FQuiet;
    { The nik.lock entries a resolution may reuse. }
    property LockView: TLockedPackageArray read FLockView write FLockView;
    { The package ids named by 'nik pkg update <name>'. }
    property UpdateIds: TStringArray read FUpdateIds write FUpdateIds;
  end;

implementation

uses
  nik.log, nik.fetch.git;

{ TResolveSession }

procedure TResolveSession.WarnOnce(const Message: string);
var
  I: Integer;
begin
  if FQuiet then
    Exit;
  for I := 0 to High(FWarned) do
    if FWarned[I] = Message then
      Exit;
  SetLength(FWarned, Length(FWarned) + 1);
  FWarned[High(FWarned)] := Message;
  LogWarn(Message);
end;

function TResolveSession.Inspect(const NormUrl: string): TGitRepoInspection;
var
  I, N: Integer;
  Fetcher: TGitSourceFetcher;
begin
  for I := 0 to High(FInspections) do
    if FInspections[I].NormUrl = NormUrl then
      Exit(FInspections[I].Info);

  Fetcher := TGitSourceFetcher.Create(NormUrl, FQuiet);
  try
    Result := Fetcher.Inspect;
  finally
    Fetcher.Free;
  end;
  N := Length(FInspections);
  SetLength(FInspections, N + 1);
  FInspections[N].NormUrl := NormUrl;
  FInspections[N].Info := Result;
end;

function TResolveSession.FindDownloadedArchive(const Url: string; out Sha256, CacheDir: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FArchives) do
    if FArchives[I].Url = Url then
    begin
      Sha256 := FArchives[I].Sha256;
      CacheDir := FArchives[I].CacheDir;
      Exit(True);
    end;
  Sha256 := '';
  CacheDir := '';
  Result := False;
end;

procedure TResolveSession.RememberDownloadedArchive(const Url, Sha256, CacheDir: string);
var
  N: Integer;
begin
  N := Length(FArchives);
  SetLength(FArchives, N + 1);
  FArchives[N].Url := Url;
  FArchives[N].Sha256 := Sha256;
  FArchives[N].CacheDir := CacheDir;
end;

{ The name given to 'nik pkg update' is matched against the root manifest (UpdateIds), not against the
  alias of whichever edge reached the package first. }
function TResolveSession.ShouldUpdate(const Options: TPackageResolveOptions; const PkgId: string): Boolean;
var
  I: Integer;
begin
  if Options.UpdateAll then
    Exit(True);
  if Trim(Options.UpdateTargetName) = '' then
    Exit(False);
  if SameText(PkgId, Trim(Options.UpdateTargetName)) then
    Exit(True);
  for I := 0 to High(FUpdateIds) do
    if FUpdateIds[I] = PkgId then
      Exit(True);
  Result := False;
end;

end.
