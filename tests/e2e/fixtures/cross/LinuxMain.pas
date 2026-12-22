program cross_linux_hello;
uses
  cthreads, cwstring, SysUtils, Classes, nikmanifest;
var
  Out: string;
  SL: TStringList;
begin
  SL := TStringList.Create;
  try
    SL.Add(BuildTarget);
    {$IFDEF CROSS_LINUX_OK}SL.Add('CROSS_LINUX_OK');{$ENDIF}
    Out := StringReplace(Trim(SL.Text), LineEnding, '|', [rfReplaceAll]);
    WriteLn(Out);
  finally
    SL.Free;
  end;
end.
