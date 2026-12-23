unit nik.coverage.types;

{ The data of a coverage run: the probes of every instrumented unit and, once the runner has reported them,
  their counts. }

interface

uses
  SysUtils;

type
  TCoverageCountPair = record
    Covered: Integer;
    Total: Integer;
  end;

  TCoverageBranchInfo = record
    ProbeId: Integer;
    ImplicitElseOfStmtProbeId: Integer;
    LabelText: string;
    Line: Integer;
    Column: Integer;
    EndLine: Integer;
    EndColumn: Integer;
    Count: Int64;
  end;
  TCoverageBranchInfoArray = array of TCoverageBranchInfo;

  TCoverageStatementInfo = record
    ProbeId: Integer;
    Line: Integer;
    Column: Integer;
    EndLine: Integer;
    EndColumn: Integer;
    Count: Int64;
    Branches: TCoverageBranchInfoArray;
  end;
  TCoverageStatementInfoArray = array of TCoverageStatementInfo;

  TCoverageDeclarationInfo = record
    ProbeId: Integer;
    Name: string;
    Line: Integer;
    Column: Integer;
    EndLine: Integer;
    EndColumn: Integer;
    Count: Int64;
  end;
  TCoverageDeclarationInfoArray = array of TCoverageDeclarationInfo;

  TCoveragePerTestPair = record
    Index: Integer;
    Count: Int64;
  end;
  TCoveragePerTestPairArray = array of TCoveragePerTestPair;

  TCoveragePerTestBranchTriple = record
    StmtIndex: Integer;
    BranchIndex: Integer;
    Count: Int64;
  end;
  TCoveragePerTestBranchTripleArray = array of TCoveragePerTestBranchTriple;

  TCoveragePerTestFileEntry = record
    TestId: string;
    Statements: TCoveragePerTestPairArray;
    Declarations: TCoveragePerTestPairArray;
    Branches: TCoveragePerTestBranchTripleArray;
  end;
  TCoveragePerTestFileEntryArray = array of TCoveragePerTestFileEntry;

  TCoverageFileReport = record
    FilePath: string;
    UnitName: string;
    OverlayPath: string;
    StatementsCount: TCoverageCountPair;
    BranchesCount: TCoverageCountPair;
    DeclarationsCount: TCoverageCountPair;
    Statements: TCoverageStatementInfoArray;
    Declarations: TCoverageDeclarationInfoArray;
    PerTest: TCoveragePerTestFileEntryArray;
  end;
  TCoverageFileReportArray = array of TCoverageFileReport;

  { A unit whose source could not be read to its end: what is behind Line of FilePath is not in the report. }
  TCoverageGap = record
    FilePath: string;
    Line: Integer;
    Message: string;
  end;
  TCoverageGapArray = array of TCoverageGap;

  TCoverageSession = record
    Enabled: Boolean;
    TotalProbeCount: Integer;
    OverlayDirs: TStringArray;
    ExtraIncludeDirs: TStringArray;
    Files: TCoverageFileReportArray;
    Gaps: TCoverageGapArray;
    StatementsCount: TCoverageCountPair;
    BranchesCount: TCoverageCountPair;
    DeclarationsCount: TCoverageCountPair;
    LcovPath: string;
  end;

implementation

end.
