unit nik.fpc.catalog;

{ Single source of truth for all Free Pascal compiler flags, syntax modes, modeswitches,
  runtime safety checks, debug symbol formats, and Pascal compiler directives used by `nik`
  (CLI arg assembly, fpc.cfg generation, manifest schema/validation, CodeTools integration,
  source generation, and future LSP directive hover help). }

interface

uses
  SysUtils, nik.types;

type
  TFpcFlagCategory = (
    ffcConfig,
    ffcVerbosity,
    ffcBuildControl,
    ffcDialect,
    ffcCodegen,
    ffcDefines,
    ffcDebug,
    ffcChecks,
    ffcOptimization,
    ffcPaths,
    ffcLinkerCross
  );

  TFpcFlagSyntax = (
    ffsPlain,         // -n, -B, -Cn, -vq, -viwn, -vb, -gl, -gw2, -Xi, -Xd, ...
    ffsToggle,        // -Sh / -Sh-, -Sc / -Sc-, -Cr / -Cr-, -l / -l-, -g / -g-, ...
    ffsValue,         // -Fu<dir>, -M<mode>, -d<SYMBOL>, -k<arg>, @<file>, ...
    ffsToggleOrValue, // -O- / -O<level>
    ffsOptionalValue  // -XP / -XP<prefix>
  );

  TFpcFlag = (
    // Config
    ffNoDefaultConfig,
    ffConfigFile,
    // Verbosity & messages
    ffShowMessageNumbers,
    ffVerboseInfoWarnNote,
    ffFullPaths,
    ffLogo,
    ffShowHints,
    ffShowNotes,
    ffWarningsAsErrors,
    ffSuppressMessage,
    // Build control
    ffCleanRebuild,
    ffSkipLinking,
    // Dialect & syntax
    ffModeOrSwitch,
    ffLongStrings,
    ffCOperators,
    ffAssertions,
    ffInline,
    // Target, subsystem & codegen
    ffTargetCpu,
    ffTargetOs,
    ffWinGuiApp,
    ffPic,
    ffCpuType,
    ffFpuType,
    ffStackSize,
    ffMacOsMinVersion,
    // Conditional compilation
    ffDefine,
    ffUndefine,
    // Debug info & heaptrc
    ffDebugInfo,
    ffDebugLineInfo,
    ffDebugStabs,
    ffDebugDwarf2,
    ffDebugDwarf3,
    ffDebugDwarfSets,
    ffDebugExternal,
    ffDebugHeaptrc,
    // Runtime checks
    ffCheckRange,
    ffCheckOverflow,
    ffCheckIo,
    ffCheckStack,
    ffCheckObject,
    // Optimization & linking
    ffOptimization,
    ffCreateSmartLink,
    ffLinkSmart,
    ffStripSymbols,
    // Search paths & output
    ffUnitPath,
    ffIncludePath,
    ffLibraryPath,
    ffObjectPath,
    ffUnitOutputDir,
    ffExeOutputDir,
    ffBinutilsPath,
    ffDynamicLinker,
    ffOutputName,
    // Linker & cross-tools
    ffLinkerArg,
    ffBinutilsPrefix,
    ffSysroot,
    ffNoStandardLibPaths,
    ffInternalLinker,
    ffFpcresResources
  );

  TFpcFlagInfo = record
    Flag: TFpcFlag;
    Category: TFpcFlagCategory;
    Syntax: TFpcFlagSyntax;
    CliPrefix: string;
    ValuePlaceholder: string;
    DirectiveShort: string;
    DirectiveLong: string;
    ManifestField: string;
    Summary: string;
    OnDescription: string;
    OffDescription: string;
  end;

  TFpcMode = (
    fmObjFpc,
    fmDelphi,
    fmDelphiUnicode,
    fmFpc,
    fmTp,
    fmMacPas,
    fmIso,
    fmExtendedPascal
  );

  TFpcModeInfo = record
    Mode: TFpcMode;
    Name: string;
    IsDefault: Boolean;
    SupportsUnitsAndLibraries: Boolean;
    StarterNeedsLongStrings: Boolean;
    Summary: string;
  end;

  TFpcModeSwitch = (
    fmsAdvancedRecords,
    fmsTypeHelpers,
    fmsFunctionReferences,
    fmsAnonymousFunctions,
    fmsManagementOperators,
    fmsImplicitFunctionSpecialization,
    fmsPrefixedAttributes,
    fmsMultiHelpers,
    fmsArrayOperators,
    fmsNestedProcVars,
    fmsAutoderef,
    fmsUnicodeStrings,
    fmsDefaultParameters,
    fmsOut,
    fmsResult
  );

  TFpcModeSwitchInfo = record
    Switch: TFpcModeSwitch;
    Name: string;
    MinFpcVersion: string;
    Summary: string;
  end;

  TFpcRuntimeCheck = (
    frcRange,
    frcOverflow,
    frcIo,
    frcStack,
    frcObject
  );

  TFpcRuntimeCheckInfo = record
    Check: TFpcRuntimeCheck;
    Name: string;
    Flag: TFpcFlag;
    ShortLabel: string;
    Summary: string;
  end;

  TFpcDebugInfoFormat = (
    fdiDwarf2,
    fdiDwarf3,
    fdiLineInfo,
    fdiExternal,
    fdiStabs,
    fdiNone
  );

  TFpcDebugInfoSpec = record
    Format: TFpcDebugInfoFormat;
    Name: string;
    FlagLabel: string;
    DetailSuffix: string;
    Summary: string;
  end;

  TFpcDirective = (
    fdMode,
    fdModeSwitch,
    fdCodePage,
    fdResource,
    fdInclude,
    fdIfDef,
    fdIfNDef,
    fdIf,
    fdElse,
    fdElseIf,
    fdIfOpt,
    fdIfEnd,
    fdEndIf,
    fdPush,
    fdPop,
    // Toggle switches
    fdBoolEval,
    fdWriteableConst,
    fdTypeInfo,
    fdTypedAddress,
    fdVarStringChecks,
    fdExtendedSyntax,
    fdScopedEnums,
    fdZeroBasedStrings,
    fdMacro,
    fdWarnings,
    // Value & control directives
    fdMinEnumSize,
    fdPackEnum,
    fdPackRecords,
    fdAlign,
    fdInterfaces,
    fdLinkLib,
    fdLink,
    fdHint,
    fdNote,
    fdWarning,
    fdError,
    fdFatal,
    fdMessage
  );

  TFpcDirectiveInfo = record
    Directive: TFpcDirective;
    ShortName: string;
    LongName: string;
    Summary: string;
    OnDescription: string;
    OffDescription: string;
  end;

function FpcFlagInfo(Flag: TFpcFlag): TFpcFlagInfo;
function FpcFlagOn(Flag: TFpcFlag): string;
function FpcFlagOff(Flag: TFpcFlag): string;
function FpcFlagToggle(Flag: TFpcFlag; Enabled: Boolean): string;
function FpcFlagValue(Flag: TFpcFlag; const Value: string): string;
function FpcFlagLabel(Flag: TFpcFlag): string;
function FpcFlagEqualsArg(Flag: TFpcFlag; const Arg: string): Boolean;
function FpcFlagStartsArg(Flag: TFpcFlag; const Arg: string): Boolean;

