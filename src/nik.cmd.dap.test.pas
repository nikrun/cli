unit nik.cmd.dap.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the command line of 'nik dap': its flags and the --socket port
  range check before opening any transport. }
interface

uses
  SysUtils, fpcunit, testregistry;

type
  TDapCommandTests = class(TTestCase)
  private
    function SocketError(const Port: string): string;
  published
    procedure TestCommandAndFlags;
    procedure TestDefaults;
    procedure TestSocketPortMustBeInRange;
  end;

implementation

uses
  Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.types, nik.cmd.dap, nik.testkit;

procedure TDapCommandTests.TestCommandAndFlags;
var
  Root, DapCmd: TCommand;
  Flag: TFlagSpec;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TDapCommand.Create);
    DapCmd := Root.FindChild('dap');
    AssertNotNull(DapCmd);
    AssertTrue('the handler is set', Assigned(DapCmd.Handler));
    AssertTrue(DapCmd.FindFlag('stdio', Flag));
    AssertTrue(DapCmd.FindFlag('socket', Flag));
    AssertTrue(DapCmd.FindFlag('log-file', Flag));
    AssertTrue(DapCmd.FindShortFlag('m', Flag));
    AssertEquals('manifest', Flag.Name);
    AssertTrue(DapCmd.FindShortFlag('p', Flag));
    AssertEquals('profile', Flag.Name);
  finally
    Root.Free;
  end;
end;

procedure TDapCommandTests.TestDefaults;
var
  Root: TCommand;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TDapCommand.Create);
    Parsed := ParseArgs(Root, ['dap', '--stdio']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('the debug profile', 'debug', Parsed.GetString('profile'));
      AssertFalse('stdio unless --socket', Parsed.IsSet('socket'));
      AssertEquals('no log file', '', Parsed.GetString('log-file'));
    finally
      Parsed.Free;
    end;

    Parsed := ParseArgs(Root, ['dap', '--socket', 'many']);
    try
      AssertTrue('the port is a number', Parsed.Error = peInvalidValue);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

function TDapCommandTests.SocketError(const Port: string): string;
var
  Root: TCommand;
  Parsed: TParseResult;
  Context: TCommandContext;
begin
  Result := '';
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TDapCommand.Create);
    Parsed := ParseArgs(Root, ['dap', '--socket', Port]);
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

procedure TDapCommandTests.TestSocketPortMustBeInRange;
begin
  AssertEquals('Invalid TCP port for --socket: ''0'' (expected 1..65535).', SocketError('0'));
  AssertEquals('Invalid TCP port for --socket: ''65536'' (expected 1..65535).', SocketError('65536'));
  AssertEquals('Invalid TCP port for --socket: ''-1'' (expected 1..65535).', SocketError('-1'));
end;

initialization
  RegisterTest(TDapCommandTests);
end.
