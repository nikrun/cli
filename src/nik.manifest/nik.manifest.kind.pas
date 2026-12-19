unit nik.manifest.kind;

{ The rules of the three artifact kinds of nik.yaml: program, library and package.

  A manifest record keeps its kind as the value TManifestKind; ArtifactKindOf gives the class with the
  rules of that kind. The classes have no state and are never created: their class methods are virtual,
  so TArtifactKind holds what the kinds share and each kind overrides what is its own. }

interface

uses
  SysUtils, nik.manifest.types, nik.compiler.types;

type
  TArtifactKind = class
  public
    class function Kind: TManifestKind; virtual; abstract;
    { The root key of nik.yaml ('program', 'library', 'package'). }
    class function Name: string; virtual; abstract;
    { False for a package: it compiles into other projects and has no entry, output or binary. }
    class function ProducesBinary: Boolean; virtual;
    { What the compiler builds from the entry; a package has no binary and raises ENikError. }
    class function BinaryArtifact: TCompileArtifactKind; virtual; abstract;
    { Whether ProjectName may name a project of this kind (it becomes a file or directory name). }
    class function IsValidName(const ProjectName: string): Boolean; virtual;
    { Whether the artifact root and its overlays may hold Key. }
    class function AllowsKey(const Key: string): Boolean; virtual;
    { Free Pascal supports the modes iso and extendedpascal for programs only. }
    class function SupportsIsoModes: Boolean; virtual;
    { Whether the binary is started by itself: nik run and nik debug start it, Windows gets its default
      application manifest. }
    class function IsRunnable: Boolean; virtual;
    { Checks the entry of a resolved manifest that is not built for 'nik test' and fills in the default
      output. Raises a manifest error at ManifestPath:RootLine when RequireEntry and no entry is set. }
    class procedure FinalizeEntryAndOutput(var Resolved: TResolvedManifest; const ManifestPath: string;
      RootLine: Integer; RequireEntry: Boolean); virtual;
  protected
    class function MissingEntryMessage(const ProfileName: string): string; virtual; abstract;
  end;

  TArtifactKindClass = class of TArtifactKind;

  TProgramKind = class(TArtifactKind)
  public
    class function Kind: TManifestKind; override;
    class function Name: string; override;
    class function BinaryArtifact: TCompileArtifactKind; override;
    class function SupportsIsoModes: Boolean; override;
    class function IsRunnable: Boolean; override;
  protected
    class function MissingEntryMessage(const ProfileName: string): string; override;
  end;

  TLibraryKind = class(TArtifactKind)
  public
    class function Kind: TManifestKind; override;
    class function Name: string; override;
    class function BinaryArtifact: TCompileArtifactKind; override;
  protected
    class function MissingEntryMessage(const ProfileName: string): string; override;
  end;

  TPackageKind = class(TArtifactKind)
  public
    class function Kind: TManifestKind; override;
    class function Name: string; override;
    class function ProducesBinary: Boolean; override;
    class function BinaryArtifact: TCompileArtifactKind; override;
    class function IsValidName(const ProjectName: string): Boolean; override;
    class procedure FinalizeEntryAndOutput(var Resolved: TResolvedManifest; const ManifestPath: string;
      RootLine: Integer; RequireEntry: Boolean); override;
  protected
    class function MissingEntryMessage(const ProfileName: string): string; override;
  end;

{ The rules of Kind. }
function ArtifactKindOf(Kind: TManifestKind): TArtifactKindClass;
{ True when the project resolves with its test section: when ForTest asks for the tests, and for a kind
  without a binary (a package) that has tests, because there is nothing else to build. }
function ResolvesForTests(const Parsed: TParsedManifest; ForTest: Boolean): Boolean;
{ The kind whose root key is RootKey ('program', 'library', 'package'); False for any other key. }
function FindArtifactKind(const RootKey: string; out Found: TArtifactKindClass): Boolean;

implementation

uses
  nik.types, nik.paths;

const
  ArtifactKinds: array[TManifestKind] of TArtifactKindClass = (TProgramKind, TLibraryKind, TPackageKind);

function ResolvesForTests(const Parsed: TParsedManifest; ForTest: Boolean): Boolean;
begin
  Result := ForTest or ((not ArtifactKindOf(Parsed.Kind).ProducesBinary) and Parsed.HasTest);
end;

