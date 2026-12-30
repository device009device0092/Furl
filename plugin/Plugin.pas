/// The functions that Total Commander calls. Those without W at the end are for old versions of it and pass everything on.
unit Plugin;

interface

uses
  Winapi.Windows, WcxApi;

function OpenArchiveW(var Data: TOpenArchiveDataW): THandle; stdcall;
function OpenArchive(var Data: TOpenArchiveData): THandle; stdcall;
function ReadHeaderExW(Archive: THandle; var Header: THeaderDataExW): Integer; stdcall;
function ReadHeaderEx(Archive: THandle; var Header: THeaderDataEx): Integer; stdcall;
function ReadHeader(Archive: THandle; var Header: THeaderData): Integer; stdcall;
function ProcessFileW(Archive: THandle; Operation: Integer; DestPath, DestName: PWideChar): Integer; stdcall;
function ProcessFile(Archive: THandle; Operation: Integer; DestPath, DestName: PAnsiChar): Integer; stdcall;
function CloseArchive(Archive: THandle): Integer; stdcall;
procedure SetChangeVolProcW(Archive: THandle; Proc: TChangeVolProcW); stdcall;
procedure SetChangeVolProc(Archive: THandle; Proc: TChangeVolProc); stdcall;
procedure SetProcessDataProcW(Archive: THandle; Proc: TProcessDataProcW); stdcall;
procedure SetProcessDataProc(Archive: THandle; Proc: TProcessDataProc); stdcall;
function PackFilesW(PackedFile, SubPath, SrcPath, AddList: PWideChar; Flags: Integer): Integer; stdcall;
function PackFiles(PackedFile, SubPath, SrcPath, AddList: PAnsiChar; Flags: Integer): Integer; stdcall;
function DeleteFilesW(PackedFile, DeleteList: PWideChar): Integer; stdcall;
function DeleteFiles(PackedFile, DeleteList: PAnsiChar): Integer; stdcall;
function CanYouHandleThisFileW(FileName: PWideChar): BOOL; stdcall;
function CanYouHandleThisFile(FileName: PAnsiChar): BOOL; stdcall;
function GetPackerCaps: Integer; stdcall;
function GetBackgroundFlags: Integer; stdcall;
procedure ConfigurePacker(Parent: HWND; DllInstance: THandle); stdcall;
procedure PackSetDefaultParams(var Params: TPackDefaultParams); stdcall;
procedure PkSetCryptCallbackW(Proc: TPkCryptProcW; CryptoNr, Flags: Integer); stdcall;

implementation

uses
  System.SysUtils, System.AnsiStrings, System.Classes, Bridge, Dialogs, Passwords;

const
  SECTION = 'Furl';
  INI_LEVEL = 'Level';

type
  TOpened = class
    Bridge: TBridge;
    Archive: string;
    /// The entry whose turn it is. `ReadHeader` tells what it is, `ProcessFile` goes on to the next.
    Current: Integer;
    OnData: TProcessDataProcW;
    OnDataA: TProcessDataProc;
    destructor Destroy; override;
    function Told(const Name: string; Size: Integer): Boolean;
    procedure Tell(Bytes: UInt64);
  end;

var
  /// For making and changing archives, where there is no handle.
  PackProc: TProcessDataProcW;
  PackProcA: TProcessDataProc;
  IniName: string;

{ ---- common }

function AsError(const O: TOutcome): Integer;
begin
  case O.Code of
    FURL_OK: Result := E_SUCCESS;
    FURL_CANCELLED: Result := E_EABORTED;
    FURL_NOT_FOUND, FURL_ACCESS_DENIED: Result := E_EOPEN;
    FURL_EXISTS: Result := E_ECREATE;
    FURL_DISK_FULL: Result := E_EWRITE;
    FURL_NO_ARCHIVE: Result := E_UNKNOWN_FORMAT;
    FURL_DAMAGED: Result := E_BAD_DATA;
    FURL_NO_MEMORY: Result := E_NO_MEMORY;
    FURL_NEWER_VERSION, FURL_INVALID, FURL_UNSUPPORTED, FURL_NOT_ENCRYPTED: Result := E_NOT_SUPPORTED;
    FURL_NEEDS_PASSWORD, FURL_WRONG_PASSWORD: Result := E_EABORTED; // somebody was asked and has cancelled
    FURL_IO, FURL_LEFT_OUT: Result := E_EREAD;
  else
    Result := E_ECLOSE;
  end;
