unit nik.dap.host.test;

{$mode objfpc}{$H+}
{$INTERFACES CORBA}

{ fpcunit tests for the nik dap debugger host: lifetime of watch and locals requests that the
  debugger backend still holds when nik dap stops waiting for them. }
interface

uses
  SysUtils, Classes, Contnrs, fpcunit, testregistry,
  LazDebuggerIntf, LazDebuggerIntfBaseTypes, DbgIntfDebuggerBase,
  nikrun.dap.types;

type
  TDapHostRequestTests = class(TTestCase)
  private
    FCancelCount: Integer;
    procedure CountCancel(Sender: IDbgDataRequestIntf; Data: TDbgDataRequestEventData);
  published
    procedure TestAbandonedWatchStaysAliveWhileTheBackendHoldsIt;
    procedure TestAbandonedWatchIsCancelled;
    procedure TestAbandonUnheldRequestFreesItAtOnce;
    procedure TestWatchFinishesWhenTheBackendRejectsIt;
    procedure TestLocalsFinishOnlyAfterTheBackendReleasesThem;
    procedure TestAbandonedLocalsStayAliveWhileTheBackendHoldsThem;
  end;

  TDapHostNoDebugTests = class(TTestCase)
  published
    procedure TestExceptionsStopOnlyWhenDebugging;
    procedure TestBreakpointsAreUnverifiedWithoutDebugging;
  end;

implementation

uses
  nik.dap.host;

procedure TDapHostRequestTests.CountCancel(Sender: IDbgDataRequestIntf; Data: TDbgDataRequestEventData);
begin
  Inc(FCancelCount);
end;

procedure TDapHostRequestTests.TestAbandonedWatchStaysAliveWhileTheBackendHoldsIt;
var
  Orphans: TNikRequestOrphans;
  Req: TNikWatchReq;
  Backend: IDbgWatchValueIntf;
begin
  Orphans := TNikRequestOrphans.Create;
  try
    Req := TNikWatchReq.Create('Value', 1, 0);
    Backend := Req;
    Backend.BeginUpdate;
    AssertFalse('a held request is not finished', Req.Finished);
    Orphans.Abandon(Req);
    AssertEquals('the held request is kept', 1, Orphans.Count);
    Orphans.Sweep;
    AssertEquals('sweeping keeps a request the backend still holds', 1, Orphans.Count);
    // The backend may still write into the request after nik dap gave up on it.
    Backend.ResData.CreateString('late');
    Backend.EndUpdate;
    Orphans.Sweep;
    AssertEquals('the released request is freed by the next sweep', 0, Orphans.Count);
  finally
    Orphans.Free;
  end;
end;

procedure TDapHostRequestTests.TestAbandonedWatchIsCancelled;
var
  Orphans: TNikRequestOrphans;
  Req: TNikWatchReq;
  Backend: IDbgWatchValueIntf;
begin
  FCancelCount := 0;
  Orphans := TNikRequestOrphans.Create;
  try
    Req := TNikWatchReq.Create('Value', 1, 0);
    Backend := Req;
    Backend.BeginUpdate;
    Backend.AddNotification(weeCancel, @CountCancel);
    Orphans.Abandon(Req);
    AssertEquals('abandoning asks the backend to stop evaluating', 1, FCancelCount);
    Backend.RemoveNotification(weeCancel, @CountCancel);
    Backend.EndUpdate;
  finally
    Orphans.Free;
  end;
end;

procedure TDapHostRequestTests.TestAbandonUnheldRequestFreesItAtOnce;
var
  Orphans: TNikRequestOrphans;
begin
  Orphans := TNikRequestOrphans.Create;
  try
    Orphans.Abandon(TNikWatchReq.Create('Value', 1, 0));
    Orphans.Abandon(TNikLocalsReq.Create(1, 0));
    AssertEquals('requests the backend never took are freed at once', 0, Orphans.Count);
  finally
    Orphans.Free;
  end;
end;