function ArtifactKindOf(Kind: TManifestKind): TArtifactKindClass;
begin
  if (Ord(Kind) < Ord(Low(TManifestKind))) or (Ord(Kind) > Ord(High(TManifestKind))) then
    raise ENikError.CreateFmt('Unsupported TManifestKind ordinal: %d', [Ord(Kind)]);
  Result := ArtifactKinds[Kind];
end;

function FindArtifactKind(const RootKey: string; out Found: TArtifactKindClass): Boolean;
var
  Kind: TManifestKind;
begin
  for Kind := Low(TManifestKind) to High(TManifestKind) do
    if ArtifactKinds[Kind].Name = RootKey then
    begin
      Found := ArtifactKinds[Kind];
      Exit(True);
    end;
  Found := nil;
  Result := False;
end;

{ TArtifactKind }

class function TArtifactKind.ProducesBinary: Boolean;
begin
  Result := True;
end;

class function TArtifactKind.IsValidName(const ProjectName: string): Boolean;
begin
  Result := IsSafePathSegment(ProjectName);
end;

class function TArtifactKind.AllowsKey(const Key: string): Boolean;
begin
  Result := ProducesBinary or ((Key <> 'entry') and (Key <> 'output') and (Key <> 'windows'));
end;

class function TArtifactKind.SupportsIsoModes: Boolean;
begin
  Result := False;
end;

class function TArtifactKind.IsRunnable: Boolean;
begin
  Result := False;
end;

class procedure TArtifactKind.FinalizeEntryAndOutput(var Resolved: TResolvedManifest;
  const ManifestPath: string; RootLine: Integer; RequireEntry: Boolean);
begin
  if RequireEntry and (Trim(Resolved.Entry) = '') then
    RaiseSourceError(ManifestPath, RootLine, MissingEntryMessage(Resolved.ProfileName));
  if Trim(Resolved.Output) = '' then
    Resolved.Output := '.nik/bin/' + Resolved.ProjectName;
end;

{ TProgramKind }

class function TProgramKind.Kind: TManifestKind;
begin
  Result := mkProgram;
end;

class function TProgramKind.Name: string;
begin
  Result := 'program';
end;

class function TProgramKind.BinaryArtifact: TCompileArtifactKind;
begin
  Result := cakExecutable;
end;

class function TProgramKind.SupportsIsoModes: Boolean;
begin
  Result := True;
end;

class function TProgramKind.IsRunnable: Boolean;
begin
  Result := True;
end;

class function TProgramKind.MissingEntryMessage(const ProfileName: string): string;
begin
  Result := Format('Missing required ''program.entry'' (e.g. src/main.pas) for profile ''%s''.', [ProfileName]);
end;

{ TLibraryKind }

class function TLibraryKind.Kind: TManifestKind;
begin
  Result := mkLibrary;
end;

class function TLibraryKind.Name: string;
begin
  Result := 'library';
end;

class function TLibraryKind.BinaryArtifact: TCompileArtifactKind;
begin
  Result := cakSharedLibrary;
end;

class function TLibraryKind.MissingEntryMessage(const ProfileName: string): string;
begin
  Result := '''library'' requires ''entry'' (builds a native .dll/.so/.dylib). Did you mean ''package'' for a Pascal unit package?';
end;

{ TPackageKind }

class function TPackageKind.Kind: TManifestKind;
begin
  Result := mkPackage;
end;

class function TPackageKind.Name: string;
begin
  Result := 'package';
end;

class function TPackageKind.ProducesBinary: Boolean;
begin
  Result := False;
end;

class function TPackageKind.BinaryArtifact: TCompileArtifactKind;
begin
  // Never returned: the compiler does not see that the raise ends the call.
  Result := Default(TCompileArtifactKind);
  raise ENikError.Create('Cannot determine binary artifact kind for a source-only ''package'' manifest.');
end;

class function TPackageKind.IsValidName(const ProjectName: string): Boolean;
begin
  // A package name may carry an owner prefix ('owner/pkg').
  Result := IsSafeRelativePath(ProjectName) and (ProjectName = Trim(ProjectName));
end;

class procedure TPackageKind.FinalizeEntryAndOutput(var Resolved: TResolvedManifest;
  const ManifestPath: string; RootLine: Integer; RequireEntry: Boolean);
begin
  // A source unit package has no binary entry or output.
  Resolved.Entry := '';
  Resolved.Output := '';
end;

class function TPackageKind.MissingEntryMessage(const ProfileName: string): string;
begin
  Result := '';
end;

end.