end;

/// Total Commander has a sentence for each of its errors. This is for what they do not say.
procedure Explain(const O: TOutcome);
begin
  case O.Code of
    FURL_NO_BRIDGE: Dialogs.Tell(Trim(Say(wNoBridge) + sLineBreak + sLineBreak + O.Text));
    FURL_NOT_ENCRYPTED: Dialogs.Tell(Say(wNotEncrypted));
    FURL_LEFT_OUT: Dialogs.Tell(Say(wLeftOut) + sLineBreak + O.Text);
    FURL_NEWER_VERSION, FURL_INVALID, FURL_UNSUPPORTED, FURL_IO: Dialogs.Tell(O.Text);
  end;
end;

type
  TTry = reference to function(const Password: string): TOutcome;

/// Does something with the password that is known, and asks until it is the right one or somebody has enough.
function WithPassword(const Archive: string; const Attempt: TTry): TOutcome;
var
  Password: string;
  Save: Boolean;
begin
  Password := Known(Archive);
  Save := False;
  Result := Attempt(Password);
  while Result.Code in [FURL_NEEDS_PASSWORD, FURL_WRONG_PASSWORD] do
  begin
    Forget(Archive);
    if not AskPassword(Archive, (Result.Code = FURL_WRONG_PASSWORD) and (Password <> ''), False, CanSave, Password, Save) then
      Exit;
    Result := Attempt(Password);
    if not(Result.Code in [FURL_NEEDS_PASSWORD, FURL_WRONG_PASSWORD]) then
      Remember(Archive, Password, Save);
  end;
end;

function Level: Integer;
begin
  Result := GetPrivateProfileInt(SECTION, INI_LEVEL, 2, PChar(IniName));
  if (Result < 0) or (Result > 4) then
    Result := 2;
end;

/// "a\0b\0\0"
function ListOf(P: PWideChar): TArray<string>;
var
  Count: Integer;
