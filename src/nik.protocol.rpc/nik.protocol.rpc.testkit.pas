unit nik.protocol.rpc.testkit;

{ Test support for the protocol servers: a transport whose input fails and a list that collects log lines. }

interface

uses
  SysUtils, Classes, nik.protocol.rpc.transport;

type
  { A transport whose input fails with an EStreamError on every read, as a broken pipe does. }
  TBrokenTransport = class(TRpcTransport)
  private
    FWritten: TStringList;
  protected
    procedure DoWriteMessage(const Payload: string); override;
  public
    constructor Create;
    destructor Destroy; override;
    function ReadMessage(out Payload: string): Boolean; override;
    property Written: TStringList read FWritten;
  end;

  { Collects the lines a server logs; Add fits the OnLog events of the servers. }
  TLogLines = class
  private
    FLines: TStringList;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Add(const Message: string);
    { True when a line contains Part. }
    function Contains(const Part: string): Boolean;
    property Lines: TStringList read FLines;
  end;

implementation

constructor TBrokenTransport.Create;
begin
  inherited Create;
  FWritten := TStringList.Create;
end;

destructor TBrokenTransport.Destroy;
begin
  FWritten.Free;
  inherited Destroy;
end;

procedure TBrokenTransport.DoWriteMessage(const Payload: string);
begin
  FWritten.Add(Payload);
end;

function TBrokenTransport.ReadMessage(out Payload: string): Boolean;
begin
  Payload := '';
  raise EStreamError.Create('The pipe is broken.');
end;

constructor TLogLines.Create;
begin
  inherited Create;
  FLines := TStringList.Create;
end;

destructor TLogLines.Destroy;
begin
  FLines.Free;
  inherited Destroy;
end;

procedure TLogLines.Add(const Message: string);
begin
  FLines.Add(Message);
end;

function TLogLines.Contains(const Part: string): Boolean;
var
  I: Integer;
begin
  for I := 0 to FLines.Count - 1 do
    if Pos(Part, FLines[I]) > 0 then
      Exit(True);
  Result := False;
end;

end.
