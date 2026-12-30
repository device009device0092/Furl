/// The other end of furl-bridge.exe, where the engine of Furl runs. "bridge\src\wire.rs" says what the messages look like.
unit Bridge;

interface

uses
  Winapi.Windows, System.SysUtils;

const
  // as in main.rs
  FURL_OK = 0;
  FURL_CANCELLED = 1;
  FURL_NOT_FOUND = 2;
  FURL_ACCESS_DENIED = 3;
  FURL_EXISTS = 4;
  FURL_DISK_FULL = 5;
  FURL_IO = 6;
  FURL_NO_ARCHIVE = 7;
  FURL_NEWER_VERSION = 8;
  FURL_DAMAGED = 9;
  FURL_NEEDS_PASSWORD = 10;
  FURL_WRONG_PASSWORD = 11;
  FURL_NO_MEMORY = 12;
  FURL_INVALID = 13;
  FURL_UNSUPPORTED = 14;
  FURL_NOT_ENCRYPTED = 100;
  FURL_LEFT_OUT = 101;
  /// The program is missing, does not start, or has ended in the middle.
  FURL_NO_BRIDGE = 200;

type
  TFurlEntry = record
    Name: string;
    Attributes: Cardinal;
    Size, Packed_: UInt64;
    Modified: UInt64; // FILETIME, UTC
  end;

  TOutcome = record
    Code: Cardinal;
    Text: string;
    function Ok: Boolean;
  end;

  /// Total = 0: nothing is known yet, only a sign of life. False cancels.
  TOnProgress = reference to function(Done, Total: UInt64; const Name: string): Boolean;

  /// A line of a file with the phrase that was looked for. Marks say where in it (from 0) the phrase begins, and how long it is.
  TFurlLine = record
    Number: Cardinal;
    Text: string;
    Marks: TArray<TPoint>;
  end;

  TOnFound = reference to procedure(Index: Cardinal; Times: UInt64);

  TMessage = record
  private
    FData: TBytes;
    FSize: Integer;
    procedure Need(Count: Integer);
  public
    procedure Number(Value: Cardinal);
    procedure Text(const Value: string);
  end;

  TBridge = class
  private
    FProcess, FTo, FFrom: THandle;
    FKind: Byte;
    FReply: TBytes;
    FAt: Integer;
    FOnFound: TOnFound;
    FLines: TArray<TFurlLine>;
    function Start: Boolean;
    function Write(Kind: Byte; const Data: TBytes; Size: Integer): Boolean;
    function ReadAll(Buffer: PByte; Count: Integer): Boolean;
    function Waiting: Integer;
    function Next(const OnProgress: TOnProgress; var Cancelled: Boolean): Boolean;
    function TakeNumber: Cardinal;
    function TakeLong: UInt64;
    function TakeText: string;
    procedure TakeEntries;
    procedure TakeLines;
    function Request(Kind: Byte; const M: TMessage; const OnProgress: TOnProgress): TOutcome;
  public
    Entries: TArray<TFurlEntry>;
    Count: Integer;
    destructor Destroy; override;
    function Version: string;
    function Open(const Archive, Password: string; const OnProgress: TOnProgress): TOutcome;
    function Extract(Index: Cardinal; const Target: string; const OnProgress: TOnProgress): TOutcome;
    function Test(Index: Cardinal; const OnProgress: TOnProgress): TOutcome;
    /// Which files have the phrase. Mask: "*.txt *.md | old*", or '' for all.
    function Find(const Phrase: string; Flags: Cardinal; const Mask: string; const OnFound: TOnFound;
      const OnProgress: TOnProgress): TOutcome;
    /// The lines of one file that have it. The text of the outcome is not empty if there are more.
    function Show(Index: Cardinal; const Phrase: string; Flags: Cardinal; out Lines: TArray<TFurlLine>): TOutcome;
    function Add(const Archive, Password: string; Level, Flags: Cardinal; const Base, Below: string;
      const Names: TArray<string>; const OnProgress: TOnProgress): TOutcome;
    function Delete(const Archive, Password: string; const Names: TArray<string>; const OnProgress: TOnProgress): TOutcome;
  end;

const
  ADD_MOVE = 1;
  ADD_ENCRYPT = 2;
  ADD_WITH_PATHS = 4;
  FIND_MATCH_CASE = 1;

/// Where this plugin lies, with a backslash at the end.
function OwnFolder: string;

implementation