{ True when Arg should be forwarded to Lazarus CodeTools (dialect, syntax flags, defines, unit/include paths). }
function FpcArgIsCodeToolsRelevant(const Arg: string): Boolean;

function FpcModeInfo(Mode: TFpcMode): TFpcModeInfo;
function FpcModeArg(Mode: TFpcMode): string;
function TryParseFpcMode(const Raw: string; out Mode: TFpcMode): Boolean;

function FpcModeSwitchInfo(Switch: TFpcModeSwitch): TFpcModeSwitchInfo;
function FpcModeSwitchArg(Switch: TFpcModeSwitch): string;
function TryParseFpcModeSwitch(const Raw: string; out Switch: TFpcModeSwitch): Boolean;

function FpcRuntimeCheckInfo(Check: TFpcRuntimeCheck): TFpcRuntimeCheckInfo;
function TryParseFpcRuntimeCheck(const Raw: string; out Check: TFpcRuntimeCheck): Boolean;

function FpcDebugInfoSpec(Format: TFpcDebugInfoFormat): TFpcDebugInfoSpec;
function TryParseFpcDebugInfoFormat(const Raw: string; out Format: TFpcDebugInfoFormat;
  AcceptAliases: Boolean = False): Boolean;

function FpcDirectiveInfo(Directive: TFpcDirective): TFpcDirectiveInfo;
function FpcModeDirective(Mode: TFpcMode): string;
function FpcFlagDirectiveToggle(Flag: TFpcFlag; Enabled: Boolean): string;
function FpcDirectiveWithArg(Directive: TFpcDirective; const Arg: string;
  LowerName: Boolean = False): string;

function TryFindFpcFlagByDirective(const Name: string; out Flag: TFpcFlag): Boolean;
function TryFindFpcDirectiveByName(const Name: string; out Directive: TFpcDirective): Boolean;

{ True for a word that Free Pascal rejects as an identifier (a program, unit or variable name) in at least one of
  its modes; case-insensitive. These are the reserved words of mode objfpc plus 'inline' of mode tp. }
function IsReservedPascalWord(const Ident: string): Boolean;
{ True for a lower-case word that the Pascal source shows as a keyword: the reserved words and the words with a
  meaning of their own in some places (generic, specialize, out, constref, exit, true, ...). }
function IsPascalKeyword(const IdentLower: string): Boolean;

implementation