procedure TDapHostRequestTests.TestWatchFinishesWhenTheBackendRejectsIt;
var
  Req: TNikWatchReq;
  Backend: IDbgWatchValueIntf;
begin
  Req := TNikWatchReq.Create('Value', 1, 0);
  try
    Backend := Req;
    AssertFalse('a fresh request is not finished', Req.Finished);
    // A backend that is not paused only marks the request invalid, without Begin/EndUpdate.
    Backend.Validity := ddsInvalid;
    AssertTrue('a rejected request is finished', Req.Finished);
  finally
    Req.Free;
  end;
end;

procedure TDapHostRequestTests.TestLocalsFinishOnlyAfterTheBackendReleasesThem;
var
  Req: TNikLocalsReq;
  Backend: IDbgLocalsListIntf;
  Names: TStringArray;
  Values: TObjectList;
begin
  Req := TNikLocalsReq.Create(1, 0);
  try
    Backend := Req;
    Backend.BeginUpdate;
    Backend.Add('First').CreateNumValue(1, True, 4);
    Backend.Validity := ddsValid;
    AssertFalse('locals still held by the backend are not finished', Req.Finished);
    Backend.EndUpdate;
    AssertTrue('released locals are finished', Req.Finished);
    Req.ExtractValues(Names, Values);
    try
      AssertEquals(1, Length(Names));
      AssertEquals('First', Names[0]);
    finally
      Values.Free;
    end;
  finally
    Req.Free;
  end;
end;

procedure TDapHostRequestTests.TestAbandonedLocalsStayAliveWhileTheBackendHoldsThem;
var
  Orphans: TNikRequestOrphans;
  Req: TNikLocalsReq;
  Backend: IDbgLocalsListIntf;
begin
  Orphans := TNikRequestOrphans.Create;
  try
    Req := TNikLocalsReq.Create(1, 0);
    Backend := Req;
    Backend.BeginUpdate;
    Orphans.Abandon(Req);
    AssertEquals(1, Orphans.Count);
    Backend.Add('Late').CreateString('value');
    Backend.EndUpdate;
    Orphans.Sweep;
    AssertEquals(0, Orphans.Count);
  finally
    Orphans.Free;
  end;
end;

procedure TDapHostNoDebugTests.TestExceptionsStopOnlyWhenDebugging;
begin
  AssertTrue('a raised exception stops when the raised filter is on',
    ExceptionStopsTarget(deInternal, True, False));
  AssertFalse('a raised exception runs on when the raised filter is off',
    ExceptionStopsTarget(deInternal, False, False));
  AssertTrue('a crash stops while debugging', ExceptionStopsTarget(deExternal, False, False));
  AssertTrue('a run error stops while debugging', ExceptionStopsTarget(deRunError, False, False));
  AssertFalse('noDebug never stops on a raised exception', ExceptionStopsTarget(deInternal, True, True));
  AssertFalse('noDebug never stops on a crash', ExceptionStopsTarget(deExternal, True, True));
  AssertFalse('noDebug never stops on a run error', ExceptionStopsTarget(deRunError, True, True));
end;

procedure TDapHostNoDebugTests.TestBreakpointsAreUnverifiedWithoutDebugging;
var
  Host: TNikDapHost;
  Specs: TDapSourceBreakpointArray;
  Bps: TDapBreakpointArray;
begin
  Specs := nil;
  SetLength(Specs, 1);
  Specs[0].Line := 12;
  Host := TNikDapHost.Create;
  try
    Host.NoDebug := True;
    Bps := Host.SetFileBreakpoints('main.pas', 'main.pas', Specs);
    AssertEquals(1, Length(Bps));
    AssertFalse('noDebug ignores breakpoints', Bps[0].Verified);
    AssertTrue('the client learns why', Pos('without debugging', Bps[0].Message) > 0);
  finally
    Host.Free;
  end;
end;

initialization
  RegisterTest(TDapHostRequestTests);
  RegisterTest(TDapHostNoDebugTests);
end.
