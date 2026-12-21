unit nik.lsp.manifest.keys.test;

{ fpcunit tests for the keys the language server knows in a section of nik.yaml. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TLspManifestKeysTests = class(TTestCase)
  published
    procedure TestKeysFollowTheSchema;
    procedure TestMarkdownNamesDefaultAndFlag;
  end;

implementation

uses
  nik.types, nik.manifest.schema, nik.lsp.manifest.document, nik.lsp.manifest.keys;

function NamesIn(const Path: array of string): string;
var
  Keys: TStringArray;
  Specs: TManifestKeySpecArray;
  I: Integer;
begin
  Keys := nil;
  for I := 0 to High(Path) do
    AppendString(Keys, Path[I]);
  Specs := KeysAllowedIn(TManifestSection.Create(Keys));
  Result := ' ';
  for I := 0 to High(Specs) do
    Result := Result + Specs[I].Name + ' ';
end;

procedure TLspManifestKeysTests.TestKeysFollowTheSchema;

  procedure CheckAll(const Path: array of string; Scope: TManifestScope);
  var
    Expected: TStringArray;
    Names: string;
    I: Integer;
  begin
    Expected := ManifestScopeKeys(Scope);
    Names := '';
    for I := 0 to High(Expected) do
      Names := Names + ' ' + Expected[I];
    AssertEquals(Names + ' ', NamesIn(Path));
  end;

begin
  CheckAll([], msDocRoot);
  CheckAll(['program'], msArtifact);
  CheckAll(['program', 'test'], msTest);
  CheckAll(['program', 'targets'], msTargets);
  CheckAll(['program', 'targets', 'linux'], msSubOverlay);
  CheckAll(['template'], msTemplateRoot);
  CheckAll(['template', 'profiles', 'x'], msTemplateSub);
  CheckAll(['program', 'build', 'warnings'], msWarnings);
  CheckAll(['program', 'dependencies', 'x'], msDependency);
  CheckAll(['program', 'windows', 'manifest'], msWindowsManifest);
  AssertEquals('a package has no entry', 0, Pos(' entry ', NamesIn(['package'])));
  AssertTrue('the built-in profiles', Pos(' release ', NamesIn(['program', 'profiles'])) > 0);
  AssertEquals('free names', ' ', NamesIn(['program', 'dependencies']));
end;

procedure TLspManifestKeysTests.TestMarkdownNamesDefaultAndFlag;
var
  Spec: TManifestKeySpec;
begin
  Spec := Default(TManifestKeySpec);
  Spec.Name := 'k';
  Spec.Summary := 'S.';
  AssertEquals('**`k`**'#10#10'S.', KeyMarkdown(Spec));
  Spec.TypeLabel := 'string';
  Spec.FpcFlagLabel := '-O';
  AssertEquals('**`k`** — *string*'#10#10'S.'#10#10'- **Compiler flag (`ppc*`):** `-O`', KeyMarkdown(Spec));
  Spec.DefaultLabel := 'd';
  Spec.DetailsMarkdown := 'More.';
  AssertEquals('**`k`** — *string*'#10#10'S.'#10#10'- **Default:** `d`'#10 +
    '- **Compiler flag (`ppc*`):** `-O`'#10#10'More.', KeyMarkdown(Spec));
end;

initialization
  RegisterTest(TLspManifestKeysTests);
end.
