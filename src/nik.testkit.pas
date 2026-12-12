unit nik.testkit;

{$mode objfpc}{$H+}

{ Helpers shared by the unit tests (not part of nik). }

interface

uses
  SysUtils, fpjson, Pascaline.Cli.Command, nik.types, nik.process.runner, nik.http;

{ Path of a new, not yet existing directory in the system temp directory: Prefix plus a GUID, so that
  parallel test runs never share a directory. }
function UniqueTempDir(const Prefix: string): string;

{ Id of a child process that has already ended, as a work folder of an aborted nik names it. }
function EndedProcessId: SizeUInt;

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

{ Parses Args against the commands below Root (raises when they do not parse) and calls the handler of the
  parsed command with a test context. Output is what the command wrote to the context. }
function RunCommandArgs(Root: TCommand; const Args: array of string; out Output: string): Integer;

{ RunCommandArgs for a command that writes one JSON object; raises when the output is not one. The caller
  frees the result. }
function RunCommandJson(Root: TCommand; const Args: array of string; out ExitCode: Integer): TJSONObject;

type
  { A process runner that starts nothing. It keeps every request in Requests and answers with the next output
    of QueueOutput: exit code 0 and no output once the queue is empty. FindProgram knows the programs of
    AddProgram, at FAKE_BIN_DIR/<name>. }
  TFakeProcessRunner = class(TProcessRunner)
  private
    FPrograms: TStringArray;
    FOutputs: array of TProcessOutput;
    FNextOutput: Integer;
  public
    Requests: array of TProcessRequest;
    procedure AddProgram(const Name: string);
    procedure QueueOutput(ExitCode: Integer; const StdOut, StdErr: string);
    function FindProgram(const Name: string): string; override;
    function Run(const Request: TProcessRequest): TProcessOutput; override;
  end;

  { An HTTP client that fetches nothing. A URL of AddBody answers with its body; any other URL raises
    ENikError, and DownloadFile writes a partial file before it does. Urls lists every requested URL. }
  TFakeHttpClient = class(THttpClient)
  private
    FBodyUrls: TStringArray;
    FBodies: TStringArray;
    function BodyOf(const Url: string): string;
  public
    Urls: TStringArray;
    procedure AddBody(const Url, Body: string);
    function GetText(const Url: string): string; override;
    procedure DownloadFile(const Url, DestPath: string; Progress: TDownloadProgressProc;
      ExpectedSize: Int64); override;
  end;

const
  FAKE_BIN_DIR = '/fake/bin';

implementation

uses
  Classes, Process, Pascaline.Text, Pascaline.Core.Render, Pascaline.Style.Theme,
  jsonparser, Pascaline.Cli.Parser, Pascaline.Cli.App, nik.paths, nik.fs, nik.platform, nik.sdk.manifest;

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

function EndedProcessId: SizeUInt;
var
  Proc: TProcess;
begin
  Proc := TProcess.Create(nil);
  try
    {$IFDEF WINDOWS}
    Proc.Executable := GetEnvironmentVariable('ComSpec');
    Proc.Parameters.Add('/c');
    {$ELSE}
    Proc.Executable := '/bin/sh';
    Proc.Parameters.Add('-c');
    {$ENDIF}
    Proc.Parameters.Add('exit 0');
    Proc.Options := [poNoConsole, poWaitOnExit];
    Proc.Execute;
    Result := Proc.ProcessID;
  finally
    Proc.Free;
  end;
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
  Manifest: TSdkManifest;
begin
  SdkDir := JoinPath(JoinPath(Home, 'sdks'), SdkId);
  {$IFDEF WINDOWS}
  PpcRel := 'bin/ppcfake.exe';
  {$ELSE}
  PpcRel := 'bin/ppcfake';
  {$ENDIF}
  EnsureDirExists(JoinPath(SdkDir, 'bin'));
  Manifest := Default(TSdkManifest);
  Manifest.SchemaVersion := SDK_MANIFEST_SCHEMA_VERSION;
  Manifest.SdkId := SdkId;
  Manifest.FpcVersion := FpcVersion;
  Manifest.GitCommit := GitCommit;
  Manifest.BuiltAtUtc := BuiltAtUtc;
  Manifest.HostOs := GetHostOs;
  Manifest.HostCpu := GetHostCpu;
  Manifest.HostTriplet := GetHostCpu + '-' + GetHostOs;
  Manifest.Paths.BinDir := 'bin';
  Manifest.Paths.FpcBinary := PpcRel;
  Manifest.Paths.PpcBinary := PpcRel;
  Manifest.Paths.UnitsDir := 'units/' + GetHostCpu + '-' + GetHostOs;
  Manifest.Paths.RtlSourceDir := 'source/rtl';
  Manifest.Paths.PackagesSourceDir := 'source/packages';
  WriteSdkManifest(SdkDir, Manifest);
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


