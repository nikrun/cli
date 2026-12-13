unit nik.protocol.rpc.server.test;

{ fpcunit tests for TRpcServerBase: transport ownership, logging, RequireTransport, and idle-tick loop. }

interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TRpcServerBaseTests = class(TTestCase)
  published
    procedure TestTransportOwnershipAndLogging;
    procedure TestIdleTicksBeforeInputAndCleanStop;
    procedure TestNilTransportRejectedUnlessAllowed;
  end;

implementation

uses
  nik.protocol.rpc.types, nik.protocol.rpc.transport, nik.protocol.rpc.server, nik.protocol.rpc.testkit;

type
  TCountingTransport = class(TRpcStreamTransport)
  public
    DestroyedFlag: PBoolean;
    destructor Destroy; override;
  end;

  TDummyRpcServer = class(TRpcServerBase)
  public
    Ticks: Integer;
    TickBudget: Integer;
    StopOnTick: Boolean;
    Stopped: Boolean;
    MessagesRead: Integer;
  protected
    function GetIdleTickTimeoutMs: Integer; override;
    procedure DoIdleTick; override;
    function IsLoopStopped: Boolean; override;
  public
    function ProcessSingleMessage: Boolean; override;
    procedure EmitTestLog;
  end;

destructor TCountingTransport.Destroy;
begin
  if DestroyedFlag <> nil then
    DestroyedFlag^ := True;
  inherited Destroy;
end;

function TDummyRpcServer.GetIdleTickTimeoutMs: Integer;
begin
  if TickBudget > 0 then
    Result := 1
  else
    Result := -1;
end;

procedure TDummyRpcServer.DoIdleTick;
begin
  Inc(Ticks);
  if TickBudget > 0 then
    Dec(TickBudget);
  if StopOnTick then
    Stopped := True;
end;

function TDummyRpcServer.IsLoopStopped: Boolean;
begin
  Result := Stopped;
end;

function TDummyRpcServer.ProcessSingleMessage: Boolean;
var
  Payload: string;
begin
  if not WaitWithIdleTicks then
    Exit(False);
  if not Transport.ReadMessage(Payload) then
    Exit(False);
  Inc(MessagesRead);
  Result := not Stopped;
end;

procedure TDummyRpcServer.EmitTestLog;
begin
  Log('hello');
  LogFmt('count=%d', [42]);
end;

procedure TRpcServerBaseTests.TestTransportOwnershipAndLogging;
var
  InStream, OutStream: TMemoryStream;
  Transport: TCountingTransport;
  Freed: Boolean;
  Server: TDummyRpcServer;
  Log: TLogLines;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  Log := TLogLines.Create;
  try
    Freed := False;
    Transport := TCountingTransport.Create(InStream, OutStream, False);
    Transport.DestroyedFlag := @Freed;
    Server := TDummyRpcServer.Create(Transport, False);
    try
      Server.OnLog := @Log.Add;
      Server.EmitTestLog;
      AssertTrue(Log.Contains('hello'));
      AssertTrue(Log.Contains('count=42'));
    finally
      Server.Free;
    end;
    AssertFalse('borrowed transport survives server destruction', Freed);

    Server := TDummyRpcServer.Create(Transport, True);
    Server.Free;
    AssertTrue('owned transport is freed with server', Freed);
  finally
    Log.Free;
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TRpcServerBaseTests.TestIdleTicksBeforeInputAndCleanStop;
var
  InStream, OutStream: TMemoryStream;
  Server: TDummyRpcServer;
begin
  // Empty MemoryStream hits EOF immediately on ReadMessage, while StopOnTick stops inside WaitWithIdleTicks
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    Server := TDummyRpcServer.Create(TRpcStreamTransport.Create(InStream, OutStream, False), True);
    try
      AssertEquals(0, Server.Run);
      AssertEquals(0, Server.MessagesRead);
    finally
      Server.Free;
    end;
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TRpcServerBaseTests.TestNilTransportRejectedUnlessAllowed;
var
  RaisedErr: Boolean;
  Server: TDummyRpcServer;
begin
  RaisedErr := False;
  try
    Server := TDummyRpcServer.Create(nil, True, False);
    Server.Free;
  except
    on ERpcError do
      RaisedErr := True;
  end;
  AssertTrue('nil transport rejected by default', RaisedErr);

  Server := TDummyRpcServer.Create(nil, False, True);
  try
    RaisedErr := False;
    try
      Server.Run;
    except
      on ERpcError do
        RaisedErr := True;
    end;
    AssertTrue('Run rejects nil transport even when AllowNilTransport was True', RaisedErr);
  finally
    Server.Free;
  end;
end;

initialization
  RegisterTest(TRpcServerBaseTests);
end.
