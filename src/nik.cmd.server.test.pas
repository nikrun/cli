unit nik.cmd.server.test;

{$mode objfpc}{$H+}

{ fpcunit tests for nik.cmd.server: the flags of the protocol server commands, the check of --socket,
  the transport and log file handed to RunServer, and TServerLogFile. The servers themselves are covered by
  the tests of nik lsp and nik dap and by test.ps1. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TProtocolServerCommandTests = class(TTestCase)
  private
    FDir: string;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestFlags;
    procedure TestInvalidPortsAreRejected;
    procedure TestStdioAndSocketAreRejectedTogether;
    procedure TestStdioWithoutLogFile;
    procedure TestTheLogFileIsHandedOver;
    procedure TestLogFileAppends;
    procedure TestTwoServersShareALogFile;
  end;

implementation

uses
  Classes, Pascaline.Cli.Command, nikrun.rpc.transport, nik.types, nik.fs, nik.paths, nik.cmd.server,
  nik.testkit;

type
  { Records what Execute hands over instead of serving. }
  TProbeServerCommand = class(TProtocolServerCommand)
  protected
    function RunServer(Context: TCommandContext; Transport: TRpcTransport;
      LogFile: TServerLogFile): Integer; override;
  public
    Called: Boolean;
    TransportClass: string;
    HadLogFile: Boolean;
    constructor Create;
  end;

constructor TProbeServerCommand.Create;
begin
  inherited Create('probe', 'Probe server', 'PRB', 'Write a trace to this file');
end;

function TProbeServerCommand.RunServer(Context: TCommandContext; Transport: TRpcTransport;
  LogFile: TServerLogFile): Integer;
begin
  Called := True;
  TransportClass := Transport.ClassName;
  HadLogFile := LogFile <> nil;
  if LogFile <> nil then
    LogFile.WriteLogLine('served');
  // The server owns the transport.
  Transport.Free;
  Result := 5;
end;

function NewTree(out Probe: TProbeServerCommand): TCommand;
begin
  Result := TCommand.Create('nik', '');
  Probe := TProbeServerCommand.Create;
  Result.AddCommand(Probe);
end;

procedure TProtocolServerCommandTests.SetUp;
begin
  FDir := UniqueTempDir('nik-server-test');
end;

procedure TProtocolServerCommandTests.TearDown;
begin
  if DirectoryExists(FDir) then
    DeleteDirectoryRecursive(FDir);
end;

procedure TProtocolServerCommandTests.TestFlags;
var
  Root: TCommand;
  Probe: TProbeServerCommand;
  Flag: TFlagSpec;
begin
  Root := NewTree(Probe);
  try
    AssertEquals('Editor commands', Probe.Group);
    AssertTrue(Probe.FindFlag('stdio', Flag));
    AssertTrue(Probe.FindFlag('socket', Flag));
    AssertTrue('the protocol in the help', Pos('single PRB client', Flag.Description) > 0);
    AssertTrue(Probe.FindFlag('log-file', Flag));
    AssertEquals('Write a trace to this file', Flag.Description);
    AssertTrue(Probe.FindShortFlag('p', Flag));
    AssertEquals('profile', Flag.Name);
    AssertEquals('debug', Flag.Default);
    AssertTrue(Probe.FindShortFlag('m', Flag));
    AssertEquals('manifest', Flag.Name);
  finally
    Root.Free;
  end;
end;

procedure TProtocolServerCommandTests.TestInvalidPortsAreRejected;
const
  Ports: array[0..2] of string = ('0', '65536', '-1');
var
  Root: TCommand;
  Probe: TProbeServerCommand;
  Output, Message: string;
  I: Integer;
begin
  Root := NewTree(Probe);
  try
    for I := Low(Ports) to High(Ports) do
    begin
      Message := '';
      try
        RunCommandArgs(Root, ['probe', '--socket=' + Ports[I]], Output);
      except
        on E: ENikError do
          Message := E.Message;
      end;
      AssertEquals('port ' + Ports[I],
        'Invalid TCP port for --socket: ''' + Ports[I] + ''' (expected 1..65535).', Message);
      AssertFalse('no server for port ' + Ports[I], Probe.Called);
    end;
  finally
    Root.Free;
  end;
end;

procedure TProtocolServerCommandTests.TestStdioAndSocketAreRejectedTogether;
var
  Root: TCommand;
  Probe: TProbeServerCommand;
  Output, Message: string;
  Code: Integer;
begin
  Root := NewTree(Probe);
  try
    Message := '';
    Code := 0;
    try
      RunCommandArgs(Root, ['probe', '--stdio', '--socket=4711'], Output);
    except
      on E: ENikError do
      begin
        Message := E.Message;
        Code := E.ExitCode;
      end;
    end;
    AssertEquals('Options --stdio and --socket cannot be combined.', Message);
    AssertEquals('a usage error', 2, Code);
    AssertFalse('no server', Probe.Called);
  finally
    Root.Free;
  end;
end;

procedure TProtocolServerCommandTests.TestStdioWithoutLogFile;
var
  Root: TCommand;
  Probe: TProbeServerCommand;
  Output: string;
begin
  Root := NewTree(Probe);
  try
    AssertEquals('the exit code of the server', 5, RunCommandArgs(Root, ['probe'], Output));
    AssertTrue(Probe.Called);
    AssertEquals(TRpcStdioTransport.ClassName, Probe.TransportClass);
    AssertFalse('no --log-file', Probe.HadLogFile);
  finally
    Root.Free;
  end;
end;

procedure TProtocolServerCommandTests.TestTheLogFileIsHandedOver;
var
  Root: TCommand;
  Probe: TProbeServerCommand;
  Output, LogPath, Text: string;
begin
  LogPath := JoinPath(JoinPath(FDir, 'logs'), 'trace.log');
  Root := NewTree(Probe);
  try
    AssertEquals(5, RunCommandArgs(Root, ['probe', '--stdio', '--log-file', LogPath], Output));
    AssertTrue(Probe.HadLogFile);
  finally
    Root.Free;
  end;
  AssertTrue('created with its directory', FileExists(LogPath));
  Text := ReadFileTextUtf8(LogPath);
  AssertTrue(Text, Pos(' served' + LineEnding, Text) > 0);
end;

procedure TProtocolServerCommandTests.TestLogFileAppends;
var
  LogPath, Text: string;
  Log: TServerLogFile;
begin
  LogPath := JoinPath(FDir, 'trace.log');
  Log := TServerLogFile.Create(LogPath);
  try
    Log.WriteLogLine('first');
  finally
    Log.Free;
  end;
  Log := TServerLogFile.Create(LogPath);
  try
    Log.WriteLogLine('second');
  finally
    Log.Free;
  end;
  Text := ReadFileTextUtf8(LogPath);
  AssertTrue('time stamp first: ' + Text, (Length(Text) > 24) and (Text[5] = '-') and (Text[24] = ' '));
  AssertTrue('the first line stays', Pos(' first' + LineEnding, Text) > 0);
  AssertTrue('appended', Pos(' first' + LineEnding, Text) < Pos(' second' + LineEnding, Text));
end;

procedure TProtocolServerCommandTests.TestTwoServersShareALogFile;
var
  LogPath, Text: string;
  First, Second: TServerLogFile;
begin
  // Two servers (two editor windows) write to the same log at the same time: every line is kept
  LogPath := JoinPath(FDir, 'shared.log');
  First := TServerLogFile.Create(LogPath);
  try
    Second := TServerLogFile.Create(LogPath);
    try
      First.WriteLogLine('first server, line 1');
      Second.WriteLogLine('second server, line 1');
      First.WriteLogLine('first server, line 2');
      Second.WriteLogLine('second server, line 2');
    finally
      Second.Free;
    end;
  finally
    First.Free;
  end;
  Text := ReadFileTextUtf8(LogPath);
  AssertTrue(Text, Pos(' first server, line 1' + LineEnding, Text) > 0);
  AssertTrue(Text, Pos(' second server, line 1' + LineEnding, Text) > 0);
  AssertTrue(Text, Pos(' first server, line 2' + LineEnding, Text) > 0);
  AssertTrue(Text, Pos(' second server, line 2' + LineEnding, Text) > 0);
  AssertTrue('in the order written: ' + Text,
    Pos('second server, line 1', Text) < Pos('first server, line 2', Text));
end;

initialization
  RegisterTest(TProtocolServerCommandTests);
end.
