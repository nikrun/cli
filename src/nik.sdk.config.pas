unit nik.sdk.config;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, fpjson, jsonparser, nik.types, nik.sdk.manifest;

function UtcNowIso8601: string;

{ True for an exact Free Pascal version <major>.<minor>.<patch> (digits only, no ranges or names). }
function IsExactFpcVersion(const Raw: string): Boolean;
function TryParseExactVersionParts(const Raw: string; out Major, Minor, Patch: Integer): Boolean;

{ The first 8 characters of a Git commit in lower case, 'unknown' when there is none. }
function ShortCommitOrUnknown(const GitCommit: string): string;

function ParseSdkIndexJson(const AJsonText: string): TSdkIndex;

{ Refuses an index entry that cannot be installed safely: it needs a download URL, a plain
  archive file name and, unless ASkipVerify is set, a SHA-256 checksum to verify against. }
procedure ValidateRemoteSdkEntryForInstall(const AEntry: TRemoteSdkEntry; ASkipVerify: Boolean);

function GenerateFpcCfgForSdk(const ASdkPath: string; const AManifest: TSdkManifest): string;

implementation

uses
  DateUtils, nik.paths, nik.fs, nik.platform, nik.process.runner, nik.fpc.catalog;

function IsAllAsciiDigits(const S: string): Boolean;
var
  I: Integer;
begin
  if S = '' then
    Exit(False);
  for I := 1 to Length(S) do
    if (S[I] < '0') or (S[I] > '9') then
      Exit(False);
  Result := True;
end;

function TryParseExactVersionParts(const Raw: string; out Major, Minor, Patch: Integer): Boolean;
var
  S, MajStr, Rest, MinStr, PatStr: string;
  Dot1, Dot2, Err1, Err2, Err3: Integer;
begin
  Result := False;
  Major := 0;
  Minor := 0;
  Patch := 0;

  S := Trim(Raw);
  Dot1 := Pos('.', S);
  if Dot1 <= 1 then
    Exit;
  MajStr := Copy(S, 1, Dot1 - 1);
  Rest := Copy(S, Dot1 + 1, MaxInt);

  Dot2 := Pos('.', Rest);
  if Dot2 <= 1 then
    Exit;
  MinStr := Copy(Rest, 1, Dot2 - 1);
  PatStr := Copy(Rest, Dot2 + 1, MaxInt);

  if Pos('.', PatStr) > 0 then
    Exit;

  if (not IsAllAsciiDigits(MajStr)) or (not IsAllAsciiDigits(MinStr)) or (not IsAllAsciiDigits(PatStr)) then
    Exit;

  Val(MajStr, Major, Err1);
  Val(MinStr, Minor, Err2);
  Val(PatStr, Patch, Err3);
  Result := (Err1 = 0) and (Err2 = 0) and (Err3 = 0);
end;

function IsExactFpcVersion(const Raw: string): Boolean;
var
  Major, Minor, Patch: Integer;
begin
  Result := TryParseExactVersionParts(Raw, Major, Minor, Patch);
end;

function ShortCommitOrUnknown(const GitCommit: string): string;
var
  Trimmed: string;
begin
  Trimmed := LowerCase(Trim(GitCommit));
  if Trimmed <> '' then
    Result := Copy(Trimmed, 1, 8)
  else
    Result := 'unknown';
end;

function UtcNowIso8601: string;
var
  UtcDt: TDateTime;
begin
  UtcDt := LocalTimeToUniversal(Now);
  Result := FormatDateTime('yyyy"-"mm"-"dd"T"hh":"nn":"ss"Z"', UtcDt);
end;

function GetJsonStr(AObj: TJSONObject; const AKey: string; const ADefault: string = ''): string;
var
  Item: TJSONData;
begin
  Result := ADefault;
  if AObj = nil then
    Exit;
  Item := AObj.Find(AKey);
  if (Item <> nil) and (not Item.IsNull) then
    Result := Item.AsString;
end;

function GetJsonInt(AObj: TJSONObject; const AKey: string; ADefault: Integer = 0): Integer;
var
  Item: TJSONData;
begin
  Result := ADefault;
  if AObj = nil then
    Exit;
  Item := AObj.Find(AKey);
  if (Item <> nil) and (Item.JSONType = jtNumber) then
    Result := Item.AsInteger;
end;

