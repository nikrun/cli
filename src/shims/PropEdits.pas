unit PropEdits;

{$mode objfpc}{$H+}

{ Minimal headless stub for Lazarus debuggerpropertiesbase.pas, which only registers
  an IDE Object Inspector property editor for TXmlConfStringList. }
interface

uses
  Classes, TypInfo;

type
  TPropertyEditor = class
  public
    function GetObjectValue: TPersistent;
    function GetValue: AnsiString; virtual;
  end;

  TStringsPropertyEditor = class(TPropertyEditor);
  TPropertyEditorClass = class of TPropertyEditor;

procedure RegisterPropertyEditor(PropertyType: PTypeInfo; ComponentClass: TClass;
  const PropertyName: ShortString; EditorClass: TPropertyEditorClass);

implementation

function TPropertyEditor.GetObjectValue: TPersistent;
begin
  Result := nil;
end;

function TPropertyEditor.GetValue: AnsiString;
begin
  Result := '';
end;

procedure RegisterPropertyEditor(PropertyType: PTypeInfo; ComponentClass: TClass;
  const PropertyName: ShortString; EditorClass: TPropertyEditorClass);
begin
  // No-op outside the Lazarus IDE Object Inspector.
end;

end.
