unit nik.lsp.overlay.test;

{ fpcunit tests for the copies of the open documents the compiler reads. }

interface

uses
  testregistry, nik.lsp.workspace.testkit, nik.lsp.overlay, nik.protocol.rpc.lsp.documents;

type
  TLspOverlayTests = class(TLspProjectTestCase)
  private
    FDocs: TLspDocumentStore;
    FOverlayDir: string;
    FOverlay: TNikOverlay;
    procedure Sync;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestCopiesAreLaidOutLikeTheProject;
    procedure TestCopiesOfClosedDocumentsAreDeleted;
    procedure TestACopyKeepsTheBomOfItsFile;
    procedure TestTheCompilerReadsTheCopyBeforeTheFile;
    procedure TestTheFileOfAPathTheCompilerNames;
    procedure TestAFileIsFoundInAnySpellingOfItsPath;
  end;

implementation

uses
  SysUtils, Classes, nik.types, nik.paths, nik.fs, nik.protocol.rpc.uri, nik.testkit;

function FileSizeOf(const Path: string): Int64;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    Result := Stream.Size;
  finally
    Stream.Free;
  end;
end;

function OpenText(Docs: TLspDocumentStore; const Path, Text: string): string;
begin
  Result := FilePathToUri(Path);
  Docs.OpenDocument(Result, 'objectpascal', 1, Text);
end;

procedure TLspOverlayTests.SetUp;
var
  Root: string;
begin
  inherited SetUp;
  Root := UniqueTempDir('nik-lsp-overlay-test');
  WriteFakeSdk(JoinPath(Root, 'home'), '3.2.2');
  UseProjectBelow(Root);
  FDocs := TLspDocumentStore.Create;
  FOverlayDir := JoinPath(FRoot, 'overlay');
  FOverlay := Default(TNikOverlay);
end;

procedure TLspOverlayTests.TearDown;
begin
  FreeAndNil(FDocs);
  inherited TearDown;
end;

procedure TLspOverlayTests.Sync;
begin
  FOverlay.Sync(FOverlayDir, FProj, FDocs);
end;

procedure TLspOverlayTests.TestCopiesAreLaidOutLikeTheProject;
var
  Outside, CopyOutside: string;
begin
  Outside := JoinPath(JoinPath(FRoot, 'other'), 'far.inc');
  OpenText(FDocs, ProjectPath('src/main.pas'), 'unsaved');
  OpenText(FDocs, Outside, 'far');
  OpenText(FDocs, ProjectPath('nik.yaml'), 'no Pascal');
  Sync;
  AssertEquals('only Pascal documents', 2, Length(FOverlay.Files));
  AssertEquals(JoinPath(JoinPath(FOverlayDir, 'src'), 'main.pas'), FOverlay.Files[0].OverlayPath);
  AssertEquals('/overlay/src/main.pas', FOverlay.Files[0].RelSlashSuffix);
  AssertEquals('unsaved', ReadFileTextUtf8(FOverlay.Files[0].OverlayPath));
  AssertEquals('the text that was checked', 'unsaved', FOverlay.Files[0].Text);
  CopyOutside := FOverlay.Files[1].OverlayPath;
  AssertEquals('a file outside of the project apart', JoinPath(FOverlayDir, '_ext'),
    ExtractFileDir(ExtractFileDir(CopyOutside)));
  AssertEquals('far.inc', ExtractFileName(CopyOutside));
  AssertEquals('far', ReadFileTextUtf8(CopyOutside));
end;

procedure TLspOverlayTests.TestCopiesOfClosedDocumentsAreDeleted;
var
  MainCopy, HelperCopy, HelperUri: string;
  Old: LongInt;
begin
  OpenText(FDocs, ProjectPath('src/main.pas'), 'main');
  HelperUri := OpenText(FDocs, ProjectPath('lib/helper.pas'), 'helper');
  Sync;
  MainCopy := FOverlay.Files[0].OverlayPath;
  HelperCopy := FOverlay.Files[1].OverlayPath;
  AssertTrue(FileExists(HelperCopy));
  Old := DateTimeToFileDate(Now - 1);
  FileSetDate(MainCopy, Old);
  Old := FileAge(MainCopy);

  FDocs.CloseDocument(HelperUri);
  Sync;
  AssertEquals(1, Length(FOverlay.Files));
  AssertFalse('the copy of the closed document', FileExists(HelperCopy));
  AssertFalse('and its directory', DirectoryExists(ExtractFileDir(HelperCopy)));
  AssertEquals('an unchanged copy is not written again', Old, FileAge(MainCopy));

  FOverlay.Sync(FOverlayDir, FProj, nil);
  AssertEquals('no documents', 0, Length(FOverlay.Files));
  AssertFalse('no copies', FileExists(MainCopy));
  FOverlay.Sync('', FProj, FDocs);
  AssertEquals('no directory for copies', 0, Length(FOverlay.Files));