begin
  Count := 0;
  Result := nil;
  while (P <> nil) and (P^ <> #0) do
  begin
    if Count = Length(Result) then
      SetLength(Result, Count * 2 + 16);
    Result[Count] := P;
    Inc(P, Length(Result[Count]) + 1);
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

function WideList(P: PAnsiChar): string;
var
  Item: string;
begin
  Result := '';
  while (P <> nil) and (P^ <> #0) do
  begin
    Item := string(AnsiString(P));
    Result := Result + Item + #0;
    Inc(P, System.AnsiStrings.StrLen(P) + 1);
  end;
  Result := Result + #0;
end;

/// Total Commander wants local time as DOS had it.
function DosTime(FileTime: UInt64): Integer;
var
  Utc, Local: TFileTime;
  Date, Time: Word;
begin
  Utc := TFileTime(FileTime);
  if (FileTime <> 0) and FileTimeToLocalFileTime(Utc, Local) and FileTimeToDosDateTime(Local, Date, Time) then
    Result := Integer(Cardinal(Date) shl 16 or Time)
  else
    Result := 0;
end;

procedure Put(const Text: string; var Buffer: array of WideChar);
begin
  StrPLCopy(Buffer, Text, High(Buffer));
end;

procedure PutA(const Text: string; var Buffer: array of AnsiChar);
begin
  System.AnsiStrings.StrPLCopy(Buffer, AnsiString(Text), High(Buffer));
end;

{ TOpened }

destructor TOpened.Destroy;
begin
  Bridge.Free;
  inherited;
end;

function TOpened.Told(const Name: string; Size: Integer): Boolean;
begin
  Result := True;
  if Assigned(OnData) then
    Result := OnData(PChar(Name), Size) <> 0
  else if Assigned(OnDataA) then
    Result := OnDataA(PAnsiChar(AnsiString(Name)), Size) <> 0;
end;

/// So many bytes more are done. One call can tell of two gigabytes at most.
procedure TOpened.Tell(Bytes: UInt64);
const
  MOST = 1 shl 30;
var
  Name: string;
begin
  Name := Bridge.Entries[Current].Name;
  while Bytes > MOST do
  begin
    Told(Name, MOST);
    Dec(Bytes, MOST);
  end;
  Told(Name, Integer(Bytes));
end;

{ ---- reading }

function OpenArchiveW(var Data: TOpenArchiveDataW): THandle; stdcall;
var
  X: TOpened;
  O: TOutcome;
begin
  Result := 0;
  X := nil;
  try
    X := TOpened.Create;
    X.Bridge := TBridge.Create;
    X.Archive := Data.ArcName;
    O := WithPassword(X.Archive,
      function(const Password: string): TOutcome
      begin
        Result := X.Bridge.Open(X.Archive, Password, nil);
      end);
    Data.OpenResult := AsError(O);
    if O.Ok then
    begin
      // that something is wrong with the archive is told when it is opened, not again for every file
      if (O.Text <> '') and (Data.OpenMode = PK_OM_LIST) then
        Dialogs.Tell(ExtractFileName(X.Archive) + sLineBreak + sLineBreak + O.Text);
      Exit(THandle(X));
    end;
    if O.Code = FURL_DAMAGED then
      Data.OpenResult := E_BAD_ARCHIVE;
    if O.Code in [FURL_NO_BRIDGE, FURL_NEWER_VERSION] then
      Explain(O);
  except
    Data.OpenResult := E_NO_MEMORY;
  end;
  X.Free;
end;

function OpenArchive(var Data: TOpenArchiveData): THandle; stdcall;
var
  Wide: TOpenArchiveDataW;
  Name: string;
begin
  Name := string(AnsiString(Data.ArcName));
  Wide := Default (TOpenArchiveDataW);
  Wide.ArcName := PChar(Name);
  Wide.OpenMode := Data.OpenMode;
  Result := OpenArchiveW(Wide);
  Data.OpenResult := Wide.OpenResult;
end;

function ReadHeaderExW(Archive: THandle; var Header: THeaderDataExW): Integer; stdcall;
var
  X: TOpened;
begin
  X := TOpened(Archive);
  if X.Current >= X.Bridge.Count then
    Exit(E_END_ARCHIVE);
  FillChar(Header, SizeOf(Header), 0);
  Put(X.Archive, Header.ArcName);
  with X.Bridge.Entries[X.Current] do
  begin
    Put(Name, Header.FileName);
    Header.PackSize := Cardinal(Packed_);
    Header.PackSizeHigh := Cardinal(Packed_ shr 32);
    Header.UnpSize := Cardinal(Size);
    Header.UnpSizeHigh := Cardinal(Size shr 32);
    Header.FileTime := DosTime(Modified);
    Header.FileAttr := Attributes;
  end;
  Result := E_SUCCESS;
end;

function ReadHeaderEx(Archive: THandle; var Header: THeaderDataEx): Integer; stdcall;
var
  Wide: THeaderDataExW;
begin
  Result := ReadHeaderExW(Archive, Wide);
  if Result <> E_SUCCESS then
    Exit;
  FillChar(Header, SizeOf(Header), 0);
  PutA(Wide.ArcName, Header.ArcName);
  PutA(Wide.FileName, Header.FileName);
  Header.PackSize := Wide.PackSize;
  Header.PackSizeHigh := Wide.PackSizeHigh;
  Header.UnpSize := Wide.UnpSize;
  Header.UnpSizeHigh := Wide.UnpSizeHigh;
  Header.FileTime := Wide.FileTime;
  Header.FileAttr := Wide.FileAttr;
end;

function ReadHeader(Archive: THandle; var Header: THeaderData): Integer; stdcall;
var
  Wide: THeaderDataExW;
begin
  Result := ReadHeaderExW(Archive, Wide);
  if Result <> E_SUCCESS then
    Exit;
  FillChar(Header, SizeOf(Header), 0);
  PutA(Wide.ArcName, Header.ArcName);
  PutA(Wide.FileName, Header.FileName);
  Header.PackSize := Integer(Wide.PackSize);
  Header.UnpSize := Integer(Wide.UnpSize);
  Header.FileTime := Wide.FileTime;
  Header.FileAttr := Wide.FileAttr;
end;

function ProcessFileW(Archive: THandle; Operation: Integer; DestPath, DestName: PWideChar): Integer; stdcall;
var
  X: TOpened;
  O: TOutcome;
  Size, Told: UInt64;
  Target: string;
  OnProgress: TOnProgress;
begin
  X := TOpened(Archive);
  if X.Current >= X.Bridge.Count then
    Exit(E_END_ARCHIVE);
  Result := E_SUCCESS;
  if Operation <> PK_SKIP then
    try
      Size := X.Bridge.Entries[X.Current].Size;
      Told := 0;
      OnProgress :=
          function(Done, Total: UInt64; const Name: string): Boolean
        begin
          // The engine may be making other files as well, or testing all of them: only what belongs to this one counts.
          if (Total = Size) and (Done > Told) and (Done <= Size) then
          begin
            Done := Done - Told;
            if Done > 1 shl 30 then
              Done := 1 shl 30;
            Inc(Told, Done);
            Result := X.Told(X.Bridge.Entries[X.Current].Name, Integer(Done));
          end
          else
            Result := X.Told(X.Bridge.Entries[X.Current].Name, 0);
        end;
      if Operation = PK_TEST then
        O := X.Bridge.Test(X.Current, OnProgress)
      else
      begin
        Target := DestName;
        if DestPath <> nil then
          Target := IncludeTrailingPathDelimiter(DestPath) + Target;
        O := X.Bridge.Extract(X.Current, Target, OnProgress);
      end;
      Result := AsError(O);
      if O.Ok then
        X.Tell(Size - Told)
      else if O.Code in [FURL_ACCESS_DENIED, FURL_NOT_FOUND, FURL_EXISTS] then
        Result := E_ECREATE // what could be meant is only the target: the archive is open
      else if O.Code = FURL_NO_BRIDGE then
        Explain(O);
    except
      Result := E_NO_MEMORY;
    end;
  Inc(X.Current);
end;

function ProcessFile(Archive: THandle; Operation: Integer; DestPath, DestName: PAnsiChar): Integer; stdcall;
var
  Path, Name: string;
  P: PWideChar;
begin
  P := nil;
  if DestPath <> nil then
  begin
    Path := string(AnsiString(DestPath));
    P := PChar(Path);
  end;
  Name := string(AnsiString(DestName));
  Result := ProcessFileW(Archive, Operation, P, PChar(Name));
end;

function CloseArchive(Archive: THandle): Integer; stdcall;
begin
  TOpened(Archive).Free;
  Result := E_SUCCESS;
end;

procedure SetChangeVolProcW(Archive: THandle; Proc: TChangeVolProcW); stdcall;
begin
  // a Furl archive is always one file
end;

procedure SetChangeVolProc(Archive: THandle; Proc: TChangeVolProc); stdcall;
begin
end;

function IsNoArchive(Archive: THandle): Boolean;
begin
  Result := (Archive = 0) or (Archive = INVALID_HANDLE_VALUE);
end;

procedure SetProcessDataProcW(Archive: THandle; Proc: TProcessDataProcW); stdcall;
begin
  if IsNoArchive(Archive) then
    PackProc := Proc
  else
    TOpened(Archive).OnData := Proc;
end;

procedure SetProcessDataProc(Archive: THandle; Proc: TProcessDataProc); stdcall;
begin
  if IsNoArchive(Archive) then
    PackProcA := Proc
  else
    TOpened(Archive).OnDataA := Proc;
end;

{ ---- changing }

/// Percent for both bars, as Total Commander wants them: -1 to -100 for the upper one, -1000 to -1100 for the lower one.
function PackProgress: TOnProgress;
var
  Proc: TProcessDataProcW;
  ProcA: TProcessDataProc;
  Last: string;
  Before: Integer;
begin
  Proc := PackProc;
  ProcA := PackProcA;
  Before := 0;
  Result :=
      function(Done, Total: UInt64; const Name: string): Boolean
    var
      Percent: Integer;

      function Told(Size: Integer): Boolean;
      begin
        if Assigned(Proc) then
          Result := Proc(PChar(Last), Size) <> 0
        else if Assigned(ProcA) then
          Result := ProcA(PAnsiChar(AnsiString(Last)), Size) <> 0
        else
          Result := True;
      end;

    begin
      if Name <> '' then
        Last := StringReplace(Name, '/', '\', [rfReplaceAll]);
      if Total <> 0 then
      begin
        Percent := 100;
        if Done < Total then
          Percent := Trunc(Done / Total * 100);
        if Percent > 0 then
          Before := Percent;
      end;
      if Before = 0 then
        Exit(Told(0));
      Result := Told(-Before) and Told(-1000 - Before);
    end;
end;

function PackFilesW(PackedFile, SubPath, SrcPath, AddList: PWideChar; Flags: Integer): Integer; stdcall;
var
  B: TBridge;
  Archive, Below, Base, New: string;
  Names: TArray<string>;
  How: Cardinal;
  Save: Boolean;
  O: TOutcome;
  OnProgress: TOnProgress;
begin
  try
    Archive := PackedFile;
    Below := SubPath;
    Base := SrcPath;
    Names := ListOf(AddList);
    if Names = nil then
      Exit(E_NO_FILES);
    How := 0;
    if Flags and PK_PACK_MOVE_FILES <> 0 then
      How := How or ADD_MOVE;
    if Flags and PK_PACK_ENCRYPT <> 0 then
      How := How or ADD_ENCRYPT;
    if Flags and PK_PACK_SAVE_PATHS <> 0 then
      How := How or ADD_WITH_PATHS;
    New := '';
    Save := False;
    if (How and ADD_ENCRYPT <> 0) and not FileExists(Archive) then
    begin
      // nothing that was known for an archive of that name which has gone since
      Forget(Archive);
      if not AskPassword(Archive, False, True, CanSave, New, Save) then
        Exit(E_EABORTED);
    end;
    OnProgress := PackProgress();
    B := TBridge.Create;
    try
      if New <> '' then
      begin
        O := B.Add(Archive, New, Level, How, Base, Below, Names, OnProgress);
        if O.Ok then
          Remember(Archive, New, Save);
      end
      else if not FileExists(Archive) then
        O := B.Add(Archive, '', Level, How, Base, Below, Names, OnProgress)
      else
        O := WithPassword(Archive,
          function(const Password: string): TOutcome
          begin
            Result := B.Add(Archive, Password, Level, How, Base, Below, Names, OnProgress);
          end);
    finally
      B.Free;
    end;
    Explain(O);
    Result := AsError(O);
  except
    Result := E_NO_MEMORY;
  end;
end;

function PackFiles(PackedFile, SubPath, SrcPath, AddList: PAnsiChar; Flags: Integer): Integer; stdcall;
var
  Name, Below, Base, List: string;
begin
  Name := string(AnsiString(PackedFile));
  Below := string(AnsiString(SubPath));
  Base := string(AnsiString(SrcPath));
  List := WideList(AddList);
  Result := PackFilesW(PChar(Name), PChar(Below), PChar(Base), PChar(List), Flags);
end;

function DeleteFilesW(PackedFile, DeleteList: PWideChar): Integer; stdcall;
var
  B: TBridge;
  Archive: string;
  Names: TArray<string>;
  O: TOutcome;
  OnProgress: TOnProgress;
begin
  try
    Archive := PackedFile;
    Names := ListOf(DeleteList);
    if Names = nil then
      Exit(E_NO_FILES);
    OnProgress := PackProgress();
    B := TBridge.Create;
    try
      O := WithPassword(Archive,
        function(const Password: string): TOutcome
        begin
          Result := B.Delete(Archive, Password, Names, OnProgress);
        end);
    finally
      B.Free;
    end;
    Explain(O);
    Result := AsError(O);
  except
    Result := E_NO_MEMORY;
  end;
end;

function DeleteFiles(PackedFile, DeleteList: PAnsiChar): Integer; stdcall;
var
  Name, List: string;
begin
  Name := string(AnsiString(PackedFile));
  List := WideList(DeleteList);
  Result := DeleteFilesW(PChar(Name), PChar(List));
end;

{ ---- the rest }

const
  SIGNATURE: array [0 .. 6] of Byte = ($46, $55, $52, $4C, $1A, $0D, $0A);

function IsSignature(P: PByte): Boolean;
begin
  // the last byte is the version of the format, 5 since Furl 1.6. The bridge says so if one is too new for it.
  Result := CompareMem(P, @SIGNATURE, SizeOf(SIGNATURE)) and (P[7] in [1 .. 99]);
end;

/// Also for programs that unpack themselves: there the archive begins within a megabyte behind the last section.
function CanYouHandleThisFileW(FileName: PWideChar): BOOL; stdcall;
const
  BEHIND = 1 shl 20;
var
  S: TFileStream;
  Dos: TImageDosHeader;
  Nt: packed record
    Signature: DWORD;
    FileHeader: TImageFileHeader;
  end;
  Part: TImageSectionHeader;
  Last, I, Got: Int64;
  Data: TBytes;
begin
  Result := False;
  try
    S := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
    try
      Dos := Default (TImageDosHeader);
      if (S.Read(Dos, SizeOf(Dos)) >= 8) and IsSignature(@Dos) then
        Exit(True);
      if Dos.e_magic <> IMAGE_DOS_SIGNATURE then
        Exit;
      S.Position := Cardinal(Dos._lfanew);
      if (S.Read(Nt, SizeOf(Nt)) <> SizeOf(Nt)) or (Nt.Signature <> IMAGE_NT_SIGNATURE) then
        Exit;
      S.Position := S.Position + Nt.FileHeader.SizeOfOptionalHeader;
      Last := 0;
      for I := 1 to Nt.FileHeader.NumberOfSections do
      begin
        if S.Read(Part, SizeOf(Part)) <> SizeOf(Part) then
          Exit;
        if Int64(Part.PointerToRawData) + Part.SizeOfRawData > Last then
          Last := Int64(Part.PointerToRawData) + Part.SizeOfRawData;
      end;
      if (Last = 0) or (Last >= S.Size) then
        Exit;
      S.Position := Last;
      SetLength(Data, BEHIND);
      Got := S.Read(Data[0], BEHIND);
      for I := 0 to Got - 8 do
        if (Data[I] = SIGNATURE[0]) and IsSignature(@Data[I]) then
          Exit(True);
    finally
      S.Free;
    end;
  except
    Result := False;
  end;
end;

function CanYouHandleThisFile(FileName: PAnsiChar): BOOL; stdcall;
var
  Name: string;
begin
  Name := string(AnsiString(FileName));
  Result := CanYouHandleThisFileW(PChar(Name));
end;

function GetPackerCaps: Integer; stdcall;
begin
  Result := PK_CAPS_NEW or PK_CAPS_MODIFY or PK_CAPS_MULTIPLE or PK_CAPS_DELETE or PK_CAPS_OPTIONS or PK_CAPS_BY_CONTENT or
    PK_CAPS_SEARCHTEXT or PK_CAPS_ENCRYPT;
end;

/// Every archive has a process of its own, and nothing is shared but the function for progress, which is taken over at the beginning.
function GetBackgroundFlags: Integer; stdcall;
begin
  Result := BACKGROUND_UNPACK or BACKGROUND_PACK;
end;

procedure ConfigurePacker(Parent: HWND; DllInstance: THandle); stdcall;
var
  B: TBridge;
  About: string;
  L: Integer;
begin
  try
    B := TBridge.Create;
    try
      About := B.Version;
    finally
      B.Free;
    end;
    if About = '' then
      About := Say(wNoBridge);
    L := Level;
    if AskOptions(Parent, About, L) then
      WritePrivateProfileString(SECTION, INI_LEVEL, PChar(IntToStr(L)), PChar(IniName));
  except
  end;
end;

procedure PackSetDefaultParams(var Params: TPackDefaultParams); stdcall;
begin
  if Params.DefaultIniName[0] <> #0 then
    IniName := string(AnsiString(PAnsiChar(@Params.DefaultIniName)));
end;

procedure PkSetCryptCallbackW(Proc: TPkCryptProcW; CryptoNr, Flags: Integer); stdcall;
begin
  UseManager(Proc, CryptoNr);
end;

initialization
  IsMultiThread := True; // Total Commander calls from several threads, which the memory manager cannot know
  IniName := OwnFolder + 'furl.ini';

end.
