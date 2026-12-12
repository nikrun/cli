unit nik.cmd.clean;

{ 'nik clean': removes checkout-local build cache files (.nik/cache), either completely
  (default, like 'cargo clean') or selectively with --stale. }

interface

uses
  SysUtils, fpjson, Pascaline.Cli.Command, nik.cmd, nik.cache;

{ Serializes a cache clean result to JSON (--json); the caller frees the returned object. }
function CleanResultToJson(const Res: TCacheCleanResult): TJSONObject;

{ Formats a cache clean result as human-readable text. }
function FormatCleanResult(const Res: TCacheCleanResult): string;

type
  { 'nik clean': cleans .nik/cache for the current project. }
  TCleanCommand = class(TReportingCommand)
  protected
    function TextReporterClass: TReporterClass; override;
    function JsonReporterClass: TReporterClass; override;
    function Execute(Context: TCommandContext): Integer; override;
  public
    constructor Create;
  end;

implementation

uses
  nik.types, nik.cli, nik.log, nik.manifest.io;

{$push}{$warn 6018 off}
function CleanModeName(Mode: TCacheCleanMode): string;
begin
  case Mode of
    ccmAll:   Result := 'all';
    ccmStale: Result := 'stale';
  else
    raise ENikError.CreateFmt('Unsupported TCacheCleanMode ordinal: %d', [Ord(Mode)]);
  end;
end;
{$pop}

function EntriesToJsonArray(const Entries: TCacheCleanEntryArray): TJSONArray;
var
  I: Integer;
  Item: TJSONObject;
begin
  Result := TJSONArray.Create;
  for I := 0 to High(Entries) do
  begin
    Item := TJSONObject.Create;
    Item.Add('path', Entries[I].Path);
    Item.Add('relativePath', Entries[I].RelativePath);
    Item.Add('sdkId', Entries[I].SdkId);
    Item.Add('profile', Entries[I].ProfileName);
    Item.Add('slot', Entries[I].SlotName);
    Item.Add('reason', Entries[I].Reason);
    Item.Add('sizeBytes', Entries[I].SizeBytes);
    Result.Add(Item);
  end;
end;

function CleanResultToJson(const Res: TCacheCleanResult): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('success', True);
  Result.Add('projectDir', Res.ProjectDir);
  Result.Add('cacheDir', Res.CacheDir);
  Result.Add('mode', CleanModeName(Res.Mode));
  Result.Add('dryRun', Res.DryRun);
  Result.Add('maxAgeDays', Res.MaxAgeDays);
  Result.Add('freedBytes', Res.FreedBytes);
  Result.Add('removed', EntriesToJsonArray(Res.Removed));
  Result.Add('skipped', EntriesToJsonArray(Res.Skipped));
end;

function FormatCleanResult(const Res: TCacheCleanResult): string;
var
  I: Integer;
  ActionWord, EntryWord, Lines: string;

  procedure AppendLine(const Text: string);
  begin
    if Lines <> '' then
      Lines := Lines + LineEnding;
    Lines := Lines + Text;
  end;

begin
  if (Length(Res.Removed) = 0) and (Length(Res.Skipped) = 0) then
  begin
    if Res.Mode = ccmStale then
      Exit('No stale cache entries found.');
    Exit('Cache is already clean.');
  end;

  Lines := '';
  if Res.DryRun then
    ActionWord := 'Would remove'
  else
    ActionWord := 'Removed';

  for I := 0 to High(Res.Removed) do
    AppendLine(Format('%s %s (%s)', [ActionWord, Res.Removed[I].RelativePath,
      FormatByteSize(Res.Removed[I].SizeBytes)]));

  for I := 0 to High(Res.Skipped) do
    AppendLine(Format('Skipped %s (%s)', [Res.Skipped[I].RelativePath, Res.Skipped[I].Reason]));

  if Length(Res.Removed) = 1 then
    EntryWord := 'entry'
  else
    EntryWord := 'entries';

  if Res.DryRun then
    AppendLine(Format('Would remove %d cache %s, freeing %s.',
      [Length(Res.Removed), EntryWord, FormatByteSize(Res.FreedBytes)]))
  else
    AppendLine(Format('Removed %d cache %s, freed %s.',
      [Length(Res.Removed), EntryWord, FormatByteSize(Res.FreedBytes)]));

  Result := Lines;
