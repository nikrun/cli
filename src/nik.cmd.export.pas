unit nik.cmd.export;

{ 'nik export': exports static shell completion scripts and the Draft-07 JSON Schema for nik.yaml
  directly to standard output in their native target formats. }

interface

uses
  Pascaline.Cli.Command;

type
  { 'nik export manifest-schema': outputs the canonical Draft-07 JSON Schema document for nik.yaml. }
  TManifestSchemaCommand = class(TCommand)
  public
    constructor Create;
  end;

  { Parent command grouping static artifact exports ('completion' and 'manifest-schema'). }
  TExportCommand = class(TCommand)
  public
    constructor Create;
  end;

implementation

uses
  fpjson, Pascaline.Cli.App, nik.manifest.jsonschema;

function RunManifestSchemaExport(Context: TCommandContext): Integer;
var
  Root: TJSONObject;
begin
  Root := BuildManifestJsonSchema;
  try
    Context.WriteLine(Root.FormatJSON([], 2));
  finally
    Root.Free;
  end;
  Result := 0;
end;

{ TManifestSchemaCommand }

constructor TManifestSchemaCommand.Create;
begin
  inherited Create('manifest-schema', 'Output the Draft-07 JSON Schema for nik.yaml');
  Description :=
    'Outputs the canonical Draft-07 JSON Schema document (`https://nikrun.dev/schemas/nik-v1.schema.json`) ' +
    'for `nik.yaml` directly to standard output, for editors using `yaml-language-server` and schema ' +
    'validation tools.';
  Examples :=
    '```'#10 +
    'nik export manifest-schema'#10 +
    'nik export manifest-schema > nik-v1.schema.json'#10 +
    '```';
  Handler := @RunManifestSchemaExport;
end;

{ TExportCommand }

constructor TExportCommand.Create;
var
  Completion: TCommand;
begin
  inherited Create('export', 'Export shell completions and editor schemas');
  Group := 'Integration commands';
  Description :=
    'Exports static integration files generated from `nik`''s command tree and manifest table directly ' +
    'to standard output, ready to load into a shell profile or redirect to a file.';
  Examples :=
    '```'#10 +
    'nik export completion bash'#10 +
    'nik export completion powershell'#10 +
    'nik export manifest-schema > nik-v1.schema.json'#10 +
    '```';

  Completion := AddCommand(NewCompletionCommand);
  Completion.Description :=
    'Generates a static tab-completion script for your shell (`bash`, `zsh`, `fish` or `powershell`) ' +
    'and writes it to standard output.';
  Completion.Examples :=
    '```'#10 +
    'source <(nik export completion bash)'#10 +
    'nik export completion zsh > "${fpath[1]}/_nik"'#10 +
    'nik export completion fish > ~/.config/fish/completions/nik.fish'#10 +
    'nik export completion powershell | Out-String | Invoke-Expression'#10 +
    '```';

  AddCommand(TManifestSchemaCommand.Create);
end;

end.
