unit nik.dap.session.test;

{$mode objfpc}{$H+}

{ fpcunit tests for TNikDapSession without a debugged program: handle numbering across stops and
  requests that name frames the session does not know. }
interface

uses
  SysUtils, Classes, fpcunit, testregistry;

type
  TDapSessionHandleTests = class(TTestCase)
  published
    procedure TestHandlesOfTheCurrentStopAreFound;
    procedure TestHandlesOfAnEarlierStopAreUnknown;
    procedure TestUnknownFrameIsRejected;
  end;

  TDapSessionLaunchTests = class(TTestCase)
  published
    procedure TestPackageIsNoProgram;
    procedure TestProgramWithoutExtensionIsFoundOnWindows;
  end;

  TDapSessionLocalsTests = class(TTestCase)
  private
    procedure CheckShown(const Expected: array of Integer; const Names: array of string;
      const FrameName: string);
  published
    procedure TestFunctionResultIsShownOnceAsResult;
    procedure TestProcedureLocalsAreAllShown;
    procedure TestFunctionNameStandsForTheResultWithoutResult;
    procedure TestLoneResultSymbolIsShown;
  end;

implementation

uses
  fpjson, nikrun.rpc.transport, nikrun.dap.types, nikrun.dap.codec, nik.fs, nik.paths, nik.testkit,
  nik.dap.session;

procedure WriteRequest(Stream: TStream; Seq: Int64; const Command: string; Args: TJSONObject = nil);
var
  Writer: TRpcStreamTransport;
begin
  Writer := TRpcStreamTransport.Create(nil, Stream, False);
  try
    Writer.WriteMessage(BuildDapRequestJson(Seq, Command, Args));
  finally
    Writer.Free;
  end;
end;

procedure TDapSessionHandleTests.TestHandlesOfTheCurrentStopAreFound;
begin
  AssertEquals(0, HandleSlot(1, 0, 3));
  AssertEquals(2, HandleSlot(3, 0, 3));
  AssertEquals(0, HandleSlot(11, 10, 2));
  AssertEquals(1, HandleSlot(12, 10, 2));
end;

procedure TDapSessionHandleTests.TestHandlesOfAnEarlierStopAreUnknown;
begin
  AssertEquals('handle of the stop before', -1, HandleSlot(3, 10, 2));
  AssertEquals('not handed out yet', -1, HandleSlot(13, 10, 2));
  AssertEquals(-1, HandleSlot(0, 0, 3));
  AssertEquals(-1, HandleSlot(1, 0, 0));
end;

procedure TDapSessionHandleTests.TestUnknownFrameIsRejected;
var
  InStream, OutStream: TMemoryStream;
  Transport, Reader: TRpcStreamTransport;
  Session: TNikDapSession;
  Payload: string;
  Msg: TDapMessage;
  Found: Boolean;
