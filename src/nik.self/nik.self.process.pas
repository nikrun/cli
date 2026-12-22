unit nik.self.process;

{ The running nik and other processes of the same binary, per operating system. }

interface

{ Full path to the currently executing nik binary. }
function GetCurrentExecutablePath: string;
{ Ends every process that runs the binary TargetExe, except this one and CallerPid (0 = none). Returns how many
  were ended. }
function StopProcessesAtExecutable(const TargetExe: string; CallerPid: SizeUInt): Integer;

implementation

uses
  SysUtils, nik.paths, nik.fs
  {$IFDEF LINUX}
  , nik.types
  {$ENDIF}
  {$IFDEF WINDOWS}
  , Windows
  {$ENDIF}
  {$IFDEF UNIX}
  , BaseUnix, Unix
  {$ENDIF};

{$IFDEF DARWIN}
function NSGetExecutablePath(Buf: PChar; var BufSize: Cardinal): LongInt; cdecl; external 'c' name '_NSGetExecutablePath';
function DarwinProcListAllPids(Buffer: Pointer; BufferSize: LongInt): LongInt; cdecl; external 'c' name 'proc_listallpids';
function DarwinProcPidPath(Pid: LongInt; Buffer: Pointer; BufferSize: Cardinal): LongInt; cdecl; external 'c' name 'proc_pidpath';
{$ENDIF}

{$IFDEF WINDOWS}
const
  TH32CS_SNAPPROCESS = DWORD($00000002);
  PROCESS_QUERY_LIMITED_INFORMATION = DWORD($00001000);

{$PUSH}
{$PACKRECORDS C}
type
  TWinProcessEntry32W = record
    dwSize: DWORD;
    cntUsage: DWORD;
    th32ProcessID: DWORD;
    th32DefaultHeapID: ULONG_PTR;
    th32ModuleID: DWORD;
    cntThreads: DWORD;
    th32ParentProcessID: DWORD;
    pcPriClassBase: LongInt;
    dwFlags: DWORD;
    szExeFile: array[0..MAX_PATH - 1] of WideChar;
  end;
{$POP}

function WinCreateToolhelp32Snapshot(dwFlags, th32ProcessID: DWORD): THandle; stdcall;
  external 'kernel32' name 'CreateToolhelp32Snapshot';
function WinProcess32FirstW(hSnapshot: THandle; var lppe: TWinProcessEntry32W): BOOL; stdcall;
  external 'kernel32' name 'Process32FirstW';
function WinProcess32NextW(hSnapshot: THandle; var lppe: TWinProcessEntry32W): BOOL; stdcall;
  external 'kernel32' name 'Process32NextW';
function WinQueryFullProcessImageNameW(hProcess: THandle; dwFlags: DWORD;
  lpExeName: PWideChar; var lpdwSize: DWORD): BOOL; stdcall;
  external 'kernel32' name 'QueryFullProcessImageNameW';
{$ENDIF}

function GetCurrentExecutablePath: string;
{$IFDEF WINDOWS}
var
  Buf: UnicodeString;
  Cap, Copied: DWORD;
begin
  Cap := MAX_PATH;
  repeat
    SetLength(Buf, Cap);
    Copied := GetModuleFileNameW(0, PWideChar(Buf), Cap);
    if Copied = 0 then
      Break;
    if Copied < Cap - 1 then
    begin
      SetLength(Buf, Copied);
      Exit(ExpandFileName(string(Buf)));
    end;
    Cap := Cap * 2;
  until Cap > 32768;
  Result := ExpandFileName(ParamStr(0));
end;
{$ELSE}
{$IFDEF LINUX}
var
  LinkTarget: RawByteString;
begin
  LinkTarget := fpReadLink('/proc/self/exe');
  if LinkTarget <> '' then
    Exit(string(LinkTarget));
  Result := ExpandFileName(ParamStr(0));
end;
{$ELSE}
{$IFDEF DARWIN}
var
  Buf: string;
  ReqSize: Cardinal;
begin
  ReqSize := 1024;
  SetLength(Buf, ReqSize);
  if NSGetExecutablePath(PChar(Buf), ReqSize) <> 0 then
  begin
    SetLength(Buf, ReqSize);
    if NSGetExecutablePath(PChar(Buf), ReqSize) = 0 then
      Exit(ExpandFileName(string(PChar(Buf))));
  end
  else
    Exit(ExpandFileName(string(PChar(Buf))));
  Result := ExpandFileName(ParamStr(0));
end;
{$ELSE}
begin
  Result := ExpandFileName(ParamStr(0));
end;
{$ENDIF}
{$ENDIF}
{$ENDIF}

function MatchesTargetExecutable(const CandidatePath, NormTarget, RealTarget: string): Boolean;
var
  Expanded: string;
begin
  if CandidatePath = '' then
    Exit(False);
  Expanded := ExpandFileName(CandidatePath);
  Result := SamePathText(Expanded, NormTarget) or SamePathText(Expanded, RealTarget);
  if (not Result) and
     (SamePathText(ExtractFileName(Expanded), ExtractFileName(NormTarget)) or
      SamePathText(ExtractFileName(Expanded), ExtractFileName(RealTarget))) then
    Result := SamePathText(ExpandFileName(ResolveRealPath(Expanded)), RealTarget);
end;

function StopProcessesAtExecutable(const TargetExe: string; CallerPid: SizeUInt): Integer;
{$IFDEF WINDOWS}
var
  Snap, ProcHandle: THandle;
  Entry: TWinProcessEntry32W;
  SelfPid, Pid, ImgLen: DWORD;
  TargetName, RealName, ExeName, NormTarget, RealTarget, CandidatePath: string;
  ImgBuf: array[0..4095] of WideChar;
  WideCandidate: UnicodeString;
