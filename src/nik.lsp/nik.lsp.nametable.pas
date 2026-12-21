unit nik.lsp.nametable;

{ A table of named entries with constant lookup time: the names, each with the index of its entry. The
  descendant keeps the entries themselves in an array of its own type. }

interface

uses
  Contnrs;

type
  TNameTable = class
  private
    FHash: TFPHashList;
  protected
    { The index for a new entry Name; -1 when the table has the name already or it is empty. Names are compared
      byte by byte, so the caller passes them in one letter case. }
    function AddName(const Name: string): Integer;
    { The index of the entry Name, -1 when there is none. }
    function IndexOfName(const Name: string): Integer;
    { The length for an entry array that is full with Count entries. }
    class function GrownLength(Count: Integer): Integer; static;
  public
    constructor Create;
    destructor Destroy; override;
  end;

implementation

uses
  SysUtils;

constructor TNameTable.Create;
begin
  inherited Create;
  FHash := TFPHashList.Create;
end;

destructor TNameTable.Destroy;
begin
  FreeAndNil(FHash);
  inherited Destroy;
end;

function TNameTable.AddName(const Name: string): Integer;
begin
  if (Name = '') or (FHash.Find(Name) <> nil) then
    Exit(-1);
  Result := FHash.Count;
  // Index + 1, because nil means "not found"
  FHash.Add(Name, Pointer(PtrUInt(Result + 1)));
end;

function TNameTable.IndexOfName(const Name: string): Integer;
begin
  if Name = '' then
    Exit(-1);
  Result := Integer(PtrUInt(FHash.Find(Name))) - 1;
end;

class function TNameTable.GrownLength(Count: Integer): Integer;
begin
  if Count < 16 then
    Result := 16
  else
    Result := Count * 2;
end;

end.
