unit nikrun.rpc.uri;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

function FilePathToUri(const FilePath: string): string;
function TryUriToFilePath(const Uri: string; out FilePath: string): Boolean;
function UriToFilePath(const Uri: string): string;
function NormalizeDocumentUri(const Uri: string): string;
{ The key under which two URIs of one document match: the normalized URI, its case folded only where file
  names ignore case by default (Windows, macOS), so /A.pas and /a.pas stay two documents on Linux. }
function DocumentUriKey(const Uri: string): string;

implementation

function IsUnreservedUriChar(Ch: Char): Boolean; inline;
begin
  Result :=
    ((Ch >= 'A') and (Ch <= 'Z')) or
    ((Ch >= 'a') and (Ch <= 'z')) or
    ((Ch >= '0') and (Ch <= '9')) or
    (Ch = '-') or (Ch = '.') or (Ch = '_') or (Ch = '~') or (Ch = '/');
end;

function HexVal(Ch: Char): Integer; inline;
begin
  if (Ch >= '0') and (Ch <= '9') then
    Result := Ord(Ch) - Ord('0')
  else if (Ch >= 'A') and (Ch <= 'F') then
    Result := Ord(Ch) - Ord('A') + 10
  else if (Ch >= 'a') and (Ch <= 'f') then
    Result := Ord(Ch) - Ord('a') + 10
  else
    Result := -1;
end;

function PercentEncodePath(const RawPath: string): string;
const
  HEX_DIGITS: array[0..15] of Char = '0123456789ABCDEF';
var
  I, OutLen: Integer;
  B: Byte;
  Ch: Char;
begin
  Result := '';
  SetLength(Result, Length(RawPath) * 3);
  OutLen := 0;
  for I := 1 to Length(RawPath) do
  begin
    Ch := RawPath[I];
    if IsUnreservedUriChar(Ch) then
    begin
      Inc(OutLen);
      Result[OutLen] := Ch;
    end
    else
    begin
      B := Byte(Ch);
      Inc(OutLen);
      Result[OutLen] := '%';
      Inc(OutLen);
      Result[OutLen] := HEX_DIGITS[(B shr 4) and $0F];
      Inc(OutLen);
      Result[OutLen] := HEX_DIGITS[B and $0F];
    end;
  end;
  SetLength(Result, OutLen);
end;

function PercentDecode(const Encoded: string): string;
var
  I, OutLen, HiNibble, LoNibble: Integer;
begin
  Result := '';
  SetLength(Result, Length(Encoded));
  OutLen := 0;
  I := 1;
  while I <= Length(Encoded) do
  begin
    if (Encoded[I] = '%') and (I + 2 <= Length(Encoded)) then
    begin
      HiNibble := HexVal(Encoded[I + 1]);
      LoNibble := HexVal(Encoded[I + 2]);
      if (HiNibble >= 0) and (LoNibble >= 0) then
      begin
        Inc(OutLen);
        Result[OutLen] := Char((HiNibble shl 4) or LoNibble);
        Inc(I, 3);
        Continue;
      end;
    end;
    Inc(OutLen);
    Result[OutLen] := Encoded[I];
    Inc(I);
  end;
  SetLength(Result, OutLen);
end;

function IsAsciiAlpha(Ch: Char): Boolean; inline;
begin
  Result := ((Ch >= 'A') and (Ch <= 'Z')) or ((Ch >= 'a') and (Ch <= 'z'));
end;

function FilePathToUri(const FilePath: string): string;
var
  Normalized, Authority, PathPart: string;
  I, SlashPos: Integer;
  DriveLetter: Char;
begin
  if Trim(FilePath) = '' then
    Exit('');

  Normalized := FilePath;
  for I := 1 to Length(Normalized) do
    if Normalized[I] = '\' then
      Normalized[I] := '/';

  // Windows UNC path: //server/share/path -> file://server/share/path
  if (Length(Normalized) >= 3) and (Normalized[1] = '/') and (Normalized[2] = '/') and
     (Normalized[3] <> '/') then
  begin
    PathPart := Copy(Normalized, 3, MaxInt);
    SlashPos := Pos('/', PathPart);
    if SlashPos > 0 then
    begin
      Authority := Copy(PathPart, 1, SlashPos - 1);
      PathPart := Copy(PathPart, SlashPos, MaxInt);
    end
    else
    begin
      Authority := PathPart;
      PathPart := '/';
    end;
    Exit('file://' + LowerCase(Authority) + PercentEncodePath(PathPart));
  end;

  // Windows drive path: C:/dir/file.pas -> file:///c:/dir/file.pas
  if (Length(Normalized) >= 2) and IsAsciiAlpha(Normalized[1]) and (Normalized[2] = ':') then
  begin
    DriveLetter := LowerCase(Normalized[1]);
    PathPart := Copy(Normalized, 3, MaxInt);
    if (PathPart = '') or (PathPart[1] <> '/') then
      PathPart := '/' + PathPart;
    Exit('file:///' + DriveLetter + ':' + PercentEncodePath(PathPart));
  end;

  // POSIX absolute path: /home/user/file.pas -> file:///home/user/file.pas
  if Normalized[1] <> '/' then
    Normalized := '/' + Normalized;
  Result := 'file://' + PercentEncodePath(Normalized);
