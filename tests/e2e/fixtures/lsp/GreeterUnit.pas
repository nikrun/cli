unit GreeterUnit;
{$mode objfpc}{$H+}
interface

/// Builds a friendly greeting string for the given user.
function BuildGreeting(const AName: string): string;

implementation

function BuildGreeting(const AName: string): string;
begin
  Result := 'Hello, ' + AName;
end;

end.
