unit nik.cmd.help;

{ Additional help topics registered on the root command tree ('nik help manifest [section]'). }

interface

uses
  Pascaline.Cli.Command;

{ Human-readable nik.yaml manifest reference summary, optionally filtered to one section. }
function FormatManifestSchema(const SectionFilter: string): string;

{ Creates the 'manifest' (alias 'nik.yaml') help topic for 'nik help manifest [section] [--json]'. }
function NewManifestHelpTopic: THelpTopic;

implementation

uses
  SysUtils, fpjson, nik.types, nik.term, nik.manifest.kind, nik.manifest.schema, nik.inspect.manifest,
  nik.inspect.json;

function FormatManifestSchema(const SectionFilter: string): string;
var
  Selected: TSchemaSectionEntryArray;
  Keys: TManifestKeySpecArray;
  Enums: TManifestEnumSpecArray;
  I, J, K, MaxNameLen: Integer;
  FieldPath, Meta, EnumLine, Output: string;
begin
  Selected := SelectSchemaSections(SectionFilter);
  Output := '';
  for I := 0 to High(Selected) do
  begin
    if I > 0 then
      Output := Output + LineEnding + LineEnding;
    Output := Output + '[' + Selected[I].Name + '] -- ' + Selected[I].Description;
    Keys := KeysForSchemaSection(Selected[I]);
    MaxNameLen := 0;
    for J := 0 to High(Keys) do
      if Length(Keys[J].Name) > MaxNameLen then
        MaxNameLen := Length(Keys[J].Name);

    for J := 0 to High(Keys) do
    begin
      Meta := Keys[J].TypeLabel;
      if Keys[J].DefaultLabel <> '' then
        Meta := Meta + ', default: ' + Keys[J].DefaultLabel;
      if Keys[J].FpcFlagLabel <> '' then
        Meta := Meta + ', flag: ' + Keys[J].FpcFlagLabel;
      FieldPath := Selected[I].FieldPrefix + '.' + Keys[J].Name;
      if IsAdditiveManifestListField(FieldPath) then
        Meta := Meta + ', additive';
      if Selected[I].CheckPackageAllowed and (not TPackageKind.AllowsKey(Keys[J].Name)) then
        Meta := Meta + ', not on package';

      Output := Output + LineEnding + '  ' + Keys[J].Name +
        StringOfChar(' ', MaxNameLen - Length(Keys[J].Name) + 2) +
        Meta + ' -- ' + Keys[J].Summary;

      Enums := ManifestFieldEnumSpecs(FieldPath, False);
      if Length(Enums) > 0 then
      begin
        EnumLine := '';
        for K := 0 to High(Enums) do
        begin
          if K > 0 then
            EnumLine := EnumLine + ', ';
          EnumLine := EnumLine + Enums[K].Value;
        end;
        Output := Output + LineEnding + '  ' + StringOfChar(' ', MaxNameLen + 2) +
          'values: ' + EnumLine;
      end;
    end;
  end;
  Result := Output;
end;

function RunManifestHelpTopic(Context: TCommandContext): Integer;
var
  SectionFilter: string;
  Root: TJSONObject;
begin
  if Length(Context.Args) > 2 then
    raise ENikError.CreateWithCodeFmt(
      'Too many arguments for `nik help %s` (expected at most one optional section name).',
      [Context.Args[0]], 2);

  if Length(Context.Args) = 2 then
    SectionFilter := Context.Args[1]
  else
    SectionFilter := '';

  if Context.FlagBool('json') then
  begin
    Root := ManifestSchemaToJson(SectionFilter);
    try
      Context.WriteLine(FormatJsonOutput(Root));
    finally
      Root.Free;
    end;
  end
  else
    Context.WriteLine(FormatManifestSchema(SectionFilter));

  Result := 0;
end;

function NewManifestHelpTopic: THelpTopic;
begin
  Result := THelpTopic.Create(
    'manifest',
    'Declarative nik.yaml manifest keys, defaults, enums and compiler flags');
  Result.SetAliases(['nik.yaml']);
  Result.Handler := @RunManifestHelpTopic;
end;

end.
