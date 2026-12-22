program sleeper;
// The mock compiler of the lsp-check area: hangs on the check of main.pas and then marks its process with a
// file hanging-<process id> next to the program; every other call ends at once.
uses SysUtils;
var
  I: Integer;
begin
  for I := 1 to ParamCount do
    if ParamStr(I) = '-Cn' then
    begin
      if SameText(ExtractFileName(ParamStr(ParamCount)), 'main.pas') then
      begin
        FileClose(FileCreate(ExtractFilePath(ParamStr(0)) + 'hanging-' + IntToStr(GetProcessID)));
        Sleep(30000);
      end;
      Halt(0);
    end;
  Halt(1);
end.
