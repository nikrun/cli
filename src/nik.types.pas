unit nik.types;

interface

uses
  SysUtils, Classes;

const
  ENV_NIKRUN_HOME = 'NIKRUN_HOME';
  { The profile a project is built with when no other is named. }
  DefaultProfileName = 'debug';
  { The version of a project whose nik.yaml names none. }
  DefaultProjectVersion = '0.1.0';

type
  ENikError = class(Exception)
  private
    FExitCode: Integer;
  public
    procedure AfterConstruction; override;
    constructor CreateWithCode(const AMsg: string; AExitCode: Integer);
    constructor CreateWithCodeFmt(const Fmt: string; const Args: array of const; Code: Integer);
    property ExitCode: Integer read FExitCode write FExitCode;
  end;

  { An error at a place in a source file (nik.yaml, nik.lock, any YAML document): Path, Line (0 when the
    file as a whole is meant) and Detail; the message is '<Path>:<Line>: <Detail>'. }
  ESourceError = class(ENikError)
  private
    FPath: string;
    FLine: Integer;
    FDetail: string;
  public
    constructor CreateAt(const SourcePath: string; SourceLine: Integer; const SourceDetail: string);
    constructor CreateAtFmt(const SourcePath: string; SourceLine: Integer; const Fmt: string;
      const Args: array of const);
    property Path: string read FPath;
    property Line: Integer read FLine;
    property Detail: string read FDetail;
  end;

{ Raises ESourceError for Detail at Line (0 = none) of the file Path. }
procedure RaiseSourceError(const Path: string; Line: Integer; const Detail: string); overload;
procedure RaiseSourceError(const Path: string; Line: Integer; const Fmt: string;
  const Args: array of const); overload;

{ Appends Value to Items unless it is empty or already there (compared with or without case). }
procedure AppendUniqueString(var Items: TStringArray; const Value: string; IgnoreCase: Boolean);
{ Appends Value to Items, also when it is empty or already there. }
procedure AppendString(var Items: TStringArray; const Value: string);
{ An empty sorted list of keys, each once and compared byte by byte. For paths and URIs, which may be longer
  than the 255 characters a TFPHashList of Free Pascal 3.2.2 keeps of a key. }
function CreateKeyList: TStringList;

{ True when Text begins (ends) with Prefix (Suffix), ASCII letters compared without case. }
function StartsWithIgnoreCase(const Text, Prefix: string): Boolean;
function EndsWithIgnoreCase(const Text, Suffix: string): Boolean;

{ The items joined with ', '. }
function JoinCommaSeparated(const Items: array of string): string;

{ Character classes of ASCII text; bytes of UTF-8 sequences are in none of them. }
function IsAsciiDigit(Ch: Char): Boolean; inline;
function IsAsciiLetter(Ch: Char): Boolean; inline;
{ Digits only, at least one. }
function IsDigitsOnly(const S: string): Boolean;
{ A Pascal identifier starts with a letter or '_' and goes on with letters, digits and '_'. }
function IsPascalIdentStart(Ch: Char): Boolean; inline;
function IsPascalIdentChar(Ch: Char): Boolean; inline;
{ A blank inside a line: space or tab. }
function IsSpaceOrTab(Ch: Char): Boolean; inline;

implementation

procedure AppendUniqueString(var Items: TStringArray; const Value: string; IgnoreCase: Boolean);
var
  I, N: Integer;
begin
  if Value = '' then
    Exit;
  for I := 0 to High(Items) do
    if IgnoreCase then
    begin
      if SameText(Items[I], Value) then
        Exit;
    end
    else if Items[I] = Value then
      Exit;
  N := Length(Items);
  SetLength(Items, N + 1);
  Items[N] := Value;
end;

constructor ESourceError.CreateAt(const SourcePath: string; SourceLine: Integer; const SourceDetail: string);
begin
  if SourceLine > 0 then
    inherited Create(Format('%s:%d: %s', [SourcePath, SourceLine, SourceDetail]))
  else
    inherited Create(Format('%s: %s', [SourcePath, SourceDetail]));
  FPath := SourcePath;
  FLine := SourceLine;
  FDetail := SourceDetail;
end;

constructor ESourceError.CreateAtFmt(const SourcePath: string; SourceLine: Integer; const Fmt: string;
  const Args: array of const);
begin
  CreateAt(SourcePath, SourceLine, Format(Fmt, Args));
end;

function CreateKeyList: TStringList;
begin
  Result := TStringList.Create;
  Result.CaseSensitive := True;
  Result.UseLocale := False;
  Result.Sorted := True;
  Result.Duplicates := dupIgnore;
end;

procedure RaiseSourceError(const Path: string; Line: Integer; const Detail: string);
begin
  raise ESourceError.CreateAt(Path, Line, Detail);
end;

procedure RaiseSourceError(const Path: string; Line: Integer; const Fmt: string;
  const Args: array of const);
begin
  raise ESourceError.CreateAtFmt(Path, Line, Fmt, Args);
end;

procedure ENikError.AfterConstruction;
begin
  inherited AfterConstruction;
  if FExitCode = 0 then
    FExitCode := 1;
end;

constructor ENikError.CreateWithCode(const AMsg: string; AExitCode: Integer);
begin
  inherited Create(AMsg);
  if AExitCode <> 0 then
    FExitCode := AExitCode
  else
    FExitCode := 1;
end;

constructor ENikError.CreateWithCodeFmt(const Fmt: string; const Args: array of const; Code: Integer);
begin
  CreateWithCode(Format(Fmt, Args), Code);
end;

procedure AppendString(var Items: TStringArray; const Value: string);
var
  N: Integer;
begin
  N := Length(Items);
  SetLength(Items, N + 1);
  Items[N] := Value;
end;

function StartsWithIgnoreCase(const Text, Prefix: string): Boolean;
begin
  Result := (Length(Text) >= Length(Prefix)) and SameText(Copy(Text, 1, Length(Prefix)), Prefix);
end;

function EndsWithIgnoreCase(const Text, Suffix: string): Boolean;
begin
  Result := (Length(Text) >= Length(Suffix)) and
    SameText(Copy(Text, Length(Text) - Length(Suffix) + 1, Length(Suffix)), Suffix);
end;

function JoinCommaSeparated(const Items: array of string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(Items) do
  begin
    if I > 0 then
      Result := Result + ', ';
    Result := Result + Items[I];
  end;
end;

function IsAsciiDigit(Ch: Char): Boolean;
begin
  Result := (Ch >= '0') and (Ch <= '9');
end;

function IsAsciiLetter(Ch: Char): Boolean;
begin
  Result := ((Ch >= 'A') and (Ch <= 'Z')) or ((Ch >= 'a') and (Ch <= 'z'));
end;

function IsDigitsOnly(const S: string): Boolean;
var
  I: Integer;
begin
  if S = '' then
    Exit(False);
  for I := 1 to Length(S) do
    if not IsAsciiDigit(S[I]) then
      Exit(False);
  Result := True;
end;

function IsPascalIdentStart(Ch: Char): Boolean;
begin
  Result := IsAsciiLetter(Ch) or (Ch = '_');
end;

function IsPascalIdentChar(Ch: Char): Boolean;
begin
  Result := IsAsciiLetter(Ch) or IsAsciiDigit(Ch) or (Ch = '_');
end;

function IsSpaceOrTab(Ch: Char): Boolean;
begin
  Result := (Ch = ' ') or (Ch = #9);
end;

end.