end;

function TryUriToFilePath(const Uri: string; out FilePath: string): Boolean;
const
  FILE_SCHEME = 'file://';
var
  Rest, Authority, RawPath, Decoded: string;
  SlashPos, QueryPos, FragPos, I: Integer;
  {$IFNDEF WINDOWS}
  IsWinStylePath: Boolean;
  {$ENDIF}
begin
  FilePath := '';
  Result := False;
  if Length(Uri) < Length(FILE_SCHEME) then
    Exit;
  if not SameText(Copy(Uri, 1, Length(FILE_SCHEME)), FILE_SCHEME) then
    Exit;

  Rest := Copy(Uri, Length(FILE_SCHEME) + 1, MaxInt);
  FragPos := Pos('#', Rest);
  if FragPos > 0 then
    Rest := Copy(Rest, 1, FragPos - 1);
  QueryPos := Pos('?', Rest);
  if QueryPos > 0 then
    Rest := Copy(Rest, 1, QueryPos - 1);

  if Rest = '' then
    Exit;

  if Rest[1] = '/' then
  begin
    Authority := '';
    RawPath := Rest;
  end
  else
  begin
    SlashPos := Pos('/', Rest);
    if SlashPos > 0 then
    begin
      Authority := PercentDecode(Copy(Rest, 1, SlashPos - 1));
      RawPath := Copy(Rest, SlashPos, MaxInt);
    end
    else
    begin
      Authority := PercentDecode(Rest);
      RawPath := '/';
    end;
    if SameText(Authority, 'localhost') then
      Authority := '';
  end;

  Decoded := PercentDecode(RawPath);
  if Authority = '' then
  begin
    while (Length(Decoded) > 1) and (Decoded[1] = '/') and (Decoded[2] = '/') do
      Delete(Decoded, 1, 1);
  end;

  // Strip leading '/' before a Windows drive letter: /c:/foo or /C:/foo -> C:/foo
  {$IFNDEF WINDOWS}
  IsWinStylePath := False;
  {$ENDIF}
  if (Authority = '') and (Length(Decoded) >= 3) and (Decoded[1] = '/') and
     IsAsciiAlpha(Decoded[2]) and (Decoded[3] = ':') then
  begin
    Delete(Decoded, 1, 1);
    Decoded[1] := UpCase(Decoded[1]);
    {$IFNDEF WINDOWS}
    IsWinStylePath := True;
    {$ENDIF}
  end;

  if Authority <> '' then
  begin
    // UNC path
    {$IFDEF WINDOWS}
    FilePath := '\\' + Authority + Decoded;
    for I := 1 to Length(FilePath) do
      if FilePath[I] = '/' then
        FilePath[I] := '\';
    {$ELSE}
    FilePath := '//' + Authority + Decoded;
    {$ENDIF}
    Exit(True);
  end;

  {$IFDEF WINDOWS}
  for I := 1 to Length(Decoded) do
    if Decoded[I] = '/' then
      Decoded[I] := '\';
  {$ELSE}
  if IsWinStylePath then
  begin
    // Preserve clean forward slashes when testing Windows URIs on POSIX hosts
    for I := 1 to Length(Decoded) do
      if Decoded[I] = '\' then
        Decoded[I] := '/';
  end;
  {$ENDIF}

  FilePath := Decoded;
  Result := FilePath <> '';
end;

function UriToFilePath(const Uri: string): string;
begin
  if not TryUriToFilePath(Uri, Result) then
    Result := '';
end;

function NormalizeDocumentUri(const Uri: string): string;
var
  LocalPath: string;
begin
  if TryUriToFilePath(Uri, LocalPath) then
    Result := FilePathToUri(LocalPath)
  else
    Result := Trim(Uri);
end;

function DocumentUriKey(const Uri: string): string;
begin
  Result := NormalizeDocumentUri(Uri);
  {$IF DEFINED(WINDOWS) or DEFINED(DARWIN)}
  Result := LowerCase(Result);
  {$ENDIF}
end;

end.
