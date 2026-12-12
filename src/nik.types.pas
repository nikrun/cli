unit nik.types;

interface

uses
  SysUtils;

const
  ENV_NIKRUN_HOME = 'NIKRUN_HOME';
  ENV_SYSROOT     = 'NIKRUN_SYSROOT';

type
  ENikError = class(Exception)
  private
    FExitCode: Integer;
  public
    procedure AfterConstruction; override;
    constructor CreateWithCode(const AMsg: string; AExitCode: Integer);
    property ExitCode: Integer read FExitCode write FExitCode;
  end;

  TDownloadProgressProc = procedure(ABytesRead, ATotalBytes: Int64);

{ Appends Value to Items unless it is empty or already there (compared with or without case). }
procedure AppendUniqueString(var Items: TStringArray; const Value: string; IgnoreCase: Boolean);

implementation

procedure AppendUniqueString(var Items: TStringArray; const Value: string; IgnoreCase: Boolean);
var
  I, N: Integer;
begin
  if Value = '' then
    Exit;
  for I := 0 to High(Items) do
    if IgnoreCase then
    begin
      if SameText(Items[I], Value) then
        Exit;
    end
    else if Items[I] = Value then
      Exit;
  N := Length(Items);
  SetLength(Items, N + 1);
  Items[N] := Value;
end;

procedure ENikError.AfterConstruction;
begin
  inherited AfterConstruction;
  if FExitCode = 0 then
    FExitCode := 1;
end;

constructor ENikError.CreateWithCode(const AMsg: string; AExitCode: Integer);
begin
  inherited Create(AMsg);
  if AExitCode <> 0 then
    FExitCode := AExitCode
  else
    FExitCode := 1;
end;

end.
