unit nik.types;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

const
  NIK_SCHEMA_VERSION    = 1;
  DEFAULT_SDK_INDEX_URL = 'https://github.com/nikrun/sdk/releases/download/latest/index.json';
  ENV_NIKRUN_HOME       = 'NIKRUN_HOME';
  ENV_SDK_INDEX_URL     = 'NIKRUN_SDK_INDEX_URL';
  ENV_SYSROOT           = 'NIKRUN_SYSROOT';

type
  ENikError = class(Exception)
  private
    FExitCode: Integer;
  public
    procedure AfterConstruction; override;
    constructor CreateWithCode(const AMsg: string; AExitCode: Integer);
    property ExitCode: Integer read FExitCode write FExitCode;
  end;

  TRemoteSdkEntry = record
    SdkId: string;
    FpcVersion: string;
    GitRepo: string;
    GitRef: string;
    GitCommit: string;
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    CrossCpus: TStringArray;
    BuiltAtUtc: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
  end;
  TRemoteSdkArray = array of TRemoteSdkEntry;

  TRemoteTargetPackEntry = record
    TargetPackId: string;
    FpcVersion: string;
    GitRepo: string;
    GitRef: string;
    GitCommit: string;
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;
    BuiltAtUtc: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
  end;
  TRemoteTargetPackArray = array of TRemoteTargetPackEntry;

  TRemoteCrossToolsEntry = record
    ToolsId: string;
    Version: string;
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    TargetOs: string;
    Targets: TStringArray;
    BuiltAtUtc: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
  end;
  TRemoteCrossToolsArray = array of TRemoteCrossToolsEntry;

  TRemoteTargetSysrootEntry = record
    SysrootId: string;
    Baseline: string;
    Distro: string;
    TargetOs: string;
    TargetCpuArch: string;
    TargetTriplet: string;
    DynamicLinker: string;
    BuiltAtUtc: string;
    FileName: string;
    SizeBytes: Int64;
    Sha256: string;
    DownloadUrl: string;
  end;
  TRemoteTargetSysrootArray = array of TRemoteTargetSysrootEntry;

  { The Host Free Pascal SDK build nik.lock pins for one FPC version and host triplet.
    Note: serialized under the YAML key 'target:' in lockVersion: 1 for toolchain compatibility. }
  TSdkPin = record
    FpcVersion: string;
    HostTriplet: string;
    SdkId: string;
    GitCommit: string; // 40 hex digits, lower case
    Sha256: string;    // archive checksum, '' when unknown
  end;
  TSdkPinArray = array of TSdkPin;

  TSdkIndex = record
    SchemaVersion: Integer;
    ReleaseTag: string;
    UpdatedAtUtc: string;
    Sdks: TRemoteSdkArray;
    Targets: TRemoteTargetPackArray;
    CrossTools: TRemoteCrossToolsArray;
    Sysroots: TRemoteTargetSysrootArray;
  end;

  TSdkUpdateAction = (suaUpToDate, suaUpdated);

  TSdkUpdateItem = record
    FpcVersion: string;
    HostOs: string;
    HostCpuArch: string;
    HostTriplet: string;
    Action: TSdkUpdateAction;
    PreviousSdkId: string;
    PreviousCommit: string;
    CurrentSdkId: string;
    CurrentCommit: string;
    InstallPath: string;
    RemovedPaths: TStringArray;
  end;
  TSdkUpdateItemArray = array of TSdkUpdateItem;

  TDownloadProgressProc = procedure(ABytesRead, ATotalBytes: Int64);

{ Appends Value to Items unless it is empty or already there (compared with or without case). }
procedure AppendUniqueString(var Items: TStringArray; const Value: string; IgnoreCase: Boolean);

implementation

procedure AppendUniqueString(var Items: TStringArray; const Value: string; IgnoreCase: Boolean);
var
  I, N: Integer;
begin
  if Value = '' then
    Exit;
  for I := 0 to High(Items) do
    if IgnoreCase then
    begin
      if SameText(Items[I], Value) then
        Exit;
    end
    else if Items[I] = Value then
      Exit;
  N := Length(Items);
  SetLength(Items, N + 1);
  Items[N] := Value;
end;

procedure ENikError.AfterConstruction;
begin
  inherited AfterConstruction;
  if FExitCode = 0 then
    FExitCode := 1;
end;

constructor ENikError.CreateWithCode(const AMsg: string; AExitCode: Integer);
begin
  inherited Create(AMsg);
  if AExitCode <> 0 then
    FExitCode := AExitCode
  else
    FExitCode := 1;
end;

end.
