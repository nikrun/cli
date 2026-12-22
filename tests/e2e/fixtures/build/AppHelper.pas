unit AppHelper;
interface
type
  TIntHelper = type helper for Integer
    function AddTen: Integer;
  end;

function UnusedParamCheck(AUsed, AUnused: Integer): Integer;

implementation

function TIntHelper.AddTen: Integer;
begin
  Result := Self + 10;
end;

function UnusedParamCheck(AUsed, AUnused: Integer): Integer;
begin
  Result := AUsed;
end;

end.