begin
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    WriteRequest(InStream, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(InStream, 2, 'scopes', TJSONObject.Create(['frameId', 7]));
    WriteRequest(InStream, 3, 'evaluate', TJSONObject.Create(['expression', 'X', 'frameId', 7, 'context', 'watch']));
    WriteRequest(InStream, 4, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Session := TNikDapSession.Create(Transport, '', 'debug', True);
    try
      Session.Run;
    finally
      Session.Free;
    end;

    OutStream.Position := 0;
    Found := False;
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Payload) do
      begin
        Msg := ParseDapMessage(Payload);
        try
          if (Msg.Kind = dmkResponse) and (Msg.RequestSeq in [2, 3]) then
          begin
            AssertFalse(Msg.Command + ' must not fall back to another frame', Msg.Success);
            AssertTrue(Msg.Command + ': ' + Msg.MessageText, Pos('frame', Msg.MessageText) > 0);
            Found := True;
          end;
        finally
          Msg.Free;
        end;
      end;
    finally
      Reader.Free;
    end;
    AssertTrue('scopes and evaluate are answered', Found);
  finally
    OutStream.Free;
    InStream.Free;
  end;
end;

procedure TDapSessionLaunchTests.TestPackageIsNoProgram;
var
  Root: string;
  InStream, OutStream: TMemoryStream;
  Transport, Reader: TRpcStreamTransport;
  Session: TNikDapSession;
  Payload: string;
  Msg: TDapMessage;
  LaunchText: string;
begin
  Root := UniqueTempDir('nik-dap-session-test');
  InStream := TMemoryStream.Create;
  OutStream := TMemoryStream.Create;
  try
    WriteFileTextUtf8(JoinPath(Root, 'nik.yaml'),
      'schemaVersion: 1' + LineEnding +
      'package:' + LineEnding +
      '  name: shapes' + LineEnding +
      '  version: 0.1.0' + LineEnding +
      '  toolchain:' + LineEnding +
      '    fpc: 3.3.1' + LineEnding);
    WriteRequest(InStream, 1, 'initialize', TJSONObject.Create(['adapterID', 'nik']));
    WriteRequest(InStream, 2, 'launch', TJSONObject.Create(['cwd', Root]));
    WriteRequest(InStream, 3, 'disconnect');
    InStream.Position := 0;

    Transport := TRpcStreamTransport.Create(InStream, OutStream, False);
    Session := TNikDapSession.Create(Transport, '', 'debug', True);
    try
      Session.Run;
    finally
      Session.Free;
    end;

    OutStream.Position := 0;
    LaunchText := '';
    Reader := TRpcStreamTransport.Create(OutStream, nil, False);
    try
      while Reader.ReadMessage(Payload) do
      begin
        Msg := ParseDapMessage(Payload);
        try
          if (Msg.Kind = dmkResponse) and (Msg.RequestSeq = 2) then
          begin
            AssertFalse('launch fails', Msg.Success);
            LaunchText := Msg.MessageText;
          end;
        finally
          Msg.Free;
        end;
      end;
    finally
      Reader.Free;
    end;
    AssertTrue('names the reason: ' + LaunchText, Pos('describes a package', LaunchText) > 0);
  finally
    OutStream.Free;
    InStream.Free;
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TDapSessionLaunchTests.TestProgramWithoutExtensionIsFoundOnWindows;
var
  Root, Prog: string;
begin
  Root := UniqueTempDir('nik-dap-program-test');
  try
    Prog := JoinPath(Root, 'hello');
    WriteFileTextUtf8(Prog + '.exe', 'x');
    {$IFDEF WINDOWS}
    AssertEquals('a launch.json for every platform', Prog + '.exe', ResolveProgramFile(Prog));
    {$ELSE}
    AssertEquals(Prog, ResolveProgramFile(Prog));
    {$ENDIF}
    AssertEquals('an existing file is kept', Prog + '.exe', ResolveProgramFile(Prog + '.exe'));
    AssertEquals('a missing file is reported as given', JoinPath(Root, 'other'),
      ResolveProgramFile(JoinPath(Root, 'other')));
  finally
    DeleteDirectoryRecursive(Root);
  end;
end;

procedure TDapSessionLocalsTests.CheckShown(const Expected: array of Integer;
  const Names: array of string; const FrameName: string);
var
  Given: TStringArray;
  Shown: TNikIndexArray;
  I: Integer;
begin
  Given := nil;
  SetLength(Given, Length(Names));
  for I := 0 to High(Names) do
    Given[I] := Names[I];
  Shown := ShownLocals(Given, FrameName);
  AssertEquals('count in ' + FrameName, Length(Expected), Length(Shown));
  for I := 0 to High(Expected) do
    AssertEquals('entry ' + IntToStr(I) + ' in ' + FrameName, Expected[I], Shown[I]);
end;

procedure TDapSessionLocalsTests.TestFunctionResultIsShownOnceAsResult;
begin
  // Free Pascal describes the result three times: $result, the function name and RESULT.
  CheckShown([1, 3], ['$result', 'Name', 'CREATEFOR', 'RESULT'], 'TBuildBanner.CreateFor(''World'')');
  CheckShown([0, 2], ['RESULT', '$result', 'I', 'TWICE'], 'Twice(21)');
  // Other compiler versions name the first one result instead of $result.
  CheckShown([0, 1], ['N', 'result', 'TWICE', 'RESULT'], 'TWICE(21)');
end;

procedure TDapSessionLocalsTests.TestProcedureLocalsAreAllShown;
begin
  CheckShown([0, 1], ['Name', 'I'], 'Greet(''World'')');
  CheckShown([0], ['X'], 'X');
  CheckShown([], [], '$main');
end;

procedure TDapSessionLocalsTests.TestFunctionNameStandsForTheResultWithoutResult;
begin
  CheckShown([1, 2], ['$result', 'FOO', 'I'], 'Foo');
end;

procedure TDapSessionLocalsTests.TestLoneResultSymbolIsShown;
begin
  CheckShown([0, 1], ['$result', 'I'], '');
end;

initialization
  RegisterTest(TDapSessionHandleTests);
  RegisterTest(TDapSessionLaunchTests);
  RegisterTest(TDapSessionLocalsTests);
end.
