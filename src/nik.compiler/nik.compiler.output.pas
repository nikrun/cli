unit nik.compiler.output;

{ Where the compiler writes the program or library of a build. }

interface

uses
  nik.platform, nik.compiler.types;

{ The full path of the binary RawOutput (relative to ProjectDir) names for TargetOs: with the file extension,
  and for a library the 'lib' prefix, of that system unless RawOutput already has the extension of a binary.
  '' for a check-only run without output. }
function ResolveOutputBinaryPath(const ProjectDir, RawOutput: string; TargetOs: TOs;
  ArtifactKind: TCompileArtifactKind): string;

implementation

uses
  SysUtils, nik.types, nik.paths;

function EnsureLibPrefix(const BaseName: string): string;
begin
  if (Length(BaseName) >= 3) and (Copy(LowerCase(BaseName), 1, 3) = 'lib') then
    Result := BaseName
  else
    Result := 'lib' + BaseName;
end;

function IsKnownArtifactExtension(const ExtLower: string): Boolean;
const
  KNOWN: array[0..11] of string = (
    '.exe', '.dll', '.so', '.dylib', '.bin', '.out', '.elf', '.com', '.wasm', '.a', '.lib', '.o');
var
  I: Integer;
begin
  for I := Low(KNOWN) to High(KNOWN) do
    if KNOWN[I] = ExtLower then
      Exit(True);
  Result := False;
end;

{$push}{$warn 6018 off}
function ResolveOutputBinaryPath(const ProjectDir, RawOutput: string; TargetOs: TOs;
  ArtifactKind: TCompileArtifactKind): string;
var
  Ext, DirPart, FilePart, LibPrefix, LibExt: string;
  Plat: TPlatform;
begin
  if (ArtifactKind = cakCheckOnly) and (Trim(RawOutput) = '') then
    Exit('');

  Result := ResolveRelativePath(ProjectDir, RawOutput);
  Ext := LowerCase(ExtractFileExt(Result));
  // A dot inside the name ("Acme.Tools") is not a file extension: only an extension of a known
  // artifact kind counts as already given. A check-only run keeps any extension.
  if (Ext <> '') and ((ArtifactKind = cakCheckOnly) or IsKnownArtifactExtension(Ext)) then
    Exit;

  Plat := TPlatform.Create(caUnknown, TargetOs);
  case ArtifactKind of
    cakSharedLibrary:
      begin
        DirPart := ExtractFileDir(Result);
        FilePart := ExtractFileName(Result);
        LibPrefix := Plat.SharedLibPrefix;
        LibExt := Plat.SharedLibExt;
        if LibExt = '' then
        begin
          LibPrefix := PlatformX86_64Linux.SharedLibPrefix;
          LibExt := PlatformX86_64Linux.SharedLibExt;
        end;
        if LibPrefix <> '' then
          FilePart := EnsureLibPrefix(FilePart);
        Result := JoinPath(DirPart, FilePart + LibExt);
      end;
    cakExecutable, cakCheckOnly:
      Result := Result + Plat.ExecutableExt;
  else
    raise ENikError.CreateFmt('Unsupported TCompileArtifactKind ordinal: %d', [Ord(ArtifactKind)]);
  end;
end;
{$pop}

end.
