unit nik.fpc.catalog.test;

{ fpcunit tests for the central Free Pascal flag, mode, modeswitch, check, debug-info,
  and directive catalog (nik.fpc.catalog). }

interface

uses
  SysUtils, fpcunit, testregistry, nik.types, nik.fpc.catalog;

type
  TFpcCatalogTests = class(TTestCase)
  published
    procedure TestFlagTableIntegrityAndUniquePrefixes;
    procedure TestModeSwitchCheckDebugAndDirectiveTables;
    procedure TestFlagFormattingAndInvalidSyntaxErrors;
    procedure TestArgMatchingAndCodeToolsFilter;
    procedure TestModeSwitchCheckAndDebugInfoParsing;
    procedure TestDirectiveFormattingAndLookup;
    procedure TestReservedWordsAndKeywords;
  end;

implementation

procedure TFpcCatalogTests.TestFlagTableIntegrityAndUniquePrefixes;
var
  F1, F2: TFpcFlag;
  Info1, Info2: TFpcFlagInfo;
begin
  for F1 := Low(TFpcFlag) to High(TFpcFlag) do
  begin
    Info1 := FpcFlagInfo(F1);
    AssertEquals('Flag ordinal matches table slot', Ord(F1), Ord(Info1.Flag));
    AssertTrue('CliPrefix non-empty for flag ' + IntToStr(Ord(F1)), Info1.CliPrefix <> '');
    if Info1.Syntax = ffsValue then
      AssertTrue('ValuePlaceholder non-empty for ' + Info1.CliPrefix, Info1.ValuePlaceholder <> '');
    if Info1.ManifestField <> '' then
    begin
      // Public flags that own a dedicated manifest field or directive should keep consistent metadata
      AssertTrue('FpcFlagLabel non-empty for ' + Info1.CliPrefix, FpcFlagLabel(F1) <> '');
    end;

    for F2 := Succ(F1) to High(TFpcFlag) do
    begin
      if F2 <= F1 then
        Continue;
      Info2 := FpcFlagInfo(F2);
      AssertFalse('Duplicate CliPrefix ' + Info1.CliPrefix, Info1.CliPrefix = Info2.CliPrefix);
    end;
  end;
end;

procedure TFpcCatalogTests.TestModeSwitchCheckDebugAndDirectiveTables;
var
  M1, M2: TFpcMode;
  S1, S2: TFpcModeSwitch;
  C1, C2: TFpcRuntimeCheck;
  D1, D2: TFpcDebugInfoFormat;
  Dir1, Dir2: TFpcDirective;
  DefaultModeCount: Integer;
