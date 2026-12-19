unit nik.host;

{ Host runtime environment for the running nik process: process hardening
  and detection of the platform it runs on. }

interface

uses
  SysUtils, nik.platform;

procedure HardenHostProcess;

{ The platform this process runs on. On Windows the CPU is the one of the machine (an x86_64 nik
  emulated on ARM64 gets aarch64), elsewhere the one nik was compiled for. }
function GetHostPlatform: TPlatform;
{ The platform nik was compiled for. }
function GetCompileTimePlatform: TPlatform;

implementation

{$IFDEF WINDOWS}
uses
  Windows;
{$ENDIF}

const
{$IF DEFINED(WINDOWS)}
  CompileTimeOs = osWin64;
{$ELSEIF DEFINED(DARWIN)}
  CompileTimeOs = osDarwin;
{$ELSEIF DEFINED(LINUX)}
  CompileTimeOs = osLinux;
{$ELSE}
  CompileTimeOs = osUnknown;
{$ENDIF}
{$IF DEFINED(CPUAARCH64)}
  CompileTimeCpuArch = caAarch64;
{$ELSEIF DEFINED(CPUX86_64)}
  CompileTimeCpuArch = caX86_64;
{$ELSE}
  CompileTimeCpuArch = caUnknown;
{$ENDIF}

procedure HardenHostProcess;
{$IFDEF WINDOWS}
const
  LOAD_LIBRARY_SEARCH_SYSTEM32 = DWORD($00000800);
type
  TSetDefaultDllDirectoriesFn = function(DirectoryFlags: DWORD): BOOL; stdcall;
var
  KernelMod: HMODULE;
  SetDefaultDllDirs: TSetDefaultDllDirectoriesFn;
{$ENDIF}
begin
{$IFDEF WINDOWS}
  KernelMod := GetModuleHandle('kernel32.dll');
  if KernelMod <> 0 then
  begin
    Pointer(SetDefaultDllDirs) := GetProcAddress(KernelMod, 'SetDefaultDllDirectories');
    if Assigned(SetDefaultDllDirs) then
      SetDefaultDllDirs(LOAD_LIBRARY_SEARCH_SYSTEM32);
  end;
{$ENDIF}
end;

function HostCpuArch: TCpuArch;
{$IFDEF WINDOWS}
const
  IMAGE_FILE_MACHINE_ARM64 = Word($AA64);
  IMAGE_FILE_MACHINE_AMD64 = Word($8664);
type
  TIsWow64Process2Fn = function(hProcess: HANDLE; pProcessMachine, pNativeMachine: PWORD): BOOL; stdcall;
var
  KernelMod: HMODULE;
  IsWow64Process2Fn: TIsWow64Process2Fn;
  ProcMachine, NativeMachine: Word;
  ArchEnv, WowArchEnv: string;
{$ENDIF}
begin
{$IFDEF WINDOWS}
  KernelMod := GetModuleHandle('kernel32.dll');
  if KernelMod <> 0 then
  begin
    Pointer(IsWow64Process2Fn) := GetProcAddress(KernelMod, 'IsWow64Process2');
    if Assigned(IsWow64Process2Fn) then
    begin
      ProcMachine := 0;
      NativeMachine := 0;
      if IsWow64Process2Fn(GetCurrentProcess, @ProcMachine, @NativeMachine) then
      begin
        if NativeMachine = IMAGE_FILE_MACHINE_ARM64 then
          Exit(caAarch64);
        if NativeMachine = IMAGE_FILE_MACHINE_AMD64 then
          Exit(caX86_64);
      end;
    end;
  end;

  WowArchEnv := UpperCase(Trim(SysUtils.GetEnvironmentVariable('PROCESSOR_ARCHITEW6432')));
  ArchEnv := UpperCase(Trim(SysUtils.GetEnvironmentVariable('PROCESSOR_ARCHITECTURE')));
  if (WowArchEnv = 'ARM64') or (ArchEnv = 'ARM64') then
    Exit(caAarch64);
  if (WowArchEnv = 'AMD64') or (ArchEnv = 'AMD64') then
    Exit(caX86_64);
{$ENDIF}
  Result := CompileTimeCpuArch;
end;

function GetHostPlatform: TPlatform;
begin
  Result := TPlatform.Create(HostCpuArch, CompileTimeOs);
end;

function GetCompileTimePlatform: TPlatform;
begin
  Result := TPlatform.Create(CompileTimeCpuArch, CompileTimeOs);
end;

end.
