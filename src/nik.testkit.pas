unit nik.testkit;

{$mode objfpc}{$H+}

{ Helpers shared by the unit tests (not part of nik). }

interface

{ Path of a new, not yet existing directory in the system temp directory: Prefix plus a GUID, so that
  parallel test runs never share a directory. }
function UniqueTempDir(const Prefix: string): string;

implementation

uses
  SysUtils;

function UniqueTempDir(const Prefix: string): string;
var
  Guid: TGUID;
  Text: string;
begin
  if CreateGUID(Guid) <> 0 then
    raise Exception.Create('CreateGUID failed');
  Text := LowerCase(GUIDToString(Guid));
  // '{xxxxxxxx-...}' without the braces
  Text := Copy(Text, 2, Length(Text) - 2);
  Result := IncludeTrailingPathDelimiter(GetTempDir(False)) + Prefix + '-' + Text;
end;

end.
