unit nik.gen;

{$mode objfpc}{$H+}

{ Writes the files nik generates for a program/library build into the project build cache: the unit
  'nikmanifest' (always) and, for Windows targets with a 'windows' section, the compiled Windows resource
  windows.res that the unit links (see internal-notes/specs/nik-yaml.md, sections 5 and 6). }

interface

uses
  SysUtils, nik.types, nik.sdk.manifest, nik.manifest.types;

type
  { Compiles the .rc/.res inputs into AOutputRes; the default runs the SDK's fpcres. Tests inject a stub. }
  TWinResCompileProc = procedure(const AFpcres, AWorkDir: string; const AInputs: TStringArray;
    const AOutputRes: string);

  TGeneratedFiles = record
    Generated: Boolean;      // False for packages (nothing is generated)
    Dir: string;             // directory to add to the unit search path
    HasResource: Boolean;    // windows.res was produced and nikmanifest links it
    // The unit text or the resource changed: the compiled nikmanifest.ppu/.o must be rebuilt (FPC compares
    // source and .ppu times with 2 s resolution and does not track {$R} files).
    UnitChanged: Boolean;
    Warnings: TStringArray;
  end;

function GenerateProjectFiles(const AManifest: TResolvedManifest; const ASdk: TInstalledSdk;
  const AGenDir: string; ACompile: TWinResCompileProc = nil): TGeneratedFiles; overload;
function GenerateProjectFiles(const Manifest: TResolvedManifest; const HostSdk: TInstalledSdk;
  const TargetOs, TargetTriplet, GenDir: string;
  Compile: TWinResCompileProc = nil): TGeneratedFiles; overload;

// Only the unit nikmanifest, never the Windows resource (for tools that parse the project but do not link it,
// such as nik lsp). The unit then has no {$R} line.
function GenerateNikManifestUnit(const AManifest: TResolvedManifest; const ASdk: TInstalledSdk;
  const AGenDir: string): TGeneratedFiles; overload;
function GenerateNikManifestUnit(const Manifest: TResolvedManifest; const HostSdk: TInstalledSdk;
  const TargetOs, TargetTriplet, GenDir: string): TGeneratedFiles; overload;

{ Puts a copy of windows.res next to the compiled units. A nikmanifest.ppu that is reused from the unit
  cache makes the compiler look for the bare resource file name beside the .ppu, not beside the generated
  source; without the copy the second build of an unchanged project fails with "Can't open file ...windows.res". }
procedure CopyResourceToUnitCache(const AGenDir, AUnitOutputDir: string);

{ True for the Windows targets whose programs can carry an application manifest (win32, win64). }
function IsWindowsTargetOs(const TargetOs: string): Boolean;

{ Resource with only the default application manifest (requestedExecutionLevel asInvoker) for a program that
  nik generates itself: writes <BaseName>.manifest and <BaseName>.rc into Dir and compiles <BaseName>.res
  there. Unchanged inputs are not compiled again; returns True when the resource was (re)compiled. }
function GenerateManifestResource(const Sdk: TInstalledSdk; const Dir, BaseName: string;
  Compile: TWinResCompileProc = nil): Boolean;

{ Deletes the compiled nikmanifest unit (.ppu/.o) from the unit output directory so the compiler
  rebuilds it; used when TGeneratedFiles.UnitChanged is set. }
procedure DiscardCompiledNikManifest(const AUnitOutputDir: string);

implementation

uses
  Classes, nik.fs, nik.paths, nik.compiler, nik.gen.manifest, nik.gen.winres, nik.manifest.kind;

const
  WINDOWS_RC_FILE = 'windows.rc';
  // The fpcres inputs of the last compile of windows.res, one per line
  WINDOWS_INPUTS_FILE = 'windows.inputs';

procedure AppendStr(var AList: TStringArray; const AValue: string);
var
  N: Integer;
begin
  N := Length(AList);
  SetLength(AList, N + 1);
  AList[N] := AValue;
end;

function JoinStrings(const AList: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(AList) do
    Result := Result + AList[I] + LineEnding;
end;

procedure DiscardCompiledNikManifest(const AUnitOutputDir: string);
begin
  DeleteFile(JoinPath(AUnitOutputDir, NIKMANIFEST_UNIT_NAME + '.ppu'));
  DeleteFile(JoinPath(AUnitOutputDir, NIKMANIFEST_UNIT_NAME + '.o'));
end;

{ Returns True when the file was (re)written. }
function WriteTextIfChanged(const APath, AContent: string): Boolean;
begin
  Result := not (FileExists(APath) and (ReadFileTextUtf8(APath) = AContent));
  if Result then
    WriteFileTextUtf8(APath, AContent);
end;

function SameFileContent(const APathA, APathB: string): Boolean;
var
  A, B: TFileStream;
  BufA, BufB: array[0..8191] of Byte;
  ReadA, ReadB: LongInt;
begin
  Result := False;
  if (not FileExists(APathA)) or (not FileExists(APathB)) then
    Exit;
  A := TFileStream.Create(APathA, fmOpenRead or fmShareDenyNone);
  try
    B := TFileStream.Create(APathB, fmOpenRead or fmShareDenyNone);
    try
      if A.Size <> B.Size then
        Exit;
      repeat
        ReadA := A.Read(BufA, SizeOf(BufA));
        ReadB := B.Read(BufB, SizeOf(BufB));
        if (ReadA <> ReadB) or ((ReadA > 0) and (not CompareMem(@BufA, @BufB, ReadA))) then
          Exit;
      until ReadA <= 0;
      Result := True;
    finally
      B.Free;
    end;
  finally
    A.Free;
  end;
end;

{ Returns True when the destination was (re)written. }
function CopyFileIfChanged(const ASource, ADest: string): Boolean;
var
  Src, Dst: TFileStream;
begin
  Result := not SameFileContent(ASource, ADest);
  if not Result then
    Exit;
  Src := TFileStream.Create(ASource, fmOpenRead or fmShareDenyNone);
  try
    Dst := TFileStream.Create(ADest, fmCreate);
    try
      Dst.CopyFrom(Src, 0);
    finally
      Dst.Free;
    end;
  finally
    Src.Free;
  end;
end;

function NewestFileAge(const APaths: TStringArray): LongInt;
var
  I: Integer;
  Age: LongInt;
begin
  Result := 0;
  for I := 0 to High(APaths) do
  begin
    Age := FileAge(APaths[I]);
    if Age > Result then
      Result := Age;
  end;
end;

{ Adds the existing files an extra .rc script names (ICON "app.ico", RCDATA data.bin, #include "ids.h"),
  relative to the script's directory, so that a change to one of them recompiles the resource. }
procedure AppendRcReferencedFiles(const ARcPath: string; var AFiles: TStringArray);
var
  Text, Token, Candidate: string;
  I, Len: Integer;
begin
  Text := ReadFileTextUtf8(ARcPath);
  Len := Length(Text);
  I := 1;
  while I <= Len do
  begin
    if Text[I] = '"' then
    begin
      Token := '';
      Inc(I);
      while (I <= Len) and (Text[I] <> '"') do
      begin
        // "\\" in a quoted file name stands for one backslash
        if (Text[I] = '\') and (I < Len) and (Text[I + 1] = '\') then
          Inc(I);
        Token := Token + Text[I];
        Inc(I);
      end;
      Inc(I);
    end
    else if Text[I] in [#0..' ', ',', '{', '}', '(', ')', '<', '>'] then
    begin
      Inc(I);
      Continue;
    end
    else
    begin
      Token := '';
      while (I <= Len) and not (Text[I] in [#0..' ', ',', '{', '}', '(', ')', '<', '>', '"']) do
      begin
        Token := Token + Text[I];
        Inc(I);
      end;
    end;
    if Pos('.', Token) = 0 then
      Continue;
    Candidate := ResolveRelativePath(ExtractFileDir(ARcPath), Token);
    if FileExists(Candidate) and not DirectoryExists(Candidate) then
      AppendStr(AFiles, Candidate);
  end;
end;

procedure RunFpcres(const AFpcres, AWorkDir: string; const AInputs: TStringArray;
  const AOutputRes: string);
var
  Args: TStringArray;
  I, Code: Integer;
  Output: string;
  DurationMs: Int64;
begin
  Args := nil;
  for I := 0 to High(AInputs) do
    AppendStr(Args, AInputs[I]);
  AppendStr(Args, '-o');
  AppendStr(Args, AOutputRes);
  AppendStr(Args, '-of');
  AppendStr(Args, 'res');
  Code := ExecuteCompilerProcess(AFpcres, ExtractFileDir(AFpcres), AWorkDir, Args, Output, DurationMs);
  if (Code <> 0) or (not FileExists(JoinPath(AWorkDir, AOutputRes))) then
    raise ENikError.CreateFmt('fpcres failed to compile the Windows resource (exit %d):%s%s',
      [Code, LineEnding, Trim(Output)]);
end;

function FpcresPath(const ASdk: TInstalledSdk): string;
begin
  Result := JoinPath(ResolveSdkPaths(ASdk).BinDir,
    {$IFDEF WINDOWS}'fpcres.exe'{$ELSE}'fpcres'{$ENDIF});
  if not FileExists(Result) then
    raise ENikError.CreateFmt('SDK ''%s'' does not contain fpcres (%s), which is needed to build the ''windows'' resource.',
      [ASdk.Manifest.SdkId, Result]);
end;

{ Returns True when windows.res was (re)compiled. }
function BuildWindowsResource(const AManifest: TResolvedManifest; const ASdk: TInstalledSdk;
  const AGenDir, AVersionText: string; ACompile: TWinResCompileProc): Boolean;
var
  Win: TResolvedWindows;
  IconSrc, ManifestSrc, IconDst, ManifestDst, RcPath, ResPath, Extra: string;
  HasIcon, HasManifest, Rewritten: Boolean;
  Inputs, Dependencies: TStringArray;
  I: Integer;
begin
  Result := False;
  Rewritten := False;
  Win := AManifest.Windows;
  Inputs := nil;
  Dependencies := nil;
  RcPath := JoinPath(AGenDir, WINDOWS_RC_FILE);
  ResPath := JoinPath(AGenDir, NIKMANIFEST_RESOURCE_FILE);

  HasIcon := Trim(Win.Icon) <> '';
  if HasIcon then
  begin
    IconSrc := ResolveRelativePath(AManifest.ProjectDir, Win.Icon);
    if not FileExists(IconSrc) then
      raise ENikError.CreateFmt('%s: windows.icon file not found: %s', [AManifest.ManifestPath, IconSrc]);
    IconDst := JoinPath(AGenDir, WINRES_ICON_FILE);
    if CopyFileIfChanged(IconSrc, IconDst) then
      Rewritten := True;
    AppendStr(Dependencies, IconDst);
  end;

  // Without an own manifest a program gets the default one, unless an extra resource may bring its own
  // (a second RT_MANIFEST with the same id would collide); DLLs are never treated as installers.
  HasManifest := Win.HasManifest or ((AManifest.Kind = mkProgram) and (Length(Win.Resources) = 0));
  if HasManifest then
  begin
    ManifestDst := JoinPath(AGenDir, WINRES_MANIFEST_FILE);
    if not Win.HasManifest then
    begin
      if WriteTextIfChanged(ManifestDst, BuildDefaultWindowsManifestXml) then
        Rewritten := True;
    end
    else if Trim(Win.ManifestFile) <> '' then
    begin
      ManifestSrc := ResolveRelativePath(AManifest.ProjectDir, Win.ManifestFile);
      if not FileExists(ManifestSrc) then
        raise ENikError.CreateFmt('%s: windows.manifest.file not found: %s',
          [AManifest.ManifestPath, ManifestSrc]);
      if CopyFileIfChanged(ManifestSrc, ManifestDst) then
        Rewritten := True;
    end
    else if WriteTextIfChanged(ManifestDst, BuildWindowsManifestXml(Win)) then
      Rewritten := True;
    AppendStr(Dependencies, ManifestDst);
  end;

  if WriteTextIfChanged(RcPath, BuildWindowsRcSource(AManifest, AVersionText, HasIcon, HasManifest)) then
    Rewritten := True;
  AppendStr(Dependencies, RcPath);
  AppendStr(Inputs, WINDOWS_RC_FILE);

  for I := 0 to High(Win.Resources) do
  begin
    Extra := ResolveRelativePath(AManifest.ProjectDir, Win.Resources[I]);
    if not FileExists(Extra) then
      raise ENikError.CreateFmt('%s: windows.resources file not found: %s', [AManifest.ManifestPath, Extra]);
    AppendStr(Inputs, Extra);
    AppendStr(Dependencies, Extra);
    if SameText(ExtractFileExt(Extra), '.rc') then
      AppendRcReferencedFiles(Extra, Dependencies);
  end;

  // Another list of extra resources (possibly older files) must recompile the resource, too
  if WriteTextIfChanged(JoinPath(AGenDir, WINDOWS_INPUTS_FILE), JoinStrings(Inputs)) then
    Rewritten := True;

  // Recompile when nik rewrote one of its own inputs (file times only have second resolution) or when an
  // extra resource file, or a file it names, is newer than the existing resource; otherwise keep
  // incremental builds cheap.
  if (not Rewritten) and FileExists(ResPath) and (FileAge(ResPath) >= NewestFileAge(Dependencies)) then
    Exit;

  try
    if Assigned(ACompile) then
      ACompile(FpcresPath(ASdk), AGenDir, Inputs, NIKMANIFEST_RESOURCE_FILE)
    else
      RunFpcres(FpcresPath(ASdk), AGenDir, Inputs, NIKMANIFEST_RESOURCE_FILE);
  except
    // The inputs are already recorded: without this the next build would keep the outdated resource
    DeleteFile(ResPath);
    raise;
  end;
  Result := True;
end;

function IsWindowsTargetOs(const TargetOs: string): Boolean;
begin
  Result := SameText(TargetOs, 'win64') or SameText(TargetOs, 'win32');
end;

function GenerateManifestResource(const Sdk: TInstalledSdk; const Dir, BaseName: string;
  Compile: TWinResCompileProc): Boolean;
var
  ManifestName, RcName, ResName: string;
  Rewritten: Boolean;
  Inputs: TStringArray;
begin
  ManifestName := BaseName + '.manifest';
  RcName := BaseName + '.rc';
  ResName := BaseName + '.res';
  EnsureDirExists(Dir);
  Rewritten := WriteTextIfChanged(JoinPath(Dir, ManifestName), BuildDefaultWindowsManifestXml);
  // 1 = CREATEPROCESS_MANIFEST_RESOURCE_ID, 24 = RT_MANIFEST
  if WriteTextIfChanged(JoinPath(Dir, RcName), Format('1 24 "%s"', [ManifestName]) + LineEnding) then
    Rewritten := True;
  Result := Rewritten or (not FileExists(JoinPath(Dir, ResName)));
  if not Result then
    Exit;
  Inputs := nil;
  AppendStr(Inputs, RcName);
  if Assigned(Compile) then
    Compile(FpcresPath(Sdk), Dir, Inputs, ResName)
  else
    RunFpcres(FpcresPath(Sdk), Dir, Inputs, ResName);
end;

{ True when a uses clause of Text names the unit UnitName. Comments, compiler directives and string
  literals are skipped, so a mention there does not count. }
function SourceUsesUnit(const Text, UnitName: string): Boolean;
var
  I, N, Start: Integer;
  InUses: Boolean;
  Word: string;
begin
  Result := False;
  InUses := False;
  N := Length(Text);
  I := 1;
  while I <= N do
  begin
    if Text[I] = '{' then
    begin
      while (I <= N) and (Text[I] <> '}') do
        Inc(I);
      Inc(I);
    end
    else if (Text[I] = '(') and (I < N) and (Text[I + 1] = '*') then
    begin
      Inc(I, 2);
      while (I < N) and not ((Text[I] = '*') and (Text[I + 1] = ')')) do
        Inc(I);
      Inc(I, 2);
    end
    else if (Text[I] = '/') and (I < N) and (Text[I + 1] = '/') then
    begin
      while (I <= N) and not (Text[I] in [#10, #13]) do
        Inc(I);
    end
    else if Text[I] = '''' then
    begin
      Inc(I);
      while (I <= N) and (Text[I] <> '''') do
        Inc(I);
      Inc(I);
    end
    else if Text[I] = ';' then
    begin
      InUses := False;
      Inc(I);
    end
    else if Text[I] in ['A'..'Z', 'a'..'z', '_'] then
    begin
      Start := I;
      while (I <= N) and (Text[I] in ['A'..'Z', 'a'..'z', '0'..'9', '_', '.']) do
        Inc(I);
      Word := Copy(Text, Start, I - Start);
      if SameText(Word, 'uses') then
        InUses := True
      else if InUses and SameText(Word, UnitName) then
        Exit(True);
    end
    else
      Inc(I);
  end;
end;

function SourceUsesNikManifest(const Path: string): Boolean;
begin
  Result := FileExists(Path) and SourceUsesUnit(ReadFileTextUtf8(Path), NIKMANIFEST_UNIT_NAME);
end;

function ProjectUsesNikManifest(const AManifest: TResolvedManifest): Boolean;
const
  SourcePatterns: array[0..3] of string = ('*.pas', '*.pp', '*.inc', '*.lpr');
var
  I, P: Integer;
  Dir, EntryPath: string;
  SR: TSearchRec;
  Dirs: TStringArray;
begin
  Result := False;
  EntryPath := ResolveRelativePath(AManifest.ProjectDir, AManifest.Entry);
  if SourceUsesNikManifest(EntryPath) then
    Exit(True);

  Dirs := nil;
  AppendStr(Dirs, ExtractFileDir(EntryPath));
  for I := 0 to High(AManifest.UnitPaths) do
    AppendStr(Dirs, ResolveRelativePath(AManifest.ProjectDir, AManifest.UnitPaths[I]));

  for I := 0 to High(Dirs) do
  begin
    Dir := Dirs[I];
    if (Dir = '') or (not DirectoryExists(Dir)) then
      Continue;
    for P := 0 to High(SourcePatterns) do
      if FindFirst(JoinPath(Dir, SourcePatterns[P]), faAnyFile and (not faDirectory), SR) = 0 then
      try
        repeat
          if SourceUsesNikManifest(JoinPath(Dir, SR.Name)) then
            Exit(True);
        until FindNext(SR) <> 0;
      finally
        FindClose(SR);
      end;
  end;
end;

function GenerateCore(const AManifest: TResolvedManifest; const HostSdk: TInstalledSdk;
  const TargetOs, TargetTriplet, AGenDir: string; ABuildResource: Boolean;
  ACompile: TWinResCompileProc): TGeneratedFiles;
var
  VersionText, VersionWarning: string;
begin
  Result := Default(TGeneratedFiles);
  Result.Dir := AGenDir;
  if not ArtifactKindOf(AManifest.Kind).ProducesBinary then
    Exit;

  Result.Generated := True;
  EnsureDirExists(AGenDir);

  VersionText := Trim(AManifest.ProjectVersion);
  if VersionText = '' then
    VersionText := '0.1.0';

  Result.HasResource := ABuildResource and AManifest.Windows.Present
    and IsWindowsTargetOs(TargetOs) and (not AManifest.ForTest);

  if Result.HasResource then
  begin
    if BuildWindowsResource(AManifest, HostSdk, AGenDir, VersionText, ACompile) then
      Result.UnitChanged := True;
    VersionWarning := WindowsVersionWarning(AManifest.Windows, VersionText);
    if VersionWarning <> '' then
      AppendStr(Result.Warnings, VersionWarning);
    if (Trim(AManifest.Entry) <> '') and (not ProjectUsesNikManifest(AManifest)) then
      AppendStr(Result.Warnings, Format(
        'windows section is set, but no source of this project uses the unit ''%s'': the Windows resource is only linked when a unit named %s is used (add ''uses %s;'' to the program).',
        [NIKMANIFEST_UNIT_NAME, NIKMANIFEST_UNIT_NAME, NIKMANIFEST_UNIT_NAME]));
  end;

  if WriteTextIfChanged(JoinPath(AGenDir, NIKMANIFEST_UNIT_FILE),
       BuildNikManifestUnitSource(AManifest, VersionText, TargetTriplet,
         HostSdk.Manifest.FpcVersion, Result.HasResource)) then
    Result.UnitChanged := True;
end;

function GenerateProjectFiles(const AManifest: TResolvedManifest; const ASdk: TInstalledSdk;
  const AGenDir: string; ACompile: TWinResCompileProc): TGeneratedFiles;
begin
  Result := GenerateCore(AManifest, ASdk, ASdk.Manifest.HostOs, ASdk.Manifest.HostTriplet,
    AGenDir, True, ACompile);
end;

function GenerateProjectFiles(const Manifest: TResolvedManifest; const HostSdk: TInstalledSdk;
  const TargetOs, TargetTriplet, GenDir: string; Compile: TWinResCompileProc): TGeneratedFiles;
begin
  Result := GenerateCore(Manifest, HostSdk, TargetOs, TargetTriplet, GenDir, True, Compile);
end;

procedure CopyResourceToUnitCache(const AGenDir, AUnitOutputDir: string);
var
  Source: string;
begin
  Source := JoinPath(AGenDir, NIKMANIFEST_RESOURCE_FILE);
  if not FileExists(Source) then
    Exit;
  EnsureDirExists(AUnitOutputDir);
  CopyFileIfChanged(Source, JoinPath(AUnitOutputDir, NIKMANIFEST_RESOURCE_FILE));
end;

function GenerateNikManifestUnit(const AManifest: TResolvedManifest; const ASdk: TInstalledSdk;
  const AGenDir: string): TGeneratedFiles;
begin
  Result := GenerateCore(AManifest, ASdk, ASdk.Manifest.HostOs, ASdk.Manifest.HostTriplet,
    AGenDir, False, nil);
end;

function GenerateNikManifestUnit(const Manifest: TResolvedManifest; const HostSdk: TInstalledSdk;
  const TargetOs, TargetTriplet, GenDir: string): TGeneratedFiles;
begin
  Result := GenerateCore(Manifest, HostSdk, TargetOs, TargetTriplet, GenDir, False, nil);
end;

end.
