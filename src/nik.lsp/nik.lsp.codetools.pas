unit nik.lsp.codetools;

{ Reading helpers on top of the Lazarus code tools, for cases their own functions do not cover. }

interface

uses
  CodeCache, CodeTree, LinkScanner, PascalReaderTool;

type
  { What a type definition declares, as the language server shows it. Classes, interfaces and records
    (with their helpers) are the types with members. }
  TPascalTypeShape = (ptsOther, ptsClass, ptsInterface, ptsStruct, ptsEnum);

const
  TypeShapesWithMembers = [ptsClass, ptsInterface, ptsStruct];

{ The shape of the type node Desc (the body of a type definition); ptsOther for aliases, pointers, sets,
  arrays, procedure types and everything that is no type. }
function TypeShapeOfNode(Desc: TCodeTreeNodeDesc): TPascalTypeShape;
{ The node of the type that the type definition TypeDefNode declares: its first child behind the generic
  name, the generic parameters and attributes; nil when there is none. }
function TypeDefinitionBody(TypeDefNode: TCodeTreeNode): TCodeTreeNode;

{ The declared type of a property, '' when it has none. A property that only changes its specifiers in a
  descendant ('property AutoSize default True;') has no type, and ExtractPropType of the code tools raises
  for it. }
function ToolPropertyType(Tool: TPascalReaderTool; PropNode: TCodeTreeNode): string;

{ True when the property PropNode has a read specifier and no write specifier. }
function ToolPropertyIsReadOnly(Tool: TPascalReaderTool; PropNode: TCodeTreeNode): Boolean;
{ True when Node (a type, property, variable or routine) carries the hint 'deprecated'. }
function ToolNodeHasDeprecatedHint(Tool: TPascalReaderTool; Node: TCodeTreeNode): Boolean;
{ True for a class method ('class procedure', 'class function'). }
function ToolProcIsClassMethod(Tool: TPascalReaderTool; ProcNode: TCodeTreeNode): Boolean;
{ The lowercase name of the first ancestor in the heritage list of the class or record StructNode,
  '' without one. }
function ToolFindClassHeritageNameLower(Tool: TPascalReaderTool; StructNode: TCodeTreeNode): string;
{ The code tools buffer of AFilePath: the one already loaded, else with ALoadFromDisk the file from disk
  and without a new empty buffer; nil when there is none. }
function ObtainCodeBuffer(const AFilePath: string; ALoadFromDisk: Boolean): TCodeBuffer;

{ To be called for each file the code tools read, so that RefreshFilesFromDisk knows it. }
procedure NoteLoadedFile(const FilePath: string);
{ From now on the code tools see the files as they are on disk: new and deleted ones, and what changed in the
  files they have loaded. Documents open in the editor keep their text. }
procedure RefreshFilesFromDisk;

{ Makes the code tools read the sources in the mode and with the mode switches of the compiler options Options
  (-M<mode>, -M<switch>, -M<switch>-), in place of those of the call before; returns the mode. On their own the
  code tools take mode switches only from $modeswitch in a source. One difference to Free Pascal remains: a
  source that sets this very mode again keeps the switches of Options. }
function UseModeOptions(const Options: array of string): TCompilerMode;
{ The mode switches UseModeOptions has set, as text. The code tools read a source again only when a macro of its
  folder has changed, so one of them has to have this value. }
function ModeSwitchesInUse: string;

implementation

uses
  SysUtils, Classes, DateUtils,
  LazFileCache, CodeAtom, CodeToolManager,
  nik.types, nik.paths, nik.fpc.catalog;

const
  { How many seconds apart two changes of a file may be and leave it with the same time: 2 on FAT, and one more
    for a clock that is not exactly that of the file system. }
  FileTimeResolution = 3;

var
  { The files that were read so soon after a change that their time would not show another one. }
  GRecentFiles: TStringList = nil;
  { The mode switches of each mode as the code tools define them, before UseModeOptions changed one. }
  GModeSwitchesOfModes: array[TCompilerMode] of TCompilerModeSwitches;

function TypeShapeOfNode(Desc: TCodeTreeNodeDesc): TPascalTypeShape;
begin
  case Desc of
    ctnClass, ctnObject, ctnObjCClass, ctnObjCCategory, ctnCPPClass, ctnClassHelper, ctnTypeHelper:
      Result := ptsClass;
    ctnClassInterface, ctnDispinterface, ctnObjCProtocol:
      Result := ptsInterface;
    ctnRecordType, ctnRecordHelper:
      Result := ptsStruct;
    ctnEnumerationType:
      Result := ptsEnum;
  else
    Result := ptsOther;
  end;
end;