function GetJsonObj(Obj: TJSONObject; const Key: string): TJSONObject;
var
  Item: TJSONData;
begin
  Result := nil;
  if Obj = nil then
    Exit;
  Item := Obj.Find(Key);
  if (Item <> nil) and (Item is TJSONObject) then
    Result := TJSONObject(Item);
end;

function GetJsonInt64(AObj: TJSONObject; const AKey: string; ADefault: Int64 = 0): Int64;
var
  Item: TJSONData;
begin
  Result := ADefault;
  if AObj = nil then
    Exit;
  Item := AObj.Find(AKey);
  if (Item <> nil) and (Item.JSONType = jtNumber) then
    Result := Item.AsInt64;
end;

function CompareRemoteEntry(const A, B: TRemoteSdkEntry): Integer;
begin
  Result := CompareText(A.FpcVersion, B.FpcVersion);
  if Result <> 0 then Exit;
  Result := CompareText(A.HostOs, B.HostOs);
  if Result <> 0 then Exit;
  Result := CompareText(A.HostCpuArch, B.HostCpuArch);
  if Result <> 0 then Exit;
  // Prefer newer builds first when multiple snapshots exist for the same version/host
  Result := CompareText(B.BuiltAtUtc, A.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(A.SdkId, B.SdkId);
end;

procedure SortRemoteEntries(var AEntries: TRemoteSdkArray);
var
  I, J: Integer;
  Tmp: TRemoteSdkEntry;
begin
  for I := 0 to High(AEntries) - 1 do
    for J := I + 1 to High(AEntries) do
      if CompareRemoteEntry(AEntries[J], AEntries[I]) < 0 then
      begin
        Tmp := AEntries[I];
        AEntries[I] := AEntries[J];
        AEntries[J] := Tmp;
      end;
end;

function CompareRemoteTargetEntry(const A, B: TRemoteTargetPackEntry): Integer;
begin
  Result := CompareText(A.FpcVersion, B.FpcVersion);
  if Result <> 0 then Exit;
  Result := CompareText(A.TargetOs, B.TargetOs);
  if Result <> 0 then Exit;
  Result := CompareText(A.TargetCpuArch, B.TargetCpuArch);
  if Result <> 0 then Exit;
  Result := CompareText(B.BuiltAtUtc, A.BuiltAtUtc);
  if Result <> 0 then Exit;
  Result := CompareText(A.TargetPackId, B.TargetPackId);
end;

procedure SortRemoteTargetEntries(var Entries: TRemoteTargetPackArray);
var
  I, J: Integer;
  Tmp: TRemoteTargetPackEntry;
begin
  for I := 0 to High(Entries) - 1 do
    for J := I + 1 to High(Entries) do
      if CompareRemoteTargetEntry(Entries[J], Entries[I]) < 0 then
      begin
        Tmp := Entries[I];
        Entries[I] := Entries[J];
        Entries[J] := Tmp;
      end;
end;

function ParseStringArrayField(Obj: TJSONObject; const Key: string): TStringArray;
var
  Node, Item: TJSONData;
  Arr: TJSONArray;
  I, Count: Integer;
  S: string;
begin
  Result := nil;
  if Obj = nil then
    Exit;
  Node := Obj.Find(Key);
  if (Node = nil) or (not (Node is TJSONArray)) then
    Exit;
  Arr := TJSONArray(Node);
  SetLength(Result, Arr.Count);
  Count := 0;
  for I := 0 to Arr.Count - 1 do
  begin
    Item := Arr.Items[I];
    if (Item <> nil) and (not Item.IsNull) then
    begin
      S := LowerCase(Trim(Item.AsString));
      if S <> '' then
      begin
        Result[Count] := S;
        Inc(Count);
      end;
    end;
  end;
  SetLength(Result, Count);
end;

function ParseSdkIndexJson(const AJsonText: string): TSdkIndex;
var
  Data, SdksNode, TargetsNode, CrossToolsNode, SysrootsNode, ItemNode: TJSONData;
  Root, ItemObj, FpcObj, GitObj, HostObj, TargetObj: TJSONObject;
  Arr: TJSONArray;
  I, Count: Integer;
begin
  Result := Default(TSdkIndex);
  try
    Data := GetJSON(StripUtf8Bom(AJsonText));
  except
    on E: Exception do
      raise ENikError.CreateFmt('Failed to parse index.json: %s', [E.Message]);
  end;

  try
    if not (Data is TJSONObject) then
      raise ENikError.Create('Invalid index.json format (expected JSON object).');

    Root := TJSONObject(Data);
    Result.SchemaVersion := GetJsonInt(Root, 'schemaVersion', 1);
    Result.ReleaseTag    := GetJsonStr(Root, 'releaseTag');
    Result.UpdatedAtUtc  := GetJsonStr(Root, 'updatedAtUtc');

    SdksNode := Root.Find('sdks');
    if (SdksNode = nil) or (not (SdksNode is TJSONArray)) then
      raise ENikError.Create('Invalid index.json format (missing "sdks" array).');

    Arr := TJSONArray(SdksNode);
    SetLength(Result.Sdks, Arr.Count);
    Count := 0;
    for I := 0 to Arr.Count - 1 do
    begin
      ItemNode := Arr.Items[I];
      if not (ItemNode is TJSONObject) then
        Continue;
      ItemObj := TJSONObject(ItemNode);
      FpcObj := GetJsonObj(ItemObj, 'fpc');
      GitObj := GetJsonObj(ItemObj, 'git');
      HostObj := GetJsonObj(ItemObj, 'host');

      Result.Sdks[Count].SdkId       := GetJsonStr(ItemObj, 'id');
      Result.Sdks[Count].FpcVersion  := GetJsonStr(FpcObj, 'version');
      Result.Sdks[Count].GitRepo     := GetJsonStr(GitObj, 'repo');
      Result.Sdks[Count].GitRef      := GetJsonStr(GitObj, 'ref');
      Result.Sdks[Count].GitCommit   := LowerCase(Trim(GetJsonStr(GitObj, 'commit')));
      Result.Sdks[Count].HostOs      := GetJsonStr(HostObj, 'os');
      Result.Sdks[Count].HostCpuArch     := GetJsonStr(HostObj, 'cpu');
      Result.Sdks[Count].HostTriplet := GetJsonStr(HostObj, 'triplet');
      Result.Sdks[Count].CrossCpus   := ParseStringArrayField(ItemObj, 'crossCpus');
      Result.Sdks[Count].BuiltAtUtc  := GetJsonStr(ItemObj, 'builtAtUtc');
      Result.Sdks[Count].FileName    := GetJsonStr(ItemObj, 'fileName');
      Result.Sdks[Count].SizeBytes   := GetJsonInt64(ItemObj, 'sizeBytes', 0);
      Result.Sdks[Count].Sha256      := LowerCase(Trim(GetJsonStr(ItemObj, 'sha256')));
      Result.Sdks[Count].DownloadUrl := GetJsonStr(ItemObj, 'downloadUrl');
      if Result.Sdks[Count].SdkId <> '' then
      begin
        // id and fileName become directory and file names below ~/.nikrun.
        if not IsSafePathSegment(Result.Sdks[Count].SdkId) then
          raise ENikError.CreateFmt('Invalid index.json: id ''%s'' is not a plain directory name.',
            [Result.Sdks[Count].SdkId]);
        if (Result.Sdks[Count].FileName <> '') and (not IsSafePathSegment(Result.Sdks[Count].FileName)) then
          raise ENikError.CreateFmt('Invalid index.json: fileName ''%s'' of SDK ''%s'' is not a plain file name.',
            [Result.Sdks[Count].FileName, Result.Sdks[Count].SdkId]);
        Inc(Count);
      end;
    end;
    SetLength(Result.Sdks, Count);
    SortRemoteEntries(Result.Sdks);

    TargetsNode := Root.Find('targets');
    if (TargetsNode <> nil) and (TargetsNode is TJSONArray) then
    begin
      Arr := TJSONArray(TargetsNode);
      SetLength(Result.Targets, Arr.Count);
      Count := 0;
      for I := 0 to Arr.Count - 1 do
      begin
        ItemNode := Arr.Items[I];
        if not (ItemNode is TJSONObject) then
          Continue;
        ItemObj := TJSONObject(ItemNode);
        FpcObj := GetJsonObj(ItemObj, 'fpc');
        GitObj := GetJsonObj(ItemObj, 'git');
        TargetObj := GetJsonObj(ItemObj, 'target');

        Result.Targets[Count].TargetPackId  := GetJsonStr(ItemObj, 'id');
        Result.Targets[Count].FpcVersion    := GetJsonStr(FpcObj, 'version');
        Result.Targets[Count].GitRepo       := GetJsonStr(GitObj, 'repo');
        Result.Targets[Count].GitRef        := GetJsonStr(GitObj, 'ref');
        Result.Targets[Count].GitCommit     := LowerCase(Trim(GetJsonStr(GitObj, 'commit')));
        Result.Targets[Count].TargetOs      := GetJsonStr(TargetObj, 'os');
        Result.Targets[Count].TargetCpuArch     := GetJsonStr(TargetObj, 'cpu');
        Result.Targets[Count].TargetTriplet := GetJsonStr(TargetObj, 'triplet');
        Result.Targets[Count].BuiltAtUtc    := GetJsonStr(ItemObj, 'builtAtUtc');
        Result.Targets[Count].FileName      := GetJsonStr(ItemObj, 'fileName');
        Result.Targets[Count].SizeBytes     := GetJsonInt64(ItemObj, 'sizeBytes', 0);
        Result.Targets[Count].Sha256        := LowerCase(Trim(GetJsonStr(ItemObj, 'sha256')));
        Result.Targets[Count].DownloadUrl   := GetJsonStr(ItemObj, 'downloadUrl');
        if Result.Targets[Count].TargetPackId <> '' then
        begin
          if not IsSafePathSegment(Result.Targets[Count].TargetPackId) then
            raise ENikError.CreateFmt('Invalid index.json: target id ''%s'' is not a plain directory name.',
              [Result.Targets[Count].TargetPackId]);
          if (Result.Targets[Count].FileName <> '') and (not IsSafePathSegment(Result.Targets[Count].FileName)) then
            raise ENikError.CreateFmt('Invalid index.json: fileName ''%s'' of target pack ''%s'' is not a plain file name.',
              [Result.Targets[Count].FileName, Result.Targets[Count].TargetPackId]);
          Inc(Count);
        end;
      end;
      SetLength(Result.Targets, Count);
      SortRemoteTargetEntries(Result.Targets);
    end;

    CrossToolsNode := Root.Find('crossTools');
    if (CrossToolsNode <> nil) and (CrossToolsNode is TJSONArray) then
    begin
      Arr := TJSONArray(CrossToolsNode);
      SetLength(Result.CrossTools, Arr.Count);
      Count := 0;
      for I := 0 to Arr.Count - 1 do
      begin
        ItemNode := Arr.Items[I];
        if not (ItemNode is TJSONObject) then
          Continue;
        ItemObj := TJSONObject(ItemNode);
        HostObj := GetJsonObj(ItemObj, 'host');

        Result.CrossTools[Count].ToolsId     := GetJsonStr(ItemObj, 'id');
        Result.CrossTools[Count].Version     := GetJsonStr(ItemObj, 'version');
        Result.CrossTools[Count].HostOs      := GetJsonStr(HostObj, 'os');
        Result.CrossTools[Count].HostCpuArch     := GetJsonStr(HostObj, 'cpu');
        Result.CrossTools[Count].HostTriplet := GetJsonStr(HostObj, 'triplet');
        Result.CrossTools[Count].TargetOs    := GetJsonStr(ItemObj, 'targetOs');
        Result.CrossTools[Count].Targets     := ParseStringArrayField(ItemObj, 'targets');
        Result.CrossTools[Count].BuiltAtUtc  := GetJsonStr(ItemObj, 'builtAtUtc');
        Result.CrossTools[Count].FileName    := GetJsonStr(ItemObj, 'fileName');
        Result.CrossTools[Count].SizeBytes   := GetJsonInt64(ItemObj, 'sizeBytes', 0);
        Result.CrossTools[Count].Sha256      := LowerCase(Trim(GetJsonStr(ItemObj, 'sha256')));
        Result.CrossTools[Count].DownloadUrl := GetJsonStr(ItemObj, 'downloadUrl');
        if Result.CrossTools[Count].ToolsId <> '' then
        begin
          if not IsSafePathSegment(Result.CrossTools[Count].ToolsId) then
            raise ENikError.CreateFmt('Invalid index.json: crossTools id ''%s'' is not a plain directory name.',
              [Result.CrossTools[Count].ToolsId]);
          if (Result.CrossTools[Count].FileName <> '') and
             (not IsSafePathSegment(Result.CrossTools[Count].FileName)) then
            raise ENikError.CreateFmt('Invalid index.json: fileName ''%s'' of cross-tools ''%s'' is not a plain file name.',
              [Result.CrossTools[Count].FileName, Result.CrossTools[Count].ToolsId]);
          Inc(Count);
        end;
      end;
      SetLength(Result.CrossTools, Count);
    end;

    SysrootsNode := Root.Find('sysroots');
    if (SysrootsNode <> nil) and (SysrootsNode is TJSONArray) then
    begin
      Arr := TJSONArray(SysrootsNode);
      SetLength(Result.Sysroots, Arr.Count);
      Count := 0;
      for I := 0 to Arr.Count - 1 do
      begin
        ItemNode := Arr.Items[I];
        if not (ItemNode is TJSONObject) then
          Continue;
        ItemObj := TJSONObject(ItemNode);
        TargetObj := GetJsonObj(ItemObj, 'target');

        Result.Sysroots[Count].SysrootId     := GetJsonStr(ItemObj, 'id');
        Result.Sysroots[Count].Baseline      := GetJsonStr(ItemObj, 'baseline');
        Result.Sysroots[Count].Distro        := GetJsonStr(ItemObj, 'distro');
        Result.Sysroots[Count].TargetOs      := GetJsonStr(TargetObj, 'os');
        Result.Sysroots[Count].TargetCpuArch     := GetJsonStr(TargetObj, 'cpu');
        Result.Sysroots[Count].TargetTriplet := GetJsonStr(TargetObj, 'triplet');
        Result.Sysroots[Count].DynamicLinker := GetJsonStr(ItemObj, 'dynamicLinker');
        Result.Sysroots[Count].BuiltAtUtc    := GetJsonStr(ItemObj, 'builtAtUtc');
        Result.Sysroots[Count].FileName      := GetJsonStr(ItemObj, 'fileName');
        Result.Sysroots[Count].SizeBytes     := GetJsonInt64(ItemObj, 'sizeBytes', 0);
        Result.Sysroots[Count].Sha256        := LowerCase(Trim(GetJsonStr(ItemObj, 'sha256')));
        Result.Sysroots[Count].DownloadUrl   := GetJsonStr(ItemObj, 'downloadUrl');
        if Result.Sysroots[Count].SysrootId <> '' then
        begin
          if not IsSafePathSegment(Result.Sysroots[Count].SysrootId) then
            raise ENikError.CreateFmt('Invalid index.json: sysroot id ''%s'' is not a plain directory name.',
              [Result.Sysroots[Count].SysrootId]);
          if (Result.Sysroots[Count].FileName <> '') and
             (not IsSafePathSegment(Result.Sysroots[Count].FileName)) then
            raise ENikError.CreateFmt('Invalid index.json: fileName ''%s'' of sysroot ''%s'' is not a plain file name.',
              [Result.Sysroots[Count].FileName, Result.Sysroots[Count].SysrootId]);
          Inc(Count);
        end;
      end;
      SetLength(Result.Sysroots, Count);
    end;
  finally
    Data.Free;
  end;
end;

procedure ValidateRemoteSdkEntryForInstall(const AEntry: TRemoteSdkEntry; ASkipVerify: Boolean);
begin
  if Trim(AEntry.DownloadUrl) = '' then
    raise ENikError.CreateFmt('SDK ''%s'' has no downloadUrl in the SDK index.', [AEntry.SdkId]);
  if not IsSafePathSegment(AEntry.FileName) then
    raise ENikError.CreateFmt('SDK ''%s'' has no valid fileName in the SDK index.', [AEntry.SdkId]);
  if (not ASkipVerify) and (Trim(AEntry.Sha256) = '') then
    raise ENikError.CreateFmt(
      'SDK ''%s'' has no sha256 in the SDK index; refusing to install an unverified archive ' +
      '(pass --skip-verify to install it anyway).', [AEntry.SdkId]);
end;

function CaptureCommandFirstLine(const AExe: string; const AArgs: array of string): string;
var
  Ran: TProcessOutput;
  Lines: TStringList;
begin
  Result := '';
  if (AExe = '') or (not FileExists(AExe)) then
    Exit;
  try
    Ran := ProcessRunner.Run(NewProcessRequest(AExe, AArgs));
  except
    // A probe that cannot be started finds nothing
    Exit;
  end;
  if Ran.ExitCode <> 0 then
    Exit;
  Lines := TStringList.Create;
  try
    Lines.Text := Ran.StdOut;
    if Lines.Count > 0 then
      Result := Trim(Lines[0]);
  finally
    Lines.Free;
  end;
end;

function BuildExtraPlatformFpcCfg(const AManifest: TSdkManifest): string;
var
  Lines: TStringList;
  HostPlat: TPlatform;
  Multiarch, MinMacOs, XcrunBin, MacSdk, GccBin, CrtBegin, GccLibDir, Candidate: string;
  LinuxCandidates: array[0..5] of string;
  I: Integer;
begin
  Result := '';
  HostPlat := SdkHostPlatform(AManifest);
  Lines := TStringList.Create;
  try
    if HostPlat.IsDarwin then
    begin
      MinMacOs := HostPlat.DefaultMacOsMinVersion;
      if MinMacOs = '' then
        MinMacOs := '10.15';
      Lines.Add(FpcFlagValue(ffMacOsMinVersion, MinMacOs));

      XcrunBin := FindExecutableInPath('xcrun');
      if XcrunBin <> '' then
      begin
        MacSdk := CaptureCommandFirstLine(XcrunBin, ['--show-sdk-path']);
        if MacSdk <> '' then
        begin
          Lines.Add(FpcFlagValue(ffSysroot, MacSdk));
          if DirectoryExists(MacSdk + '/usr/lib') then
            Lines.Add(FpcFlagValue(ffLibraryPath, MacSdk + '/usr/lib'));
        end;
      end;

      if DirectoryExists('/Library/Developer/CommandLineTools/usr/bin') then
        Lines.Add(FpcFlagValue(ffBinutilsPath, '/Library/Developer/CommandLineTools/usr/bin'));

      if Lines.Count > 0 then
        Result := LineEnding + '# macOS SDK sysroot, library stubs, and toolchain paths' +
                  LineEnding + TrimRight(Lines.Text);
    end
    else if HostPlat.IsLinux then
    begin
      Multiarch := HostPlat.LinuxGnuMultiarch;
      if Multiarch <> '' then
      begin
        LinuxCandidates[0] := '/lib/' + Multiarch;
        LinuxCandidates[1] := '/usr/lib/' + Multiarch;
      end
      else
      begin
        LinuxCandidates[0] := '';
        LinuxCandidates[1] := '';
      end;
      LinuxCandidates[2] := '/lib64';
      LinuxCandidates[3] := '/usr/lib64';
      LinuxCandidates[4] := '/lib';
      LinuxCandidates[5] := '/usr/lib';
      for I := Low(LinuxCandidates) to High(LinuxCandidates) do
      begin
        Candidate := LinuxCandidates[I];
        if (Candidate <> '') and DirectoryExists(Candidate) then
          Lines.Add(FpcFlagValue(ffLibraryPath, Candidate));
      end;

      GccBin := FindExecutableInPath('gcc');
      if GccBin <> '' then
      begin
        CrtBegin := CaptureCommandFirstLine(GccBin, ['-print-file-name=crtbegin.o']);
        if (CrtBegin <> '') and FileExists(CrtBegin) then
        begin
          GccLibDir := ExtractFileDir(CrtBegin);
          if GccLibDir <> '' then
            Lines.Add(FpcFlagValue(ffLibraryPath, NormalizeForwardSlashes(GccLibDir)));
        end;
      end;

      if HostPlat.CpuArch = caAarch64 then
      begin
        Lines.Add(FpcFlagValue(ffLinkerArg, '--defsym=__libc_csu_init=0'));
        Lines.Add(FpcFlagValue(ffLinkerArg, '--defsym=__libc_csu_fini=0'));
      end;

      if Lines.Count > 0 then
        Result := LineEnding + '# System C library search paths' +
                  LineEnding + TrimRight(Lines.Text);
    end;
  finally
    Lines.Free;
  end;
end;

procedure WriteFileIfChanged(const FilePath, Content: string);
begin
  if FileExists(FilePath) and (ReadFileTextUtf8(FilePath) = Content) then
    Exit;
  WriteFileTextUtf8(FilePath, Content);
end;

function GenerateFpcCfgForSdk(const ASdkPath: string; const AManifest: TSdkManifest): string;
var
  Paths: TSdkResolvedPaths;
  NormalizedBin, NormalizedUnits, ExtraCfg, UnixEtcDir: string;
  SL: TStringList;
  Major, Minor, Patch: Integer;
begin
  Paths := ResolveSdkPaths(ASdkPath, AManifest);
  NormalizedBin := NormalizeForwardSlashes(Paths.BinDir);
  NormalizedUnits := NormalizeForwardSlashes(Paths.UnitsDir);
  ExtraCfg := BuildExtraPlatformFpcCfg(AManifest);

  SL := TStringList.Create;
  try
    SL.Add('# ==============================================================================');
    SL.Add('# Nikrun Portable Free Pascal SDK Configuration (Auto-generated)');
    SL.Add(Format('# SDK: %s (FPC %s, %s)', [AManifest.SdkId, AManifest.FpcVersion, AManifest.HostTriplet]));
    SL.Add('# ==============================================================================');
    SL.Add('');
    SL.Add('# Default to Object Pascal mode with AnsiStrings unless overridden in source');
    SL.Add(FpcModeArg(fmObjFpc));
    SL.Add(FpcFlagOn(ffLongStrings));
    SL.Add(FpcFlagOn(ffCOperators));
    SL.Add(FpcFlagOn(ffInline));
    SL.Add('');
    SL.Add('# Enable DWARF debug info & line info when -dDEBUG is passed, strip in -dRELEASE');
    SL.Add('#IFDEF DEBUG');
    SL.Add(FpcFlagOn(ffDebugLineInfo));
    SL.Add(FpcFlagOn(ffDebugDwarf2));
    SL.Add(FpcFlagOn(ffCheckRange));
    SL.Add(FpcFlagOn(ffCheckIo));
    SL.Add(FpcFlagOn(ffCheckOverflow));
    SL.Add('#ENDIF');
    SL.Add('');
    SL.Add('#IFDEF RELEASE');
    SL.Add(FpcFlagValue(ffOptimization, '2'));
    SL.Add(FpcFlagOn(ffStripSymbols));
    SL.Add(FpcFlagOn(ffCreateSmartLink));
    SL.Add(FpcFlagOn(ffLinkSmart));
    SL.Add('#ENDIF');
    SL.Add('');
    SL.Add('# Unit search paths (RTL & Packages)');
    SL.Add(FpcFlagValue(ffUnitPath, NormalizedUnits));
    SL.Add(FpcFlagValue(ffUnitPath, NormalizedUnits + '/*'));
    SL.Add(FpcFlagValue(ffUnitPath, NormalizedUnits + '/rtl'));
    SL.Add('');
    SL.Add('# Binary & Binutils search path (ld, as, ar, windres)');
    SL.Add(FpcFlagValue(ffBinutilsPath, NormalizedBin));
    SL.Add('');
    SL.Add('# Library search path');
    SL.Add(FpcFlagValue(ffLibraryPath, NormalizedUnits) + ExtraCfg);
    if TryParseExactVersionParts(AManifest.FpcVersion, Major, Minor, Patch) and
       ((Major > 3) or ((Major = 3) and (Minor >= 3))) then
    begin
      SL.Add('');
      SL.Add('# Compile {$R x.rc} with fpcres: windres fails on the include path the compiler passes it');
      SL.Add(FpcFlagOn(ffFpcresResources));
    end;
    SL.Add('');
    SL.Add('# Display errors, warnings, and notes with full file paths for IDE Problem Matchers');
    SL.Add(FpcFlagOn(ffVerboseInfoWarnNote));
    SL.Add(FpcFlagOn(ffFullPaths));
    SL.Add(FpcFlagOff(ffLogo));

    // The paths are those of the SDK as it lies now: a moved NIKRUN_HOME or a copied SDK gets them anew.
    // Unchanged files are not written again, so builds running side by side do not write the same file.
    WriteFileIfChanged(Paths.FpcCfg, SL.Text);

    // Also <sdk>/etc/fpc.cfg (beside bin/), which a Unix fpc finds as ../etc/fpc.cfg on its own
    UnixEtcDir := JoinPath(ExtractFileDir(ExcludeTrailingPathDelimiter(Paths.BinDir)), 'etc');
    EnsureDirExists(UnixEtcDir);
    WriteFileIfChanged(JoinPath(UnixEtcDir, 'fpc.cfg'), SL.Text);

    Result := Paths.FpcCfg;
  finally
    SL.Free;
  end;
end;

end.
