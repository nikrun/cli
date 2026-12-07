unit nik.cmd.mcp.test;

{$mode objfpc}{$H+}

{ fpcunit tests for 'nik mcp' CLI flags, NDJSON transport framing selection, and --socket validation. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TMcpCommandTests = class(TTestCase)
  private
    function SocketError(const Port: string): string;
  published
    procedure TestCommandAndFlags;
    procedure TestDefaults;
    procedure TestFramingIsNewline;
    procedure TestSocketPortMustBeInRange;
  end;

implementation

uses
  Pascaline.Cli.Command, Pascaline.Cli.Parser, nikrun.rpc.transport,
  nik.types, nik.cmd.mcp, nik.testkit;

type
  TMcpCommandProbe = class(TMcpCommand)
  public
    function ExposedFraming: TRpcFraming;
  end;

function TMcpCommandProbe.ExposedFraming: TRpcFraming;
begin
  Result := TransportFraming;
end;

procedure TMcpCommandTests.TestCommandAndFlags;
var
  Root, Mcp: TCommand;
  Flag: TFlagSpec;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TMcpCommand.Create);
    Mcp := Root.FindChild('mcp');
    AssertNotNull(Mcp);
    AssertTrue('the handler is set', Assigned(Mcp.Handler));
    AssertTrue(Mcp.FindFlag('stdio', Flag));
    AssertTrue(Mcp.FindFlag('socket', Flag));
    AssertTrue(Mcp.FindFlag('log-file', Flag));
    AssertTrue(Mcp.FindShortFlag('m', Flag));
    AssertEquals('manifest', Flag.Name);
    AssertTrue(Mcp.FindShortFlag('p', Flag));
    AssertEquals('profile', Flag.Name);
  finally
    Root.Free;
  end;
end;

procedure TMcpCommandTests.TestDefaults;
var
  Root: TCommand;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TMcpCommand.Create);
    Parsed := ParseArgs(Root, ['mcp', '--stdio']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('debug', Parsed.GetString('profile'));
      AssertFalse('stdio unless --socket', Parsed.IsSet('socket'));
      AssertEquals('', Parsed.GetString('log-file'));
    finally
      Parsed.Free;
    end;

    Parsed := ParseArgs(Root, ['mcp', '--socket', 'abc']);
    try
      AssertTrue('the port must be an integer', Parsed.Error = peInvalidValue);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TMcpCommandTests.TestFramingIsNewline;
var
  Probe: TMcpCommandProbe;
begin
  Probe := TMcpCommandProbe.Create;
  try
    AssertTrue('nik mcp uses NDJSON framing', Probe.ExposedFraming = rfNewline);
  finally
    Probe.Free;
  end;
end;

function TMcpCommandTests.SocketError(const Port: string): string;
var
  Root: TCommand;
  Parsed: TParseResult;
  Context: TCommandContext;
begin
  Result := '';
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TMcpCommand.Create);
    Parsed := ParseArgs(Root, ['mcp', '--socket', Port]);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      Context := NewTestContext(Parsed);
      try
        try
          Parsed.Command.Handler(Context);
        except
          on E: ENikError do
            Result := E.Message;
        end;
      finally
        Context.Free;
      end;
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TMcpCommandTests.TestSocketPortMustBeInRange;
begin
  AssertEquals('Invalid TCP port for --socket: ''0'' (expected 1..65535).', SocketError('0'));
  AssertEquals('Invalid TCP port for --socket: ''65536'' (expected 1..65535).', SocketError('65536'));
  AssertEquals('Invalid TCP port for --socket: ''-1'' (expected 1..65535).', SocketError('-1'));
end;

initialization
  RegisterTest(TMcpCommandTests);
end.