const
  FpcFlagTable: array[TFpcFlag] of TFpcFlagInfo = (
    // Config
    (
      Flag: ffNoDefaultConfig;
      Category: ffcConfig;
      Syntax: ffsPlain;
      CliPrefix: '-n';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffConfigFile;
      Category: ffcConfig;
      Syntax: ffsValue;
      CliPrefix: '@';
      ValuePlaceholder: '<file>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    // Verbosity & messages
    (
      Flag: ffShowMessageNumbers;
      Category: ffcVerbosity;
      Syntax: ffsPlain;
      CliPrefix: '-vq';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffVerboseInfoWarnNote;
      Category: ffcVerbosity;
      Syntax: ffsPlain;
      CliPrefix: '-viwn';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffFullPaths;
      Category: ffcVerbosity;
      Syntax: ffsPlain;
      CliPrefix: '-vb';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffLogo;
      Category: ffcVerbosity;
      Syntax: ffsToggle;
      CliPrefix: '-l';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffShowHints;
      Category: ffcVerbosity;
      Syntax: ffsToggle;
      CliPrefix: '-vh';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: 'HINTS';
      ManifestField: 'warnings.hints';
      Summary: 'Enable or disable Free Pascal compiler hints.';
      OnDescription: 'Emit compiler hints (`{$HINTS ON}`).';
      OffDescription: 'Suppress compiler hints (`{$HINTS OFF}`).'
    ),
    (
      Flag: ffShowNotes;
      Category: ffcVerbosity;
      Syntax: ffsToggle;
      CliPrefix: '-vn';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: 'NOTES';
      ManifestField: 'warnings.notes';
      Summary: 'Enable or disable Free Pascal compiler notes.';
      OnDescription: 'Emit compiler notes (`{$NOTES ON}`).';
      OffDescription: 'Suppress compiler notes (`{$NOTES OFF}`).'
    ),
    (
      Flag: ffWarningsAsErrors;
      Category: ffcVerbosity;
      Syntax: ffsPlain;
      CliPrefix: '-Sew';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'warnings.asErrors';
      Summary: 'Treat compiler warnings as fatal errors.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffSuppressMessage;
      Category: ffcVerbosity;
      Syntax: ffsValue;
      CliPrefix: '-vm';
      ValuePlaceholder: '<id>';
      DirectiveShort: '';
      DirectiveLong: 'WARN';
      ManifestField: 'warnings.suppress';
      Summary: 'Specific Free Pascal message numbers to suppress (e.g. `[5024]`).';
      OnDescription: '';
      OffDescription: ''
    ),
    // Build control
    (
      Flag: ffCleanRebuild;
      Category: ffcBuildControl;
      Syntax: ffsPlain;
      CliPrefix: '-B';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffSkipLinking;
      Category: ffcBuildControl;
      Syntax: ffsPlain;
      CliPrefix: '-Cn';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    // Dialect & syntax
    (
      Flag: ffModeOrSwitch;
      Category: ffcDialect;
      Syntax: ffsValue;
      CliPrefix: '-M';
      ValuePlaceholder: '<mode>';
      DirectiveShort: '';
      DirectiveLong: 'MODE';
      ManifestField: 'build.mode';
      Summary: 'Default Object Pascal syntax mode (`objfpc`, `delphi`, …).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffLongStrings;
      Category: ffcDialect;
      Syntax: ffsToggle;
      CliPrefix: '-Sh';
      ValuePlaceholder: '';
      DirectiveShort: 'H';
      DirectiveLong: 'LONGSTRINGS';
      ManifestField: 'build.longStrings';
      Summary: 'Enable `AnsiString` (`{$H+}`) for `string` by default.';
      OnDescription: 'Treat `string` as dynamically managed `AnsiString`.';
      OffDescription: 'Treat `string` as 255-byte `ShortString`.'
    ),
    (
      Flag: ffCOperators;
      Category: ffcDialect;
      Syntax: ffsToggle;
      CliPrefix: '-Sc';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: 'COPERATORS';
      ManifestField: 'build.cOperators';
      Summary: 'Enable C-style assignment operators (`+=`, `-=`, `*=`, `/=`).';
      OnDescription: 'Allow C-style compound assignment operators (`+=`, `-=`, `*=`, `/=`).';
      OffDescription: 'Disallow C-style compound assignment operators.'
    ),
    (
      Flag: ffAssertions;
      Category: ffcDialect;
      Syntax: ffsToggle;
      CliPrefix: '-Sa';
      ValuePlaceholder: '';
      DirectiveShort: 'C';
      DirectiveLong: 'ASSERTIONS';
      ManifestField: 'build.assertions';
      Summary: 'Compile `Assert(...)` runtime checks.';
      OnDescription: 'Generate code for `Assert(...)` checks at runtime.';
      OffDescription: 'Omit `Assert(...)` runtime checks.'
    ),
    (
      Flag: ffInline;
      Category: ffcDialect;
      Syntax: ffsToggle;
      CliPrefix: '-Si';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: 'INLINE';
      ManifestField: 'build.inline';
      Summary: 'Enable `inline` routine expansion.';
      OnDescription: 'Allow the compiler to expand routines marked `inline`.';
      OffDescription: 'Disable `inline` routine expansion.'
    ),
    // Target, subsystem & codegen
    (
      Flag: ffTargetCpu;
      Category: ffcCodegen;
      Syntax: ffsValue;
      CliPrefix: '-P';
      ValuePlaceholder: '<cpu>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'toolchain.target';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffTargetOs;
      Category: ffcCodegen;
      Syntax: ffsValue;
      CliPrefix: '-T';
      ValuePlaceholder: '<os>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'toolchain.target';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffWinGuiApp;
      Category: ffcCodegen;
      Syntax: ffsToggle;
      CliPrefix: '-WG';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: 'APPTYPE';
      ManifestField: 'build.subsystem';
      Summary: 'Application subsystem (`console` or `gui`).';
      OnDescription: 'Target the Windows GUI subsystem without an attached console.';
      OffDescription: 'Target the standard console subsystem.'
    ),
    (
      Flag: ffPic;
      Category: ffcCodegen;
      Syntax: ffsToggle;
      CliPrefix: '-Cg';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.pic';
      Summary: 'Position-independent code generation (`auto`, `true`, `false`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffCpuType;
      Category: ffcCodegen;
      Syntax: ffsValue;
      CliPrefix: '-Cp';
      ValuePlaceholder: '<cpu>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.cpuType';
      Summary: 'Target CPU instruction set (e.g. `COREAVX2`, `ARMV8`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffFpuType;
      Category: ffcCodegen;
      Syntax: ffsValue;
      CliPrefix: '-Cf';
      ValuePlaceholder: '<fpu>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.fpuType';
      Summary: 'Target FPU / vector instruction set (e.g. `AVX2`, `VFPv4`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffStackSize;
      Category: ffcCodegen;
      Syntax: ffsValue;
      CliPrefix: '-Cs';
      ValuePlaceholder: '<bytes>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.stackSize';
      Summary: 'Explicit stack size in bytes.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffMacOsMinVersion;
      Category: ffcCodegen;
      Syntax: ffsValue;
      CliPrefix: '-WM';
      ValuePlaceholder: '<version>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    // Conditional compilation
    (
      Flag: ffDefine;
      Category: ffcDefines;
      Syntax: ffsValue;
      CliPrefix: '-d';
      ValuePlaceholder: '<SYMBOL>';
      DirectiveShort: '';
      DirectiveLong: 'DEFINE';
      ManifestField: 'build.defines';
      Summary: 'Conditional compilation symbols (`{$IFDEF SYMBOL}`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffUndefine;
      Category: ffcDefines;
      Syntax: ffsValue;
      CliPrefix: '-u';
      ValuePlaceholder: '<SYMBOL>';
      DirectiveShort: '';
      DirectiveLong: 'UNDEF';
      ManifestField: 'build.undefines';
      Summary: 'Conditional symbols to undefine (emitted before `defines`).';
      OnDescription: '';
      OffDescription: ''
    ),
    // Debug info & heaptrc
    (
      Flag: ffDebugInfo;
      Category: ffcDebug;
      Syntax: ffsToggle;
      CliPrefix: '-g';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.debugInfo';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffDebugLineInfo;
      Category: ffcDebug;
      Syntax: ffsPlain;
      CliPrefix: '-gl';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.debugInfo';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffDebugStabs;
      Category: ffcDebug;
      Syntax: ffsPlain;
      CliPrefix: '-gs';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.debugInfo';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffDebugDwarf2;
      Category: ffcDebug;
      Syntax: ffsPlain;
      CliPrefix: '-gw2';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.debugInfo';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffDebugDwarf3;
      Category: ffcDebug;
      Syntax: ffsPlain;
      CliPrefix: '-gw3';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.debugInfo';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffDebugDwarfSets;
      Category: ffcDebug;
      Syntax: ffsPlain;
      CliPrefix: '-godwarfsets';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffDebugExternal;
      Category: ffcDebug;
      Syntax: ffsPlain;
      CliPrefix: '-Xg';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.debugInfo';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffDebugHeaptrc;
      Category: ffcDebug;
      Syntax: ffsPlain;
      CliPrefix: '-gh';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.heaptrc';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    // Runtime checks
    (
      Flag: ffCheckRange;
      Category: ffcChecks;
      Syntax: ffsToggle;
      CliPrefix: '-Cr';
      ValuePlaceholder: '';
      DirectiveShort: 'R';
      DirectiveLong: 'RANGECHECKS';
      ManifestField: 'build.checks';
      Summary: 'Verify array, string, and subrange bounds at runtime (`-Cr`).';
      OnDescription: 'Enable runtime range checking for arrays, strings, and subranges.';
      OffDescription: 'Disable runtime range checking.'
    ),
    (
      Flag: ffCheckOverflow;
      Category: ffcChecks;
      Syntax: ffsToggle;
      CliPrefix: '-Co';
      ValuePlaceholder: '';
      DirectiveShort: 'Q';
      DirectiveLong: 'OVERFLOWCHECKS';
      ManifestField: 'build.checks';
      Summary: 'Detect integer arithmetic overflows at runtime (`-Co`).';
      OnDescription: 'Enable runtime integer overflow checking.';
      OffDescription: 'Disable runtime integer overflow checking.'
    ),
    (
      Flag: ffCheckIo;
      Category: ffcChecks;
      Syntax: ffsToggle;
      CliPrefix: '-Ci';
      ValuePlaceholder: '';
      DirectiveShort: 'I';
      DirectiveLong: 'IOCHECKS';
      ManifestField: 'build.checks';
      Summary: 'Check `IOResult` automatically after standard file I/O operations (`-Ci`).';
      OnDescription: 'Check `IOResult` automatically after standard I/O calls.';
      OffDescription: 'Do not automatically check `IOResult` after I/O calls.'
    ),
    (
      Flag: ffCheckStack;
      Category: ffcChecks;
      Syntax: ffsToggle;
      CliPrefix: '-Ct';
      ValuePlaceholder: '';
      DirectiveShort: 'S';
      DirectiveLong: 'STACKCHECKS';
      ManifestField: 'build.checks';
      Summary: 'Check for stack overflow on routine entry (`-Ct`).';
      OnDescription: 'Enable runtime stack overflow checking on routine entry.';
      OffDescription: 'Disable runtime stack overflow checking.'
    ),
    (
      Flag: ffCheckObject;
      Category: ffcChecks;
      Syntax: ffsToggle;
      CliPrefix: '-CR';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: 'OBJECTCHECKS';
      ManifestField: 'build.checks';
      Summary: 'Verify virtual method calls and `as`/`is` object casts (`-CR`).';
      OnDescription: 'Verify `Self` and virtual method tables on object/class calls.';
      OffDescription: 'Disable runtime object/method verification.'
    ),
    // Optimization & linking
    (
      Flag: ffOptimization;
      Category: ffcOptimization;
      Syntax: ffsToggleOrValue;
      CliPrefix: '-O';
      ValuePlaceholder: '<level>';
      DirectiveShort: '';
      DirectiveLong: 'OPTIMIZATION';
      ManifestField: 'build.optimization';
      Summary: 'Compiler optimization level (`0`..`4`, `none`, `default`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffCreateSmartLink;
      Category: ffcOptimization;
      Syntax: ffsToggle;
      CliPrefix: '-CX';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: 'SMARTLINK';
      ManifestField: 'build.smartLink';
      Summary: 'Create smartlinkable units (`{$SMARTLINK ON}`).';
      OnDescription: 'Emit smartlinkable code sections per routine/symbol.';
      OffDescription: 'Emit a single monolithic object section per unit.'
    ),
    (
      Flag: ffLinkSmart;
      Category: ffcOptimization;
      Syntax: ffsToggle;
      CliPrefix: '-XX';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.smartLink';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffStripSymbols;
      Category: ffcOptimization;
      Syntax: ffsToggle;
      CliPrefix: '-Xs';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.stripSymbols';
      Summary: 'Strip debug/symbol tables from the linked binary.';
      OnDescription: '';
      OffDescription: ''
    ),
    // Search paths & output
    (
      Flag: ffUnitPath;
      Category: ffcPaths;
      Syntax: ffsValue;
      CliPrefix: '-Fu';
      ValuePlaceholder: '<dir>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.unitPaths';
      Summary: 'Unit search directories relative to `nik.yaml`.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffIncludePath;
      Category: ffcPaths;
      Syntax: ffsValue;
      CliPrefix: '-Fi';
      ValuePlaceholder: '<dir>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.includePaths';
      Summary: 'Include file (`{$I ...}`) search directories.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffLibraryPath;
      Category: ffcPaths;
      Syntax: ffsValue;
      CliPrefix: '-Fl';
      ValuePlaceholder: '<dir>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.libraryPaths';
      Summary: 'Native linker library search directories.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffObjectPath;
      Category: ffcPaths;
      Syntax: ffsValue;
      CliPrefix: '-Fo';
      ValuePlaceholder: '<dir>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.objectPaths';
      Summary: 'Object file (`.o` / `.obj`) search directories.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffUnitOutputDir;
      Category: ffcPaths;
      Syntax: ffsValue;
      CliPrefix: '-FU';
      ValuePlaceholder: '<dir>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffExeOutputDir;
      Category: ffcPaths;
      Syntax: ffsValue;
      CliPrefix: '-FE';
      ValuePlaceholder: '<dir>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'output';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffBinutilsPath;
      Category: ffcPaths;
      Syntax: ffsValue;
      CliPrefix: '-FD';
      ValuePlaceholder: '<dir>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffDynamicLinker;
      Category: ffcPaths;
      Syntax: ffsValue;
      CliPrefix: '-FL';
      ValuePlaceholder: '<path>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffOutputName;
      Category: ffcPaths;
      Syntax: ffsValue;
      CliPrefix: '-o';
      ValuePlaceholder: '<name>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'output';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    // Linker & cross-tools
    (
      Flag: ffLinkerArg;
      Category: ffcLinkerCross;
      Syntax: ffsValue;
      CliPrefix: '-k';
      ValuePlaceholder: '<arg>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: 'build.linkerArgs';
      Summary: 'Raw flags forwarded directly to the linker.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffBinutilsPrefix;
      Category: ffcLinkerCross;
      Syntax: ffsOptionalValue;
      CliPrefix: '-XP';
      ValuePlaceholder: '<prefix>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffSysroot;
      Category: ffcLinkerCross;
      Syntax: ffsValue;
      CliPrefix: '-XR';
      ValuePlaceholder: '<dir>';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffNoStandardLibPaths;
      Category: ffcLinkerCross;
      Syntax: ffsPlain;
      CliPrefix: '-Xd';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffInternalLinker;
      Category: ffcLinkerCross;
      Syntax: ffsPlain;
      CliPrefix: '-Xi';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Flag: ffFpcresResources;
      Category: ffcLinkerCross;
      Syntax: ffsPlain;
      CliPrefix: '-FF';
      ValuePlaceholder: '';
      DirectiveShort: '';
      DirectiveLong: '';
      ManifestField: '';
      Summary: '';
      OnDescription: '';
      OffDescription: ''
    )
  );

  FpcModeTable: array[TFpcMode] of TFpcModeInfo = (
    (
      Mode: fmObjFpc;
      Name: 'objfpc';
      IsDefault: True;
      SupportsUnitsAndLibraries: True;
      StarterNeedsLongStrings: True;
      Summary: 'Object Pascal mode with strict Free Pascal extensions (`@` proc pointers, `specialize`/`generic`).'
    ),
    (
      Mode: fmDelphi;
      Name: 'delphi';
      IsDefault: False;
      SupportsUnitsAndLibraries: True;
      StarterNeedsLongStrings: True;
      Summary: 'Delphi-compatible Object Pascal syntax mode.'
    ),
    (
      Mode: fmDelphiUnicode;
      Name: 'delphiunicode';
      IsDefault: False;
      SupportsUnitsAndLibraries: True;
      StarterNeedsLongStrings: False;
      Summary: 'Delphi mode where `string` defaults to `UnicodeString`.'
    ),
    (
      Mode: fmFpc;
      Name: 'fpc';
      IsDefault: False;
      SupportsUnitsAndLibraries: True;
      StarterNeedsLongStrings: False;
      Summary: 'Classic Free Pascal dialect mode (without classes/exceptions by default).'
    ),
    (
      Mode: fmTp;
      Name: 'tp';
      IsDefault: False;
      SupportsUnitsAndLibraries: True;
      StarterNeedsLongStrings: False;
      Summary: 'Turbo Pascal 7 compatibility mode.'
    ),
    (
      Mode: fmMacPas;
      Name: 'macpas';
      IsDefault: False;
      SupportsUnitsAndLibraries: True;
      StarterNeedsLongStrings: False;
      Summary: 'Macintosh Pascal dialect compatibility mode.'
    ),
    (
      Mode: fmIso;
      Name: 'iso';
      IsDefault: False;
      SupportsUnitsAndLibraries: False;
      StarterNeedsLongStrings: False;
      Summary: 'ISO 7185 Standard Pascal mode.'
    ),
    (
      Mode: fmExtendedPascal;
      Name: 'extendedpascal';
      IsDefault: False;
      SupportsUnitsAndLibraries: False;
      StarterNeedsLongStrings: False;
      Summary: 'ISO 10206 Extended Pascal mode.'
    )
  );

  FpcModeSwitchTable: array[TFpcModeSwitch] of TFpcModeSwitchInfo = (
    (
      Switch: fmsAdvancedRecords;
      Name: 'advancedRecords';
      MinFpcVersion: '';
      Summary: 'Allow methods, properties, class operators, and visibility sections on `record` types.'
    ),
    (
      Switch: fmsTypeHelpers;
      Name: 'typeHelpers';
      MinFpcVersion: '';
      Summary: 'Allow `record helper` / `type helper` extensions on primitive and structured types.'
    ),
    (
      Switch: fmsFunctionReferences;
      Name: 'functionReferences';
      MinFpcVersion: '3.3.1';
      Summary: 'Enable `reference to procedure/function` closure types (FPC 3.3.1+).'
    ),
    (
      Switch: fmsAnonymousFunctions;
      Name: 'anonymousFunctions';
      MinFpcVersion: '3.3.1';
      Summary: 'Enable inline anonymous `procedure`/`function` expressions (FPC 3.3.1+).'
    ),
    (
      Switch: fmsManagementOperators;
      Name: 'managementOperators';
      MinFpcVersion: '';
      Summary: 'Enable `Initialize`, `Finalize`, `Copy`, and `AddRef` record operators.'
    ),
    (
      Switch: fmsImplicitFunctionSpecialization;
      Name: 'implicitFunctionSpecialization';
      MinFpcVersion: '3.3.1';
      Summary: 'Infer generic routine type parameters without explicit `specialize` (FPC 3.3.1+).'
    ),
    (
      Switch: fmsPrefixedAttributes;
      Name: 'prefixedAttributes';
      MinFpcVersion: '';
      Summary: 'Enable `[Attribute]` syntax before types, methods, and properties.'
    ),
    (
      Switch: fmsMultiHelpers;
      Name: 'multiHelpers';
      MinFpcVersion: '';
      Summary: 'Allow multiple active helpers on the same target type simultaneously.'
    ),
    (
      Switch: fmsArrayOperators;
      Name: 'arrayOperators';
      MinFpcVersion: '';
      Summary: 'Enable `+` concatenation operator on dynamic arrays.'
    ),
    (
      Switch: fmsNestedProcVars;
      Name: 'nestedProcVars';
      MinFpcVersion: '';
      Summary: 'Allow passing nested local procedures as `is nested` procedural values.'
    ),
    (
      Switch: fmsAutoderef;
      Name: 'autoderef';
      MinFpcVersion: '';
      Summary: 'Automatically dereference typed pointers on field/element access.'
    ),
    (
      Switch: fmsUnicodeStrings;
      Name: 'unicodestrings';
      MinFpcVersion: '';
      Summary: 'Map `string` to UTF-16 `UnicodeString` (`{$H+}`).'
    ),
    (
      Switch: fmsDefaultParameters;
      Name: 'defaultParameters';
      MinFpcVersion: '';
      Summary: 'Allow default parameter values in routine declarations.'
    ),
    (
      Switch: fmsOut;
      Name: 'out';
      MinFpcVersion: '';
      Summary: 'Enable the `out` parameter modifier.'
    ),
    (
      Switch: fmsResult;
      Name: 'result';
      MinFpcVersion: '';
      Summary: 'Enable the implicit `Result` variable inside functions.'
    )
  );

  FpcRuntimeCheckTable: array[TFpcRuntimeCheck] of TFpcRuntimeCheckInfo = (
    (
      Check: frcRange;
      Name: 'range';
      Flag: ffCheckRange;
      ShortLabel: 'range checking';
      Summary: 'Verify array, string, and subrange bounds at runtime (`-Cr`).'
    ),
    (
      Check: frcOverflow;
      Name: 'overflow';
      Flag: ffCheckOverflow;
      ShortLabel: 'integer overflow';
      Summary: 'Detect integer arithmetic overflows at runtime (`-Co`).'
    ),
    (
      Check: frcIo;
      Name: 'io';
      Flag: ffCheckIo;
      ShortLabel: 'I/O checking';
      Summary: 'Check `IOResult` automatically after standard file I/O operations (`-Ci`).'
    ),
    (
      Check: frcStack;
      Name: 'stack';
      Flag: ffCheckStack;
      ShortLabel: 'stack checking';
      Summary: 'Check for stack overflow on routine entry (`-Ct`).'
    ),
    (
      Check: frcObject;
      Name: 'object';
      Flag: ffCheckObject;
      ShortLabel: 'method/object verification';
      Summary: 'Verify virtual method calls and `as`/`is` object casts (`-CR`).'
    )
  );

  FpcDebugInfoTable: array[TFpcDebugInfoFormat] of TFpcDebugInfoSpec = (
    (
      Format: fdiDwarf2;
      Name: 'dwarf2';
      FlagLabel: '-gl -gw2';
      DetailSuffix: ' (debug default)';
      Summary: 'DWARF v2 debug symbols with `lineinfo` backtraces (broadest LLDB/GDB compatibility).'
    ),
    (
      Format: fdiDwarf3;
      Name: 'dwarf3';
      FlagLabel: '-gl -gw3';
      DetailSuffix: '';
      Summary: 'DWARF v3 debug symbols with `lineinfo` backtraces (improved dynamic array/string inspection).'
    ),
    (
      Format: fdiLineInfo;
      Name: 'lineinfo';
      FlagLabel: '-gl';
      DetailSuffix: '';
      Summary: 'Lightweight line-number backtrace info without full DWARF type tables.'
    ),
    (
      Format: fdiExternal;
      Name: 'external';
      FlagLabel: '-gl -gw2 -Xg';
      DetailSuffix: '';
      Summary: 'Emit debug symbols into an external `.dbg` companion file (`-Xg`).'
    ),
    (
      Format: fdiStabs;
      Name: 'stabs';
      FlagLabel: '-gl -gs';
      DetailSuffix: '';
      Summary: 'Legacy Stabs debug symbol format (`-gs`).'
    ),
    (
      Format: fdiNone;
      Name: 'none';
      FlagLabel: '-g-';
      DetailSuffix: ' (release default)';
      Summary: 'Omit debug symbol generation.'
    )
  );

  FpcDirectiveTable: array[TFpcDirective] of TFpcDirectiveInfo = (
    (
      Directive: fdMode;
      ShortName: '';
      LongName: 'MODE';
      Summary: 'Set the Pascal syntax dialect for the current unit or program.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdModeSwitch;
      ShortName: '';
      LongName: 'MODESWITCH';
      Summary: 'Enable or disable an individual Free Pascal syntax feature switch.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdCodePage;
      ShortName: '';
      LongName: 'CODEPAGE';
      Summary: 'Specify the character encoding of string literals in the source file.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdResource;
      ShortName: 'R';
      LongName: 'RESOURCE';
      Summary: 'Link a compiled resource file (`.res`, `.lfm`) into the binary.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdInclude;
      ShortName: 'I';
      LongName: 'INCLUDE';
      Summary: 'Include a source fragment or compiler information macro (`%DATE%`, `%FPCVERSION%`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdIfDef;
      ShortName: '';
      LongName: 'IFDEF';
      Summary: 'Compile the following block only if the specified symbol is defined.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdIfNDef;
      ShortName: '';
      LongName: 'IFNDEF';
      Summary: 'Compile the following block only if the specified symbol is not defined.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdIf;
      ShortName: '';
      LongName: 'IF';
      Summary: 'Compile the following block when a compile-time expression evaluates to true.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdElse;
      ShortName: '';
      LongName: 'ELSE';
      Summary: 'Alternative branch for a conditional compilation directive.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdElseIf;
      ShortName: '';
      LongName: 'ELSEIF';
      Summary: 'Conditional alternative branch evaluated when the preceding `{$IF}` / `{$ELSEIF}` condition is false.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdIfOpt;
      ShortName: '';
      LongName: 'IFOPT';
      Summary: 'Compile the following block depending on whether a short compiler switch (e.g. `R+`, `H+`) is currently active.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdIfEnd;
      ShortName: '';
      LongName: 'IFEND';
      Summary: 'Close a conditional compilation block started by `{$IF}` / `{$IFOPT}`.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdEndIf;
      ShortName: '';
      LongName: 'ENDIF';
      Summary: 'Close a conditional compilation block.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdPush;
      ShortName: '';
      LongName: 'PUSH';
      Summary: 'Save the current compiler directive and warning settings on a stack.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdPop;
      ShortName: '';
      LongName: 'POP';
      Summary: 'Restore the previously saved compiler directive and warning settings.';
      OnDescription: '';
      OffDescription: ''
    ),
    // Toggle switches
    (
      Directive: fdBoolEval;
      ShortName: 'B';
      LongName: 'BOOLEVAL';
      Summary: 'Control complete vs. short-circuit boolean expression evaluation.';
      OnDescription: 'Evaluate all terms of boolean expressions completely (no short-circuiting).';
      OffDescription: 'Use short-circuit boolean evaluation (stop once the result is known).'
    ),
    (
      Directive: fdWriteableConst;
      ShortName: 'J';
      LongName: 'WRITEABLECONST';
      Summary: 'Allow or disallow assigning new values to typed `const` declarations.';
      OnDescription: 'Treat typed constants as writable (assignable) static variables.';
      OffDescription: 'Treat typed constants as read-only (non-assignable).'
    ),
    (
      Directive: fdTypeInfo;
      ShortName: 'M';
      LongName: 'TYPEINFO';
      Summary: 'Control runtime type information (RTTI) generation for `published` sections.';
      OnDescription: 'Generate RTTI (`{$M+}`) for classes and their `published` members.';
      OffDescription: 'Do not automatically generate `published` RTTI for declared classes.'
    ),
    (
      Directive: fdTypedAddress;
      ShortName: 'T';
      LongName: 'TYPEDADDRESS';
      Summary: 'Control whether the `@` operator returns a typed pointer or an untyped `Pointer`.';
      OnDescription: 'The `@` address operator returns a typed pointer (`^T`).';
      OffDescription: 'The `@` address operator returns an untyped `Pointer`.'
    ),
    (
      Directive: fdVarStringChecks;
      ShortName: 'V';
      LongName: 'VARSTRINGCHECKS';
      Summary: 'Require exact declared string size matching for `ShortString` `var` parameters.';
      OnDescription: 'Enforce strict declared length matching on `ShortString` `var` parameters.';
      OffDescription: 'Allow passing any `ShortString` size to `var` `string` parameters.'
    ),
    (
      Directive: fdExtendedSyntax;
      ShortName: 'X';
      LongName: 'EXTENDEDSYNTAX';
      Summary: 'Enable extended Pascal syntax (discarding function return values, `PChar` strings).';
      OnDescription: 'Allow calling functions as procedures and using null-terminated `PChar` operations.';
      OffDescription: 'Require strict Pascal syntax (function results cannot be discarded).'
    ),
    (
      Directive: fdScopedEnums;
      ShortName: '';
      LongName: 'SCOPEDENUMS';
      Summary: 'Require enumeration type qualification when referencing enum members (`TEnum.Value`).';
      OnDescription: 'Require enum members to be qualified with their type name (`TEnum.Value`).';
      OffDescription: 'Allow referencing enum members without their type prefix.'
    ),
    (
      Directive: fdZeroBasedStrings;
      ShortName: '';
      LongName: 'ZEROBASEDSTRINGS';
      Summary: 'Switch string character indexing between 0-based and 1-based.';
      OnDescription: 'Index string characters starting at `0` (`S[0]`).';
      OffDescription: 'Index string characters starting at `1` (`S[1]`, standard Pascal).'
    ),
    (
      Directive: fdMacro;
      ShortName: '';
      LongName: 'MACRO';
      Summary: 'Enable or disable C-style `{$DEFINE}` macro expansion in source code.';
      OnDescription: 'Enable `{$DEFINE name:=value}` macro substitution.';
      OffDescription: 'Disable macro substitution (`{$DEFINE}` only sets conditional symbols).'
    ),
    (
      Directive: fdWarnings;
      ShortName: '';
      LongName: 'WARNINGS';
      Summary: 'Enable or disable compiler warnings locally from this point forward.';
      OnDescription: 'Emit compiler warning messages.';
      OffDescription: 'Suppress compiler warning messages locally.'
    ),
    // Value & control directives
    (
      Directive: fdMinEnumSize;
      ShortName: 'Z';
      LongName: 'MINENUMSIZE';
      Summary: 'Set the minimum storage size in bytes for enumeration types (`1`, `2`, or `4`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdPackEnum;
      ShortName: '';
      LongName: 'PACKENUM';
      Summary: 'Set the minimum byte size for enumeration types (`1`, `2`, `4`, `NORMAL`, or `DEFAULT`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdPackRecords;
      ShortName: '';
      LongName: 'PACKRECORDS';
      Summary: 'Set record field alignment in bytes (`1`, `2`, `4`, `8`, `16`, `C`, or `DEFAULT`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdAlign;
      ShortName: 'A';
      LongName: 'ALIGN';
      Summary: 'Control data and record field alignment (`ON`, `OFF`, `1`, `2`, `4`, `8`, `16`, `DEFAULT`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdInterfaces;
      ShortName: '';
      LongName: 'INTERFACES';
      Summary: 'Select the default interface model (`COM` reference-counted or `CORBA` raw interfaces).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdLinkLib;
      ShortName: '';
      LongName: 'LINKLIB';
      Summary: 'Pass an external native library to the linker (e.g. `{$linklib c}`).';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdLink;
      ShortName: 'L';
      LongName: 'LINK';
      Summary: 'Link an external object file (`.o` / `.obj`) into the compiled binary.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdHint;
      ShortName: '';
      LongName: 'HINT';
      Summary: 'Emit a custom compiler hint message at this location.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdNote;
      ShortName: '';
      LongName: 'NOTE';
      Summary: 'Emit a custom compiler note message at this location.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdWarning;
      ShortName: '';
      LongName: 'WARNING';
      Summary: 'Emit a custom compiler warning message at this location.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdError;
      ShortName: '';
      LongName: 'ERROR';
      Summary: 'Emit a custom compiler error message at this location.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdFatal;
      ShortName: '';
      LongName: 'FATAL';
      Summary: 'Emit a fatal compiler error message and immediately abort compilation.';
      OnDescription: '';
      OffDescription: ''
    ),
    (
      Directive: fdMessage;
      ShortName: '';
      LongName: 'MESSAGE';
      Summary: 'Emit a custom compiler message (`HINT`, `NOTE`, `WARN`, `ERROR`, or `FATAL`).';
      OnDescription: '';
      OffDescription: ''
    )
  );

function FpcFlagInfo(Flag: TFpcFlag): TFpcFlagInfo;
begin
  if (Ord(Flag) < Ord(Low(TFpcFlag))) or (Ord(Flag) > Ord(High(TFpcFlag))) then
    raise ENikError.CreateFmt('Unsupported TFpcFlag ordinal: %d', [Ord(Flag)]);
  Result := FpcFlagTable[Flag];
end;

function FpcFlagOn(Flag: TFpcFlag): string;
begin
  Result := FpcFlagInfo(Flag).CliPrefix;
end;

function FpcFlagOff(Flag: TFpcFlag): string;
var
  Info: TFpcFlagInfo;
begin
  Info := FpcFlagInfo(Flag);
  if not (Info.Syntax in [ffsToggle, ffsToggleOrValue]) then
    raise ENikError.CreateFmt('FPC flag ''%s'' does not support ''-'' negation.', [Info.CliPrefix]);
  Result := Info.CliPrefix + '-';
end;

function FpcFlagToggle(Flag: TFpcFlag; Enabled: Boolean): string;
begin
  if Enabled then
    Result := FpcFlagOn(Flag)
  else
    Result := FpcFlagOff(Flag);
end;

function FpcFlagValue(Flag: TFpcFlag; const Value: string): string;
var
  Info: TFpcFlagInfo;
begin
  Info := FpcFlagInfo(Flag);
  if not (Info.Syntax in [ffsValue, ffsToggleOrValue, ffsOptionalValue]) then
    raise ENikError.CreateFmt('FPC flag ''%s'' does not accept a value argument.', [Info.CliPrefix]);
  Result := Info.CliPrefix + Value;
end;

{$push}{$warn 6018 off}
function FpcFlagLabel(Flag: TFpcFlag): string;
var
  Info: TFpcFlagInfo;
begin
  Info := FpcFlagInfo(Flag);
  case Info.Syntax of
    ffsPlain:
      Result := Info.CliPrefix;
    ffsToggle:
      Result := Info.CliPrefix + ' / ' + Info.CliPrefix + '-';
    ffsValue:
      Result := Info.CliPrefix + Info.ValuePlaceholder;
    ffsToggleOrValue:
      Result := Info.CliPrefix + '- / ' + Info.CliPrefix + Info.ValuePlaceholder;
    ffsOptionalValue:
      if Info.ValuePlaceholder <> '' then
        Result := Info.CliPrefix + '[' + Info.ValuePlaceholder + ']'
      else
        Result := Info.CliPrefix;
  else
    raise ENikError.CreateFmt('Unsupported TFpcFlagSyntax ordinal: %d', [Ord(Info.Syntax)]);
  end;
end;
{$pop}

function FpcFlagEqualsArg(Flag: TFpcFlag; const Arg: string): Boolean;
begin
  Result := Arg = FpcFlagInfo(Flag).CliPrefix;
end;

function FpcFlagStartsArg(Flag: TFpcFlag; const Arg: string): Boolean;
var
  Prefix: string;
begin
  Prefix := FpcFlagInfo(Flag).CliPrefix;
  Result := (Length(Arg) >= Length(Prefix)) and (Copy(Arg, 1, Length(Prefix)) = Prefix);
end;

function FpcArgIsCodeToolsRelevant(const Arg: string): Boolean;
begin
  // Forward dialect (-M*), all syntax/strictness flags (-S*, including -Sh, -Sc, -Sa, -Si, -Sew,
  // and user fpcArgs), conditional symbols (-d*, -u*), and unit/include search paths (-Fu*, -Fi*).
  Result :=
    FpcFlagStartsArg(ffModeOrSwitch, Arg) or
    ((Length(Arg) >= 2) and (Arg[1] = '-') and (Arg[2] = 'S')) or
    FpcFlagStartsArg(ffDefine, Arg) or
    FpcFlagStartsArg(ffUndefine, Arg) or
    FpcFlagStartsArg(ffUnitPath, Arg) or
    FpcFlagStartsArg(ffIncludePath, Arg);
end;

function FpcModeInfo(Mode: TFpcMode): TFpcModeInfo;
begin
  if (Ord(Mode) < Ord(Low(TFpcMode))) or (Ord(Mode) > Ord(High(TFpcMode))) then
    raise ENikError.CreateFmt('Unsupported TFpcMode ordinal: %d', [Ord(Mode)]);
  Result := FpcModeTable[Mode];
end;

function FpcModeArg(Mode: TFpcMode): string;
begin
  Result := FpcFlagValue(ffModeOrSwitch, FpcModeInfo(Mode).Name);
end;

function TryParseFpcMode(const Raw: string; out Mode: TFpcMode): Boolean;
var
  Trimmed: string;
  M: TFpcMode;
begin
  Trimmed := Trim(Raw);
  for M := Low(TFpcMode) to High(TFpcMode) do
    if SameText(Trimmed, FpcModeTable[M].Name) then
    begin
      Mode := M;
      Exit(True);
    end;
  Mode := Low(TFpcMode);
  Result := False;
end;

function FpcModeSwitchInfo(Switch: TFpcModeSwitch): TFpcModeSwitchInfo;
begin
  if (Ord(Switch) < Ord(Low(TFpcModeSwitch))) or (Ord(Switch) > Ord(High(TFpcModeSwitch))) then
    raise ENikError.CreateFmt('Unsupported TFpcModeSwitch ordinal: %d', [Ord(Switch)]);
  Result := FpcModeSwitchTable[Switch];
end;

function FpcModeSwitchArg(Switch: TFpcModeSwitch): string;
begin
  Result := FpcFlagValue(ffModeOrSwitch, FpcModeSwitchInfo(Switch).Name);
end;

function TryParseFpcModeSwitch(const Raw: string; out Switch: TFpcModeSwitch): Boolean;
var
  Trimmed: string;
  Sw: TFpcModeSwitch;
begin
  Trimmed := Trim(Raw);
  for Sw := Low(TFpcModeSwitch) to High(TFpcModeSwitch) do
    if SameText(Trimmed, FpcModeSwitchTable[Sw].Name) then
    begin
      Switch := Sw;
      Exit(True);
    end;
  Switch := Low(TFpcModeSwitch);
  Result := False;
end;

function FpcRuntimeCheckInfo(Check: TFpcRuntimeCheck): TFpcRuntimeCheckInfo;
begin
  if (Ord(Check) < Ord(Low(TFpcRuntimeCheck))) or (Ord(Check) > Ord(High(TFpcRuntimeCheck))) then
    raise ENikError.CreateFmt('Unsupported TFpcRuntimeCheck ordinal: %d', [Ord(Check)]);
  Result := FpcRuntimeCheckTable[Check];
end;

function TryParseFpcRuntimeCheck(const Raw: string; out Check: TFpcRuntimeCheck): Boolean;
var
  Trimmed: string;
  C: TFpcRuntimeCheck;
begin
  Trimmed := Trim(Raw);
  for C := Low(TFpcRuntimeCheck) to High(TFpcRuntimeCheck) do
    if SameText(Trimmed, FpcRuntimeCheckTable[C].Name) then
    begin
      Check := C;
      Exit(True);
    end;
  Check := Low(TFpcRuntimeCheck);
  Result := False;
end;

function FpcDebugInfoSpec(Format: TFpcDebugInfoFormat): TFpcDebugInfoSpec;
begin
  if (Ord(Format) < Ord(Low(TFpcDebugInfoFormat))) or (Ord(Format) > Ord(High(TFpcDebugInfoFormat))) then
    raise ENikError.CreateFmt('Unsupported TFpcDebugInfoFormat ordinal: %d', [Ord(Format)]);
  Result := FpcDebugInfoTable[Format];
end;

function TryParseFpcDebugInfoFormat(const Raw: string; out Format: TFpcDebugInfoFormat;
  AcceptAliases: Boolean): Boolean;
var
  Trimmed: string;
  Fmt: TFpcDebugInfoFormat;
begin
  Trimmed := Trim(Raw);
  for Fmt := Low(TFpcDebugInfoFormat) to High(TFpcDebugInfoFormat) do
    if SameText(Trimmed, FpcDebugInfoTable[Fmt].Name) then
    begin
      Format := Fmt;
      Exit(True);
    end;

  if AcceptAliases then
  begin
    if SameText(Trimmed, 'dwarf') then
    begin
      Format := fdiDwarf2;
      Exit(True);
    end;
    if SameText(Trimmed, 'off') then
    begin
      Format := fdiNone;
      Exit(True);
    end;
  end;

  Format := Low(TFpcDebugInfoFormat);
  Result := False;
end;

function FpcDirectiveInfo(Directive: TFpcDirective): TFpcDirectiveInfo;
begin
  if (Ord(Directive) < Ord(Low(TFpcDirective))) or (Ord(Directive) > Ord(High(TFpcDirective))) then
    raise ENikError.CreateFmt('Unsupported TFpcDirective ordinal: %d', [Ord(Directive)]);
  Result := FpcDirectiveTable[Directive];
end;

function FpcModeDirective(Mode: TFpcMode): string;
begin
  Result := FpcDirectiveWithArg(fdMode, FpcModeInfo(Mode).Name, True);
end;

function FpcFlagDirectiveToggle(Flag: TFpcFlag; Enabled: Boolean): string;
var
  Info: TFpcFlagInfo;
  SwitchChar: Char;
  StateStr: string;
begin
  Info := FpcFlagInfo(Flag);
  if Info.DirectiveShort <> '' then
  begin
    if Enabled then
      SwitchChar := '+'
    else
      SwitchChar := '-';
    Result := '{$' + Info.DirectiveShort + SwitchChar + '}';
  end
  else if Info.DirectiveLong <> '' then
  begin
    if Enabled then
      StateStr := 'ON'
    else
      StateStr := 'OFF';
    Result := '{$' + Info.DirectiveLong + ' ' + StateStr + '}';
  end
  else
    raise ENikError.CreateFmt('FPC flag ''%s'' has no Pascal directive representation.', [Info.CliPrefix]);
end;

function FpcDirectiveWithArg(Directive: TFpcDirective; const Arg: string;
  LowerName: Boolean): string;
var
  Info: TFpcDirectiveInfo;
  Name: string;
begin
  Info := FpcDirectiveInfo(Directive);
  if Info.ShortName <> '' then
    Name := Info.ShortName
  else
    Name := Info.LongName;
  if LowerName then
    Name := LowerCase(Name);
  if Arg <> '' then
    Result := '{$' + Name + ' ' + Arg + '}'
  else
    Result := '{$' + Name + '}';
end;

function TryFindFpcFlagByDirective(const Name: string; out Flag: TFpcFlag): Boolean;
var
  Trimmed: string;
  F: TFpcFlag;
begin
  Trimmed := Trim(Name);
  if Trimmed <> '' then
    for F := Low(TFpcFlag) to High(TFpcFlag) do
      if ((FpcFlagTable[F].DirectiveShort <> '') and SameText(Trimmed, FpcFlagTable[F].DirectiveShort)) or
         ((FpcFlagTable[F].DirectiveLong <> '') and SameText(Trimmed, FpcFlagTable[F].DirectiveLong)) then
      begin
        Flag := F;
        Exit(True);
      end;
  Flag := Low(TFpcFlag);
  Result := False;
end;

function TryFindFpcDirectiveByName(const Name: string; out Directive: TFpcDirective): Boolean;
var
  Trimmed: string;
  D: TFpcDirective;
begin
  Trimmed := Trim(Name);
  if Trimmed <> '' then
    for D := Low(TFpcDirective) to High(TFpcDirective) do
      if ((FpcDirectiveTable[D].ShortName <> '') and SameText(Trimmed, FpcDirectiveTable[D].ShortName)) or
         ((FpcDirectiveTable[D].LongName <> '') and SameText(Trimmed, FpcDirectiveTable[D].LongName)) then
      begin
        Directive := D;
        Exit(True);
      end;
  Directive := Low(TFpcDirective);
  Result := False;
end;

function IsReservedPascalWord(const Ident: string): Boolean;
begin
  case LowerCase(Ident) of
    'and', 'array', 'as', 'asm', 'begin', 'bitpacked', 'case', 'class', 'const', 'constructor', 'cppclass',
    'destructor', 'dispinterface', 'div', 'do', 'downto', 'else', 'end', 'except', 'exports', 'file',
    'finalization', 'finally', 'for', 'function', 'goto', 'if', 'implementation', 'in', 'inherited',
    'initialization', 'inline', 'interface', 'is', 'label', 'library', 'mod', 'nil', 'not', 'object', 'of',
    'operator', 'or', 'otherwise', 'packed', 'procedure', 'program', 'property', 'raise', 'record', 'repeat',
    'resourcestring', 'set', 'shl', 'shr', 'string', 'then', 'threadvar', 'to', 'try', 'type', 'unit', 'until',
    'uses', 'var', 'while', 'with', 'xor':
      Result := True;
  else
    Result := False;
  end;
end;

function IsPascalKeyword(const IdentLower: string): Boolean;
begin
  case IdentLower of
    'and', 'array', 'as', 'asm', 'begin', 'bitpacked', 'break', 'case',
    'class', 'const', 'constref', 'constructor', 'continue', 'destructor',
    'dispinterface', 'div', 'do', 'downto', 'else', 'end', 'except', 'exit',
    'exports', 'false', 'file', 'finalization', 'finally', 'for', 'function',
    'generic', 'goto', 'if', 'implementation', 'in', 'inherited',
    'initialization', 'interface', 'is', 'label', 'library', 'mod', 'nil',
    'not', 'object', 'of', 'on', 'operator', 'or', 'out', 'package', 'packed',
    'procedure', 'program', 'property', 'raise', 'record', 'repeat',
    'resourcestring', 'set', 'shl', 'shr', 'specialize', 'then', 'threadvar',
    'to', 'true', 'try', 'type', 'unit', 'until', 'uses', 'var', 'while',
    'with', 'xor':
      Result := True;
  else
    Result := False;
  end;
end;

end.
