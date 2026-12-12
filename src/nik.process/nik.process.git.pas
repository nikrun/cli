unit nik.process.git;

{ 1:1 process client for the Git CLI binary: strips repo-local environment variables (so caller hooks
  cannot hijack nik's staging directory), disables interactive credential/SSH prompts, enforces timeouts,
  and exposes typed subcommand methods. }

interface

uses
  SysUtils, nik.process.runner;

type
  TGitFetchOptions = record
    Remote: string;
    RefSpec: string;
    { Shallow depth; <= 0 omits --depth. }
    Depth: Integer;
  end;

  TGitCloneOptions = record
    Url: string;
    DestDir: string;
    Quiet: Boolean;
    NoCheckout: Boolean;
  end;

  TGitCheckoutOptions = record
    Ref: string;
    Quiet: Boolean;
    Detach: Boolean;
  end;

  TGitClient = class
  private
    FRunner: TProcessRunner;
    function Runner: TProcessRunner;
    function RunCommand(const WorkDir: string; const Args: array of string): TProcessOutput;
  public
    constructor Create(CustomRunner: TProcessRunner = nil);

    function LsRemote(const Url: string; SymRef: Boolean = True): TProcessOutput;
    function Init(const WorkDir: string; Quiet: Boolean = True): TProcessOutput;
    function RemoteAdd(const WorkDir, Name, Url: string): TProcessOutput;
    function Fetch(const WorkDir: string; const Options: TGitFetchOptions): TProcessOutput;
    function Clone(const Options: TGitCloneOptions): TProcessOutput;
    function Checkout(const WorkDir: string; const Options: TGitCheckoutOptions): TProcessOutput;
    function RevParse(const WorkDir, Rev: string): TProcessOutput;
    function RevParseDisambiguate(const WorkDir, Prefix: string): TProcessOutput;
    function CatFileType(const WorkDir, ObjectId: string): TProcessOutput;
  end;

function IsRepoLocalGitVariable(const EnvEntry: string): Boolean;

implementation

uses
  nik.types;

// Variables that bind git to one repository ('git rev-parse --local-env-vars'). Inherited from a Git hook
// or alias they would make git act on the caller's repository instead of nik's staging directory.
const
  RepoLocalGitVariables: array[0..14] of string = (
    'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_CONFIG', 'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT',
    'GIT_OBJECT_DIRECTORY', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE',
    'GIT_INDEX_FILE', 'GIT_NO_REPLACE_OBJECTS', 'GIT_REPLACE_REF_BASE', 'GIT_PREFIX', 'GIT_SHALLOW_FILE',
    'GIT_COMMON_DIR');

function IsRepoLocalGitVariable(const EnvEntry: string): Boolean;
var
  EqPos, I: Integer;
  VarName: string;
begin
  Result := False;
  EqPos := Pos('=', EnvEntry);
  if EqPos <= 1 then
    Exit;
  VarName := Copy(EnvEntry, 1, EqPos - 1);
  for I := Low(RepoLocalGitVariables) to High(RepoLocalGitVariables) do
    {$IFDEF WINDOWS}
    if SameText(VarName, RepoLocalGitVariables[I]) then
    {$ELSE}
    if VarName = RepoLocalGitVariables[I] then
    {$ENDIF}
      Exit(True);
end;

{ TGitClient }

constructor TGitClient.Create(CustomRunner: TProcessRunner);
begin
  inherited Create;
  FRunner := CustomRunner;
end;

function TGitClient.Runner: TProcessRunner;
begin
  if FRunner <> nil then
    Result := FRunner
  else
    Result := ProcessRunner;
end;

function TGitClient.RunCommand(const WorkDir: string; const Args: array of string): TProcessOutput;
const
  GitTimeoutMs = 30 * 60 * 1000;
var
  ActiveRunner: TProcessRunner;
  GitBin: string;
  Request: TProcessRequest;
  I, N: Integer;
begin
  ActiveRunner := Runner;
  GitBin := ActiveRunner.FindProgram('git');
  if GitBin = '' then
    raise ENikError.Create('Git executable not found in PATH (required for non-HTTP or custom Git servers).');

  Request := NewProcessRequest(GitBin, ['-c', 'core.autocrlf=false', '-c', 'credential.interactive=never']);
  AddProcessArguments(Request, Args);
  Request.WorkDir := WorkDir;

  // Copy the environment without repository bindings, and never prompt (GIT_TERMINAL_PROMPT=0)
  for I := 1 to GetEnvironmentVariableCount do
    if not IsRepoLocalGitVariable(GetEnvironmentString(I)) then
    begin
      N := Length(Request.Environment);
      SetLength(Request.Environment, N + 1);
      Request.Environment[N] := GetEnvironmentString(I);
    end;
  N := Length(Request.Environment);
  SetLength(Request.Environment, N + 1);
  Request.Environment[N] := 'GIT_TERMINAL_PROMPT=0';
  // Neither does ssh: a host key or password prompt fails instead of waiting. A command the user set
  // stays theirs.
  if (SysUtils.GetEnvironmentVariable('GIT_SSH_COMMAND') = '') and
     (SysUtils.GetEnvironmentVariable('GIT_SSH') = '') then
  begin
    SetLength(Request.Environment, N + 2);
    Request.Environment[N + 1] := 'GIT_SSH_COMMAND=ssh -o BatchMode=yes';
  end;
  // A clone or fetch that hangs (a stalled connection, a prompt nobody sees) ends after all
  Request.TimeoutMs := GitTimeoutMs;

  Result := ActiveRunner.Run(Request);
  Result.StdErr := Trim(Result.StdErr);
end;

function TGitClient.LsRemote(const Url: string; SymRef: Boolean): TProcessOutput;
begin
  if SymRef then
    Result := RunCommand('', ['ls-remote', '--symref', Url])
  else
    Result := RunCommand('', ['ls-remote', Url]);
end;

function TGitClient.Init(const WorkDir: string; Quiet: Boolean): TProcessOutput;
begin
  if Quiet then
    Result := RunCommand(WorkDir, ['init', '-q'])
  else
    Result := RunCommand(WorkDir, ['init']);
end;

function TGitClient.RemoteAdd(const WorkDir, Name, Url: string): TProcessOutput;
begin
  Result := RunCommand(WorkDir, ['remote', 'add', Name, Url]);
end;

function TGitClient.Fetch(const WorkDir: string; const Options: TGitFetchOptions): TProcessOutput;
begin
  if Options.Depth > 0 then
    Result := RunCommand(WorkDir, ['fetch', '--depth', IntToStr(Options.Depth), Options.Remote, Options.RefSpec])
  else
    Result := RunCommand(WorkDir, ['fetch', Options.Remote, Options.RefSpec]);
end;

function TGitClient.Clone(const Options: TGitCloneOptions): TProcessOutput;
var
  Args: TStringArray;

  procedure Append(const Arg: string);
  var
    N: Integer;
  begin
    N := Length(Args);
    SetLength(Args, N + 1);
    Args[N] := Arg;
  end;

begin
  Args := nil;
  Append('clone');
  if Options.Quiet then
    Append('-q');
  if Options.NoCheckout then
    Append('--no-checkout');
  Append(Options.Url);
  Append(Options.DestDir);
  Result := RunCommand('', Args);
end;

function TGitClient.Checkout(const WorkDir: string; const Options: TGitCheckoutOptions): TProcessOutput;
var
  Args: TStringArray;

  procedure Append(const Arg: string);
  var
    N: Integer;
  begin
    N := Length(Args);
    SetLength(Args, N + 1);
    Args[N] := Arg;
  end;

begin
  Args := nil;
  Append('checkout');
  if Options.Quiet then
    Append('-q');
  if Options.Detach then
    Append('--detach');
  Append(Options.Ref);
  Result := RunCommand(WorkDir, Args);
end;

function TGitClient.RevParse(const WorkDir, Rev: string): TProcessOutput;
begin
  Result := RunCommand(WorkDir, ['rev-parse', Rev]);
end;

function TGitClient.RevParseDisambiguate(const WorkDir, Prefix: string): TProcessOutput;
begin
  Result := RunCommand(WorkDir, ['rev-parse', '--disambiguate=' + Prefix]);
end;

function TGitClient.CatFileType(const WorkDir, ObjectId: string): TProcessOutput;
begin
  Result := RunCommand(WorkDir, ['cat-file', '-t', ObjectId]);
end;

end.
