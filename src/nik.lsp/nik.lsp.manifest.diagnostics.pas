unit nik.lsp.manifest.diagnostics;

{ Warnings for search paths in nik.yaml that lead to no directory, on the failing segment of the entry. }

interface

uses
  nik.manifest.types, nik.protocol.rpc.lsp.types, nik.protocol.rpc.lsp.documents;

{ Checks the lists that take part in a build of ProfileName (the default profile when empty) for the target of
  the project or of its tests; an overlay for another target may name directories that exist only there. Parsed
  is the manifest read from Source. }
function BuildManifestPathDiagnostics(const ManifestPath: string; Source: TLspDocument;
  const Parsed: TParsedManifest; const ProfileName: string): TLspDiagnosticArray;

implementation

uses
  SysUtils, nik.types, nik.host, nik.platform, nik.paths, nik.paths.patterns, nik.yaml.lexer,
  nik.manifest.resolve, nik.lsp.manifest.document, nik.lsp.manifest.dependencies, nik.lsp.manifest.folders;

type
  { A list whose entries are directories. }
  TSearchPathList = record
    BaseDir: string;   // what the entries are relative to
    FieldName: string; // as the messages name it
  end;

  TManifestPathChecker = class
  private
    FDoc: TManifestDocument;
    FParsed: TParsedManifest;
    FMainTarget: TPlatform;
    FTestTarget: TPlatform;
    FDiagnostics: TLspDiagnosticArray;
    function EffectiveTarget(const ProfileName: string; ForTest: Boolean): TPlatform;
    function TargetOverlay(const Selector: string): TManifestOverlay;
    function ProfileOverlay(const Name: string): TManifestOverlay;
    function TryFindOverlay(const Section: TManifestSection; out Overlay: TManifestOverlay): Boolean;
    function TryFindDependencyDir(const Overlay: TManifestOverlay; const Name: string; out Dir: string): Boolean;
    function TryFindList(const Field, DependencyName: string; const Overlay: TManifestOverlay;
      out List: TSearchPathList): Boolean;
    procedure Add(const Range: TLspRange; Severity: TLspDiagnosticSeverity; const Text: string);
    procedure CheckEntry(const Line: TManifestLine; const Raw: TYamlSpan; const List: TSearchPathList);
    procedure CheckFlowList(const Line: TManifestLine; const Value: TYamlSpan; const List: TSearchPathList);
    procedure CheckFlowDependency(const Line: TManifestLine; const Overlay: TManifestOverlay);
    procedure CheckLine(const Line: TManifestLine);
  public
    constructor Create(Doc: TManifestDocument; const Parsed: TParsedManifest; const ProfileName: string);
    procedure Run;
    property Diagnostics: TLspDiagnosticArray read FDiagnostics;
  end;

constructor TManifestPathChecker.Create(Doc: TManifestDocument; const Parsed: TParsedManifest;
  const ProfileName: string);
var
  Profile: string;
begin
  inherited Create;
  FDoc := Doc;
  FParsed := Parsed;
  Profile := Trim(ProfileName);
  if Profile = '' then
    Profile := DefaultProfileName;
  FMainTarget := EffectiveTarget(Profile, False);
  FTestTarget := EffectiveTarget(Profile, True);
end;

function TManifestPathChecker.EffectiveTarget(const ProfileName: string; ForTest: Boolean): TPlatform;
var
  Spec: string;
  Target: TPlatform;
begin
  Result := GetHostPlatform;
  try
    Spec := ResolveEffectiveTargetSpec(FParsed, ProfileName, ForTest);
    if (Spec <> '') and (not SameText(Spec, TargetNative)) and TPlatform.TryParse(Spec, Target) then
      Result := Target;
  except
    // An unknown profile has a diagnostic of its own; the paths are checked for the host then
    Result := GetHostPlatform;
  end;
end;

function TManifestPathChecker.TargetOverlay(const Selector: string): TManifestOverlay;
var
  Name: string;
  I: Integer;