begin
  DefaultModeCount := 0;
  for M1 := Low(TFpcMode) to High(TFpcMode) do
  begin
    AssertEquals('Mode slot', Ord(M1), Ord(FpcModeInfo(M1).Mode));
    AssertTrue('Mode name', FpcModeInfo(M1).Name <> '');
    AssertTrue('Mode summary', FpcModeInfo(M1).Summary <> '');
    if FpcModeInfo(M1).IsDefault then
      Inc(DefaultModeCount);
    if M1 < High(TFpcMode) then
      for M2 := Succ(M1) to High(TFpcMode) do
        AssertFalse('Duplicate mode ' + FpcModeInfo(M1).Name,
          SameText(FpcModeInfo(M1).Name, FpcModeInfo(M2).Name));
  end;
  AssertEquals('Exactly one default mode', 1, DefaultModeCount);

  for S1 := Low(TFpcModeSwitch) to High(TFpcModeSwitch) do
  begin
    AssertEquals('Switch slot', Ord(S1), Ord(FpcModeSwitchInfo(S1).Switch));
    AssertTrue('Switch name', FpcModeSwitchInfo(S1).Name <> '');
    AssertTrue('Switch summary', FpcModeSwitchInfo(S1).Summary <> '');
    if S1 < High(TFpcModeSwitch) then
      for S2 := Succ(S1) to High(TFpcModeSwitch) do
        AssertFalse('Duplicate modeswitch ' + FpcModeSwitchInfo(S1).Name,
          SameText(FpcModeSwitchInfo(S1).Name, FpcModeSwitchInfo(S2).Name));
  end;

  for C1 := Low(TFpcRuntimeCheck) to High(TFpcRuntimeCheck) do
  begin
    AssertEquals('Check slot', Ord(C1), Ord(FpcRuntimeCheckInfo(C1).Check));
    AssertTrue('Check name', FpcRuntimeCheckInfo(C1).Name <> '');
    AssertTrue('Check short label', FpcRuntimeCheckInfo(C1).ShortLabel <> '');
    AssertTrue('Check summary', FpcRuntimeCheckInfo(C1).Summary <> '');
    if C1 < High(TFpcRuntimeCheck) then
      for C2 := Succ(C1) to High(TFpcRuntimeCheck) do
        AssertFalse('Duplicate check ' + FpcRuntimeCheckInfo(C1).Name,
          SameText(FpcRuntimeCheckInfo(C1).Name, FpcRuntimeCheckInfo(C2).Name));
  end;

  for D1 := Low(TFpcDebugInfoFormat) to High(TFpcDebugInfoFormat) do
  begin
    AssertEquals('DebugInfo slot', Ord(D1), Ord(FpcDebugInfoSpec(D1).Format));
    AssertTrue('DebugInfo name', FpcDebugInfoSpec(D1).Name <> '');
    AssertTrue('DebugInfo flagLabel', FpcDebugInfoSpec(D1).FlagLabel <> '');
    AssertTrue('DebugInfo summary', FpcDebugInfoSpec(D1).Summary <> '');
    if D1 < High(TFpcDebugInfoFormat) then
      for D2 := Succ(D1) to High(TFpcDebugInfoFormat) do
        AssertFalse('Duplicate debugInfo ' + FpcDebugInfoSpec(D1).Name,
          SameText(FpcDebugInfoSpec(D1).Name, FpcDebugInfoSpec(D2).Name));
  end;

  for Dir1 := Low(TFpcDirective) to High(TFpcDirective) do
  begin
    AssertEquals('Directive slot', Ord(Dir1), Ord(FpcDirectiveInfo(Dir1).Directive));
    AssertTrue('Directive longName', FpcDirectiveInfo(Dir1).LongName <> '');
    AssertTrue('Directive summary', FpcDirectiveInfo(Dir1).Summary <> '');
    if Dir1 < High(TFpcDirective) then
      for Dir2 := Succ(Dir1) to High(TFpcDirective) do
      begin
        AssertFalse('Duplicate directive ' + FpcDirectiveInfo(Dir1).LongName,
          SameText(FpcDirectiveInfo(Dir1).LongName, FpcDirectiveInfo(Dir2).LongName));
        if (FpcDirectiveInfo(Dir1).ShortName <> '') and (FpcDirectiveInfo(Dir2).ShortName <> '') then
          AssertFalse('Duplicate directive shortName ' + FpcDirectiveInfo(Dir1).ShortName,
            SameText(FpcDirectiveInfo(Dir1).ShortName, FpcDirectiveInfo(Dir2).ShortName));
      end;
  end;
end;

procedure TFpcCatalogTests.TestFlagFormattingAndInvalidSyntaxErrors;
var
  Raised: Boolean;
