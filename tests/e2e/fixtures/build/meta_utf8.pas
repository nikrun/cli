program meta;
{$mode objfpc}{$H+}
uses {$IFDEF UNIX}cwstring,{$ENDIF} nikmanifest;
procedure WriteHex(const U: UnicodeString);
var
  I: Integer;
begin
  for I := 1 to Length(U) do
    Write(HexStr(Ord(U[I]), 4));
end;

var
  S: string;
begin
  WriteHex(UnicodeString(ProjectDescription));
  Write('|');
  S := ProjectAuthors;
  WriteHex(UnicodeString(S));
  WriteLn;
end.
