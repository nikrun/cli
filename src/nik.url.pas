unit nik.url;

{ Splitting of absolute URLs, scheme://[userinfo@]host[:port]/path, for the places that read repository
  and archive URLs: dependencies of nik.yaml, package ids, the archives of Git hosts and 'nik run' sources. }

interface

uses
  SysUtils;

type
  TUrlParts = record
    Scheme: string;   // lower case
    UserInfo: string; // the part before '@', '' without one
    Host: string;     // lower case; an IPv6 address keeps its brackets
    Port: string;     // '' without one
    Path: string;     // from the '/' after the host on, '' without one; query and fragment stay in it
    { The host with ':<port>' unless the port is missing or the default one of the scheme. }
    function HostAndPort: string;
  end;

{ Splits Url; False when it has no 'scheme://'. A file:// URL has an empty host. }
function TryParseUrl(const Url: string; out Parts: TUrlParts): Boolean;

implementation

function DefaultPortOf(const Scheme: string): string;
begin
  if Scheme = 'https' then
    Result := '443'
  else if Scheme = 'http' then
    Result := '80'
  else if Scheme = 'ssh' then
    Result := '22'
  else
    Result := '';
end;

function TUrlParts.HostAndPort: string;
begin
  Result := Host;
  if (Port <> '') and (Port <> DefaultPortOf(Scheme)) then
    Result := Result + ':' + Port;
end;

function TryParseUrl(const Url: string; out Parts: TUrlParts): Boolean;
var
  SchemeSep, SlashPos, AtPos, Close: Integer;
  Rest, Authority, HostPort: string;
begin
  Parts := Default(TUrlParts);
  SchemeSep := Pos('://', Url);
  if SchemeSep <= 1 then
    Exit(False);
  Parts.Scheme := LowerCase(Copy(Url, 1, SchemeSep - 1));
  Rest := Copy(Url, SchemeSep + 3, MaxInt);
  SlashPos := Pos('/', Rest);
  if SlashPos > 0 then
  begin
    Authority := Copy(Rest, 1, SlashPos - 1);
    Parts.Path := Copy(Rest, SlashPos, MaxInt);
  end
  else
    Authority := Rest;

  AtPos := LastDelimiter('@', Authority);
  Parts.UserInfo := Copy(Authority, 1, AtPos - 1);
  HostPort := Copy(Authority, AtPos + 1, MaxInt);
  if (HostPort <> '') and (HostPort[1] = '[') then
  begin
    // [IPv6]:port: the colons of the address are no port separator
    Close := Pos(']', HostPort);
    if Close = 0 then
      Close := Length(HostPort);
    Parts.Host := Copy(HostPort, 1, Close);
    if Copy(HostPort, Close + 1, 1) = ':' then
      Parts.Port := Copy(HostPort, Close + 2, MaxInt);
  end
  else if Pos(':', HostPort) > 0 then
  begin
    Parts.Host := Copy(HostPort, 1, Pos(':', HostPort) - 1);
    Parts.Port := Copy(HostPort, Pos(':', HostPort) + 1, MaxInt);
  end
  else
    Parts.Host := HostPort;
  Parts.Host := LowerCase(Parts.Host);
  Result := True;
end;

end.