begin
  Name := LowerCase(ResolveTargetTripletAlias(Trim(Selector)));
  for I := 0 to High(FParsed.Targets) do
    if FParsed.Targets[I].Name = Name then
      Exit(FParsed.Targets[I].Overlay);
  Result := Default(TManifestOverlay);
end;

function TManifestPathChecker.ProfileOverlay(const Name: string): TManifestOverlay;
var
  I: Integer;
begin
  for I := 0 to High(FParsed.Profiles) do
    if SameText(FParsed.Profiles[I].Name, Name) then
      Exit(FParsed.Profiles[I].Overlay);
  Result := Default(TManifestOverlay);
end;

{ The part of the manifest Section is in; False when it takes no part in the build. }
function TManifestPathChecker.TryFindOverlay(const Section: TManifestSection;
  out Overlay: TManifestOverlay): Boolean;
var
  Kind, Selector: string;
begin
  Result := True;
  Overlay := FParsed.Base;
  if not Section.IsOverlay then
    Exit;
  Kind := Section.Keys[1];
  if Kind = 'test' then
  begin
    Overlay := FParsed.Test;
    Exit(FParsed.HasTest);
  end;
  if Length(Section.Keys) < 3 then
    Exit;
  Selector := Section.Keys[2];
  if Kind = 'targets' then
  begin
    Overlay := TargetOverlay(Selector);
    Result := TargetSelectorMatches(Selector, FMainTarget) or
      (FParsed.HasTest and TargetSelectorMatches(Selector, FTestTarget));
  end
  else
    Overlay := ProfileOverlay(Selector);
end;

{ Overlay is the part of the manifest that declares the dependency Name. }
function TManifestPathChecker.TryFindDependencyDir(const Overlay: TManifestOverlay; const Name: string;
  out Dir: string): Boolean;
var
  I: Integer;
begin
  Dir := '';
  for I := 0 to High(Overlay.Dependencies) do
    if SameText(Overlay.Dependencies[I].Name, Name) then
    begin
      Dir := DependencyDir(FDoc, Overlay.Dependencies[I]);
      Break;
    end;
  Result := Dir <> '';
end;

function TManifestPathChecker.TryFindList(const Field, DependencyName: string; const Overlay: TManifestOverlay;
  out List: TSearchPathList): Boolean;
var
  Key: string;
begin
  List := Default(TSearchPathList);
  Key := Copy(Field, Pos('.', Field) + 1, MaxInt);
  if IsDirectoryListField(Field) then
  begin
    List.BaseDir := FDoc.ProjectDir;
    List.FieldName := Key;
    Exit(True);
  end;
  Result := MatchesAny(Field, ['depMapping.unitPaths', 'depMapping.includePaths', 'depMapping.excludePaths']) and
    TryFindDependencyDir(Overlay, DependencyName, List.BaseDir);
  List.FieldName := 'dependencies.' + DependencyName + '.' + Key;
end;

procedure TManifestPathChecker.Add(const Range: TLspRange; Severity: TLspDiagnosticSeverity; const Text: string);
var
  Diagnostic: TLspDiagnostic;
begin
  Diagnostic := Default(TLspDiagnostic);
  Diagnostic.Range := Range;
  Diagnostic.Severity := Severity;
  Diagnostic.Source := 'nik.yaml';
  Diagnostic.Message := Text;
  SetLength(FDiagnostics, Length(FDiagnostics) + 1);
  FDiagnostics[High(FDiagnostics)] := Diagnostic;
end;

procedure TManifestPathChecker.CheckEntry(const Line: TManifestLine; const Raw: TYamlSpan;
  const List: TSearchPathList);
var
  Entry: TYamlScalar;
  Check: TSearchDirectoryCheck;
  Range: TLspRange;
  Severity: TLspDiagnosticSeverity;
