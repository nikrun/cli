unit nik.testkit;

{$mode objfpc}{$H+}

{ Helpers shared by the unit tests (not part of nik). }

interface

{ Path of a new, not yet existing directory in the system temp directory: Prefix plus a GUID, so that
  parallel test runs never share a directory. }
function UniqueTempDir(const Prefix: string): string;

{ file:// URL of a local directory or file, in the form nik.yaml accepts (file:///c:/... on Windows). }
function FileUrl(const Path: string): string;

{ Runs git in Dir with a fixed test identity and without signing; raises on a non-zero exit code.
  Returns stdout and stderr together. }
function RunGit(const Dir: string; const Args: array of string): string;

implementation

uses
  SysUtils, Classes, Process, nik.paths;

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

function FileUrl(const Path: string): string;
var
  Norm: string;
begin
  Norm := StringReplace(ExpandFileName(Path), '\', '/', [rfReplaceAll]);
  if (Length(Norm) >= 2) and (Norm[2] = ':') then
    Result := 'file:///' + LowerCase(Norm[1]) + Copy(Norm, 2, MaxInt)
  else
    Result := 'file://' + Norm;
end;

function RunGit(const Dir: string; const Args: array of string): string;
var
  Proc: TProcess;
  Output: TStringStream;
  Buf: array[0..4095] of Byte;
  N, I: Integer;
begin
  Proc := TProcess.Create(nil);
  Output := TStringStream.Create('');
  try
    Proc.Executable := FindExecutableInPath('git');
    Proc.Parameters.Add('-C');
    Proc.Parameters.Add(Dir);
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('user.name=NikTest');
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('user.email=test@nikrun.dev');
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('commit.gpgsign=false');
    Proc.Parameters.Add('-c');
    Proc.Parameters.Add('tag.gpgSign=false');
    for I := Low(Args) to High(Args) do
      Proc.Parameters.Add(Args[I]);
    Proc.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    Proc.Execute;
    repeat
      N := Proc.Output.Read(Buf[0], SizeOf(Buf));
      if N > 0 then
        Output.WriteBuffer(Buf[0], N);
    until (N <= 0) and (not Proc.Running);
    Proc.WaitOnExit;
    Result := Output.DataString;
    if Proc.ExitStatus <> 0 then
      raise Exception.CreateFmt('git %s failed in %s: %s', [Args[0], Dir, Result]);
  finally
    Output.Free;
    Proc.Free;
  end;
end;

end.
