unit nik.testkit;

{ Helpers shared by the unit tests (not part of nik). }

interface

uses
  SysUtils, fpjson, Pascaline.Cli.Command, nik.types, nik.process.runner, nik.http, nik.sdk;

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

{ A link at Link to the directory Target: a junction on Windows, a symbolic link elsewhere. }
procedure MakeDirectoryLink(const Link, Target: string);

{ Text as Free Pascal reads it from its configuration file: on Windows its bytes in the ANSI code page, elsewhere
  Text itself. False when that code page has no character for a part of Text. }
function TryCompilerText(const Text: string; out CompilerText: string): Boolean;

{ Takes away the right to read the file Path, which can still be replaced and deleted. Root on Unix reads it all
  the same. }
procedure MakeUnreadable(const Path: string);

{ Installs a fake Free Pascal Compiler (FpcVersion, host target, a dummy compiler binary and fpc.cfg) below
  Home/sdk/compilers/fake-sdk, for code that resolves a Compiler but runs no compiler. }
procedure WriteFakeSdk(const Home, FpcVersion: string);
{ Like WriteFakeSdk for one build: Home/sdk/compilers/CompilerId with GitCommit and BuiltAtUtc in component.json. }
procedure WriteFakeSdkBuild(const Home, CompilerId, FpcVersion, GitCommit, BuiltAtUtc: string;
  Channel: TSdkChannel = scUnknown);

{ Parses Args (without the program name) against the commands below Root. The caller frees the result. }
function ParseArgs(Root: TCommand; const Args: array of string): TParseResult;

{ A context for calling a command handler directly: output goes to a buffer, plain theme, 80 columns.
  The caller frees it, and Parsed after it. }
function NewTestContext(Parsed: TParseResult): TCommandContext;

{ Parses Args against the commands below Root (raises when they do not parse) and calls the handler of the
  parsed command with a test context. Output is what the command wrote to the context. }
function RunCommandArgs(Root: TCommand; const Args: array of string; out Output: string): Integer; overload;
{ The same; Errors is what the command wrote to the error output of the context. }
function RunCommandArgs(Root: TCommand; const Args: array of string; out Output, Errors: string): Integer; overload;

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
  {$IFDEF UNIX}BaseUnix,{$ENDIF}
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  Classes, fpcunit, Pascaline.Text, Pascaline.Core.Render, Pascaline.Style.Theme,
  jsonparser, Pascaline.Cli.Parser, Pascaline.Cli.App, nik.paths, nik.fs, nik.host,
  nik.process, nik.process.git,
  nik.sdk.component, nik.sdk.component.compiler, nik.sdk.testkit;

function TryCompilerText(const Text: string; out CompilerText: string): Boolean;
{$IFDEF WINDOWS}
var
  Ansi: RawByteString;
begin
  Ansi := UTF8Encode(UnicodeString(Text));
  SetCodePage(Ansi, Windows.GetACP, True);
  Result := UnicodeString(Ansi) = UnicodeString(Text);
  // The bytes, not a conversion back into the code page of string
  CompilerText := '';
  SetLength(CompilerText, Length(Ansi));
  if Length(Ansi) > 0 then
    Move(Ansi[1], CompilerText[1], Length(Ansi));
end;
{$ELSE}
begin
  CompilerText := Text;
  Result := True;
end;
{$ENDIF}

procedure MakeDirectoryLink(const Link, Target: string);
{$IFDEF WINDOWS}
var
  Proc: TProcess;
begin
  Proc := TProcess.Create('cmd.exe');
  try
    Proc.AddArgs(['/c', 'mklink', '/J', Link, Target]);
    Proc.IoMode := pimQuiet;
    Proc.Guarded := False;
    Proc.WaitOnStart := True;
    Proc.Start;
    TAssert.AssertEquals('junction was created', 0, Proc.WaitExitCode);
  finally
    Proc.Free;
  end;
end;
{$ELSE}
begin
  TAssert.AssertEquals('directory symlink was created', 0, fpSymlink(PChar(Target), PChar(Link)));
end;
{$ENDIF}

procedure MakeUnreadable(const Path: string);
{$IFDEF WINDOWS}
var
  Proc: TProcess;
begin
  Proc := TProcess.Create('icacls.exe');
  try
    // S-1-1-0: everyone, whatever the language of the system calls them
    Proc.AddArgs([Path, '/deny', '*S-1-1-0:(RD)']);
    Proc.IoMode := pimQuiet;
    Proc.Guarded := False;
    Proc.WaitOnStart := True;
    Proc.Start;
    TAssert.AssertEquals('reading is denied', 0, Proc.WaitExitCode);
  finally
    Proc.Free;
  end;
end;
{$ELSE}
begin
  TAssert.AssertEquals('reading is denied', 0, fpChmod(Path, 0));
