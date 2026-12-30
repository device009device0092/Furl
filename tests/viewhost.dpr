/// Opens the window that looks for text (furlfind.wlx) like Total Commander, and uses it like people do: through its controls. For the tests in "run.py".
///
///   viewhost <plugin> <archive> <phrase> <mask or -> <flags> [width] [picture.bmp]
///
/// flags: c = match case, d = dark, s = stop at once, n = the next file (the same archive once more), x = close it in the middle, 2 = search twice.
program viewhost;

{$APPTYPE CONSOLE}

uses
  Winapi.Windows, Winapi.Messages, Winapi.CommCtrl, System.SysUtils;

type
  TLoad = function(Parent: HWND; Name: PWideChar; Flags: Integer): HWND; stdcall;
  TLoadNext = function(Parent, Window: HWND; Name: PWideChar; Flags: Integer): Integer; stdcall;
  TClose = procedure(Window: HWND); stdcall;

const
  PHRASE = 100;
  MATCH = 101;
  MASK = 102;
  GO = 103;
  LIST = 104;
  LINES = 105;
  STATUS = 106;

var
  Parent, Window: HWND;

function PrintWindow(Window: HWND; Screen: HDC; Flags: UINT): BOOL; stdcall; external user32;

procedure Say(const Text: string);
var
  Bytes: UTF8String;
  Done: DWORD;
begin
  Bytes := UTF8Encode(Text + #10);
  WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), Pointer(Bytes)^, Length(Bytes), Done, nil);
end;

procedure Pump(Milliseconds: Cardinal);
var
  M: TMsg;
  Until_: UInt64;
begin
  Until_ := GetTickCount64 + Milliseconds;
  repeat
    while PeekMessage(M, 0, 0, 0, PM_REMOVE) do
    begin
      TranslateMessage(M);
      DispatchMessage(M);
    end;
    Sleep(1);
  until GetTickCount64 >= Until_;
end;

function TextOf(Id: Integer): string;
var
  H: HWND;
begin
  H := GetDlgItem(Window, Id);
  SetLength(Result, SendMessage(H, WM_GETTEXTLENGTH, 0, 0));
  if Result = '' then // it has no memory to write to
    Exit;
  SetLength(Result, SendMessage(H, WM_GETTEXT, Length(Result) + 1, LPARAM(PChar(Result))));
end;

function Cell(Row, Column: Integer): string;
var
  Text: array [0 .. 1023] of Char;
begin
  Text[0] := #0;
  ListView_GetItemText(GetDlgItem(Window, LIST), Row, Column, Text, Length(Text));
  Result := Text;
end;

procedure Press;
begin
  SendMessage(GetDlgItem(Window, GO), BM_CLICK, 0, 0);
end;

/// The button says what goes on.
procedure WaitForEnd;
var
  Begun: UInt64;
begin
  Begun := GetTickCount64;
  while (TextOf(GO) = 'Stop') or (TextOf(GO) = 'Зупинити') do
  begin
    if GetTickCount64 - Begun > 60000 then
    begin
      Say('it does not end');
      Halt(1);
    end;
    Pump(5);
  end;
end;

procedure SavePicture(const Name: string);
var
  R: TRect;
  Screen, Memory: HDC;
  Info: TBitmapInfo;
  Head: TBitmapFileHeader;
  Bits: Pointer;
  Picture: HBITMAP;
  F: THandle;
  Done: DWORD;
begin
  GetWindowRect(Parent, R);
  Screen := GetDC(0);
  Memory := CreateCompatibleDC(Screen);
  Info := Default (TBitmapInfo);
  Info.bmiHeader.biSize := SizeOf(Info.bmiHeader);
  Info.bmiHeader.biWidth := R.Width;
  Info.bmiHeader.biHeight := R.Height;
  Info.bmiHeader.biPlanes := 1;
  Info.bmiHeader.biBitCount := 32;
  Picture := CreateDIBSection(Memory, Info, DIB_RGB_COLORS, Bits, 0, 0);
  SelectObject(Memory, Picture);
  PrintWindow(Parent, Memory, 2);
  GdiFlush;
  Head := Default (TBitmapFileHeader);
  Head.bfType := $4D42;
  Head.bfOffBits := SizeOf(Head) + SizeOf(Info.bmiHeader);
  Head.bfSize := Head.bfOffBits + DWORD(R.Width * R.Height * 4);
  F := CreateFile(PChar(Name), GENERIC_WRITE, 0, nil, CREATE_ALWAYS, 0, 0);
  WriteFile(F, Head, SizeOf(Head), Done, nil);
  WriteFile(F, Info.bmiHeader, SizeOf(Info.bmiHeader), Done, nil);
  WriteFile(F, Bits^, R.Width * R.Height * 4, Done, nil);
  CloseHandle(F);