const
  ASK_OPEN = 1;
  ASK_EXTRACT = 2;
  ASK_TEST = 3;
  ASK_ADD = 4;
  ASK_DELETE = 5;
  ASK_CANCEL = 6;
  ASK_HELLO = 7;
  ASK_FIND = 8;
  ASK_SHOW = 9;
  TELL_ERROR = 1;
  TELL_ENTRIES = 2;
  TELL_DONE = 3;
  TELL_PROGRESS = 4;
  TELL_FOUND = 5;
  TELL_LINES = 6;
  /// Total Commander is told so often (milliseconds) that something is going on, and can answer that it is to stop.
  SIGN_OF_LIFE = 100;

function OwnFolder: string;
var
  Path: array [0 .. 32767] of Char;
begin
  GetModuleFileName(HInstance, Path, Length(Path));
  Result := ExtractFilePath(Path);
end;

{ TOutcome }

function TOutcome.Ok: Boolean;
begin
  Result := Code = FURL_OK;
end;

{ TMessage }

procedure TMessage.Need(Count: Integer);
begin
  if FSize + Count > Length(FData) then
    SetLength(FData, (FSize + Count) * 2);
end;

procedure TMessage.Number(Value: Cardinal);
begin
  Need(4);
  PCardinal(@FData[FSize])^ := Value;
  Inc(FSize, 4);
end;

procedure TMessage.Text(const Value: string);
begin
  Number(Length(Value));
  if Value = '' then
    Exit;
  Need(Length(Value) * 2);
  Move(Pointer(Value)^, FData[FSize], Length(Value) * 2);
  Inc(FSize, Length(Value) * 2);
end;

{ TBridge }

destructor TBridge.Destroy;
begin
  // that is how it knows that nothing more will come; it clears up and ends by itself
  if FTo <> 0 then
    CloseHandle(FTo);
  if FFrom <> 0 then
    CloseHandle(FFrom);
  if FProcess <> 0 then
  begin
    WaitForSingleObject(FProcess, 5000);
    CloseHandle(FProcess);
  end;
  inherited;
end;

function InitializeProcThreadAttributeList(List: Pointer; Count, Flags: DWORD; var Size: SIZE_T): BOOL; stdcall;
  external kernel32;
function UpdateProcThreadAttribute(List: Pointer; Flags: DWORD; Attribute: DWORD_PTR; Value: Pointer; Size: SIZE_T;
  Previous: Pointer; ReturnSize: PSIZE_T): BOOL; stdcall; external kernel32;
procedure DeleteProcThreadAttributeList(List: Pointer); stdcall; external kernel32;

function TBridge.Start: Boolean;
const
  PROC_THREAD_ATTRIBUTE_HANDLE_LIST = $20002;
  EXTENDED_STARTUPINFO_PRESENT = $80000;
type
  TStartupInfoEx = record
    Info: TStartupInfo;
    Attributes: Pointer;
  end;
var
  Security: TSecurityAttributes;
  TheirIn, TheirOut, Nowhere: THandle;
  Handed: array [0 .. 2] of THandle;
  Startup: TStartupInfoEx;
  Process: TProcessInformation;
  Size: SIZE_T;
  Attributes: TBytes;
  Path, Command: string;
