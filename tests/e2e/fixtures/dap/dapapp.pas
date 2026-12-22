program dapapp;
{$mode objfpc}{$H+}

type
  TInner = class
    Value: Integer;
  end;

  TOuter = class
    Inner: TInner;
  end;

procedure Run(const Mode: string);
var
  Outer: TOuter;
  I, Total: Integer;
  Line: string;
begin
  Outer := TOuter.Create;
  Outer.Inner := TInner.Create;
  Outer.Inner.Value := 42;
  Total := 0;
  for I := 1 to 10 do
    Total := Total + I; // @loop
  WriteLn('Total: ', Total); // @total
  if Mode = 'input' then // @afterTotal
  begin
    ReadLn(Line);
    WriteLn('Got: ', Line);
  end;
  Outer.Inner.Free;
  Outer.Free;
end;

function Twice(N: Integer): Integer;
begin
  Result := N * 2; // @twice
end;

begin
  WriteLn('Args: [', ParamStr(1), '] [', ParamStr(2), ']'); // @main
  Run(ParamStr(1));
  WriteLn('Twice: ', Twice(21));
end.
