unit nik.version.tag;

{ Nikrun release and build version tags built on top of pure SemVer 2.0.0 (nik.semver):
  channel inference ('stable', 'insider', 'dev'), CI build number extraction from
  pre-release ('-insider.<N>', '-dev.<N>') or build metadata ('+build.<N>'), and clean
  MAJOR.MINOR.PATCH extraction. }

interface

uses
  SysUtils, nik.types, nik.semver;

const
  VersionChannelStable  = 'stable';
  VersionChannelInsider = 'insider';
  VersionChannelDev     = 'dev';

type
  { Parsed Nikrun version tag on top of TSemVer. Channel is 'stable' when PreRelease is empty,
    'insider' or 'dev' for matching pre-release prefixes, and '' for other pre-release labels
    (e.g. '1.0.0-rc.1'). }
  TVersionTag = record
    SemVer: TSemVer;
    Channel: string;
    HasBuildNumber: Boolean;
    BuildNumber: Int64;

    class function TryParse(const Raw: string; out Tag: TVersionTag): Boolean; static;
  end;

{ Extracts MAJOR.MINOR.PATCH from a SemVer version or release tag (e.g. 'v0.13.0-insider.42' -> '0.13.0');
  non-SemVer strings stay as they are, without a leading 'v'. }
function ExtractCleanVersion(const RawTag: string): string;

{ Infers 'stable', 'insider', or 'dev' from a version or release tag (falls back to 'stable'
  when unparseable or carrying an unknown pre-release label). }
function DetectChannelFromVersion(const RawTag: string): string;

implementation

function TryParseNonNegInt64(const Digits: string; out Value: Int64): Boolean;
var
  I: Integer;
  Acc: Int64;
begin
  Result := False;
  Value := 0;
  if Digits = '' then
    Exit;
  Acc := 0;
  for I := 1 to Length(Digits) do
  begin
    if not IsAsciiDigit(Digits[I]) then
      Exit;
    if Acc > (High(Int64) - 9) div 10 then
      Exit;
    Acc := Acc * 10 + (Ord(Digits[I]) - Ord('0'));
  end;
  Value := Acc;
  Result := True;
end;

function PopDotSegment(var S: string): string;
var
  DotPos: Integer;
begin
  DotPos := Pos('.', S);
  if DotPos > 0 then
  begin
    Result := Copy(S, 1, DotPos - 1);
    Delete(S, 1, DotPos);
  end
  else
  begin
    Result := S;
    S := '';
  end;
end;

function TryExtractBuildMetaNumber(const BuildMeta: string; out BuildNum: Int64): Boolean;
var
  Rem, Seg, NextSeg: string;
begin
  Result := False;
  BuildNum := 0;
  Rem := LowerCase(BuildMeta);
  while Rem <> '' do
  begin
    Seg := PopDotSegment(Rem);
    if (Seg = 'build') and (Rem <> '') then
    begin
      NextSeg := PopDotSegment(Rem);
      if TryParseNonNegInt64(NextSeg, BuildNum) then
        Exit(True);
    end;
  end;
end;

class function TVersionTag.TryParse(const Raw: string; out Tag: TVersionTag): Boolean;
var
  Rem, FirstSeg, NumSeg: string;
  ParsedNum: Int64;
begin
  Tag := Default(TVersionTag);
  if not TSemVer.TryParse(Raw, Tag.SemVer, True) then
    Exit(False);

  if Tag.SemVer.PreRelease = '' then
    Tag.Channel := VersionChannelStable
  else
  begin
    Rem := Tag.SemVer.PreRelease;
    FirstSeg := LowerCase(PopDotSegment(Rem));
    if (FirstSeg = VersionChannelInsider) or (FirstSeg = VersionChannelDev) then
    begin
      Tag.Channel := FirstSeg;
      if Rem <> '' then
      begin
        NumSeg := PopDotSegment(Rem);
        if TryParseNonNegInt64(NumSeg, ParsedNum) then
        begin
          Tag.HasBuildNumber := True;
          Tag.BuildNumber := ParsedNum;
        end;
      end;
    end;
  end;

  if (not Tag.HasBuildNumber) and Tag.SemVer.HasBuildMeta then
    if TryExtractBuildMetaNumber(Tag.SemVer.BuildMeta, ParsedNum) then
    begin
      Tag.HasBuildNumber := True;
      Tag.BuildNumber := ParsedNum;
    end;

  Result := True;
end;

function ExtractCleanVersion(const RawTag: string): string;
var
  Ver: TSemVer;
begin
  if TSemVer.TryParse(RawTag, Ver, True) then
    Result := Ver.CoreString
  else
    Result := StripLeadingV(RawTag);
end;

function DetectChannelFromVersion(const RawTag: string): string;
var
  Tag: TVersionTag;
begin
  if TVersionTag.TryParse(RawTag, Tag) and (Tag.Channel <> '') then
    Exit(Tag.Channel);
  Result := VersionChannelStable;
end;

end.
