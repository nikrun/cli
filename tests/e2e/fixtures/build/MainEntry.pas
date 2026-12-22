program MainEntry;
uses
  SysUtils, ExtGreeting, AppHelper;
{$I banner.inc}
var
  N: Integer;
  Tags: string;
begin
  N := 30;
  N += 2; // C-style operator enabled via build.cOperators
  N := UnusedParamCheck(N.AddTen, 99); // Type helper enabled via build.modeSwitches
  Assert(N = 42, 'Expected 42');
  Tags := GetGreetingPrefix + '|' + APP_BANNER + '|' + IntToStr(N) + '|STR' + IntToStr(SizeOf(Char));
  {$IFDEF BASE_TAG}Tags := Tags + '|BASE';{$ENDIF}
  {$IFDEF TARGET_OS_OK}Tags := Tags + '|TOS';{$ENDIF}
  {$IFDEF TARGET_CPU_OK}Tags := Tags + '|TCPU';{$ENDIF}
  {$IFDEF DEBUG}Tags := Tags + '|DEBUG';{$ENDIF}
  {$IFDEF EXTRA_DBG}Tags := Tags + '|EXTRA_DBG';{$ENDIF}
  {$IFDEF RELEASE}Tags := Tags + '|RELEASE';{$ENDIF}
  {$IFDEF ONLY_CUSTOM}Tags := Tags + '|ONLY_CUSTOM';{$ENDIF}
  WriteLn(Tags);
end.
