unit nik.manifest.windows;

{ The 'windows' section of nik.yaml and templates: icon, version, version info, application manifest and
  resources. }

interface

uses
  nik.yaml, nik.manifest.types;

procedure ParseWindowsSection(ASec: TYamlNode; const AContext, AManifestPath: string;
  out AWindows: TWindowsOverlay);

implementation

uses
  SysUtils, nik.types, nik.manifest.schema, nik.manifest.fields;

procedure ParseWindowsInfo(ASec: TYamlNode; const AContext, AManifestPath: string;
  out AInfo: TWindowsInfoOverlay);
const
  FLAG_CHOICES: array[0..2] of string = ('debug', 'prerelease', 'privateBuild');
var
  Sub: TYamlNode;
begin
  AInfo := Default(TWindowsInfoOverlay);
  if (ASec = nil) or (ASec.Kind = ynkNull) then
    Exit;
  ExpectMapping(ASec, AContext, AManifestPath);
  ValidateAllowedKeys(ASec, ManifestScopeKeys(msWindowsInfo), AContext, AManifestPath);

  ReadOptStr(ASec, 'company', AContext, AManifestPath, True, AInfo.HasCompany, AInfo.Company);
  ReadOptStr(ASec, 'product', AContext, AManifestPath, True, AInfo.HasProduct, AInfo.Product);
  ReadOptStr(ASec, 'description', AContext, AManifestPath, True, AInfo.HasDescription, AInfo.Description);
  ReadOptStr(ASec, 'copyright', AContext, AManifestPath, True, AInfo.HasCopyright, AInfo.Copyright);
  ReadOptStr(ASec, 'comments', AContext, AManifestPath, True, AInfo.HasComments, AInfo.Comments);
  ReadOptStr(ASec, 'internalName', AContext, AManifestPath, True, AInfo.HasInternalName, AInfo.InternalName);
  ReadOptStr(ASec, 'originalFilename', AContext, AManifestPath, True, AInfo.HasOriginalFilename,
    AInfo.OriginalFilename);

  Sub := ASec.Find('flags');
  if Sub <> nil then
  begin
    AInfo.HasFlags := True;
    AInfo.Flags := ParseChoiceList(Sub, AContext + '.flags', AManifestPath, FLAG_CHOICES);
  end;
end;

procedure ParseWindowsManifest(ASec: TYamlNode; const AContext, AManifestPath: string;
  out AManifest: TWindowsManifestOverlay);
const
  EXECUTION_LEVELS: array[0..2] of string = ('asInvoker', 'highestAvailable', 'requireAdministrator');
  DPI_AWARENESS: array[0..3] of string = ('none', 'system', 'perMonitor', 'perMonitorV2');
  SUPPORTED_OS: array[0..3] of string = ('win7', 'win8', 'win81', 'win10');
var
  Sub: TYamlNode;
begin
  AManifest := Default(TWindowsManifestOverlay);
  AManifest.Present := True;
  if ASec.Kind = ynkNull then
    Exit;
  ExpectMapping(ASec, AContext, AManifestPath);
  ValidateAllowedKeys(ASec, ManifestScopeKeys(msWindowsManifest), AContext, AManifestPath);

  Sub := ASec.Find('executionLevel');
  if Sub <> nil then
  begin
    AManifest.HasExecutionLevel := True;
    AManifest.ExecutionLevel := ParseChoice(Sub, AContext + '.executionLevel', AManifestPath,
      EXECUTION_LEVELS);
  end;
  Sub := ASec.Find('dpiAwareness');
  if Sub <> nil then
  begin
    AManifest.HasDpiAwareness := True;
    AManifest.DpiAwareness := ParseChoice(Sub, AContext + '.dpiAwareness', AManifestPath, DPI_AWARENESS);
  end;
  ReadOptBool(ASec, 'longPaths', AContext, AManifestPath, AManifest.HasLongPaths, AManifest.LongPaths);
  ReadOptBool(ASec, 'utf8', AContext, AManifestPath, AManifest.HasUtf8, AManifest.Utf8);
  Sub := ASec.Find('supportedOS');
  if Sub <> nil then
  begin
    AManifest.HasSupportedOS := True;
    AManifest.SupportedOS := ParseChoiceList(Sub, AContext + '.supportedOS', AManifestPath, SUPPORTED_OS);
  end;
  ReadOptStr(ASec, 'file', AContext, AManifestPath, False, AManifest.HasManifestFile, AManifest.ManifestFile);

  if AManifest.HasManifestFile and
     (AManifest.HasExecutionLevel or AManifest.HasDpiAwareness or AManifest.HasLongPaths or
      AManifest.HasUtf8 or AManifest.HasSupportedOS) then
    RaiseSourceError(AManifestPath, ASec.Find('file').Line,
      Format('`%s.file` embeds a hand-written manifest and cannot be combined with other `%s` keys.',
        [AContext, AContext]));
end;

procedure ParseWindowsSection(ASec: TYamlNode; const AContext, AManifestPath: string;
  out AWindows: TWindowsOverlay);
var
  Sub: TYamlNode;
  Parsed: TWindowsVersion;
  I: Integer;
  Ext: string;
begin
  AWindows := Default(TWindowsOverlay);
  AWindows.Present := True;
  if ASec.Kind = ynkNull then
    Exit;
  ExpectMapping(ASec, AContext, AManifestPath);
  ValidateAllowedKeys(ASec, ManifestScopeKeys(msWindows), AContext, AManifestPath);

  Sub := ASec.Find('icon');
  if Sub <> nil then
  begin
    AWindows.HasIcon := True;
    AWindows.Icon := ExpectScalarString(Sub, AContext + '.icon', AManifestPath);
    if not SameText(ExtractFileExt(AWindows.Icon), '.ico') then
      RaiseSourceError(AManifestPath, Sub.Line,
        Format('`%s.icon` must point to an .ico file (got `%s`).', [AContext, AWindows.Icon]));
  end;

  Sub := ASec.Find('version');
  if Sub <> nil then
  begin
    AWindows.HasVersion := True;
    AWindows.Version := ExpectScalarString(Sub, AContext + '.version', AManifestPath);
    if not TryParseWindowsVersion(AWindows.Version, Parsed) then
      RaiseSourceError(AManifestPath, Sub.Line,
        Format('Invalid `%s.version` `%s` (expected A.B.C or A.B.C.D with numbers from 0 to 65535).',
          [AContext, AWindows.Version]));
  end;

  Sub := ASec.Find('info');
  if Sub <> nil then
    ParseWindowsInfo(Sub, AContext + '.info', AManifestPath, AWindows.Info);

  Sub := ASec.Find('manifest');
  if Sub <> nil then
    ParseWindowsManifest(Sub, AContext + '.manifest', AManifestPath, AWindows.Manifest);

  Sub := ASec.Find('resources');
  if Sub <> nil then
  begin
    AWindows.HasResources := True;
    AWindows.Resources := ExpectStringList(Sub, AContext + '.resources', AManifestPath);
    for I := 0 to High(AWindows.Resources) do
    begin
      Ext := LowerCase(ExtractFileExt(AWindows.Resources[I]));
      if (Ext <> '.rc') and (Ext <> '.res') and (AWindows.Resources[I] <> '$reset') then
        RaiseSourceError(AManifestPath, Sub.GetItem(I).Line,
          Format('`%s.resources` entries must be .rc or .res files (got `%s`).',
            [AContext, AWindows.Resources[I]]));
    end;
  end;
end;

end.