end;

procedure TLspOverlayTests.TestACopyKeepsTheBomOfItsFile;
const
  Bom = #$EF#$BB#$BF;
begin
  WriteProjectFile('src/bom.pas', Bom + 'unit bom;');
  // The editor sends the text without the BOM
  OpenText(FDocs, ProjectPath('src/bom.pas'), 'unit bom; // unsaved');
  OpenText(FDocs, ProjectPath('src/main.pas'), 'program main;');
  Sync;
  AssertEquals('as the file on disk', Length(Bom) + Length('unit bom; // unsaved'),
    FileSizeOf(FOverlay.Files[0].OverlayPath));
  AssertEquals('no BOM where the file has none', Length('program main;'), FileSizeOf(FOverlay.Files[1].OverlayPath));
end;

procedure TLspOverlayTests.TestTheCompilerReadsTheCopyBeforeTheFile;
var
  Dirs: TStringArray;
  Main, Lib: string;
begin
  Main := ProjectPath('src/main.pas');
  Lib := ProjectPath('lib/open.pas');
  OpenText(FDocs, Lib, 'unit open;');
  Sync;
  AssertEquals('the copy, also of a file never saved', FOverlay.Files[0].OverlayPath, FOverlay.CopyOrFile(Lib));
  AssertEquals('the file on disk', Main, FOverlay.CopyOrFile(Main));
  AssertEquals('neither', '', FOverlay.CopyOrFile(ProjectPath('src/missing.pas')));

  Dirs := nil;
  SetLength(Dirs, 2);
  Dirs[0] := ExtractFileDir(Main);
  Dirs[1] := ExtractFileDir(Lib);
  Dirs := FOverlay.WithOverlayDirs(Dirs);
  AssertEquals(3, Length(Dirs));
  AssertEquals(ExtractFileDir(Main), Dirs[0]);
  AssertEquals('before the directory of the open file', ExtractFileDir(FOverlay.Files[0].OverlayPath), Dirs[1]);
  AssertEquals(ExtractFileDir(Lib), Dirs[2]);
end;

procedure TLspOverlayTests.TestTheFileOfAPathTheCompilerNames;
var
  Uri: string;
begin
  Uri := OpenText(FDocs, ProjectPath('src/a.pas'), 'unit a;');
  OpenText(FDocs, ProjectPath('src/twice.inc'), '');
  OpenText(FDocs, ProjectPath('lib/twice.inc'), '');
  Sync;
  AssertEquals(0, FOverlay.IndexOfCopy(FOverlay.Files[0].OverlayPath));
  AssertEquals('another way to write the directory', 2, FOverlay.IndexOfCopy('X:\short~1\Overlay\LIB\twice.inc'));
  AssertEquals('the file itself is no copy', -1, FOverlay.IndexOfCopy(ProjectPath('src/a.pas')));
  AssertEquals(0, FOverlay.IndexOfFileName('A.pas'));
  AssertEquals('two files with this name', -1, FOverlay.IndexOfFileName('twice.inc'));
  AssertEquals('no file with this name', -1, FOverlay.IndexOfFileName('b.pas'));
  AssertEquals(0, FOverlay.IndexOfUri(Uri));
  AssertEquals('not open', -1, FOverlay.IndexOfUri('file:///b.pas'));
end;

procedure TLspOverlayTests.TestAFileIsFoundInAnySpellingOfItsPath;
var
  Dirs: TStringArray;
  Lib, Copied, CopyDir: string;
begin
  Lib := ProjectPath('lib/open.pas');
  OpenText(FDocs, Lib, 'unit open;');
  Sync;
  Copied := FOverlay.Files[0].OverlayPath;
  CopyDir := ExtractFileDir(Copied);
  AssertEquals('either separator', Copied, FOverlay.CopyOrFile(NormalizeForwardSlashes(Lib)));
  AssertEquals('dots', Copied, FOverlay.CopyOrFile(ProjectPath('src/../lib/open.pas')));
  {$IFDEF WINDOWS}
  AssertEquals('case does not count on Windows', Copied, FOverlay.CopyOrFile(UpperCase(Lib)));
  {$ELSE}
  AssertEquals('case counts', '', FOverlay.CopyOrFile(ProjectPath('lib/Open.pas')));
  {$ENDIF}
  AssertEquals('no path', '', FOverlay.CopyOrFile(''));

  Dirs := nil;
  SetLength(Dirs, 1);
  Dirs[0] := IncludeTrailingPathDelimiter(ExtractFileDir(Lib));
  Dirs := FOverlay.WithOverlayDirs(Dirs);
  AssertEquals('a directory with a trailing separator', 2, Length(Dirs));
  AssertEquals(CopyDir, Dirs[0]);
end;

initialization
  RegisterTest(TLspOverlayTests);
end.
