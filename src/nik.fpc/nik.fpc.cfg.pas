unit nik.fpc.cfg;

{ Writes a configuration file (fpc.cfg) so that the Free Pascal compiler reads its paths right. On Windows the
  compiler takes the file and its command line in the ANSI code page of the system. A UTF-8 byte order mark does
  not help: Free Pascal 3.2.2 and older builds of 3.3.1 reject the file then. }

interface

uses
  Classes;

{ Path as the compiler can read it: Path itself, on Windows its short (8.3) name when the ANSI code page has no
  character for a part of it. Raises ENikError when there is no such name either. }
function CompilerReadablePath(const Path: string): string;

{ Writes Lines to CfgPath, on Windows in the ANSI code page, unless the file already holds exactly that. The
  paths in Lines come from CompilerReadablePath. }
procedure WriteFpcCfg(const CfgPath: string; Lines: TStrings);

implementation

uses
  {$IFDEF WINDOWS}
  Windows, nik.types,
  {$ENDIF}
  nik.fs;

{$IFDEF WINDOWS}
{ Text in the ANSI code page. False when a character is missing there; Windows then puts a similar one (L for the
  Polish L with stroke) or '?' in its place. }
function TryToAnsi(const Text: string; out Ansi: RawByteString): Boolean;
begin
  Ansi := UTF8Encode(UnicodeString(Text));
  SetCodePage(Ansi, Windows.GetACP, True);
  Result := UnicodeString(Ansi) = UnicodeString(Text);
end;

{ The short name of Path, Path itself where the volume keeps none, '' when Path does not exist. }
function ShortPathName(const Path: string): string;
var
  Long, Short: UnicodeString;
  Len: DWORD;
begin
  Long := UnicodeString(Path);
  Len := GetShortPathNameW(PWideChar(Long), nil, 0);
  if Len = 0 then
    Exit('');
  SetLength(Short, Len);
  SetLength(Short, GetShortPathNameW(PWideChar(Long), PWideChar(Short), Len));
  Result := string(Short);
end;
{$ENDIF}

function CompilerReadablePath(const Path: string): string;
{$IFDEF WINDOWS}
var
  Ansi: RawByteString;
begin
  Result := Path;
  if TryToAnsi(Path, Ansi) then
    Exit;
  Result := ShortPathName(Path);
  if (Result = '') or (not TryToAnsi(Result, Ansi)) then
    raise ENikError.CreateFmt('Free Pascal cannot read the path `%s`: the Windows code page %d lacks some of its ' +
      'characters, and there is no short (8.3) name for it. Use a path without these characters, for the ' +
      'toolchain with `NIKRUN_HOME` or `--nikrun-home`.', [Path, Windows.GetACP]);
end;
{$ELSE}
begin
  Result := Path;
end;
{$ENDIF}

procedure WriteFpcCfg(const CfgPath: string; Lines: TStrings);
var
  Content: string;
  {$IFDEF WINDOWS}
  Ansi: RawByteString;
  {$ENDIF}
begin
  Content := Lines.Text;
  {$IFDEF WINDOWS}
  TryToAnsi(Content, Ansi);
  // The bytes, not a conversion back into the code page of string
  SetLength(Content, Length(Ansi));
  if Length(Ansi) > 0 then
    Move(Ansi[1], Content[1], Length(Ansi));
  {$ENDIF}
  WriteFileTextIfChanged(CfgPath, Content);
end;

end.
