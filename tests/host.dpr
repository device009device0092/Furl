/// Loads the plugin and calls it in the way Total Commander does, for run.py. The last line that it writes is "result N".
program host;

{$APPTYPE CONSOLE}

uses
  Winapi.Windows, System.SysUtils, System.AnsiStrings, System.Classes, WcxApi in '..\plugin\WcxApi.pas';

var
  Lib: HMODULE;
  Calls, Bytes, Percent: Int64;
  StopAfter: Int64 = -1;
  Password: string;
  Saved: string;

function P(const Name: string): Pointer;
begin
  Result := GetProcAddress(Lib, PChar(Name));
  if Result = nil then
    raise Exception.Create('missing: ' + Name);
end;

function OnData(FileName: PWideChar; Size: Integer): Integer; stdcall;
begin
  Inc(Calls);
  if Size > 0 then
    Inc(Bytes, Size)
  else if (Size < 0) and (Size >= -100) then
  begin
    if -Size < Percent then
      Writeln('percent goes back from ', Percent, ' to ', -Size);
    Percent := -Size;
  end;
  Result := Ord((StopAfter < 0) or (Calls <= StopAfter));
end;

function OnCrypt(CryptoNr, Mode: Integer; ArchiveName, Pass: PWideChar; MaxLen: Integer): Integer; stdcall;
begin
  Result := E_EREAD;
  if (Mode = PK_CRYPT_LOAD_PASSWORD_NO_UI) and (Password <> '') then
  begin
    StrPLCopy(Pass, Password, MaxLen - 1);
    Result := E_SUCCESS;
  end;
end;

function Lines(const FileName: string): string;
var
  L: TStringList;
  S: string;
begin
  L := TStringList.Create;
  L.LoadFromFile(FileName, TEncoding.UTF8);
  Result := '';
  for S in L do
    Result := Result + S + #0;
  Result := Result + #0;
  L.Free;
end;

function Reading(const Command, Archive, Target, Which: string): Integer;
var
  Open: function(var Data: TOpenArchiveDataW): THandle; stdcall;
  Header: function(A: THandle; var H: THeaderDataExW): Integer; stdcall;
  Process: function(A: THandle; Operation: Integer; Path, Name: PWideChar): Integer; stdcall;
  Close: function(A: THandle): Integer; stdcall;
  SetData: procedure(A: THandle; Proc: TProcessDataProcW); stdcall;
  D: TOpenArchiveDataW;
  H: THeaderDataExW;
  A: THandle;
  R, N, Every, Bad: Integer;
  Wanted: Boolean;
  Name: string;
  Size: Int64;
begin
  Open := P('OpenArchiveW');
  Header := P('ReadHeaderExW');
  Process := P('ProcessFileW');
  Close := P('CloseArchive');
  SetData := P('SetProcessDataProcW');
  D := Default (TOpenArchiveDataW);
  D.ArcName := PChar(Archive);
  D.OpenMode := Ord(Command <> 'list');
  A := Open(D);
  if A = 0 then
    Exit(D.OpenResult);
  SetData(A, OnData);
  Every := StrToIntDef(Which, 1);
  Result := 0;
  Bad := 0;
  N := 0;
  repeat
    R := Header(A, H);
    if R <> 0 then
      Break;
    Size := Int64(H.UnpSizeHigh) shl 32 or H.UnpSize;
    Name := H.FileName;
    if Command = 'list' then
    begin
      Writeln(H.FileAttr, #9, Size, #9, Int64(H.PackSizeHigh) shl 32 or H.PackSize, #9, Cardinal(H.FileTime), #9, Name);
      R := Process(A, PK_SKIP, nil, nil);
    end
    else
    begin
      Wanted := H.FileAttr and faDirectory = 0;
      if Which <> '' then
        if Every > 1 then
          Wanted := Wanted and (N mod Every = 0)
        else
          Wanted := Name = Which;
      if not Wanted then
        R := Process(A, PK_SKIP, nil, nil)
      else if Command = 'test' then
        R := Process(A, PK_TEST, nil, nil)
      else
        R := Process(A, PK_EXTRACT, nil, PChar(IncludeTrailingPathDelimiter(Target) + Name));
      if R <> 0 then
      begin
        Inc(Bad);
        Writeln('error ', R, #9, Name);
        Result := R;
        if R = E_EABORTED then
          Break;
      end;
    end;
    Inc(N);
  until False;
  if (R <> E_END_ARCHIVE) and (R <> E_EABORTED) then
    Result := R;
  Close(A);
  if Command <> 'list' then
    Writeln('told ', Bytes, ' bad ', Bad);
end;

var
  Pack: function(Archive, Sub, Source, List: PWideChar; Flags: Integer): Integer; stdcall;
  Del: function(Archive, List: PWideChar): Integer; stdcall;
  Handles: function(FileName: PWideChar): BOOL; stdcall;
  Caps: function: Integer; stdcall;
  SetData: procedure(A: THandle; Proc: TProcessDataProcW); stdcall;
  SetCrypt: procedure(Proc: TPkCryptProcW; Number, Flags: Integer); stdcall;
  Defaults: procedure(var Params: TPackDefaultParams); stdcall;
  Params: TPackDefaultParams;
  R: Integer;
  Text: string;

begin
  SetConsoleOutputCP(CP_UTF8);
  SetTextCodePage(Output, CP_UTF8);
  IsMultiThread := True;
  R := -1;
  try
    Lib := LoadLibrary(PChar(ParamStr(1)));
    if Lib = 0 then
      RaiseLastOSError;
    Password := GetEnvironmentVariable('TEST_PASSWORD');
    StopAfter := StrToInt64Def(GetEnvironmentVariable('TEST_STOP'), -1);
    SetCrypt := P('PkSetCryptCallbackW');
    SetCrypt(OnCrypt, 1, 0);
    Params := Default (TPackDefaultParams);
    Params.Size := SizeOf(Params);
    System.AnsiStrings.StrPLCopy(Params.DefaultIniName, AnsiString(GetEnvironmentVariable('TEST_INI')), MAX_PATH - 1);
    Defaults := P('PackSetDefaultParams');
    Defaults(Params);
    SetData := P('SetProcessDataProcW');
    SetData(INVALID_HANDLE_VALUE, OnData);
    Text := ParamStr(2);
    if (Text = 'list') or (Text = 'test') or (Text = 'extract') then
      R := Reading(Text, ParamStr(3), ParamStr(4), ParamStr(5))
    else if Text = 'pack' then
    begin
      Pack := P('PackFilesW');
      if ParamStr(4) = '-' then
        R := Pack(PChar(ParamStr(3)), nil, PChar(ParamStr(5) + '\'), PChar(Lines(ParamStr(6))), StrToInt(ParamStr(7)))
      else
        R := Pack(PChar(ParamStr(3)), PChar(ParamStr(4)), PChar(ParamStr(5) + '\'), PChar(Lines(ParamStr(6))), StrToInt(ParamStr(7)));
      Writeln('percent ', Percent);
    end
    else if Text = 'delete' then
    begin
      Del := P('DeleteFilesW');
      R := Del(PChar(ParamStr(3)), PChar(Lines(ParamStr(4))));
    end
    else if Text = 'handles' then
    begin
      Handles := P('CanYouHandleThisFileW');
      R := Ord(Boolean(Handles(PChar(ParamStr(3)))));
    end
    else if Text = 'caps' then
    begin
      Caps := P('GetPackerCaps');
      R := Caps();
    end;
    FreeLibrary(Lib);
  except
    on E: Exception do
      Writeln('exception ', E.ClassName, ': ', E.Message);
  end;
  Writeln('result ', R);
end.