function RunCommandArgs(Root: TCommand; const Args: array of string; out Output: string): Integer;
var
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Context: TCommandContext;
  Options: TRenderOptions;
begin
  Output := '';
  Parsed := ParseArgs(Root, Args);
  try
    if Parsed.Error <> peNone then
      raise Exception.Create('does not parse: ' + Parsed.ErrorMessage);
    Sink := TBufferSink.Create;
    SinkRef := Sink;
    Options := Default(TRenderOptions);
    Options.Width := 80;
    Context := TCommandContext.Create(Parsed, SinkRef, PlainTheme, Options);
    try
      Result := Parsed.Command.Handler(Context);
      Output := Sink.Output;
    finally
      Context.Free;
    end;
  finally
    Parsed.Free;
  end;
end;


function RunCommandJson(Root: TCommand; const Args: array of string; out ExitCode: Integer): TJSONObject;
var
  Output: string;
  Data: TJSONData;
begin
  ExitCode := RunCommandArgs(Root, Args, Output);
  Data := GetJSON(Output);
  if not (Data is TJSONObject) then
  begin
    Data.Free;
    raise Exception.Create('not one JSON object: ' + Output);
  end;
  Result := TJSONObject(Data);
end;

procedure AppendText(var List: TStringArray; const Text: string);
var
  N: Integer;
begin
  N := Length(List);
  SetLength(List, N + 1);
  List[N] := Text;
end;

{ TFakeProcessRunner }

procedure TFakeProcessRunner.AddProgram(const Name: string);
begin
  AppendText(FPrograms, Name);
end;

procedure TFakeProcessRunner.QueueOutput(ExitCode: Integer; const StdOut, StdErr: string);
var
  N: Integer;
begin
  N := Length(FOutputs);
  SetLength(FOutputs, N + 1);
  FOutputs[N].ExitCode := ExitCode;
  FOutputs[N].StdOut := StdOut;
  FOutputs[N].StdErr := StdErr;
end;

function TFakeProcessRunner.FindProgram(const Name: string): string;
var
  I: Integer;
begin
  for I := 0 to High(FPrograms) do
    if FPrograms[I] = Name then
      Exit(FAKE_BIN_DIR + '/' + Name);
  Result := '';
end;

function TFakeProcessRunner.Run(const Request: TProcessRequest): TProcessOutput;
var
  N: Integer;
begin
  N := Length(Requests);
  SetLength(Requests, N + 1);
  Requests[N] := Request;
  Result := Default(TProcessOutput);
  if FNextOutput <= High(FOutputs) then
  begin
    Result := FOutputs[FNextOutput];
    Inc(FNextOutput);
  end;
end;

{ TFakeHttpClient }

procedure TFakeHttpClient.AddBody(const Url, Body: string);
begin
  AppendText(FBodyUrls, Url);
  AppendText(FBodies, Body);
end;

function TFakeHttpClient.BodyOf(const Url: string): string;
var
  I: Integer;
begin
  AppendText(Urls, Url);
  for I := 0 to High(FBodyUrls) do
    if FBodyUrls[I] = Url then
      Exit(FBodies[I]);
  raise ENikError.CreateFmt('HTTP 404 while fetching %s', [Url]);
end;

function TFakeHttpClient.GetText(const Url: string): string;
begin
  Result := BodyOf(Url);
end;

procedure TFakeHttpClient.DownloadFile(const Url, DestPath: string; Progress: TDownloadProgressProc;
  ExpectedSize: Int64);
var
  Body: string;
begin
  try
    Body := BodyOf(Url);
  except
    WriteFileTextUtf8(DestPath, 'partial');
    raise;
  end;
  WriteFileTextUtf8(DestPath, Body);
  if Assigned(Progress) then
    Progress(Length(Body), Length(Body));
end;

end.
