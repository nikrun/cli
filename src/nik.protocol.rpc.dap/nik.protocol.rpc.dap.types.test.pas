unit nik.protocol.rpc.dap.types.test;

{ fpcunit tests for the conversions of nik.protocol.rpc.dap.types: every value of the DAP enums has its protocol name,
  and a value outside the enum is an error instead of a silent default. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TDapTypesTests = class(TTestCase)
  published
    procedure TestStoppedReasons;
    procedure TestOutputCategories;
  end;

implementation

uses
  nik.protocol.rpc.dap.types;

procedure TDapTypesTests.TestStoppedReasons;
begin
  AssertEquals('step', DapStoppedReasonToStr(dsrStep));
  AssertEquals('breakpoint', DapStoppedReasonToStr(dsrBreakpoint));
  AssertEquals('exception', DapStoppedReasonToStr(dsrException));
  AssertEquals('pause', DapStoppedReasonToStr(dsrPause));
  AssertEquals('entry', DapStoppedReasonToStr(dsrEntry));
  AssertEquals('goto', DapStoppedReasonToStr(dsrGoto));
  try
    DapStoppedReasonToStr(TDapStoppedReason(99));
    Fail('a value outside the enum raises');
  except
    on E: EArgumentOutOfRangeException do
      AssertTrue(E.Message, Pos('99', E.Message) > 0);
  end;
end;

procedure TDapTypesTests.TestOutputCategories;
begin
  AssertEquals('console', DapOutputCategoryToStr(docConsole));
  AssertEquals('important', DapOutputCategoryToStr(docImportant));
  AssertEquals('stdout', DapOutputCategoryToStr(docStdout));
  AssertEquals('stderr', DapOutputCategoryToStr(docStderr));
  AssertEquals('telemetry', DapOutputCategoryToStr(docTelemetry));
  try
    DapOutputCategoryToStr(TDapOutputCategory(99));
    Fail('a value outside the enum raises');
  except
    on E: EArgumentOutOfRangeException do
      AssertTrue(E.Message, Pos('99', E.Message) > 0);
  end;
end;

initialization
  RegisterTest(TDapTypesTests);
end.
