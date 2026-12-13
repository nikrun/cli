unit nik.protocol.rpc.server;

{ Common base class for Nikrun protocol servers (LSP, DAP, MCP):
  manages TRpcTransport ownership, trace logging, exit codes, and the idle-tick message loop. }

interface

uses
  SysUtils, nik.protocol.rpc.types, nik.protocol.rpc.transport;

type
  TRpcServerBase = class abstract
  private
    FTransport: TRpcTransport;
    FOwnsTransport: Boolean;
    FOnLog: TRpcLogEvent;
    FExitCode: Integer;
  protected
    procedure Log(const Message: string);
    procedure LogFmt(const Fmt: string; const Args: array of const);
    procedure RequireTransport(const Context: string);

    { Non-blocking event loop hooks: return < 0 to block until the next incoming message,
      or >= 0 (ms) when periodic background polling / debounced work is needed. }
    function GetIdleTickTimeoutMs: Integer; virtual;
    procedure DoIdleTick; virtual;
    { Blocks until incoming input arrives or idle ticks request stopping; returns False if the loop should stop. }
    function WaitWithIdleTicks: Boolean;
    { Return True from subclasses when the server loop has requested stopping during an idle tick. }
    function IsLoopStopped: Boolean; virtual;
  public
    constructor Create(WireTransport: TRpcTransport; OwnsWireTransport: Boolean = True;
      AllowNilTransport: Boolean = False);
    destructor Destroy; override;

    { Runs the server loop until EOF or protocol termination. Returns ExitCode (0 on clean end). }
    function Run: Integer; virtual;
    { Processes a single incoming frame from Transport; returns False on EOF or termination. }
    function ProcessSingleMessage: Boolean; virtual; abstract;

    property Transport: TRpcTransport read FTransport;
    property OwnsTransport: Boolean read FOwnsTransport;
    property ExitCode: Integer read FExitCode write FExitCode;
    property OnLog: TRpcLogEvent read FOnLog write FOnLog;
  end;

implementation

constructor TRpcServerBase.Create(WireTransport: TRpcTransport; OwnsWireTransport: Boolean;
  AllowNilTransport: Boolean);
begin
  inherited Create;
  if (not AllowNilTransport) and (WireTransport = nil) then
    raise ERpcError.CreateFmt('%s requires a non-nil TRpcTransport instance.', [ClassName]);
  FTransport := WireTransport;
  FOwnsTransport := OwnsWireTransport;
  FExitCode := 0;
end;

destructor TRpcServerBase.Destroy;
begin
  if FOwnsTransport then
    FreeAndNil(FTransport);
  inherited Destroy;
end;

procedure TRpcServerBase.Log(const Message: string);
begin
  if Assigned(FOnLog) then
    FOnLog(Message);
end;

procedure TRpcServerBase.LogFmt(const Fmt: string; const Args: array of const);
begin
  if Assigned(FOnLog) then
    FOnLog(Format(Fmt, Args));
end;

procedure TRpcServerBase.RequireTransport(const Context: string);
begin
  if FTransport = nil then
    raise ERpcError.CreateFmt('%s requires a non-nil TRpcTransport instance.', [Context]);
end;

function TRpcServerBase.GetIdleTickTimeoutMs: Integer;
begin
  Result := -1;
end;

procedure TRpcServerBase.DoIdleTick;
begin
end;

function TRpcServerBase.IsLoopStopped: Boolean;
begin
  Result := False;
end;

function TRpcServerBase.WaitWithIdleTicks: Boolean;
var
  TickMs: Integer;
begin
  if IsLoopStopped then
    Exit(False);

  TickMs := GetIdleTickTimeoutMs;
  if TickMs >= 0 then
  begin
    while not FTransport.WaitForInput(TickMs) do
    begin
      DoIdleTick;
      if IsLoopStopped then
        Exit(False);
      TickMs := GetIdleTickTimeoutMs;
      if TickMs < 0 then
        Break;
    end;
  end;
  Result := not IsLoopStopped;
end;

function TRpcServerBase.Run: Integer;
begin
  RequireTransport(ClassName + '.Run');
  while ProcessSingleMessage do
    ;
  Result := FExitCode;
end;

end.