function TypeDefinitionBody(TypeDefNode: TCodeTreeNode): TCodeTreeNode;
begin
  Result := nil;
  if TypeDefNode = nil then
    Exit;
  Result := TypeDefNode.FirstChild;
  while (Result <> nil) and (Result.Desc in [ctnGenericName, ctnGenericParams, ctnAttribute]) do
    Result := Result.NextBrother;
end;

function ToolPropertyType(Tool: TPascalReaderTool; PropNode: TCodeTreeNode): string;
begin
  Result := '';
  if (Tool = nil) or (PropNode = nil) or (not Tool.MoveCursorToPropName(PropNode)) then
    Exit;
  Tool.ReadNextAtom;
  if Tool.CurPos.Flag = cafEdgedBracketOpen then
  begin
    Tool.ReadTilBracketClose(True);
    Tool.ReadNextAtom;
  end;
  if Tool.CurPos.Flag <> cafColon then
    Exit;
  Result := Tool.ExtractPropType(PropNode, False, False);
end;

function ToolPropertyIsReadOnly(Tool: TPascalReaderTool; PropNode: TCodeTreeNode): Boolean;
var
  HasRead, HasWrite: Boolean;
begin
  HasRead := False;
  HasWrite := False;
  if (Tool = nil) or (PropNode = nil) or (not Tool.MoveCursorToPropName(PropNode)) then
    Exit(False);
  // The specifiers follow the name and the index parameters, which may be called Read or Write themselves
  Tool.ReadNextAtom;
  if Tool.CurPos.Flag = cafEdgedBracketOpen then
  begin
    Tool.ReadTilBracketClose(True);
    Tool.ReadNextAtom;
  end;
  while (Tool.CurPos.StartPos > 0) and (Tool.CurPos.StartPos < PropNode.EndPos) do
  begin
    if Tool.UpAtomIs('READ') then
      HasRead := True
    else if Tool.UpAtomIs('WRITE') then
      HasWrite := True;
    Tool.ReadNextAtom;
  end;
  Result := HasRead and (not HasWrite);
end;

function ToolNodeHasDeprecatedHint(Tool: TPascalReaderTool; Node: TCodeTreeNode): Boolean;
var
  Child, HintNode: TCodeTreeNode;
begin
  Result := False;
  if (Tool = nil) or (Node = nil) then
    Exit;
  if phmDeprecated in Tool.GetHintModifiers(Node) then
    Exit(True);

  Child := Node.FirstChild;
  while Child <> nil do
  begin
    if Child.Desc = ctnHintModifier then
    begin
      Tool.MoveCursorToNodeStart(Child);
      Tool.ReadNextAtom;
      if Tool.UpAtomIs('DEPRECATED') then
        Exit(True);
    end
    else if (Child.LastChild <> nil) and (Child.LastChild.Desc = ctnHintModifier) then
    begin
      HintNode := Child.LastChild;
      while (HintNode <> nil) and (HintNode.Desc = ctnHintModifier) do
      begin
        Tool.MoveCursorToNodeStart(HintNode);
        Tool.ReadNextAtom;
        if Tool.UpAtomIs('DEPRECATED') then
          Exit(True);
        HintNode := HintNode.PriorBrother;
      end;
    end;
    Child := Child.NextBrother;
  end;

  if (Node.LastChild <> nil) and (Node.LastChild.EndPos > 0) and (Node.LastChild.EndPos < Node.EndPos) then
  begin
    Tool.MoveCursorToCleanPos(Node.LastChild.EndPos);
    Tool.ReadNextAtom;
    while (Tool.CurPos.StartPos > 0) and (Tool.CurPos.StartPos < Node.EndPos) do
    begin
      if Tool.UpAtomIs('DEPRECATED') then
        Exit(True);
      Tool.ReadNextAtom;
    end;
  end;
end;

function ToolProcIsClassMethod(Tool: TPascalReaderTool; ProcNode: TCodeTreeNode): Boolean;
begin
  Result := False;
  if (Tool = nil) or (ProcNode = nil) or (ProcNode.Desc <> ctnProcedure) then
    Exit;
  Tool.MoveCursorToNodeStart(ProcNode);
  Tool.ReadNextAtom;
  if Tool.UpAtomIs('CLASS') then
    Exit(True);
  Result := Tool.NodeIsClassMethod(ProcNode);
end;

function ToolFindClassHeritageNameLower(Tool: TPascalReaderTool; StructNode: TCodeTreeNode): string;
var
  Child: TCodeTreeNode;
begin
  Result := '';
  if (Tool = nil) or (StructNode = nil) then
    Exit;
  Child := StructNode.FirstChild;
  while Child <> nil do
  begin
    if Child.Desc = ctnClassInheritance then
    begin
      Tool.MoveCursorToNodeStart(Child);
      Tool.ReadNextAtom;
      if Tool.AtomIsChar('(') then
        Tool.ReadNextAtom;
      if Tool.AtomIsIdentifier then
        Result := LowerCase(Tool.GetAtom);
      Exit;
    end;
    Child := Child.NextBrother;
  end;
