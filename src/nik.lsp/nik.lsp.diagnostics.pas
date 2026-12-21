unit nik.lsp.diagnostics;

{ Diagnostics per file: what a compiler check reported, and what the check of the whole project last said about
  each file. }

interface

uses
  nik.protocol.rpc.lsp.types;

type
  TNikFileDiagnostics = record
    NormalizedKey: string;
    Uri: string;
    Diagnostics: TLspDiagnosticArray;
  end;
  TNikFileDiagnosticsArray = array of TNikFileDiagnostics;

  { What the project check last reported per file. The compiler reports a unit only when it compiles it, not
    when it takes it from its .ppu: a run replaces the entries of the files it compiled or reported, and the
    other files keep theirs as long as they are unchanged. }
  TNikProjectDiagnosticsStore = class
  private
    FEntries: TNikFileDiagnosticsArray;
    FAges: array of TDateTime;
    function IndexOf(const Key: string): Integer;
  public
    { Batches: CollectDiagnostics of a run with IncludeCompiledFiles, also of a run that was stopped (the
      units it finished have their .ppu and are not compiled again). }
    procedure Update(const Batches: TNikFileDiagnosticsArray);
    { The entries with diagnostics; drops those whose file changed or disappeared since. }
    function Current: TNikFileDiagnosticsArray;
    procedure Clear;
  end;

{ The index of the file NormalizedKey in Files; it is added with Uri and no diagnostics when it is missing. }
function FindOrAddFile(var Files: TNikFileDiagnosticsArray; const NormalizedKey, Uri: string): Integer;

{ Adds Diagnostic to the file NormalizedKey in Files, which is added with Uri when it is missing. }
procedure AddFileDiagnostic(var Files: TNikFileDiagnosticsArray; const NormalizedKey, Uri: string;
  const Diagnostic: TLspDiagnostic);

{ Shown followed by the diagnostics of Added that are not in it yet (same range, severity and message). }
function MergeLspDiagnostics(const Shown, Added: TLspDiagnosticArray): TLspDiagnosticArray;

implementation

uses
  SysUtils, nik.protocol.rpc.uri;

function FindOrAddFile(var Files: TNikFileDiagnosticsArray; const NormalizedKey, Uri: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Files) do
    if Files[I].NormalizedKey = NormalizedKey then
      Exit(I);
  Result := Length(Files);
  SetLength(Files, Result + 1);
  Files[Result].NormalizedKey := NormalizedKey;
  Files[Result].Uri := Uri;
  Files[Result].Diagnostics := nil;
end;

procedure AddFileDiagnostic(var Files: TNikFileDiagnosticsArray; const NormalizedKey, Uri: string;
  const Diagnostic: TLspDiagnostic);
var
  Idx, Count: Integer;
begin
  Idx := FindOrAddFile(Files, NormalizedKey, Uri);
  Count := Length(Files[Idx].Diagnostics);
  SetLength(Files[Idx].Diagnostics, Count + 1);
  Files[Idx].Diagnostics[Count] := Diagnostic;
end;

function SameLspDiagnostic(const A, B: TLspDiagnostic): Boolean;
begin
  Result := (A.Range.StartPos.Line = B.Range.StartPos.Line) and
            (A.Range.StartPos.Character = B.Range.StartPos.Character) and
            (A.Range.EndPos.Line = B.Range.EndPos.Line) and
            (A.Range.EndPos.Character = B.Range.EndPos.Character) and
            (A.Severity = B.Severity) and (A.Message = B.Message) and (A.Tags = B.Tags);
end;

function MergeLspDiagnostics(const Shown, Added: TLspDiagnosticArray): TLspDiagnosticArray;
var
  I, J: Integer;
  Known: Boolean;
begin
  Result := Copy(Shown);
  for I := 0 to High(Added) do
  begin
    Known := False;
    for J := 0 to High(Result) do
      if SameLspDiagnostic(Result[J], Added[I]) then
      begin
        Known := True;
        Break;
      end;
    if not Known then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Added[I];
    end;
  end;
end;

{ TNikProjectDiagnosticsStore }

function FileChangeTime(const Uri: string; out Age: TDateTime): Boolean;
begin
  Age := 0;
  Result := FileAge(UriToFilePath(Uri), Age);
end;

function TNikProjectDiagnosticsStore.IndexOf(const Key: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FEntries) do
    if FEntries[I].NormalizedKey = Key then
      Exit(I);
  Result := -1;
end;

procedure TNikProjectDiagnosticsStore.Update(const Batches: TNikFileDiagnosticsArray);
var
  I, Idx: Integer;
  Age: TDateTime;
begin
  for I := 0 to High(Batches) do
  begin
    Idx := IndexOf(Batches[I].NormalizedKey);
    if Idx < 0 then
    begin
      Idx := Length(FEntries);
      SetLength(FEntries, Idx + 1);
      SetLength(FAges, Idx + 1);
    end;
    FEntries[Idx] := Batches[I];
    // A file that cannot be read is dropped by the next Current
    if not FileChangeTime(Batches[I].Uri, Age) then
      Age := -1;
    FAges[Idx] := Age;
  end;
end;

function TNikProjectDiagnosticsStore.Current: TNikFileDiagnosticsArray;
var
  I, Kept: Integer;
  Age: TDateTime;
begin
  Kept := 0;
  for I := 0 to High(FEntries) do
    if FileChangeTime(FEntries[I].Uri, Age) and (Age = FAges[I]) then
    begin
      FEntries[Kept] := FEntries[I];
      FAges[Kept] := FAges[I];
      Inc(Kept);
    end;
  SetLength(FEntries, Kept);
  SetLength(FAges, Kept);

  Result := nil;
  for I := 0 to High(FEntries) do
    if Length(FEntries[I].Diagnostics) > 0 then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := FEntries[I];
    end;
end;

procedure TNikProjectDiagnosticsStore.Clear;
begin
  FEntries := nil;
  FAges := nil;
end;

end.