begin
  if FProcess <> 0 then
    Exit(True);
  Path := OwnFolder + 'furl-bridge.exe';
  Security := Default (TSecurityAttributes);
  Security.nLength := SizeOf(Security);
  Security.bInheritHandle := True;
  TheirIn := 0;
  TheirOut := 0;
  Nowhere := CreateFile('NUL', GENERIC_WRITE, FILE_SHARE_READ or FILE_SHARE_WRITE, @Security, OPEN_EXISTING, 0, 0);
  if not CreatePipe(TheirIn, FTo, @Security, 1 shl 16) or not CreatePipe(FFrom, TheirOut, @Security, 1 shl 20) then
    Exit(False);
  try
    SetHandleInformation(FTo, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(FFrom, HANDLE_FLAG_INHERIT, 0);
    // these three and nothing else: Total Commander has other handles, and other threads that start programs
    Handed[0] := TheirIn;
    Handed[1] := TheirOut;
    Handed[2] := Nowhere;
    Size := 0;
    InitializeProcThreadAttributeList(nil, 1, 0, Size);
    SetLength(Attributes, Size);
    if not InitializeProcThreadAttributeList(Pointer(Attributes), 1, 0, Size) then
      Exit(False);
    try
      if not UpdateProcThreadAttribute(Pointer(Attributes), 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, @Handed, SizeOf(Handed),
        nil, nil) then
        Exit(False);
      Startup := Default (TStartupInfoEx);
      Startup.Info.cb := SizeOf(Startup);
      Startup.Info.dwFlags := STARTF_USESTDHANDLES;
      Startup.Info.hStdInput := TheirIn;
      Startup.Info.hStdOutput := TheirOut;
      Startup.Info.hStdError := Nowhere;
      Startup.Attributes := Pointer(Attributes);
      Command := '"' + Path + '"';
      UniqueString(Command);
      Result := CreateProcess(PChar(Path), PChar(Command), nil, nil, True, CREATE_NO_WINDOW or EXTENDED_STARTUPINFO_PRESENT,
        nil, PChar(OwnFolder), Startup.Info, Process);
      if Result then
      begin
        CloseHandle(Process.hThread);
        FProcess := Process.hProcess;
      end;
    finally
      DeleteProcThreadAttributeList(Pointer(Attributes));
    end;
  finally
    CloseHandle(TheirIn);
    CloseHandle(TheirOut);
    CloseHandle(Nowhere);
  end;
end;

function TBridge.Write(Kind: Byte; const Data: TBytes; Size: Integer): Boolean;
var
  Head: packed record
    Size: Cardinal;
    Kind: Byte;
  end;
  Done: DWORD;
  At: Integer;
begin
  Head.Size := Size;
  Head.Kind := Kind;
  Result := WriteFile(FTo, Head, SizeOf(Head), Done, nil);
  At := 0;
  while Result and (At < Size) do
  begin
    Result := WriteFile(FTo, Data[At], Size - At, Done, nil);
    Inc(At, Done);
  end;
end;

function TBridge.ReadAll(Buffer: PByte; Count: Integer): Boolean;
var
  Done: DWORD;
begin
  while Count > 0 do
  begin
    if not ReadFile(FFrom, Buffer^, Count, Done, nil) or (Done = 0) then
      Exit(False);
    Inc(Buffer, Done);
    Dec(Count, Done);
  end;
  Result := True;
end;

/// Bytes that can be read at once, or -1 when the other side is gone.
function TBridge.Waiting: Integer;
var
  There: DWORD;
begin
  if not PeekNamedPipe(FFrom, nil, 0, nil, @There, nil) then
    Exit(-1);
  Result := There;
end;

/// Waits for a message. Whoever uses Total Commander can cancel meanwhile, also when the engine has nothing to tell.
function TBridge.Next(const OnProgress: TOnProgress; var Cancelled: Boolean): Boolean;
var
  Head: packed record
    Size: Cardinal;
    Kind: Byte;
  end;
  Begun, Last, Now: UInt64;
  There: Integer;
begin
  Begun := GetTickCount64;
  Last := Begun;
  repeat
    There := Waiting;
    if There < 0 then
      Exit(False);
    if There >= SizeOf(Head) then
      Break;
    Now := GetTickCount64;
    if Assigned(OnProgress) and not Cancelled and (Now - Last >= SIGN_OF_LIFE) then
    begin
      Last := Now;
      if not OnProgress(0, 0, '') then
      begin
        Cancelled := True;
        Write(ASK_CANCEL, nil, 0);
      end;
    end;
    // most answers are there within a millisecond, and there may be thousands
    if Now - Begun < 5 then
      Sleep(0)
    else
      Sleep(2);
  until False;
  if not ReadAll(@Head, SizeOf(Head)) then
    Exit(False);
  FKind := Head.Kind;
  SetLength(FReply, Head.Size);
  FAt := 0;
  Result := (Head.Size = 0) or ReadAll(@FReply[0], Head.Size);
end;

function TBridge.TakeNumber: Cardinal;
begin
  if FAt + 4 > Length(FReply) then
    raise ERangeError.Create('furl-bridge');
  Result := PCardinal(@FReply[FAt])^;
  Inc(FAt, 4);
end;

function TBridge.TakeLong: UInt64;
begin
  Result := TakeNumber;
  Result := Result or UInt64(TakeNumber) shl 32;
end;

function TBridge.TakeText: string;
var
  Units: Cardinal;
begin
  Units := TakeNumber;
  if UInt64(FAt) + UInt64(Units) * 2 > UInt64(Length(FReply)) then
    raise ERangeError.Create('furl-bridge');
  SetLength(Result, Units);
  if Units <> 0 then
    Move(FReply[FAt], Pointer(Result)^, Units * 2);
  Inc(FAt, Units * 2);
end;

procedure TBridge.TakeEntries;
var
  I: Integer;
begin
  for I := 1 to TakeNumber do
  begin
    if Count = Length(Entries) then
      SetLength(Entries, Count * 2 + 64);
    Entries[Count].Attributes := TakeNumber;
    Entries[Count].Size := TakeLong;
    Entries[Count].Packed_ := TakeLong;
    Entries[Count].Modified := TakeLong;
    Entries[Count].Name := TakeText;
    Inc(Count);
  end;
end;

procedure TBridge.TakeLines;
var
  I, K, First: Integer;
begin
  First := Length(FLines);
  SetLength(FLines, First + Integer(TakeNumber));
  for I := First to High(FLines) do
  begin
    FLines[I].Number := TakeNumber;
    FLines[I].Text := TakeText;
    SetLength(FLines[I].Marks, TakeNumber);
    for K := 0 to High(FLines[I].Marks) do
    begin
      FLines[I].Marks[K].X := TakeNumber;
      FLines[I].Marks[K].Y := TakeNumber;
    end;
  end;
end;

function TBridge.Request(Kind: Byte; const M: TMessage; const OnProgress: TOnProgress): TOutcome;
var
  Index: Cardinal;
  Cancelled: Boolean;
  Done, Total: UInt64;
begin
  Result.Code := FURL_NO_BRIDGE;
  Result.Text := '';
  if not Start then
  begin
    Result.Text := SysErrorMessage(GetLastError);
    Exit;
  end;
  if not Write(Kind, M.FData, M.FSize) then
    Exit;
  Cancelled := False;
  while Next(OnProgress, Cancelled) do
    case FKind of
      TELL_ENTRIES:
        TakeEntries;
      TELL_LINES:
        TakeLines;
      TELL_FOUND:
        begin
          Index := TakeNumber;
          if Assigned(FOnFound) then
            FOnFound(Index, TakeLong);
        end;
      TELL_PROGRESS:
        if Assigned(OnProgress) and not Cancelled then
        begin
          Done := TakeLong;
          Total := TakeLong;
          if not OnProgress(Done, Total, TakeText) then
          begin
            Cancelled := True;
            Write(ASK_CANCEL, nil, 0);
          end;
        end;
      TELL_DONE:
        begin
          Result.Code := FURL_OK;
          Result.Text := TakeText;
          Exit;
        end;
      TELL_ERROR:
        begin
          Result.Code := TakeNumber;
          Result.Text := TakeText;
          Exit;
        end;
    end;
end;

function TBridge.Version: string;
var
  M: TMessage;
begin
  M := Default (TMessage);
  Result := Request(ASK_HELLO, M, nil).Text;
end;

function TBridge.Open(const Archive, Password: string; const OnProgress: TOnProgress): TOutcome;
var
  M: TMessage;
begin
  Count := 0;
  M := Default (TMessage);
  M.Text(Archive);
  M.Text(Password);
  Result := Request(ASK_OPEN, M, OnProgress);
end;

function TBridge.Extract(Index: Cardinal; const Target: string; const OnProgress: TOnProgress): TOutcome;
var
  M: TMessage;
begin
  M := Default (TMessage);
  M.Number(Index);
  M.Text(Target);
  Result := Request(ASK_EXTRACT, M, OnProgress);
end;

function TBridge.Test(Index: Cardinal; const OnProgress: TOnProgress): TOutcome;
var
  M: TMessage;
begin
  M := Default (TMessage);
  M.Number(Index);
  Result := Request(ASK_TEST, M, OnProgress);
end;

function TBridge.Find(const Phrase: string; Flags: Cardinal; const Mask: string; const OnFound: TOnFound;
  const OnProgress: TOnProgress): TOutcome;
var
  M: TMessage;
begin
  M := Default (TMessage);
  M.Text(Phrase);
  M.Number(Flags);
  M.Text(Mask);
  FOnFound := OnFound;
  Result := Request(ASK_FIND, M, OnProgress);
  FOnFound := nil;
end;

function TBridge.Show(Index: Cardinal; const Phrase: string; Flags: Cardinal; out Lines: TArray<TFurlLine>): TOutcome;
var
  M: TMessage;
begin
  M := Default (TMessage);
  M.Number(Index);
  M.Text(Phrase);
  M.Number(Flags);
  FLines := nil;
  Result := Request(ASK_SHOW, M, nil);
  Lines := FLines;
  FLines := nil;
end;

function TBridge.Add(const Archive, Password: string; Level, Flags: Cardinal; const Base, Below: string;
  const Names: TArray<string>; const OnProgress: TOnProgress): TOutcome;
var
  M: TMessage;
  Name: string;
begin
  M := Default (TMessage);
  M.Text(Archive);
  M.Text(Password);
  M.Number(Level);
  M.Number(Flags);
  M.Text(Base);
  M.Text(Below);
  M.Number(Length(Names));
  for Name in Names do
    M.Text(Name);
  Result := Request(ASK_ADD, M, OnProgress);
end;

function TBridge.Delete(const Archive, Password: string; const Names: TArray<string>;
  const OnProgress: TOnProgress): TOutcome;
var
  M: TMessage;
  Name: string;
begin
  M := Default (TMessage);
  M.Text(Archive);
  M.Text(Password);
  M.Number(Length(Names));
  for Name in Names do
    M.Text(Name);
  Result := Request(ASK_DELETE, M, OnProgress);
end;

end.
