program sleeper;
uses SysUtils;
var
  I: Integer;
begin
  for I := 1 to ParamCount do
    if ParamStr(I) = '-Cn' then
    begin
      if SameText(ExtractFileName(ParamStr(ParamCount)), 'main.pas') then
        Sleep(30000);
      Halt(0);
    end;
  Halt(1);
end.