begin
  AssertEquals('-n', FpcFlagOn(ffNoDefaultConfig));
  AssertEquals('-B', FpcFlagOn(ffCleanRebuild));
  AssertEquals('-Cn', FpcFlagOn(ffSkipLinking));
  AssertEquals('-godwarfsets', FpcFlagOn(ffDebugDwarfSets));
  AssertEquals('-l-', FpcFlagOff(ffLogo));
  AssertEquals('-Sh', FpcFlagToggle(ffLongStrings, True));
  AssertEquals('-Sh-', FpcFlagToggle(ffLongStrings, False));
  AssertEquals('-O-', FpcFlagOff(ffOptimization));
  AssertEquals('-O2', FpcFlagValue(ffOptimization, '2'));
  AssertEquals('-Fu/tmp/units', FpcFlagValue(ffUnitPath, '/tmp/units'));
  AssertEquals('@/tmp/fpc.cfg', FpcFlagValue(ffConfigFile, '/tmp/fpc.cfg'));
  AssertEquals('-XP', FpcFlagOn(ffBinutilsPrefix));
  AssertEquals('-XPaarch64-linux-gnu-', FpcFlagValue(ffBinutilsPrefix, 'aarch64-linux-gnu-'));

  AssertEquals('-Sh / -Sh-', FpcFlagLabel(ffLongStrings));
  AssertEquals('-Fu<dir>', FpcFlagLabel(ffUnitPath));
  AssertEquals('-O- / -O<level>', FpcFlagLabel(ffOptimization));
  AssertEquals('-XP[<prefix>]', FpcFlagLabel(ffBinutilsPrefix));
  AssertEquals('-Sew', FpcFlagLabel(ffWarningsAsErrors));

  // Plain flag cannot be negated with '-'
  Raised := False;
  try
    FpcFlagOff(ffNoDefaultConfig);
  except
    on E: ENikError do
      Raised := True;
  end;
  AssertTrue('FpcFlagOff on plain flag raises ENikError', Raised);

  // Toggle-only flag cannot take an arbitrary value
  Raised := False;
  try
    FpcFlagValue(ffLongStrings, 'foo');
  except
    on E: ENikError do
      Raised := True;
  end;
  AssertTrue('FpcFlagValue on toggle flag raises ENikError', Raised);
end;

procedure TFpcCatalogTests.TestArgMatchingAndCodeToolsFilter;
begin
  AssertTrue(FpcFlagEqualsArg(ffCleanRebuild, '-B'));
  AssertFalse(FpcFlagEqualsArg(ffCleanRebuild, '-B2'));
  AssertTrue(FpcFlagStartsArg(ffModeOrSwitch, '-Mobjfpc'));
  AssertTrue(FpcFlagStartsArg(ffUnitPath, '-Fu/src'));
  AssertFalse(FpcFlagStartsArg(ffUnitPath, '-Fi/src'));

  AssertTrue(FpcArgIsCodeToolsRelevant('-Mobjfpc'));
  AssertTrue(FpcArgIsCodeToolsRelevant('-MadvancedRecords'));
  AssertTrue(FpcArgIsCodeToolsRelevant('-Sh'));
  AssertTrue(FpcArgIsCodeToolsRelevant('-Sh-'));
  AssertTrue(FpcArgIsCodeToolsRelevant('-Sc'));
  AssertTrue(FpcArgIsCodeToolsRelevant('-Sa'));
  AssertTrue(FpcArgIsCodeToolsRelevant('-Si'));
  AssertTrue(FpcArgIsCodeToolsRelevant('-dDEBUG'));
  AssertTrue(FpcArgIsCodeToolsRelevant('-uFOO'));
  AssertTrue(FpcArgIsCodeToolsRelevant('-Fu/src'));
  AssertTrue(FpcArgIsCodeToolsRelevant('-Fi/inc'));

  AssertFalse(FpcArgIsCodeToolsRelevant('-n'));
  AssertFalse(FpcArgIsCodeToolsRelevant('-O2'));
  AssertFalse(FpcArgIsCodeToolsRelevant('-gw2'));
  AssertFalse(FpcArgIsCodeToolsRelevant('-Cn'));
  AssertFalse(FpcArgIsCodeToolsRelevant('-Fl/lib'));
  AssertFalse(FpcArgIsCodeToolsRelevant('-FU/out'));
end;

