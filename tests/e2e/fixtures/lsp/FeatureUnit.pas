unit FeatureUnit;
{$mode objfpc}{$H+}
interface

{$I feature_header.inc}

implementation

{$IFDEF FEATURE_ALPHA}
function ActiveFeatureValue: Integer;
begin
  Result := 7;
end;
{$ELSE}
function InactiveFeatureOnly: Integer;
begin
  Result := 0;
end;
{$ENDIF}

end.
