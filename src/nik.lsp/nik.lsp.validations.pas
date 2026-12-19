unit nik.lsp.validations;

{ The compiler checks of open documents the language server still has to run: a queue, and the one document
  whose check waits until typing pauses (the debounce). }

interface

type
  TNikQueuedValidation = record
    NormalizedKey: string;
    Uri: string;
    FilePath: string;
  end;

  TNikValidationQueue = class
  private
    FItems: array of TNikQueuedValidation;
    FCount: Integer;
    FDebouncing: Boolean;
    FDebounced: TNikQueuedValidation;
    FDeadlineMs: QWord;
    function IndexOf(const Key: string): Integer;
  public
    { The check of the document Uri (else of the file FilePath); the key is that of its URI. }
    class function ValidationOf(const Uri, FilePath: string): TNikQueuedValidation; static;
    { Queues Item at the end, or at the front when Front; a check of the same document leaves its place. }
    procedure Enqueue(const Item: TNikQueuedValidation; Front: Boolean);
    procedure Remove(const Key: string);
    function Contains(const Key: string): Boolean;
    { Takes the first check of the queue; False when it is empty. }
    function TryDequeue(out Item: TNikQueuedValidation): Boolean;
    { Lets Item wait until DeadlineMs; it replaces the check that waited before. }
    procedure StartDebounce(const Item: TNikQueuedValidation; DeadlineMs: QWord);
    { Drops the waiting check when it is the one of the document Key. }
    procedure CancelDebounce(const Key: string);
    { Takes the waiting check; False when none waits. }
    function TryTakeDebounced(out Item: TNikQueuedValidation): Boolean;
    function DebounceDue(NowMs: QWord): Boolean;
    { Milliseconds until the waiting check is due, 0 when it is. }
    function DebounceRemainingMs(NowMs: QWord): QWord;
    { Forgets the queue and the waiting check. }
    procedure Clear;
    property Count: Integer read FCount;
    property Debouncing: Boolean read FDebouncing;
    { The document whose check waits, '' when none does. }
    function DebounceKey: string;
  end;

implementation

uses
  nik.protocol.rpc.uri;

class function TNikValidationQueue.ValidationOf(const Uri, FilePath: string): TNikQueuedValidation;
begin
  if Uri <> '' then
    Result.Uri := Uri
  else
    Result.Uri := FilePathToUri(FilePath);
  Result.NormalizedKey := DocumentUriKey(Result.Uri);
  Result.FilePath := FilePath;
end;

function TNikValidationQueue.IndexOf(const Key: string): Integer;
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    if FItems[I].NormalizedKey = Key then
      Exit(I);
  Result := -1;
end;

procedure TNikValidationQueue.Enqueue(const Item: TNikQueuedValidation; Front: Boolean);
var
  I: Integer;
begin
  Remove(Item.NormalizedKey);
  if FCount >= Length(FItems) then
    SetLength(FItems, FCount + 8);
  if Front then
  begin
    for I := FCount downto 1 do
      FItems[I] := FItems[I - 1];
    FItems[0] := Item;
  end
  else
    FItems[FCount] := Item;
  Inc(FCount);
end;

procedure TNikValidationQueue.Remove(const Key: string);
var
  I, WriteIdx: Integer;
begin
  WriteIdx := 0;
  for I := 0 to FCount - 1 do
    if FItems[I].NormalizedKey <> Key then
    begin
      if WriteIdx <> I then
        FItems[WriteIdx] := FItems[I];
      Inc(WriteIdx);
    end;
  FCount := WriteIdx;
end;

function TNikValidationQueue.Contains(const Key: string): Boolean;
begin
  Result := IndexOf(Key) >= 0;
end;

function TNikValidationQueue.TryDequeue(out Item: TNikQueuedValidation): Boolean;
var
  I: Integer;
begin
  Item := Default(TNikQueuedValidation);
  Result := FCount > 0;
  if not Result then
    Exit;
  Item := FItems[0];
  for I := 0 to FCount - 2 do
    FItems[I] := FItems[I + 1];
  Dec(FCount);
end;

procedure TNikValidationQueue.StartDebounce(const Item: TNikQueuedValidation; DeadlineMs: QWord);
begin
  FDebouncing := True;
  FDebounced := Item;
  FDeadlineMs := DeadlineMs;
end;

procedure TNikValidationQueue.CancelDebounce(const Key: string);
begin
  if FDebouncing and (FDebounced.NormalizedKey = Key) then
    FDebouncing := False;
end;

function TNikValidationQueue.TryTakeDebounced(out Item: TNikQueuedValidation): Boolean;
begin
  Result := FDebouncing;
  if Result then
    Item := FDebounced
  else
    Item := Default(TNikQueuedValidation);
  FDebouncing := False;
end;

function TNikValidationQueue.DebounceDue(NowMs: QWord): Boolean;
begin
  Result := FDebouncing and (NowMs >= FDeadlineMs);
end;

function TNikValidationQueue.DebounceRemainingMs(NowMs: QWord): QWord;
begin
  if (not FDebouncing) or (NowMs >= FDeadlineMs) then
    Result := 0
  else
    Result := FDeadlineMs - NowMs;
end;

procedure TNikValidationQueue.Clear;
begin
  FCount := 0;
  FDebouncing := False;
end;

function TNikValidationQueue.DebounceKey: string;
begin
  if FDebouncing then
    Result := FDebounced.NormalizedKey
  else
    Result := '';
end;

end.
