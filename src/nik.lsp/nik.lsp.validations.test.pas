unit nik.lsp.validations.test;

{ fpcunit tests for the compiler checks the language server still has to run. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TNikValidationQueueTests = class(TTestCase)
  published
    procedure TestQueueKeepsOneCheckPerDocument;
    procedure TestDebounceWaitsForItsDeadline;
  end;

implementation

uses
  nik.lsp.validations;

const
  UriA = 'file:///c%3A/p/a.pas';
  UriB = 'file:///c%3A/p/b.pas';
  UriC = 'file:///c%3A/p/c.pas';

procedure TNikValidationQueueTests.TestQueueKeepsOneCheckPerDocument;
var
  Queue: TNikValidationQueue;
  Item: TNikQueuedValidation;
begin
  Queue := TNikValidationQueue.Create;
  try
    Queue.Enqueue(TNikValidationQueue.ValidationOf(UriA, ''), False);
    Queue.Enqueue(TNikValidationQueue.ValidationOf(UriB, ''), False);
    Queue.Enqueue(TNikValidationQueue.ValidationOf(UriC, ''), True);
    // A again: it leaves its place at the front and goes to the end
    Queue.Enqueue(TNikValidationQueue.ValidationOf(UriA, ''), False);
    AssertEquals(3, Queue.Count);
    AssertTrue(Queue.Contains(TNikValidationQueue.ValidationOf(UriB, '').NormalizedKey));

    AssertTrue(Queue.TryDequeue(Item));
    AssertEquals('front first', UriC, Item.Uri);
    Queue.Remove(TNikValidationQueue.ValidationOf(UriB, '').NormalizedKey);
    AssertTrue(Queue.TryDequeue(Item));
    AssertEquals(UriA, Item.Uri);
    AssertFalse('empty', Queue.TryDequeue(Item));
  finally
    Queue.Free;
  end;
end;

procedure TNikValidationQueueTests.TestDebounceWaitsForItsDeadline;
var
  Queue: TNikValidationQueue;
  Item: TNikQueuedValidation;
  KeyA: string;
begin
  Queue := TNikValidationQueue.Create;
  try
    KeyA := TNikValidationQueue.ValidationOf(UriA, '').NormalizedKey;
    AssertEquals('none waits', '', Queue.DebounceKey);
    Queue.StartDebounce(TNikValidationQueue.ValidationOf(UriA, 'c:\p\a.pas'), 1000);
    AssertEquals(KeyA, Queue.DebounceKey);
    AssertFalse('before the deadline', Queue.DebounceDue(999));
    AssertEquals('remaining', 250, Int64(Queue.DebounceRemainingMs(750)));
    AssertTrue('at the deadline', Queue.DebounceDue(1000));
    AssertEquals('due', 0, Int64(Queue.DebounceRemainingMs(1200)));

    // only the check of the same document is cancelled
    Queue.CancelDebounce(TNikValidationQueue.ValidationOf(UriB, '').NormalizedKey);
    AssertTrue(Queue.Debouncing);
    AssertTrue(Queue.TryTakeDebounced(Item));
    AssertEquals('c:\p\a.pas', Item.FilePath);
    AssertFalse('taken', Queue.Debouncing);

    Queue.StartDebounce(TNikValidationQueue.ValidationOf(UriA, ''), 1000);
    Queue.CancelDebounce(KeyA);
    AssertFalse('cancelled', Queue.TryTakeDebounced(Item));
  finally
    Queue.Free;
  end;
end;

initialization
  RegisterTest(TNikValidationQueueTests);
end.