begin
  Entry := DecodeYamlScalar(Line.Text, Raw);
  if not NamesFolder(Entry.Text) then
    Exit;
  Range := Line.RangeOf(Entry.Source);
  if IsSearchPathPattern(Entry.Text) then
  begin
    if Length(MatchSearchPathPattern(List.BaseDir, Entry.Text)) = 0 then
      Add(Range, ldsWarning, Format('Pattern `%s` in `%s` matches no directory.',
        [Trim(Entry.Text), List.FieldName]));
    Exit;
  end;

  Check := InspectSearchDirectoryPath(List.BaseDir, Entry.Text);
  if Check.Status = sdsOk then
    Exit;
  if (Check.SegmentStartByte >= 1) and (Check.SegmentEndByte >= Check.SegmentStartByte) and
     (Check.SegmentEndByte <= Length(Entry.Text)) then
    Range := Line.RangeOf(Entry.SourceSpan(Check.SegmentStartByte, Check.SegmentEndByte));
  Severity := ldsWarning;
  if Check.Status = sdsNotDirectory then
    Severity := ldsError;
  Add(Range, Severity, FormatSearchDirectoryMessage(List.FieldName, Entry.Text, Check));
end;

procedure TManifestPathChecker.CheckFlowList(const Line: TManifestLine; const Value: TYamlSpan;
  const List: TSearchPathList);
var
  Items: TYamlSpanArray;
  I: Integer;
begin
  Items := Line.ItemsIn(Value);
  for I := 0 to High(Items) do
    CheckEntry(Line, Items[I], List);
end;

// 'name: {path: ../lib, unitPaths: [src]}'
procedure TManifestPathChecker.CheckFlowDependency(const Line: TManifestLine; const Overlay: TManifestOverlay);
var
  Entries: TManifestFlowEntryArray;
  List: TSearchPathList;
  I: Integer;
begin
  Entries := Line.EntriesIn(Line.Tokens.Value);
  for I := 0 to High(Entries) do
    if TryFindList('depMapping.' + Entries[I].KeyName, Line.KeyName, Overlay, List) then
      CheckFlowList(Line, Entries[I].Value, List);
end;

procedure TManifestPathChecker.CheckLine(const Line: TManifestLine);
var
  Section: TManifestSection;
  Overlay: TManifestOverlay;
  List: TSearchPathList;
begin
  Section := FDoc.SectionOf(Line);
  if MatchesAny(Section.RootArtifact, ['', 'template']) or not TryFindOverlay(Section, Overlay) then
    Exit;
  if Line.Tokens.IsSequenceItem then
  begin
    if TryFindList(Section.Name, Section.DependencyName, Overlay, List) then
      CheckEntry(Line, Line.Tokens.Item, List);
  end
  else if Section.Name = 'dependencies' then
    CheckFlowDependency(Line, Overlay)
  else if TryFindList(Section.Field(Line.KeyName), Section.DependencyName, Overlay, List) then
    CheckFlowList(Line, Line.Tokens.Value, List);
end;

procedure TManifestPathChecker.Run;
var
  I: Integer;
begin
  for I := 0 to FDoc.LineCount - 1 do
    if FDoc[I].Tokens.IsSequenceItem or (FDoc[I].IsEntry and FDoc[I].HasFlowValue) then
      CheckLine(FDoc[I]);
end;

function BuildManifestPathDiagnostics(const ManifestPath: string; Source: TLspDocument;
  const Parsed: TParsedManifest; const ProfileName: string): TLspDiagnosticArray;
var
  Doc: TManifestDocument;
  Checker: TManifestPathChecker;
begin
  Result := nil;
  Checker := nil;
  Doc := TManifestDocument.Create(Source, ManifestPath);
  try
    if (Doc.ProjectDir = '') or not DirectoryExists(Doc.ProjectDir) then
      Exit;
    Checker := TManifestPathChecker.Create(Doc, Parsed, ProfileName);
    Checker.Run;
    Result := Checker.Diagnostics;
  finally
    Checker.Free;
    Doc.Free;
  end;
end;

end.