end;
{$ENDIF}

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
  {$IFDEF WINDOWS}
  Proc := TProcess.Create(SysUtils.GetEnvironmentVariable('ComSpec'));
  Proc.AddArgs(['/c', 'exit 0']);
  {$ELSE}
  Proc := TProcess.Create('/bin/sh');
  Proc.AddArgs(['-c', 'exit 0']);
  {$ENDIF}
  try
    Proc.IoMode := pimQuiet;
    Proc.Guarded := False;
    Proc.WaitOnStart := True;
    Proc.Start;
    Proc.WaitExitCode;
    Result := Proc.ProcessId;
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
  SysRunner: TSystemProcessRunner;
  Git: TGitClient;
  Ran: TProcessOutput;
begin
  SysRunner := TSystemProcessRunner.Create;
  Git := TGitClient.Create(SysRunner);
  try
    Git.AddConfig('user.name=NikTest');
    Git.AddConfig('user.email=test@nikrun.dev');
    Git.AddConfig('commit.gpgsign=false');
    Git.AddConfig('tag.gpgSign=false');
    Ran := Git.Run(Dir, Args, True);
    Result := Ran.StdOut;
    if Ran.ExitCode <> 0 then
      raise Exception.CreateFmt('git %s failed in %s: %s', [Args[0], Dir, Result]);
  finally
    Git.Free;
    SysRunner.Free;
  end;
end;

procedure WriteFakeSdk(const Home, FpcVersion: string);
begin
  WriteFakeSdkBuild(Home, 'fake-sdk', FpcVersion, '', '');
end;

function DefaultTestChannel(const FpcVersion: string): TSdkChannel;
var
  Maj, Min, Pat: Integer;
begin
  if TryParseExactVersionParts(FpcVersion, Maj, Min, Pat) and Odd(Pat) then
    Result := scInsider
  else
    Result := scStable;
end;

procedure WriteFakeSdkBuild(const Home, CompilerId, FpcVersion, GitCommit, BuiltAtUtc: string;
  Channel: TSdkChannel);
var
  CompilerDir, PpcRel: string;
  Manifest: TCompilerManifest;
begin
  CompilerDir := JoinPath(JoinPath(JoinPath(Home, 'sdk'), 'compilers'), CompilerId);
  {$IFDEF WINDOWS}
  PpcRel := 'bin/ppcfake.exe';
  {$ELSE}
  PpcRel := 'bin/ppcfake';
  {$ENDIF}
  EnsureDirExists(JoinPath(CompilerDir, 'bin'));
  Manifest := Default(TCompilerManifest);
  Manifest.SchemaVersion := SDK_COMPONENT_SCHEMA_VERSION;
  Manifest.Id := CompilerId;
  if Channel <> scUnknown then
    Manifest.Channel := Channel
  else
    Manifest.Channel := DefaultTestChannel(FpcVersion);
  Manifest.FpcVersion := FpcVersion;
  Manifest.GitCommit := GitCommit;
  Manifest.BuiltAtUtc := BuiltAtUtc;
  Manifest.HostOs := GetHostPlatform.OsName;
  Manifest.HostCpuArch := GetHostPlatform.CpuArchName;
  Manifest.HostTriplet := GetHostPlatform.Triplet;
  Manifest.Paths.BinDir := 'bin';
  Manifest.Paths.FpcBinary := PpcRel;
  Manifest.Paths.PpcBinary := PpcRel;
  Manifest.Paths.UnitsDir := 'units/' + GetHostPlatform.Triplet;
  Manifest.Paths.RtlSourceDir := 'source/rtl';
  Manifest.Paths.PackagesSourceDir := 'source/packages';
  WriteManifest(CompilerDir, Manifest);
  WriteFileTextUtf8(JoinPath(CompilerDir, NormalizeNativeSeparators(PpcRel)), 'not a compiler');
  WriteFileTextUtf8(JoinPath(JoinPath(CompilerDir, 'bin'), 'fpc.cfg'), '# fake' + LineEnding);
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
  Errors: string;
begin
  Result := RunCommandArgs(Root, Args, Output, Errors);
end;

function RunCommandArgs(Root: TCommand; const Args: array of string; out Output, Errors: string): Integer;
var
  Parsed: TParseResult;
  Sink: TBufferSink;
  SinkRef: ICliSink;
  Context: TCommandContext;
  Options: TRenderOptions;
begin
  Output := '';
  Errors := '';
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
      Errors := Sink.Errors;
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

{ TFakeProcessRunner }

procedure TFakeProcessRunner.AddProgram(const Name: string);
begin
  AppendString(FPrograms, Name);
end;

procedure TFakeProcessRunner.QueueOutput(ExitCode: Integer; const StdOut, StdErr: string);
var
  N: Integer;
begin
  N := Length(FOutputs);
  SetLength(FOutputs, N + 1);
  FOutputs[N] := Default(TProcessOutput);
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
  if Assigned(Request.OnOutputChunk) and (Result.StdOut <> '') then
    Request.OnOutputChunk(Result.StdOut);
end;

{ TFakeHttpClient }

procedure TFakeHttpClient.AddBody(const Url, Body: string);
begin
  AppendString(FBodyUrls, Url);
  AppendString(FBodies, Body);
end;

function TFakeHttpClient.BodyOf(const Url: string): string;
var
  I: Integer;
begin
  AppendString(Urls, Url);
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