procedure TFpcCatalogTests.TestModeSwitchCheckAndDebugInfoParsing;
var
  Mode: TFpcMode;
  Sw: TFpcModeSwitch;
  Chk: TFpcRuntimeCheck;
  Fmt: TFpcDebugInfoFormat;
begin
  AssertTrue(TryParseFpcMode('  ObjFPC ', Mode));
  AssertEquals(Ord(fmObjFpc), Ord(Mode));
  AssertEquals('-Mobjfpc', FpcModeArg(Mode));
  AssertTrue(FpcModeInfo(fmObjFpc).SupportsUnitsAndLibraries);
  AssertTrue(TryParseFpcMode('ISO', Mode));
  AssertFalse(FpcModeInfo(Mode).SupportsUnitsAndLibraries);
  AssertFalse(TryParseFpcMode('unknown-mode', Mode));

  AssertTrue(TryParseFpcModeSwitch('advancedrecords', Sw));
  AssertEquals(Ord(fmsAdvancedRecords), Ord(Sw));
  AssertEquals('-MadvancedRecords', FpcModeSwitchArg(Sw));
  AssertTrue(TryParseFpcModeSwitch('functionReferences', Sw));
  AssertEquals('3.3.1', FpcModeSwitchInfo(Sw).MinFpcVersion);
  AssertFalse(TryParseFpcModeSwitch('notASwitch', Sw));

  AssertTrue(TryParseFpcRuntimeCheck('RANGE', Chk));
  AssertEquals(Ord(frcRange), Ord(Chk));
  AssertEquals(Ord(ffCheckRange), Ord(FpcRuntimeCheckInfo(Chk).Flag));
  AssertTrue(TryParseFpcRuntimeCheck('object', Chk));
  AssertEquals(Ord(ffCheckObject), Ord(FpcRuntimeCheckInfo(Chk).Flag));
  AssertFalse(TryParseFpcRuntimeCheck('all', Chk));

  AssertTrue(TryParseFpcDebugInfoFormat('dwarf2', Fmt));
  AssertEquals(Ord(fdiDwarf2), Ord(Fmt));
  AssertFalse(TryParseFpcDebugInfoFormat('dwarf', Fmt, False));
  AssertTrue(TryParseFpcDebugInfoFormat('dwarf', Fmt, True));
  AssertEquals(Ord(fdiDwarf2), Ord(Fmt));
  AssertTrue(TryParseFpcDebugInfoFormat('OFF', Fmt, True));
  AssertEquals(Ord(fdiNone), Ord(Fmt));
end;

procedure TFpcCatalogTests.TestDirectiveFormattingAndLookup;
var
  Flag: TFpcFlag;
  Dir: TFpcDirective;
  Raised: Boolean;
