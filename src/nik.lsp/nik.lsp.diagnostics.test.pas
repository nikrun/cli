unit nik.lsp.diagnostics.test;

{ fpcunit tests for the diagnostics per file and for what the project check last said about each file. }

interface

uses
  testregistry, nik.lsp.workspace.testkit;

type
  TLspDiagnosticsTests = class(TLspProjectTestCase)
  protected
    procedure SetUp; override;
  published
    procedure TestMergeAddsOnlyDiagnosticsNotShownYet;
    procedure TestStoreKeepsFilesTheRunDidNotCompile;
    procedure TestStoreDropsChangedAndDeletedFiles;
    procedure TestADiagnosticGoesToItsFile;
  end;

implementation

uses
  SysUtils, nik.paths, nik.lsp.diagnostics, nik.protocol.rpc.lsp.types, nik.protocol.rpc.uri, nik.testkit;

function Diag(Line: Integer; const Message: string; Severity: TLspDiagnosticSeverity): TLspDiagnostic;
begin
  Result := Default(TLspDiagnostic);
  Result.Range := TLspRange.SingleLine(Line, 2, 5);
  Result.Severity := Severity;
  Result.Source := 'fpc';
  Result.Message := Message;
end;

function FindBatch(const Batches: TNikFileDiagnosticsArray; const Path: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Batches) do
    if SameText(UriToFilePath(Batches[I].Uri), Path) then
      Exit(I);
  Result := -1;
end;

function FileBatch(const Path: string; Count: Integer): TNikFileDiagnostics;
var
  I: Integer;
begin
  Result := Default(TNikFileDiagnostics);
  Result.Uri := FilePathToUri(Path);
  Result.NormalizedKey := DocumentUriKey(Result.Uri);
  SetLength(Result.Diagnostics, Count);
  for I := 0 to Count - 1 do
    Result.Diagnostics[I] := Diag(I, 'warning ' + IntToStr(I), ldsWarning);
end;

function BatchList(const Items: array of TNikFileDiagnostics): TNikFileDiagnosticsArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Items));
  for I := 0 to High(Items) do
    Result[I] := Items[I];
end;

procedure TLspDiagnosticsTests.SetUp;
var
  Root: string;
begin
  inherited SetUp;
  Root := UniqueTempDir('nik-lsp-diagnostics-test');
  WriteFakeSdk(JoinPath(Root, 'home'), '3.2.2');
  UseProjectBelow(Root);
end;

procedure TLspDiagnosticsTests.TestMergeAddsOnlyDiagnosticsNotShownYet;
var
  Shown, Added, Merged: TLspDiagnosticArray;
begin
  Shown := nil;
  SetLength(Shown, 2);
  Shown[0] := Diag(1, 'Identifier not found "X"', ldsError);
  Shown[1] := Diag(4, 'Variable "Y" does not seem to be initialized', ldsWarning);
  Added := nil;
  SetLength(Added, 4);
  Added[0] := Diag(1, 'Identifier not found "X"', ldsError);
  Added[1] := Diag(2, 'Identifier not found "X"', ldsError);
  Added[2] := Diag(4, 'Variable "Y" does not seem to be initialized', ldsHint);
  Added[3] := Diag(1, 'Identifier not found "X"', ldsError);

  Merged := MergeLspDiagnostics(Shown, Added);
  AssertEquals('the same diagnostic once, other lines and severities as well', 4, Length(Merged));
  AssertEquals(1, Merged[0].Range.StartPos.Line);
  AssertEquals(4, Merged[1].Range.StartPos.Line);
  AssertEquals('another line', 2, Merged[2].Range.StartPos.Line);
  AssertTrue('another severity', Merged[3].Severity = ldsHint);

  Merged := MergeLspDiagnostics(nil, Added);
  AssertEquals('nothing shown yet: each one once', 3, Length(Merged));
  AssertEquals('nothing added', 2, Length(MergeLspDiagnostics(Shown, nil)));
end;

