/// The functions that Total Commander calls for its viewer (F3) and the quick view (Ctrl+Q). The window itself is in "Search.pas".
unit Lister;

interface

uses
  Winapi.Windows;

function ListLoadW(Parent: HWND; FileToLoad: PWideChar; ShowFlags: Integer): HWND; stdcall;
function ListLoad(Parent: HWND; FileToLoad: PAnsiChar; ShowFlags: Integer): HWND; stdcall;
function ListLoadNextW(Parent, Window: HWND; FileToLoad: PWideChar; ShowFlags: Integer): Integer; stdcall;
function ListLoadNext(Parent, Window: HWND; FileToLoad: PAnsiChar; ShowFlags: Integer): Integer; stdcall;
procedure ListCloseWindow(Window: HWND); stdcall;
procedure ListGetDetectString(DetectString: PAnsiChar; MaxLen: Integer); stdcall;
function ListSearchDialog(Window: HWND; FindNext: Integer): Integer; stdcall;
function ListSendCommand(Window: HWND; Command, Parameter: Integer): Integer; stdcall;

implementation

uses
  System.SysUtils, System.AnsiStrings, Search;

const
  LISTPLUGIN_OK = 0;
  LISTPLUGIN_ERROR = 1;
  LCP_DARKMODE = 128;
  LC_COPY = 1;

function ListLoadW(Parent: HWND; FileToLoad: PWideChar; ShowFlags: Integer): HWND; stdcall;
begin
  try
    Result := TSearchWindow.Make(Parent, FileToLoad, ShowFlags and LCP_DARKMODE <> 0);
  except
    Result := 0;
  end;
end;

function ListLoad(Parent: HWND; FileToLoad: PAnsiChar; ShowFlags: Integer): HWND; stdcall;
begin
  Result := ListLoadW(Parent, PWideChar(string(AnsiString(FileToLoad))), ShowFlags);
end;

function ListLoadNextW(Parent, Window: HWND; FileToLoad: PWideChar; ShowFlags: Integer): Integer; stdcall;
var
  W: TSearchWindow;
begin
  Result := LISTPLUGIN_ERROR;
  W := TSearchWindow.Of_(Window);
  // for other kinds of files Total Commander finds another viewer then
  if (W <> nil) and SameText(ExtractFileExt(FileToLoad), ExtractFileExt(W.Archive)) then
  begin
    W.Load(FileToLoad);
    Result := LISTPLUGIN_OK;
  end;
end;

function ListLoadNext(Parent, Window: HWND; FileToLoad: PAnsiChar; ShowFlags: Integer): Integer; stdcall;
begin
  Result := ListLoadNextW(Parent, Window, PWideChar(string(AnsiString(FileToLoad))), ShowFlags);
end;

procedure ListCloseWindow(Window: HWND); stdcall;
begin
  DestroyWindow(Window);
end;

procedure ListGetDetectString(DetectString: PAnsiChar; MaxLen: Integer); stdcall;
begin
  System.AnsiStrings.StrLCopy(DetectString, 'EXT="FURL"', MaxLen - 1);
end;

/// F7, and F3 or F5 for the next one.
function ListSearchDialog(Window: HWND; FindNext: Integer): Integer; stdcall;
var
  W: TSearchWindow;
begin
  W := TSearchWindow.Of_(Window);
  if W <> nil then
    if FindNext = 0 then
      W.FocusPhrase
    else
      W.NextFile;
  Result := LISTPLUGIN_OK;
end;

function ListSendCommand(Window: HWND; Command, Parameter: Integer): Integer; stdcall;
var
  W: TSearchWindow;
begin
  Result := LISTPLUGIN_ERROR;
  W := TSearchWindow.Of_(Window);
  if (W <> nil) and (Command = LC_COPY) then
  begin
    W.Copy;
    Result := LISTPLUGIN_OK;
  end;
end;

end.