begin
  AssertEquals('{$mode objfpc}', FpcModeDirective(fmObjFpc));
  AssertEquals('{$mode delphi}', FpcModeDirective(fmDelphi));
  AssertEquals('{$H+}', FpcFlagDirectiveToggle(ffLongStrings, True));
  AssertEquals('{$H-}', FpcFlagDirectiveToggle(ffLongStrings, False));
  AssertEquals('{$COPERATORS ON}', FpcFlagDirectiveToggle(ffCOperators, True));
  AssertEquals('{$COPERATORS OFF}', FpcFlagDirectiveToggle(ffCOperators, False));
  AssertEquals('{$INLINE ON}', FpcFlagDirectiveToggle(ffInline, True));
  AssertEquals('{$INLINE OFF}', FpcFlagDirectiveToggle(ffInline, False));
  AssertEquals('build.inline', FpcFlagInfo(ffInline).ManifestField);
  AssertEquals('{$R+}', FpcFlagDirectiveToggle(ffCheckRange, True));
  AssertEquals('{$Q-}', FpcFlagDirectiveToggle(ffCheckOverflow, False));

  AssertEquals('{$codepage utf8}', FpcDirectiveWithArg(fdCodePage, 'utf8', True));
  AssertEquals('{$R windows.res}', FpcDirectiveWithArg(fdResource, 'windows.res'));
  AssertEquals('{$IFDEF WINDOWS}', FpcDirectiveWithArg(fdIfDef, 'WINDOWS'));
  AssertEquals('{$ENDIF}', FpcDirectiveWithArg(fdEndIf, ''));

  AssertTrue(TryFindFpcFlagByDirective('h', Flag));
  AssertEquals(Ord(ffLongStrings), Ord(Flag));
  AssertTrue(TryFindFpcFlagByDirective('LONGSTRINGS', Flag));
  AssertEquals(Ord(ffLongStrings), Ord(Flag));
  AssertTrue(TryFindFpcFlagByDirective('rangechecks', Flag));
  AssertEquals(Ord(ffCheckRange), Ord(Flag));
  AssertTrue(TryFindFpcFlagByDirective('q', Flag));
  AssertEquals(Ord(ffCheckOverflow), Ord(Flag));
  AssertTrue(TryFindFpcFlagByDirective('WARN', Flag));
  AssertEquals(Ord(ffSuppressMessage), Ord(Flag));
  AssertTrue(TryFindFpcFlagByDirective('STACKCHECKS', Flag));
  AssertEquals(Ord(ffCheckStack), Ord(Flag));
  AssertFalse(TryFindFpcFlagByDirective('', Flag));
  AssertFalse(TryFindFpcFlagByDirective('NONEXISTENT', Flag));

  AssertTrue(TryFindFpcDirectiveByName('mode', Dir));
  AssertEquals(Ord(fdMode), Ord(Dir));
  AssertTrue(TryFindFpcDirectiveByName('R', Dir));
  AssertEquals(Ord(fdResource), Ord(Dir));
  AssertTrue(TryFindFpcDirectiveByName('resource', Dir));
  AssertEquals(Ord(fdResource), Ord(Dir));
  AssertTrue(TryFindFpcDirectiveByName('include', Dir));
  AssertEquals(Ord(fdInclude), Ord(Dir));
  AssertTrue(TryFindFpcDirectiveByName('elseif', Dir));
  AssertEquals(Ord(fdElseIf), Ord(Dir));
  AssertTrue(TryFindFpcDirectiveByName('scopedEnums', Dir));
  AssertEquals(Ord(fdScopedEnums), Ord(Dir));
  AssertTrue(TryFindFpcDirectiveByName('M', Dir));
  AssertEquals(Ord(fdTypeInfo), Ord(Dir));
  AssertTrue(TryFindFpcDirectiveByName('typeinfo', Dir));
  AssertEquals(Ord(fdTypeInfo), Ord(Dir));
  AssertFalse(TryFindFpcDirectiveByName('', Dir));

  // Flag without a directive raises ENikError when formatted as directive toggle
  Raised := False;
  try
    FpcFlagDirectiveToggle(ffCleanRebuild, True);
  except
    on E: ENikError do
      Raised := True;
  end;
  AssertTrue('FpcFlagDirectiveToggle on internal flag raises ENikError', Raised);
end;

procedure TFpcCatalogTests.TestReservedWordsAndKeywords;
begin
  // Checked against ppca64 3.3.1: 'program <word>;' fails in mode objfpc (or tp for inline)
  AssertTrue(IsReservedPascalWord('until'));
  AssertTrue('case-insensitive', IsReservedPascalWord('BitPacked'));
  AssertTrue(IsReservedPascalWord('otherwise'));
  AssertTrue(IsReservedPascalWord('inline'));
  AssertFalse('a keyword only in places', IsReservedPascalWord('on'));
  AssertFalse(IsReservedPascalWord('exit'));
  AssertTrue(IsPascalKeyword('specialize'));
  AssertTrue(IsPascalKeyword('until'));
  AssertFalse('an ordinary identifier', IsPascalKeyword('writeln'));
end;

initialization
  RegisterTest(TFpcCatalogTests);
end.
