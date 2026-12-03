unit nik.testkit;

{$mode objfpc}{$H+}

{ Helpers shared by the unit tests (not part of nik). }

interface

uses
  Pascaline.Cli.Command;

{ Path of a new, not yet existing directory in the system temp directory: Prefix plus a GUID, so that
  parallel test runs never share a directory. }
function UniqueTempDir(const Prefix: string): string;

{ file:// URL of a local directory or file, in the form nik.yaml accepts (file:///c:/... on Windows). }
function FileUrl(const Path: string): string;

{ Runs git in Dir with a fixed test identity and without signing; raises on a non-zero exit code.
  Returns stdout and stderr together. }
function RunGit(const Dir: string; const Args: array of string): string;

{ Installs a fake Free Pascal SDK (FpcVersion, host target, a dummy compiler binary and fpc.cfg) below
  Home/sdks/fake-sdk, for code that resolves an SDK but runs no compiler. }
procedure WriteFakeSdk(const Home, FpcVersion: string);
{ Like WriteFakeSdk for one build: Home/sdks/SdkId with GitCommit and BuiltAtUtc in sdk-manifest.json. }
procedure WriteFakeSdkBuild(const Home, SdkId, FpcVersion, GitCommit, BuiltAtUtc: string);

{ Parses Args (without the program name) against the commands below Root. The caller frees the result. }
function ParseArgs(Root: TCommand; const Args: array of string): TParseResult;

{ A context for calling a command handler directly: output goes to a buffer, plain theme, 80 columns.
  The caller frees it, and Parsed after it. }
function NewTestContext(Parsed: TParseResult): TCommandContext;

implementation

uses
  SysUtils, Classes, Process, Pascaline.Text, Pascaline.Core.Render, Pascaline.Style.Theme,
  Pascaline.Cli.Parser, Pascaline.Cli.App, nik.paths, nik.fs, nik.platform;

function UniqueTempDir(const Prefix: string): string;
var
  Guid: TGUID;
  Text: string;
begin
  if CreateGUID(Guid) <> 0 then
    raise Exception.Create('CreateGUID failed');
  Text := LowerCase(GUIDToString(Guid));
  // '{xxxxxxxx-...}' without the braces
  Text := Copy(Text, 2, Length(Text) - 2);
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) + Prefix + '-' + Text;
end;

function FileUrl(const Path: string): string;
var
  Norm: string;
begin
  Norm := StringReplace(ExpandFileName(Path), '\', '/', [rfReplaceAll]);
  if (Length(Norm) >= 2) and (Norm[2] = ':') then
    Result := 'file:///' + LowerCase(Norm[1]) + Copy(Norm, 2, MaxInt)
  else
    Result := 'file://' + Norm;
end;

function RunGit(const Dir: string; const Args: array of string): string;
var
  Proc: TProcess;
  Output: TStringStream;
  Buf: array[0..4095] of Byte;
  N, I: Integer;
begin
  Proc := TProcess.Create(nil);
  Output := TStringStream.Create('');
  try
    Proc.Executable := FindExecutableInPath('git');
    Proc.Parameters.Add('-C');
    Proc.Parameters.Add(Dir);
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('user.name=NikTest');
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('user.email=test@nikrun.dev');
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('commit.gpgsign=false');
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('tag.gpgSign=false');
    for I := Low(Args) to High(Args) do
      Proc.Parameters.Add(Args[I]);
    Proc.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    Proc.Execute;
    repeat
      N := Proc.Output.Read(Buf[0], SizeOf(Buf));
      if N > 0 then
        Output.WriteBuffer(Buf[0], N);
    until (N <= 0) and (not Proc.Running);
    Proc.WaitOnExit;
    Result := Output.DataString;
    if Proc.ExitStatus <> 0 then
      raise Exception.CreateFmt('git %s failed in %s: %s', [Args[0], Dir, Result]);
  finally
    Output.Free;
    Proc.Free;
  end;
end;

procedure WriteFakeSdk(const Home, FpcVersion: string);
begin
  WriteFakeSdkBuild(Home, 'fake-sdk', FpcVersion, '', '');
end;

procedure WriteFakeSdkBuild(const Home, SdkId, FpcVersion, GitCommit, BuiltAtUtc: string);
var
  SdkDir, PpcRel: string;
begin
  SdkDir := JoinPath(JoinPath(Home, 'sdks'), SdkId);
  {$IFDEF WINDOWS}
  PpcRel := 'bin/ppcfake.exe';
  {$ELSE}
  PpcRel := 'bin/ppcfake';
  {$ENDIF}
  EnsureDirExists(JoinPath(SdkDir, 'bin'));
  WriteFileTextUtf8(JoinPath(SdkDir, 'sdk-manifest.json'),
    '{"schemaVersion":1,"sdkId":"' + SdkId + '","fpcVersion":"' + FpcVersion + '",' +
    '"gitCommit":"' + GitCommit + '","builtAtUtc":"' + BuiltAtUtc + '",' +
    '"targetOs":"' + GetHostOs + '","targetCpu":"' + GetHostCpu + '",' +
    '"targetTriplet":"' + GetHostCpu + '-' + GetHostOs + '",' +
    '"paths":{"binDir":"bin","fpcBinary":"' + PpcRel + '","ppcBinary":"' + PpcRel + '"}}');
  WriteFileTextUtf8(JoinPath(SdkDir, NormalizeNativeSeparators(PpcRel)), 'not a compiler');
  WriteFileTextUtf8(JoinPath(JoinPath(SdkDir, 'bin'), 'fpc.cfg'), '# fake' + LineEnding);
end;

function ParseArgs(Root: TCommand; const Args: array of string): TParseResult;
var
  Lines: TTextLines;
  I: Integer;
begin
  Lines := nil;
  SetLength(Lines, Length(Args));
  for I := 0 to High(Args) do
    Lines[I] := Args[I];
  Result := ParseCommandLine(Root, Lines);
end;

function NewTestContext(Parsed: TParseResult): TCommandContext;
var
  Options: TRenderOptions;
begin
  Options := Default(TRenderOptions);
  Options.Width := 80;
  Result := TCommandContext.Create(Parsed, TBufferSink.Create, PlainTheme, Options);
end;

end.
