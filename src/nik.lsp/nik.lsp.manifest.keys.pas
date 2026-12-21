unit nik.lsp.manifest.keys;

{ The keys the manifest schema allows in a section of nik.yaml, and how hover and completion show one. }

interface

uses
  nik.manifest.schema, nik.lsp.manifest.document;

{ In schema order, without the keys the kind of the artifact has no use for; nil for a section with free keys. }
function KeysAllowedIn(const Section: TManifestSection): TManifestKeySpecArray;
function KeyMarkdown(const Spec: TManifestKeySpec): string;

implementation

uses
  nik.manifest.kind;

type
  TSectionScope = record
    Name: string;
    Scope: TManifestScope;
  end;

const
  SectionScopes: array[0..11] of TSectionScope = (
    (Name: 'root'; Scope: msDocRoot),
    (Name: 'artifact'; Scope: msArtifact),
    (Name: 'test'; Scope: msTest),
    (Name: 'subOverlay'; Scope: msSubOverlay),
    (Name: 'targets'; Scope: msTargets),
    (Name: 'toolchain'; Scope: msToolchain),
    (Name: 'build'; Scope: msBuild),
    (Name: 'warnings'; Scope: msWarnings),
    (Name: 'depMapping'; Scope: msDependency),
    (Name: 'windows'; Scope: msWindows),
    (Name: 'windows.info'; Scope: msWindowsInfo),
    (Name: 'windows.manifest'; Scope: msWindowsManifest));

function TryScopeOf(const Section: TManifestSection; out Scope: TManifestScope): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(SectionScopes) do
    if SectionScopes[I].Name = Section.Name then
    begin
      Scope := SectionScopes[I].Scope;
      if Section.RootArtifact = 'template' then
      begin
        if Scope = msArtifact then
          Scope := msTemplateRoot
        else if Scope = msSubOverlay then
          Scope := msTemplateSub;
      end;
      Exit(True);
    end;
  Scope := msDocRoot;
  Result := False;
end;

function KeysAllowedIn(const Section: TManifestSection): TManifestKeySpecArray;
var
  Scope: TManifestScope;
  Specs: TManifestKeySpecArray;
  Kind: TArtifactKindClass;
  HasKind: Boolean;
  I, Count: Integer;
begin
  Result := nil;
  // Profile names are free; the built-in ones are offered
  if Section.Name = 'profiles' then
    Exit(ManifestBuiltInProfileSpecs);
  if not TryScopeOf(Section, Scope) then
    Exit;
  Specs := ManifestScopeKeySpecs(Scope);
  HasKind := FindArtifactKind(Section.RootArtifact, Kind);
  SetLength(Result, Length(Specs));
  Count := 0;
  for I := 0 to High(Specs) do
    if (not HasKind) or Kind.AllowsKey(Specs[I].Name) then
    begin
      Result[Count] := Specs[I];
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

function KeyMarkdown(const Spec: TManifestKeySpec): string;
begin
  Result := '**`' + Spec.Name + '`**';
  if Spec.TypeLabel <> '' then
    Result := Result + ' — *' + Spec.TypeLabel + '*';
  Result := Result + #10#10 + Spec.Summary;
  if (Spec.DefaultLabel <> '') or (Spec.FpcFlagLabel <> '') then
    Result := Result + #10;
  if Spec.DefaultLabel <> '' then
    Result := Result + #10'- **Default:** `' + Spec.DefaultLabel + '`';
  if Spec.FpcFlagLabel <> '' then
    Result := Result + #10'- **Compiler flag (`ppc*`):** `' + Spec.FpcFlagLabel + '`';
  if Spec.DetailsMarkdown <> '' then
    Result := Result + #10#10 + Spec.DetailsMarkdown;
end;

end.
