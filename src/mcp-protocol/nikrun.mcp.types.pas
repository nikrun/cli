unit nikrun.mcp.types;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

{ Pure Model Context Protocol (MCP) constants, tool descriptors, and JSON builders.
  Depends only on RTL/FCL and nikrun.rpc.* so any Free Pascal project can reuse it. }

interface

uses
  SysUtils, fpjson;

const
  MCP_PROTOCOL_VERSION_2025 = '2025-03-26';
  MCP_PROTOCOL_VERSION_2024 = '2024-11-05';
  MCP_DEFAULT_PROTOCOL_VERSION = MCP_PROTOCOL_VERSION_2024;

type
  TMcpToolResult = record
    Text: string;
    IsError: Boolean;
  end;

  TMcpToolHandler = function(Args: TJSONObject): TMcpToolResult of object;

  TMcpToolDef = record
    Name: string;
    Description: string;
    InputSchemaJson: string;
    ReadOnly: Boolean;
    Handler: TMcpToolHandler;
  end;

  TMcpServerInfo = record
    Name: string;
    Version: string;
    Instructions: string;
  end;

function McpTextResult(const Text: string; IsErr: Boolean = False): TMcpToolResult;
{ Serializes Data to JSON text, frees Data, and returns a text tool result. }
function McpJsonResult(Data: TJSONData; IsErr: Boolean = False): TMcpToolResult;

function BuildMcpToolEntryJson(const ToolDef: TMcpToolDef): TJSONObject;
function BuildMcpToolCallResultJson(const ToolRes: TMcpToolResult): TJSONObject;
function BuildMcpInitializeResultJson(const Info: TMcpServerInfo;
  const NegotiatedVersion: string): TJSONObject;
function NegotiateMcpProtocolVersion(const ClientVersion: string): string;

implementation

uses
  jsonparser;

function McpTextResult(const Text: string; IsErr: Boolean): TMcpToolResult;
begin
  Result.Text := Text;
  Result.IsError := IsErr;
end;

function McpJsonResult(Data: TJSONData; IsErr: Boolean): TMcpToolResult;
begin
  try
    if Data <> nil then
      Result.Text := Data.AsJSON
    else
      Result.Text := '{}';
    Result.IsError := IsErr;
  finally
    Data.Free;
  end;
end;

function NegotiateMcpProtocolVersion(const ClientVersion: string): string;
var
  Trimmed: string;
begin
  Trimmed := Trim(ClientVersion);
  if (Trimmed = MCP_PROTOCOL_VERSION_2025) or (Trimmed = MCP_PROTOCOL_VERSION_2024) then
    Result := Trimmed
  else
    Result := MCP_DEFAULT_PROTOCOL_VERSION;
end;

function BuildMcpToolEntryJson(const ToolDef: TMcpToolDef): TJSONObject;
var
  SchemaObj, AnnObj: TJSONObject;
  Parsed: TJSONData;
begin
  Result := TJSONObject.Create;
  Result.Add('name', ToolDef.Name);
  Result.Add('description', ToolDef.Description);

  SchemaObj := nil;
  if Trim(ToolDef.InputSchemaJson) <> '' then
  begin
    Parsed := GetJSON(ToolDef.InputSchemaJson);
    if Parsed is TJSONObject then
      SchemaObj := TJSONObject(Parsed)
    else
      Parsed.Free;
  end;
  if SchemaObj = nil then
  begin
    SchemaObj := TJSONObject.Create;
    SchemaObj.Add('type', 'object');
  end;
  Result.Add('inputSchema', SchemaObj);

  AnnObj := TJSONObject.Create;
  AnnObj.Add('readOnlyHint', ToolDef.ReadOnly);
  AnnObj.Add('destructiveHint', not ToolDef.ReadOnly);
  AnnObj.Add('idempotentHint', ToolDef.ReadOnly);
  Result.Add('annotations', AnnObj);
end;

function BuildMcpToolCallResultJson(const ToolRes: TMcpToolResult): TJSONObject;
var
  ContentArr: TJSONArray;
  ItemObj: TJSONObject;
begin
  Result := TJSONObject.Create;
  ContentArr := TJSONArray.Create;
  ItemObj := TJSONObject.Create;
  ItemObj.Add('type', 'text');
  ItemObj.Add('text', ToolRes.Text);
  ContentArr.Add(ItemObj);
  Result.Add('content', ContentArr);
  if ToolRes.IsError then
    Result.Add('isError', True);
end;

function BuildMcpInitializeResultJson(const Info: TMcpServerInfo;
  const NegotiatedVersion: string): TJSONObject;
var
  CapsObj, ToolsCapObj, InfoObj: TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('protocolVersion', NegotiatedVersion);

  CapsObj := TJSONObject.Create;
  ToolsCapObj := TJSONObject.Create;
  ToolsCapObj.Add('listChanged', False);
  CapsObj.Add('tools', ToolsCapObj);
  Result.Add('capabilities', CapsObj);

  InfoObj := TJSONObject.Create;
  InfoObj.Add('name', Info.Name);
  InfoObj.Add('version', Info.Version);
  Result.Add('serverInfo', InfoObj);

  if Trim(Info.Instructions) <> '' then
    Result.Add('instructions', Info.Instructions);
end;

end.