begin
  Result := 0;
  if (Trim(TargetExe) = '') or (not FileExists(TargetExe)) then
    Exit;
  NormTarget := ExpandFileName(NormalizeNativeSeparators(TargetExe));
  RealTarget := ExpandFileName(ResolveRealPath(NormTarget));
  TargetName := ExtractFileName(NormTarget);
  RealName := ExtractFileName(RealTarget);
  SelfPid := GetCurrentProcessId;

  Snap := WinCreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if Snap = INVALID_HANDLE_VALUE then
    Exit;
  try
    Entry := Default(TWinProcessEntry32W);
    Entry.dwSize := SizeOf(TWinProcessEntry32W);
    if not WinProcess32FirstW(Snap, Entry) then
      Exit;
    repeat
      Pid := Entry.th32ProcessID;
      ExeName := string(UnicodeString(PWideChar(@Entry.szExeFile[0])));
      if (Pid <> 0) and (Pid <> SelfPid) and (SizeUInt(Pid) <> CallerPid) and
         (SameText(ExeName, TargetName) or SameText(ExeName, RealName)) then
      begin
        ProcHandle := OpenProcess(
          PROCESS_QUERY_LIMITED_INFORMATION or PROCESS_TERMINATE or SYNCHRONIZE,
          False, Pid);
        if ProcHandle <> 0 then
        begin
          try
            ImgLen := Length(ImgBuf);
            if WinQueryFullProcessImageNameW(ProcHandle, 0, @ImgBuf[0], ImgLen) and (ImgLen > 0) then
            begin
              SetString(WideCandidate, PWideChar(@ImgBuf[0]), ImgLen);
              CandidatePath := string(WideCandidate);
              if MatchesTargetExecutable(CandidatePath, NormTarget, RealTarget) then
              begin
                if TerminateProcess(ProcHandle, 0) then
                begin
                  WaitForSingleObject(ProcHandle, 2000);
                  Inc(Result);
                end;
              end;
            end;
          finally
            CloseHandle(ProcHandle);
          end;
        end;
      end;
    until not WinProcess32NextW(Snap, Entry);
  finally
    CloseHandle(Snap);
  end;
end;
{$ELSE}
{$IFDEF LINUX}
const
  DeletedSuffix = ' (deleted)';
var
  Rec: TSearchRec;
  PidInt: Int64;
  SelfPid: SizeUInt;
  LinkPath, NormTarget, RealTarget: string;
begin
  Result := 0;
  if Trim(TargetExe) = '' then
    Exit;
  NormTarget := ExpandFileName(NormalizeNativeSeparators(TargetExe));
  RealTarget := ExpandFileName(ResolveRealPath(NormTarget));
  SelfPid := SizeUInt(FpGetpid);
  if FindFirst('/proc/*', faDirectory, Rec) = 0 then
  begin
    try
      repeat
        if not TryStrToInt64(Rec.Name, PidInt) then
          Continue;
        if (PidInt <= 1) or (SizeUInt(PidInt) = SelfPid) or (SizeUInt(PidInt) = CallerPid) then
          Continue;
        LinkPath := string(fpReadLink(RawByteString('/proc/' + Rec.Name + '/exe')));
        if EndsWithIgnoreCase(LinkPath, DeletedSuffix) then
          SetLength(LinkPath, Length(LinkPath) - Length(DeletedSuffix));
        if MatchesTargetExecutable(LinkPath, NormTarget, RealTarget) then
        begin
          if fpKill(TPid(PidInt), SIGTERM) = 0 then
            Inc(Result);
        end;
      until FindNext(Rec) <> 0;
    finally
      FindClose(Rec);
    end;
  end;
  if Result > 0 then
    Sleep(200);
end;
{$ELSE}
{$IFDEF DARWIN}
var
  Pids: array of LongInt;
  Cap, Count, I, PathLen: LongInt;
  SelfPid: LongInt;
  NormTarget, RealTarget, CandidatePath: string;
  PathBuf: array[0..4095] of Char;
begin
  Result := 0;
  if Trim(TargetExe) = '' then
    Exit;
  NormTarget := ExpandFileName(NormalizeNativeSeparators(TargetExe));
  RealTarget := ExpandFileName(ResolveRealPath(NormTarget));
  SelfPid := LongInt(FpGetpid);
  // proc_listallpids returns the number of PIDs (unlike proc_listpids, which returns bytes).
  Cap := DarwinProcListAllPids(nil, 0);
  if Cap <= 0 then
    Exit;
  SetLength(Pids, Cap + 64);
  Count := DarwinProcListAllPids(@Pids[0], Length(Pids) * SizeOf(LongInt));
  if Count <= 0 then
    Exit;
  if Count > Length(Pids) then
    Count := Length(Pids);
  for I := 0 to Count - 1 do
  begin
    if (Pids[I] <= 1) or (Pids[I] = SelfPid) or (SizeUInt(Pids[I]) = CallerPid) then
      Continue;
    PathLen := DarwinProcPidPath(Pids[I], @PathBuf[0], SizeOf(PathBuf));
    if PathLen > 0 then
    begin
      SetString(CandidatePath, PChar(@PathBuf[0]), PathLen);
      if MatchesTargetExecutable(CandidatePath, NormTarget, RealTarget) then
      begin
        if fpKill(TPid(Pids[I]), SIGTERM) = 0 then
          Inc(Result);
      end;
    end;
  end;
  if Result > 0 then
    Sleep(200);
end;
{$ELSE}
begin
  Result := 0;
  if (TargetExe = '') or (CallerPid = 0) then
    Exit;
end;
{$ENDIF}
{$ENDIF}
{$ENDIF}

end.
