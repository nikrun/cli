unit nik.git;

{ Pure Git commit-hash and ref-name validation primitives, independent of repositories, caches,
  and packages. }

interface

uses
  SysUtils;

{ True for a commit id or a prefix of one: 7 to 40 hex digits, blanks around ignored. }
function IsHexCommitSpecifier(const Spec: string): Boolean;
{ True for a whole commit id: exactly 40 hex digits. }
function IsFullHexCommit(const S: string): Boolean;
function NormalizeHexCommit(const Spec: string): string;
function IsValidBranchName(const Name: string): Boolean;
function IsValidTagName(const Name: string): Boolean;

implementation

uses
  nik.types;

function IsHexChar(Ch: Char): Boolean; inline;
begin
  Result := ((Ch >= '0') and (Ch <= '9')) or
            ((Ch >= 'a') and (Ch <= 'f')) or
            ((Ch >= 'A') and (Ch <= 'F'));
end;

function IsHexCommitSpecifier(const Spec: string): Boolean;
var
  S: string;
  I: Integer;
begin
  S := Trim(Spec);
  if (Length(S) < 7) or (Length(S) > 40) then
    Exit(False);
  for I := 1 to Length(S) do
    if not IsHexChar(S[I]) then
      Exit(False);
  Result := True;
end;

function IsFullHexCommit(const S: string): Boolean;
var
  I: Integer;
begin
  if Length(S) <> 40 then
    Exit(False);
  for I := 1 to 40 do
    if not IsHexChar(S[I]) then
      Exit(False);
  Result := True;
end;

function NormalizeHexCommit(const Spec: string): string;
begin
  Result := LowerCase(Trim(Spec));
end;

function IsValidGitRefSegmentName(const Name: string): Boolean;
var
  S: string;
  I: Integer;
  Ch: Char;
begin
  S := Trim(Name);
  // The name reaches `git ls-remote` / `git fetch`: it must never look like an option, a path escape
  // or a revision expression.
  if (S = '') or (S[1] = '-') or (S[1] = '/') or (S[1] = '.') or
     (S[Length(S)] = '/') or (S[Length(S)] = '.') or
     (Pos('..', S) > 0) or (Pos('//', S) > 0) or (Pos('@{', S) > 0) or
     (Copy(S, Length(S) - 4, 5) = '.lock') then
    Exit(False);
  for I := 1 to Length(S) do
  begin
    Ch := S[I];
    if not (IsAsciiDigit(Ch) or ((Ch >= 'a') and (Ch <= 'z')) or ((Ch >= 'A') and (Ch <= 'Z')) or
            (Ch = '-') or (Ch = '_') or (Ch = '.') or (Ch = '/')) then
      Exit(False);
  end;
  Result := True;
end;

function IsValidBranchName(const Name: string): Boolean;
begin
  Result := IsValidGitRefSegmentName(Name);
end;

function IsValidTagName(const Name: string): Boolean;
begin
  Result := IsValidGitRefSegmentName(Name);
end;

end.