end;

function ObtainCodeBuffer(const AFilePath: string; ALoadFromDisk: Boolean): TCodeBuffer;
var
  ExpPath: string;
begin
  Result := nil;
  if Trim(AFilePath) = '' then
    Exit;

  ExpPath := ExpandFileName(NormalizeNativeSeparators(AFilePath));
  Result := CodeToolBoss.FindFile(ExpPath);
  if (Result <> nil) and (not Result.IsDeleted) then
    Exit;

  if ALoadFromDisk and FileExists(ExpPath) then
    Result := CodeToolBoss.LoadFile(ExpPath, False, False)
  else if not ALoadFromDisk then
  begin
    Result := CodeToolBoss.CreateFile(ExpPath);
    if Result <> nil then
      Result.IsDeleted := False;
  end;
end;

procedure NoteLoadedFile(const FilePath: string);
begin
  if FileAgeCached(FilePath) < DateTimeToUnix(LocalTimeToUniversal(Now)) - FileTimeResolution then
    Exit;
  if GRecentFiles = nil then
    GRecentFiles := CreateKeyList;
  GRecentFiles.Add(FilePath);
end;

procedure RefreshFilesFromDisk;
var
  FilePath: string;
  Buf: TCodeBuffer;
begin
  // Not only the directory cache: a scanned unit asks for the time of its include files again when the stamp of
  // the file states changes
  InvalidateFileStateCache('');
  if GRecentFiles = nil then
    Exit;
  for FilePath in GRecentFiles do
  begin
    Buf := CodeToolBoss.FindFile(FilePath);
    if Buf <> nil then
      Buf.InvalidateLoadDate;
  end;
  GRecentFiles.Clear;
end;

{ The mode called Name in any case, as in -M<mode>. }
function TryFindMode(const Name: string; out Mode: TCompilerMode): Boolean;
var
  Candidate: TCompilerMode;
begin
  Mode := cmFPC;
  Result := False;
  for Candidate := Low(TCompilerMode) to High(TCompilerMode) do
    if SameText(Name, CompilerModeNames[Candidate]) then
    begin
      Mode := Candidate;
      Exit(True);
    end;
end;

{ Changes Switches by Option: the name of a mode switch, with a '-' behind it to switch it off. One the code
  tools do not know changes nothing. }
procedure ApplyModeSwitch(const Option: string; var Switches: TCompilerModeSwitches);
var
  Name: string;
  Switch: TCompilerModeSwitch;
  IsOff: Boolean;
begin
  Name := Option;
  IsOff := (Name <> '') and (Name[Length(Name)] = '-');
  if IsOff then
    SetLength(Name, Length(Name) - 1);
  for Switch := Low(TCompilerModeSwitch) to High(TCompilerModeSwitch) do
    if SameText(Name, CompilerModeSwitchNames[Switch]) then
    begin
      if IsOff then
        Exclude(Switches, Switch)
      else
        Include(Switches, Switch);
      Break;
    end;
end;

function UseModeOptions(const Options: array of string): TCompilerMode;
var
  Option, Value: string;
  Mode: TCompilerMode;
  Switches: TCompilerModeSwitches;
begin
  Result := cmFPC;
  Switches := GModeSwitchesOfModes[Result];
  for Option in Options do
  begin
    if not FpcFlagStartsArg(ffModeOrSwitch, Option) then
      Continue;
    Value := Copy(Option, Length(FpcFlagInfo(ffModeOrSwitch).CliPrefix) + 1, MaxInt);
    if TryFindMode(Value, Mode) then
    begin
      // Like in Free Pascal a mode drops the switches before it
      Result := Mode;
      Switches := GModeSwitchesOfModes[Mode];
    end
    else
      ApplyModeSwitch(Value, Switches);
  end;
  DefaultCompilerModeSwitches := GModeSwitchesOfModes;
  DefaultCompilerModeSwitches[Result] := Switches;
end;

function ModeSwitchesInUse: string;
var
  Mode: TCompilerMode;
begin
  Result := '';
  for Mode := Low(TCompilerMode) to High(TCompilerMode) do
    if DefaultCompilerModeSwitches[Mode] <> GModeSwitchesOfModes[Mode] then
      Result := Result + CompilerModeNames[Mode] + ':' + LinkScanner.dbgs(DefaultCompilerModeSwitches[Mode]);
end;

initialization
  GModeSwitchesOfModes := DefaultCompilerModeSwitches;

finalization
  FreeAndNil(GRecentFiles);
end.
