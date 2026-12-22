unit nik.sdk.buildinfo;

{ What identifies a build of an SDK component, installed or in the SDK index, whatever its kind: the order
  builds are listed in and when two of them are the same. }

interface

uses
  nik.platform, nik.sdk;

type
  { A field that the kind of the component does not have is empty. }
  TSdkBuildInfo = record
    Id: string;
    Channel: TSdkChannel;
    FpcVersion: string;
    // The version of Cross-Tools, the baseline of a Sysroot, else the Free Pascal version
    Version: string;
    GitCommit: string;
    BuiltAtUtc: string;
    // The host of a Compiler or of Cross-Tools, the target of Target Units or a Sysroot
    Os: string;
    CpuArch: string;
    Triplet: string;
    function Platform: TPlatform;
    { By Free Pascal version (oldest first), platform, build date (newest first) and id. So the first build
      of a version and platform in a sorted list is the newest. }
    function CompareTo(const Other: TSdkBuildInfo): Integer;
    { The same id, or the same version and platform built from the same (known) Git commit. }
    function IsSameBuild(const Other: TSdkBuildInfo): Boolean;
    { Another build for the same version and platform, or the same one. }
    function IsSameTarget(const Other: TSdkBuildInfo): Boolean;
  end;
  TSdkBuildInfoArray = array of TSdkBuildInfo;

{ The platform given by its CPU and operating system, else by its triplet. Without a triplet the part that is
  known stays. }
function PlatformOfParts(const CpuArch, Os, Triplet: string): TPlatform;

implementation

uses
  SysUtils;

function PlatformOfParts(const CpuArch, Os, Triplet: string): TPlatform;
begin
  Result := TPlatform.FromParts(CpuArch, Os);
  if (not Result.IsKnown) and (Trim(Triplet) <> '') then
    Result := TPlatform.Parse(Triplet);
end;

function TSdkBuildInfo.Platform: TPlatform;
begin
  Result := PlatformOfParts(CpuArch, Os, Triplet);
end;

function TSdkBuildInfo.CompareTo(const Other: TSdkBuildInfo): Integer;
var
  OwnPlatform, OtherPlatform: TPlatform;
begin
  // By number, so 3.2.2 comes before 3.10.0
  Result := CompareFpcVersionDesc(Other.FpcVersion, FpcVersion);
  if Result <> 0 then Exit;
  OwnPlatform := Platform;
  OtherPlatform := Other.Platform;
  Result := CompareText(OwnPlatform.OsName, OtherPlatform.OsName);
  if Result <> 0 then Exit;
  Result := CompareText(OwnPlatform.CpuArchName, OtherPlatform.CpuArchName);
  if Result <> 0 then Exit;
  Result := CompareText(Other.BuiltAtUtc, BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(Id, Other.Id);
end;

function TSdkBuildInfo.IsSameTarget(const Other: TSdkBuildInfo): Boolean;
begin
  Result := SameText(FpcVersion, Other.FpcVersion) and (Platform = Other.Platform);
end;

function TSdkBuildInfo.IsSameBuild(const Other: TSdkBuildInfo): Boolean;
begin
  Result := SameText(Id, Other.Id) or
    ((Trim(GitCommit) <> '') and SameText(Trim(GitCommit), Trim(Other.GitCommit)) and IsSameTarget(Other));
end;

end.
