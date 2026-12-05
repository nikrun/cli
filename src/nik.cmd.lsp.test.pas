unit nik.cmd.lsp.test;

{$mode objfpc}{$H+}

{ fpcunit tests for the command line of 'nik lsp': its flags and the check of the --socket port, which
  happens before any transport is opened. The server itself is tested in nik.lsp.server.test. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspCommandTests = class(TTestCase)
  private
    function SocketError(const Port: string): string;
  published
    procedure TestCommandAndFlags;
    procedure TestDefaults;
    procedure TestSocketPortMustBeInRange;
  end;

implementation

uses
  Pascaline.Cli.Command, Pascaline.Cli.Parser, nik.types, nik.cmd.lsp, nik.testkit;

procedure TLspCommandTests.TestCommandAndFlags;
var
  Root, Lsp: TCommand;
  Flag: TFlagSpec;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TLspCommand.Create);
    Lsp := Root.FindChild('lsp');
    AssertNotNull(Lsp);
    AssertTrue('the handler is set', Assigned(Lsp.Handler));
    AssertTrue(Lsp.FindFlag('stdio', Flag));
    AssertTrue(Lsp.FindFlag('socket', Flag));
    AssertTrue(Lsp.FindFlag('log-file', Flag));
    AssertTrue(Lsp.FindFlag('no-project-check', Flag));
    AssertTrue(Lsp.FindShortFlag('m', Flag));
    AssertEquals('manifest', Flag.Name);
    AssertTrue(Lsp.FindShortFlag('p', Flag));
    AssertEquals('profile', Flag.Name);
  finally
    Root.Free;
  end;
end;

procedure TLspCommandTests.TestDefaults;
var
  Root: TCommand;
  Parsed: TParseResult;
begin
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TLspCommand.Create);
    Parsed := ParseArgs(Root, ['lsp', '--stdio']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertEquals('the debug profile', 'debug', Parsed.GetString('profile'));
      AssertFalse('stdio unless --socket', Parsed.IsSet('socket'));
      AssertEquals('no log file', '', Parsed.GetString('log-file'));
      AssertFalse('the project is checked on save', Parsed.GetBool('no-project-check'));
    finally
      Parsed.Free;
    end;

    Parsed := ParseArgs(Root, ['lsp', '--no-project-check']);
    try
      AssertTrue('parses: ' + Parsed.ErrorMessage, Parsed.Error = peNone);
      AssertTrue('turned off', Parsed.GetBool('no-project-check'));
    finally
      Parsed.Free;
    end;

    Parsed := ParseArgs(Root, ['lsp', '--socket', 'many']);
    try
      AssertTrue('the port is a number', Parsed.Error = peInvalidValue);
    finally
      Parsed.Free;
    end;
  finally
    Root.Free;
  end;
end;

function TLspCommandTests.SocketError(const Port: string): string;
var
  Root: TCommand;
  Parsed: TParseResult;
  Context: TCommandContext;
begin
  Result := '';
  Root := TCommand.Create('nik', '');
  try
    Root.AddCommand(TLspCommand.Create);
    Parsed := ParseArgs(Root, ['lsp', '--socket', Port]);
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

procedure TLspCommandTests.TestSocketPortMustBeInRange;
begin
  AssertEquals('Invalid TCP port for --socket: ''0'' (expected 1..65535).', SocketError('0'));
  AssertEquals('Invalid TCP port for --socket: ''65536'' (expected 1..65535).', SocketError('65536'));
  AssertEquals('Invalid TCP port for --socket: ''-1'' (expected 1..65535).', SocketError('-1'));
end;

initialization
  RegisterTest(TLspCommandTests);
end.
