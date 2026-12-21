unit nik.lsp.check.testkit;

{ Shared by the tests of the compiler checks and of the server: a check without a compiler. }

interface

uses
  nik.lsp.overlay, nik.lsp.check;

{ A finished check of OwnerKey/OwnerUri (the file OwnerPath of the project ProjectDir) whose "compiler"
  read Overlay and printed Output. OutFile: the file the output goes through; it is overwritten. }
function CheckThatPrinted(const Output, OutFile, OwnerKey, OwnerUri, OwnerPath, ProjectDir: string;
  const Overlay: TNikOverlay): TNikAsyncCompilerCheck;

implementation

uses
  SysUtils, nik.fs, nik.process, nik.process.fpc;

function CheckThatPrinted(const Output, OutFile, OwnerKey, OwnerUri, OwnerPath, ProjectDir: string;
  const Overlay: TNikOverlay): TNikAsyncCompilerCheck;
var
  Proc: TProcess;
begin
  WriteFileTextUtf8(OutFile, Output);
  {$IFDEF WINDOWS}
  Proc := TProcess.Create(GetEnvironmentVariable('ComSpec'));
  Proc.AddArgs(['/c', 'type', OutFile]);
  {$ELSE}
  Proc := TProcess.Create('/bin/cat');
  Proc.AddArg(OutFile);
  {$ENDIF}
  Proc.IoMode := pimPipesMerged;
  Proc.Guarded := False;
  Proc.Start;
  Result := TNikAsyncCompilerCheck.Create(OwnerKey, OwnerUri, OwnerPath, ProjectDir, Overlay,
    TFpcAsyncRun.Create(Proc), False);
  while not Result.PollFinished do
    Sleep(10);
end;

end.