end;

var
  Plugin: HMODULE;
  Load: TLoad;
  Next: TLoadNext;
  Close_: TClose;
  Flags, Mask_: string;
  I, Count, Width, Show: Integer;
  R: TRect;

begin
  ReportMemoryLeaksOnShutdown := False;
  Plugin := LoadLibrary(PChar(ParamStr(1)));
  if Plugin = 0 then
  begin
    Say('no plugin: ' + SysErrorMessage(GetLastError));
    Halt(1);
  end;
  Load := GetProcAddress(Plugin, 'ListLoadW');
  Next := GetProcAddress(Plugin, 'ListLoadNextW');
  Close_ := GetProcAddress(Plugin, 'ListCloseWindow');
  Flags := ParamStr(5);
  Width := StrToIntDef(ParamStr(6), 1000);
  Parent := CreateWindowEx(WS_EX_NOACTIVATE or WS_EX_TOOLWINDOW, 'STATIC', 'viewhost', WS_OVERLAPPEDWINDOW or WS_CLIPCHILDREN, 0, 0, Width, 640, 0, 0, HInstance, nil);
  if ParamStr(7) <> '' then
    ShowWindow(Parent, SW_SHOWNOACTIVATE);
  Show := 1;
  if Pos('d', Flags) <> 0 then
    Show := Show or 128 or 256;
  Window := Load(Parent, PChar(ParamStr(2)), Show);
  if Window = 0 then
  begin
    Say('no window');
    Halt(1);
  end;
  GetClientRect(Parent, R);
  MoveWindow(Window, 0, 0, R.Width, R.Height, True);
  Mask_ := ParamStr(4);
  if Mask_ = '-' then
    Mask_ := '';
  SendMessage(GetDlgItem(Window, PHRASE), WM_SETTEXT, 0, LPARAM(PChar(ParamStr(3))));
  SendMessage(GetDlgItem(Window, MASK), WM_SETTEXT, 0, LPARAM(PChar(Mask_)));
  if Pos('c', Flags) <> 0 then
    SendMessage(GetDlgItem(Window, MATCH), BM_SETCHECK, BST_CHECKED, 0);
  Press;
  if Pos('x', Flags) <> 0 then
  begin
    Pump(100);
    Close_(Window);
    FreeLibrary(Plugin);
    Say('closed');
    Halt(0);
  end;
  if Pos('s', Flags) <> 0 then
  begin
    Pump(150);
    if (TextOf(GO) = 'Stop') or (TextOf(GO) = 'Зупинити') then
      Press;
  end;
  if Pos('n', Flags) <> 0 then
  begin
    Pump(50);
    Say('next ' + IntToStr(Next(Parent, Window, PChar(ParamStr(2)), Show)));
    Say('rows ' + IntToStr(SendMessage(GetDlgItem(Window, LIST), LVM_GETITEMCOUNT, 0, 0)));
    Press;
  end;
  WaitForEnd;
  if Pos('2', Flags) <> 0 then
  begin
    Press;
    WaitForEnd;
  end;
  Pump(400); // the lines of the first file
  Count := SendMessage(GetDlgItem(Window, LIST), LVM_GETITEMCOUNT, 0, 0);
  for I := 0 to Count - 1 do
    Say('file'#9 + Cell(I, 2) + Cell(I, 0) + #9 + Cell(I, 1).Replace(#$A0, '') + #9 + Cell(I, 3).Replace(#$A0, ''));
  Say('status'#9 + TextOf(STATUS));
  Say('lines'#9 + TextOf(LINES).Replace(#13, #9).Replace(#10, ''));
  if ParamStr(7) <> '' then
    SavePicture(ParamStr(7));
  Close_(Window);
  FreeLibrary(Plugin);
  Say('closed');
end.