procedure TLspDiagnosticsTests.TestStoreKeepsFilesTheRunDidNotCompile;
var
  Store: TNikProjectDiagnosticsStore;
  A, B, C: string;
  Shown: TNikFileDiagnosticsArray;
begin
  WriteProjectFile('src/a.pas', 'unit a;');
  WriteProjectFile('src/b.pas', 'unit b;');
  WriteProjectFile('src/c.pas', 'unit c;');
  A := ProjectPath('src/a.pas');
  B := ProjectPath('src/b.pas');
  C := ProjectPath('src/c.pas');
  Store := TNikProjectDiagnosticsStore.Create;
  try
    Store.Update(BatchList([FileBatch(A, 1), FileBatch(B, 2), FileBatch(C, 0)]));
    Shown := Store.Current;
    AssertEquals('files with diagnostics', 2, Length(Shown));

    // The next run compiles only A (now without warnings) and C (now with one); B comes from its .ppu
    Store.Update(BatchList([FileBatch(A, 0), FileBatch(C, 1)]));
    Shown := Store.Current;
    AssertEquals(2, Length(Shown));
    AssertEquals('A was compiled again: its warning is gone', -1, FindBatch(Shown, A));
    AssertEquals('B keeps the warnings of the run that compiled it', 2,
      Length(Shown[FindBatch(Shown, B)].Diagnostics));
    AssertEquals('C has what this run reported', 1, Length(Shown[FindBatch(Shown, C)].Diagnostics));

    Store.Clear;
    AssertEquals('cleared', 0, Length(Store.Current));
  finally
    Store.Free;
  end;
end;

procedure TLspDiagnosticsTests.TestStoreDropsChangedAndDeletedFiles;
var
  Store: TNikProjectDiagnosticsStore;
  A, B, C: string;
  Shown: TNikFileDiagnosticsArray;
begin
  WriteProjectFile('src/a.pas', 'unit a;');
  WriteProjectFile('src/b.pas', 'unit b;');
  WriteProjectFile('src/c.pas', 'unit c;');
  A := ProjectPath('src/a.pas');
  B := ProjectPath('src/b.pas');
  C := ProjectPath('src/c.pas');
  Store := TNikProjectDiagnosticsStore.Create;
  try
    Store.Update(BatchList([FileBatch(A, 1), FileBatch(B, 1), FileBatch(C, 1)]));
    // A changed and the next run did not compile it (no longer used, or the run stopped before), B is gone
    FileSetDate(A, DateTimeToFileDate(Now + 1));
    DeleteFile(B);
    Shown := Store.Current;
    AssertEquals('only the unchanged file keeps its diagnostics', 1, Length(Shown));
    AssertTrue(FindBatch(Shown, C) >= 0);
    // A file that was missing when its diagnostics came in is dropped as well
    Store.Update(BatchList([FileBatch(B, 1)]));
    AssertEquals(1, Length(Store.Current));
  finally
    Store.Free;
  end;
end;

procedure TLspDiagnosticsTests.TestADiagnosticGoesToItsFile;
var
  Files: TNikFileDiagnosticsArray;
begin
  Files := nil;
  AddFileDiagnostic(Files, 'key-a', 'file:///a', Diag(1, 'first', ldsError));
  AssertEquals('the known file', 0, FindOrAddFile(Files, 'key-a', 'file:///other'));
  AssertEquals('a new one behind it', 1, FindOrAddFile(Files, 'key-b', 'file:///b'));
  AddFileDiagnostic(Files, 'key-a', 'file:///other', Diag(2, 'second', ldsError));
  AssertEquals(2, Length(Files));
  AssertEquals('the first URI stays', 'file:///a', Files[0].Uri);
  AssertEquals(2, Length(Files[0].Diagnostics));
  AssertEquals('in the order they come', 'second', Files[0].Diagnostics[1].Message);
  AssertEquals('a file without diagnostics', 0, Length(Files[1].Diagnostics));
end;

initialization
  RegisterTest(TLspDiagnosticsTests);
end.