end;

type
  TCleanReporter = class(TReporter)
  public
    procedure Cleaned(const Res: TCacheCleanResult); virtual; abstract;
  end;

  TCleanTextReporter = class(TCleanReporter)
  public
    procedure Cleaned(const Res: TCacheCleanResult); override;
  end;

  TCleanJsonReporter = class(TCleanReporter)
  public
    function IsJson: Boolean; override;
    procedure Cleaned(const Res: TCacheCleanResult); override;
  end;

procedure TCleanTextReporter.Cleaned(const Res: TCacheCleanResult);
begin
  Context.WriteLine(FormatCleanResult(Res));
end;

function TCleanJsonReporter.IsJson: Boolean;
begin
  Result := True;
end;

procedure TCleanJsonReporter.Cleaned(const Res: TCacheCleanResult);
var
  Root: TJSONObject;
begin
  Root := CleanResultToJson(Res);
  try
    WriteJsonObject(Root);
  finally
    Root.Free;
  end;
end;

{ TCleanCommand }

constructor TCleanCommand.Create;
begin
  inherited Create('clean', 'Remove checkout-local build cache files (.nik/cache)');
  Group := 'Project commands';
  Description :=
    'Removes checkout-local build and language-server caches under `.nik/cache`. ' +
    'By default, removes all unlocked cache slots (like `cargo clean`). ' +
    'Pass `--stale` to remove only orphaned SDK caches and unused slots older than `--max-age`.';
  Examples :=
    '```'#10 +
    'nik clean'#10 +
    'nik clean --dry-run'#10 +
    'nik clean --stale'#10 +
    'nik clean --stale --max-age 7 --json'#10 +
    '```';
  AddFlag(ManifestFlag);
  AddFlag(BoolFlag('stale', #0, 'Remove only orphaned SDK caches and unused slots older than --max-age'));
  AddFlag(StringFlag('max-age', #0, 'days',
    'Unused age threshold in days for --stale (default: 14 or $NIKRUN_CACHE_MAX_AGE_DAYS)'));
  AddFlag(BoolFlag('dry-run', #0, 'Show what would be removed without deleting anything'));
  AddFlag(JsonFlag);
end;

function TCleanCommand.TextReporterClass: TReporterClass;
begin
  Result := TCleanTextReporter;
end;

function TCleanCommand.JsonReporterClass: TReporterClass;
begin
  Result := TCleanJsonReporter;
end;

function TCleanCommand.Execute(Context: TCommandContext): Integer;
var
  Stale: Boolean;
  MaxAge: LongInt;
  RawMaxAge, ManifestFile, ProjectDir: string;
  Opts: TCacheCleanOptions;
  Res: TCacheCleanResult;
begin
  Stale := Context.FlagBool('stale');
  if Context.FlagIsSet('max-age') then
  begin
    if not Stale then
      raise ENikError.CreateWithCode('Option --max-age requires --stale.', 2);
    RawMaxAge := Trim(Context.FlagString('max-age'));
    if (not TryStrToInt(RawMaxAge, MaxAge)) or (MaxAge < 0) then
      raise ENikError.CreateWithCode(
        Format('Invalid value for --max-age: ''%s'' (expected non-negative integer days).',
          [Context.FlagString('max-age')]),
        2);
  end
  else
    MaxAge := ResolveCacheMaxAgeDays;

  ManifestFile := FindManifestFile(Context.FlagString('manifest'));
  ProjectDir := ExcludeTrailingPathDelimiter(ExtractFileDir(ExpandFileName(ManifestFile)));

  Opts := Default(TCacheCleanOptions);
  if Stale then
    Opts.Mode := ccmStale
  else
    Opts.Mode := ccmAll;
  Opts.MaxAgeDays := MaxAge;
  Opts.DryRun := Context.FlagBool('dry-run');

  Res := CleanProjectCache(ProjectDir, Opts);
  (Reporter as TCleanReporter).Cleaned(Res);
  Result := 0;
end;

end.
