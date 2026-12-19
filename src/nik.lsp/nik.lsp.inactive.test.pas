unit nik.lsp.inactive.test;

{ fpcunit tests for the inactive code of a document under its conditional directives. }

interface

uses
  SysUtils, fpcunit, testregistry;

type
  TInactiveRegionScanTests = class(TTestCase)
  published
    procedure TestExtraDefinesApplyOnlyToTheirScan;
  end;

implementation

uses
  CodeToolManager, CodeCache,
  nik.protocol.rpc.lsp.types, nik.lsp.inactive;

procedure TInactiveRegionScanTests.TestExtraDefinesApplyOnlyToTheirScan;
var
  Buf: TCodeBuffer;
  Ranges: TLspRangeArray;

  procedure Scan(const Defines: array of string);
  begin
    AssertTrue('the code tool', CodeToolBoss.InitCurCodeTool(Buf));
    AssertTrue('scanned', ScanInactiveRegions(Buf, CodeToolBoss.CurCodeTool.Scanner, Defines, [], Ranges));
  end;

begin
  Buf := CodeToolBoss.CreateFile('inactivescan.pas');
  Buf.Source :=
    'unit inactivescan;' + LineEnding +        // 0
    '{$mode objfpc}{$H+}' + LineEnding +       // 1
    'interface' + LineEnding +                 // 2
    '{$IFDEF NIK_SCAN_EXTRA}' + LineEnding +   // 3
    'const Extra = 1;' + LineEnding +          // 4
    '{$ELSE}' + LineEnding +                   // 5
    'const Plain = 2;' + LineEnding +          // 6
    '{$ENDIF}' + LineEnding +                  // 7
    'implementation' + LineEnding +
    'end.' + LineEnding;

  Scan([]);
  AssertEquals('one range', 1, Length(Ranges));
  AssertEquals('the IFDEF branch', 4, Ranges[0].StartPos.Line);
  AssertEquals(0, Ranges[0].StartPos.Character);
  AssertEquals(4, Ranges[0].EndPos.Line);
  AssertEquals(Length('const Extra = 1;'), Ranges[0].EndPos.Character);

  Scan(['NIK_SCAN_EXTRA']);
  AssertEquals('with the define', 1, Length(Ranges));
  AssertEquals('the ELSE branch', 6, Ranges[0].StartPos.Line);

  Scan([]);
  AssertEquals('the define is gone again', 4, Ranges[0].StartPos.Line);
end;

initialization
  RegisterTest(TInactiveRegionScanTests);

end.
