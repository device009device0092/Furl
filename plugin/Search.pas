/// The window that looks for text in an archive: a phrase, a mask for names, the files that were found, and the lines of the one that is chosen.
///
/// The engine works in a thread of its own (`TWorker`), which never waits for the window: it leaves what it has found under a lock and posts a message.
/// So closing the window can wait for the thread. The archive is opened with the first search, not before: in the quick view people pass by many.
unit Search;

interface

uses
  Winapi.Windows, Winapi.Messages, Winapi.CommCtrl, System.SysUtils, System.SyncObjs, Bridge;

type
  TRow = record
    Index: Cardinal;
    Name: string; // with its folders
    Size, Modified, Times: UInt64;
  end;

  TColumn = (cName, cTimes, cFolder, cSize, cDate);

  /// What somebody looks for.
  TQuery = record
    Phrase, Mask: string;
    Flags: Cardinal;
    Number: Integer; // to tell the answers to an earlier one from those to this one
  end;

  TWorker = class
  private type
    TWant = (wFind, wShow, wView);
  private
    FLock: TCriticalSection;
    FWake, FThread: THandle;
    FWindow: HWND;
    FBridge: TBridge;
    /// The archive that the bridge has open, and how it was then.
    FOpen: string;
    FStamp: TWin32FileAttributeData;
    // under the lock
    FWants: set of TWant;
    FQuit, FStop: Boolean;
    FArchive, FPassword: string;
    FQuery: TQuery;
    FShow, FView: Cardinal;
    FRows: TArray<TRow>;
    FCount: Integer;
    FLines: TArray<TFurlLine>;
    FDone, FTotal: UInt64;
    procedure Run;
    function Open(const Archive, Password: string; const OnProgress: TOnProgress): TOutcome;
    procedure Find;
    procedure Show;
    procedure View;
    procedure Tell(Msg: UINT; const Outcome: TOutcome; Number: Integer = 0);
  public
    constructor Create(Window: HWND);
    destructor Destroy; override;
    /// Ends what is going on and forgets what was found.
    procedure Load(const Archive: string);
    procedure StartFind(const Query: TQuery);
    procedure UsePassword(const Password: string);
    procedure StartShow(Index: Cardinal);
    procedure StartView(Index: Cardinal);
    procedure Stop;
    /// What was found since the last time.
    function TakeRows: TArray<TRow>;
    function TakeLines: TArray<TFurlLine>;
    function Percent: Integer;
  end;

  TSearchWindow = class
  private type
    TControl = (kPhrase, kCase, kMask, kGo, kList, kLines, kStatus);
  private
    FWindow, FParent: HWND;
    FControls: array [TControl] of HWND;
    FFont, FFixed: HFONT;
    FBack: HBRUSH;
    FDark: Boolean;
    FUnit: Integer; // the height of a line of text
    FSplit: Integer; // the part of the list, in thousandths
    FDragging: Boolean;
    FWorker: TWorker;
    FArchive: string;
    FRows: TArray<TRow>;
    FSort: TColumn;
    FDown, FSearching, FFilling: Boolean;
    FBegun, FTimes: UInt64;
    FQuery: TQuery;
    procedure MakeControls;
    procedure Arrange;
    function SplitAt(out Top, Bottom: Integer): Integer;
    procedure Go;
    procedure TakeRows;
    procedure Finished(const Outcome: TOutcome);
    procedure ShowLines(const Outcome: TOutcome);
    procedure SortRows;
    procedure Status(const Text: string);
    function Chosen: Integer;
    procedure Choose(Row: Integer);
    procedure ViewChosen;
    procedure GoToChosen;
    procedure Menu(X, Y: Integer);
    procedure CopyText(const Text: string);
    procedure FillCell(var Item: TLVItem);
    function Colour(Back: Boolean): COLORREF;
    function Handle(Msg: UINT; W: WPARAM; L: LPARAM): LRESULT;
    function Key(Control: TControl; Code: Word): Boolean;
  public
    destructor Destroy; override;
    class function Make(Parent: HWND; const Archive: string; Dark: Boolean): HWND;
    class function Of_(Window: HWND): TSearchWindow;
    procedure Load(const Archive: string);
    procedure FocusPhrase;
    procedure NextFile;
    procedure Copy;
    property Archive: string read FArchive;
  end;

implementation

uses
  Winapi.RichEdit, System.Generics.Collections, System.Generics.Defaults, Dialogs;

const
  CLASS_NAME = 'FurlSearch';
  WM_FINISHED = WM_APP + 1; // L: a POutcome, which the window frees
  WM_LINES = WM_APP + 2; // the same
  WM_VIEWED = WM_APP + 3; // the same
  TIMER = 1;
  CMD_VIEW = 1;
  CMD_GOTO = 2;
  CMD_COPY = 3;

  EM_SETTEXTEX = WM_USER + 97;

type
  POutcome = ^TOutcome;

  TSetTextEx = record
    Flags: DWORD;
    CodePage: UINT;
  end;

  TText = (tPhrase, tCase, tMask, tGo, tStop, tName, tTimes, tFolder, tSize, tDate, tReady, tSearching, tFound, tNothing, tCancelled,
    tLeftOut, tMore, tView, tGoTo, tCopy, tReading);

const
  TEXTS: array [Boolean, TText] of string = (
    ('Text to find', 'Match case', 'Files: *.txt *.md | old*', 'Find', 'Stop', 'Name', 'Hits', 'Folder', 'Size', 'Date',
     'Finds text in the files of the archive without extracting them.', 'Searching... %d %%, files found: %s',
     'Files: %s, hits: %s, %s s', 'Nothing was found (%s s)', 'Stopped. Files: %s, hits: %s', 'Some files could not be read:', '(there are more lines)',
     'View'#9'F3', 'Show in the archive'#9'Ctrl+Enter', 'Copy the path'#9'Ctrl+C', 'Reading...'),
    ('Текст для пошуку', 'Враховувати регістр', 'Файли: *.txt *.md | old*', 'Знайти', 'Зупинити', 'Назва', 'Збігів', 'Папка', 'Розмір', 'Дата',
     'Шукає текст у файлах архіву, не розпаковуючи їх на диск.', 'Пошук... %d %%, знайдено файлів: %s',
     'Файлів: %s, збігів: %s, %s с', 'Нічого не знайдено (%s с)', 'Зупинено. Файлів: %s, збігів: %s', 'Деякі файли не вдалося прочитати:', '(є ще рядки)',
     'Переглянути'#9'F3', 'Показати в архіві'#9'Ctrl+Enter', 'Копіювати шлях'#9'Ctrl+C', 'Читання...'));

var
  /// For the next window, as long as Total Commander runs.
  LastQuery: TQuery;
  Registered: Boolean;

function SetWindowTheme(Window: HWND; Name, Ids: PChar): HRESULT; stdcall; external 'uxtheme.dll';

function T(Text: TText): string;
begin
  Result := TEXTS[GetUserDefaultUILanguage and $3FF = LANG_UKRAINIAN, Text];
end;

/// 1234567 as "1 234 567"
function Grouped(X: UInt64): string;
var
  I: Integer;
begin
  Result := UIntToStr(X);
  I := Length(Result) - 2;
  while I > 1 do
  begin
    Insert(#$A0, Result, I);
    Dec(I, 3);
  end;
end;

function DateOf(Modified: UInt64): string;
var
  Time: TFileTime;
  Universal, Local: TSystemTime;
begin
  Time.dwLowDateTime := Cardinal(Modified);
  Time.dwHighDateTime := Cardinal(Modified shr 32);
  if (Modified = 0) or not FileTimeToSystemTime(Time, Universal) or not SystemTimeToTzSpecificLocalTime(nil, Universal, Local) then
    Exit('');
  Result := Format('%.4d-%.2d-%.2d %.2d:%.2d', [Local.wYear, Local.wMonth, Local.wDay, Local.wHour, Local.wMinute]);
end;

function StampOf(const Path: string): TWin32FileAttributeData;
begin
  if not GetFileAttributesEx(PChar(Path), GetFileExInfoStandard, @Result) then
    Result := Default (TWin32FileAttributeData);
end;

{ ---- files that somebody looks at: in a folder for temporary files, each in a folder of its own }

var
  /// Programs that show one, by its folder.
  Viewers: TDictionary<string, THandle>;
  ViewersLock: TCriticalSection;

function ViewFolder: string;
begin
  Result := IncludeTrailingPathDelimiter(GetEnvironmentVariable('TEMP')) + 'furl-find\';
end;

/// Takes away what nobody looks at any more. What another Total Commander has left behind goes after a day.
procedure ClearViews;
var
  Found: TSearchRec;
  Folder: string;
  Viewer: THandle;
  Old: Boolean;

  procedure Clear(const Folder: string);
  var
    F: TSearchRec;
  begin
    if FindFirst(Folder + '\*', faAnyFile, F) = 0 then
    begin
      repeat
        if F.Attr and faDirectory = 0 then
        begin
          SetFileAttributes(PChar(Folder + '\' + F.Name), FILE_ATTRIBUTE_NORMAL);
          Winapi.Windows.DeleteFile(PChar(Folder + '\' + F.Name));
        end;
      until FindNext(F) <> 0;
      System.SysUtils.FindClose(F);
    end;
    RemoveDirectory(PChar(Folder));
  end;

begin
  ViewersLock.Enter;
  try
    if FindFirst(ViewFolder + '*', faDirectory, Found) = 0 then
    begin
      repeat
        if (Found.Attr and faDirectory = 0) or (Found.Name = '.') or (Found.Name = '..') then
          Continue;
        Folder := ViewFolder + Found.Name;
        if Viewers.TryGetValue(Folder, Viewer) then
        begin
          if WaitForSingleObject(Viewer, 0) = WAIT_TIMEOUT then
            Continue;
          CloseHandle(Viewer);
          Viewers.Remove(Folder);
          Old := True;
        end
        else
          Old := Found.TimeStamp < Now - 1;
        if Old then
          Clear(Folder);
      until FindNext(Found) <> 0;
      System.SysUtils.FindClose(Found);
    end;
    RemoveDirectory(PChar(ExcludeTrailingPathDelimiter(ViewFolder)));
  finally
    ViewersLock.Leave;
  end;
end;

/// The last part of a name in an archive, as the disk takes it.
function PlainName(const Path: string): string;
var
  I: Integer;
begin
  Result := Path.Substring(Path.LastIndexOf('\') + 1);
  for I := 1 to Length(Result) do
    if (Result[I] < ' ') or CharInSet(Result[I], ['<', '>', ':', '"', '/', '|', '?', '*']) then
      Result[I] := '_';
  Result := Result.TrimRight([' ', '.']);
  if Result = '' then
    Result := '_';
end;

{ TWorker }

function WorkerProc(Worker: Pointer): Integer;
begin
  TWorker(Worker).Run;
  Result := 0;
end;

constructor TWorker.Create(Window: HWND);
var
  Id: DWORD;
begin
  FWindow := Window;
  FLock := TCriticalSection.Create;
  FWake := CreateEvent(nil, False, False, nil);
  FThread := BeginThread(nil, 0, @WorkerProc, Self, 0, Id);
end;

destructor TWorker.Destroy;
begin
  if FThread <> 0 then
  begin
    FLock.Enter;
    FQuit := True;
    FStop := True;
    FLock.Leave;
    SetEvent(FWake);
    WaitForSingleObject(FThread, INFINITE);
    CloseHandle(FThread);
  end;
  FBridge.Free;
  if FWake <> 0 then
    CloseHandle(FWake);
  FLock.Free;
  inherited;
end;

procedure TWorker.Tell(Msg: UINT; const Outcome: TOutcome; Number: Integer);
var
  P: POutcome;
begin
  New(P);
  P^ := Outcome;
  if not PostMessage(FWindow, Msg, Number, LPARAM(P)) then
    Dispose(P);
end;

procedure TWorker.Run;
var
  Want: TWant;
  Any: Boolean;
  Bad: TOutcome;
const
  ANSWERS: array [TWant] of UINT = (WM_FINISHED, WM_LINES, WM_VIEWED);
begin
  repeat
    WaitForSingleObject(FWake, INFINITE);
    repeat
      FLock.Enter;
      try
        if FQuit then
          Exit;
        Any := False;
        for Want := Low(TWant) to High(TWant) do
          if Want in FWants then
          begin
            Exclude(FWants, Want);
            Any := True;
            FStop := False;
            Break;
          end;
      finally
        FLock.Leave;
      end;
      if not Any then
        Break;
      try
        case Want of
          wFind: Find;
          wShow: Show;
          wView: View;
        end;
      except
        on E: Exception do
        begin
          // whatever the bridge has said, nobody knows any more where it is
          FreeAndNil(FBridge);
          FOpen := '';
          Bad.Code := FURL_NO_BRIDGE;
          Bad.Text := E.Message;
          Tell(ANSWERS[Want], Bad, FQuery.Number);
        end;
      end;
    until False;
  until False;
end;

/// The archive may be another one since the last search.
function TWorker.Open(const Archive, Password: string; const OnProgress: TOnProgress): TOutcome;
var
  Stamp: TWin32FileAttributeData;
begin
  Stamp := StampOf(Archive);
  if (FBridge <> nil) and (FOpen = Archive) and CompareMem(@Stamp, @FStamp, SizeOf(Stamp)) then
  begin
    Result := Default (TOutcome);
    Exit;
  end;
  FOpen := '';
  FBridge.Free;
  FBridge := nil;
  FBridge := TBridge.Create;
  Result := FBridge.Open(Archive, Password, OnProgress);
  if Result.Ok then
  begin
    FOpen := Archive;
    FStamp := Stamp;
  end
  else
    FreeAndNil(FBridge);
end;

procedure TWorker.Find;
var
  Archive, Password: string;
  Query: TQuery;
  Result: TOutcome;
  Goes: TOnProgress;
begin
  FLock.Enter;
  Archive := FArchive;
  Password := FPassword;
  Query := FQuery;
  FCount := 0;
  FDone := 0;
  FTotal := 0;
  FLock.Leave;
  Goes := function(Done, Total: UInt64; const Name: string): Boolean
    begin
      FLock.Enter;
      if Total <> 0 then
      begin
        FDone := Done;
        FTotal := Total;
      end;
      Result := not FStop;
      FLock.Leave;
    end;
  Result := Open(Archive, Password, Goes);
  if Result.Ok then
    Result := FBridge.Find(Query.Phrase, Query.Flags, Query.Mask,
      procedure(Index: Cardinal; Times: UInt64)
      var
        R: TRow;
      begin
        if Index >= Cardinal(FBridge.Count) then
          Exit;
        R.Index := Index;
        R.Name := FBridge.Entries[Index].Name;
        R.Size := FBridge.Entries[Index].Size;
        R.Modified := FBridge.Entries[Index].Modified;
        R.Times := Times;
        FLock.Enter;
        if not FStop then // else somebody has begun another search, or has gone
        begin
          if FCount = Length(FRows) then
            SetLength(FRows, FCount * 2 + 64);
          FRows[FCount] := R;
          Inc(FCount);
        end;
        FLock.Leave;
      end, Goes);
  Tell(WM_FINISHED, Result, Query.Number);
end;

procedure TWorker.Show;
var
  Index: Cardinal;
  Query: TQuery;
  Lines: TArray<TFurlLine>;
  Result: TOutcome;
begin
  FLock.Enter;
  Index := FShow;
  Query := FQuery;
  FLock.Leave;
  if FBridge = nil then
    Exit;
  Result := FBridge.Show(Index, Query.Phrase, Query.Flags, Lines);
  FLock.Enter;
  FLines := Lines;
  FLock.Leave;
  Tell(WM_LINES, Result, Query.Number);
end;

/// Opens the file in the viewer of Total Commander. That only shows it, whatever it is.
procedure TWorker.View;
var
  Index: Cardinal;
  Folder, Path, Command, Host: string;
  Result: TOutcome;
  Startup: TStartupInfo;
  Process: TProcessInformation;
  N: Integer;
begin
  FLock.Enter;
  Index := FView;
  FLock.Leave;
  if (FBridge = nil) or (Index >= Cardinal(FBridge.Count)) then
    Exit;
  N := 0;
  repeat
    Inc(N);
    Folder := Format('%s%d-%d', [ViewFolder, GetCurrentProcessId, N]);
  until not DirectoryExists(Folder);
  ForceDirectories(Folder);
  Path := Folder + '\' + PlainName(FBridge.Entries[Index].Name);
  Result := FBridge.Extract(Index, Path,
    function(Done, Total: UInt64; const Name: string): Boolean
    begin
      FLock.Enter;
      Result := not FStop;
      FLock.Leave;
    end);
  if Result.Ok then
  begin
    SetLength(Host, 32768);
    SetLength(Host, GetModuleFileName(0, PChar(Host), Length(Host)));
    Command := Format('"%s" /S=L "%s"', [Host, Path]);
    UniqueString(Command);
    Startup := Default (TStartupInfo);
    Startup.cb := SizeOf(Startup);
    if CreateProcess(PChar(Host), PChar(Command), nil, nil, False, 0, nil, nil, Startup, Process) then
    begin
      CloseHandle(Process.hThread);
      ViewersLock.Enter;
      Viewers.AddOrSetValue(Folder, Process.hProcess);
      ViewersLock.Leave;
    end
    else
    begin
      Result.Code := FURL_IO;
      Result.Text := SysErrorMessage(GetLastError);
    end;
  end;
  if not Result.Ok then
  begin
    Winapi.Windows.DeleteFile(PChar(Path));
    RemoveDirectory(PChar(Folder));
  end;
  Tell(WM_VIEWED, Result);
end;

procedure TWorker.Load(const Archive: string);
begin
  FLock.Enter;
  FWants := [];
  FStop := True;
  FArchive := Archive;
  FPassword := '';
  FCount := 0;
  FLock.Leave;
end;

procedure TWorker.StartFind(const Query: TQuery);
begin
  FLock.Enter;
  FQuery := Query;
  FWants := [wFind];
  FStop := True; // whatever goes on now
  FCount := 0;
  FLock.Leave;
  SetEvent(FWake);
end;

procedure TWorker.UsePassword(const Password: string);
begin
  FLock.Enter;
  FPassword := Password;
  FLock.Leave;
end;

procedure TWorker.StartShow(Index: Cardinal);
begin
  FLock.Enter;
  FShow := Index;
  Include(FWants, wShow);
  FLock.Leave;
  SetEvent(FWake);
end;

procedure TWorker.StartView(Index: Cardinal);
begin
  FLock.Enter;
  FView := Index;
  Include(FWants, wView);
  FLock.Leave;
  SetEvent(FWake);
end;

procedure TWorker.Stop;
begin
  FLock.Enter;
  FStop := True;
  FLock.Leave;
end;

function TWorker.TakeRows: TArray<TRow>;
begin
  FLock.Enter;
  Result := System.Copy(FRows, 0, FCount);
  FCount := 0;
  FLock.Leave;
end;

function TWorker.TakeLines: TArray<TFurlLine>;
begin
  FLock.Enter;
  Result := FLines;
  FLines := nil;
  FLock.Leave;
end;

function TWorker.Percent: Integer;
begin
  FLock.Enter;
  if FTotal = 0 then
    Result := 0
  else
    Result := FDone * 100 div FTotal;
  FLock.Leave;
end;

{ TSearchWindow }

function WindowProc(Window: HWND; Msg: UINT; W: WPARAM; L: LPARAM): LRESULT; stdcall;
var
  Self: TSearchWindow;
begin
  Self := TSearchWindow(GetWindowLongPtr(Window, GWLP_USERDATA));
  if Self = nil then
    Exit(DefWindowProc(Window, Msg, W, L));
  try
    if Msg = WM_NCDESTROY then
    begin
      SetWindowLongPtr(Window, GWLP_USERDATA, 0);
      Self.Free;
      Exit(DefWindowProc(Window, Msg, W, L));
    end;
    Result := Self.Handle(Msg, W, L);
  except
    Result := 0; // Total Commander knows nothing of our exceptions
  end;
end;

/// Keys that mean something here, and those that Total Commander wants. Id: which control.
function ControlProc(Window: HWND; Msg: UINT; W: WPARAM; L: LPARAM; Id: UINT_PTR; Data: DWORD_PTR): LRESULT; stdcall;
var
  Self: TSearchWindow;
  Draw: PNMCustomDraw;
begin
  Self := TSearchWindow(Data);
  case Msg of
    WM_KEYDOWN:
      if Self.Key(TSearchWindow.TControl(Id), W) then
        Exit(0);
    WM_CHAR:
      if (W = VK_RETURN) or (W = VK_ESCAPE) or (W = VK_TAB) or (W = 10) then
        Exit(0); // it would only beep
    WM_GETDLGCODE:
      Exit(DefSubclassProc(Window, Msg, W, L) or DLGC_WANTALLKEYS);
    WM_NOTIFY:
      // the names of the columns stay black in the dark otherwise
      if Self.FDark and (PNMHdr(L).code = NM_CUSTOMDRAW) then
      begin
        Draw := PNMCustomDraw(L);
        if Draw.dwDrawStage = CDDS_PREPAINT then
          Exit(CDRF_NOTIFYITEMDRAW);
        if Draw.dwDrawStage = CDDS_ITEMPREPAINT then
          SetTextColor(Draw.hdc, Self.Colour(False));
      end;
    WM_NCDESTROY:
      RemoveWindowSubclass(Window, @ControlProc, Id);
  end;
  Result := DefSubclassProc(Window, Msg, W, L);
end;

class function TSearchWindow.Of_(Window: HWND): TSearchWindow;
var
  Name: array [0 .. 63] of Char;
begin
  Result := nil;
  if (GetClassName(Window, Name, Length(Name)) <> 0) and (string(Name) = CLASS_NAME) then
    Result := TSearchWindow(GetWindowLongPtr(Window, GWLP_USERDATA));
end;

class function TSearchWindow.Make(Parent: HWND; const Archive: string; Dark: Boolean): HWND;
var
  Window: TSearchWindow;
  C: TWndClass;
  R: TRect;
  Common: TInitCommonControlsEx;
begin
  if not Registered then
  begin
    Common.dwSize := SizeOf(Common);
    Common.dwICC := ICC_LISTVIEW_CLASSES or ICC_STANDARD_CLASSES;
    InitCommonControlsEx(Common);
    LoadLibraryEx('msftedit.dll', 0, $800 { LOAD_LIBRARY_SEARCH_SYSTEM32 } );
    C := Default (TWndClass);
    C.lpfnWndProc := @WindowProc;
    C.hInstance := HInstance;
    C.hCursor := LoadCursor(0, IDC_ARROW);
    C.lpszClassName := CLASS_NAME;
    Registered := RegisterClass(C) <> 0;
  end;
  ClearViews;
  GetClientRect(Parent, R);
  Result := CreateWindowEx(WS_EX_CONTROLPARENT, CLASS_NAME, 'Furl', WS_CHILD or WS_CLIPCHILDREN, 0, 0, R.Width, R.Height, Parent, 0,
    HInstance, nil);
  if Result = 0 then
    Exit;
  Window := TSearchWindow.Create;
  Window.FWindow := Result;
  Window.FParent := Parent;
  Window.FDark := Dark;
  Window.FSplit := 550;
  Window.FSort := cFolder;
  SetWindowLongPtr(Result, GWLP_USERDATA, LONG_PTR(Window));
  try
    Window.MakeControls;
    Window.FWorker := TWorker.Create(Result);
    Window.Load(Archive);
  except
    DestroyWindow(Result);
    raise;
  end;
  Window.Arrange;
  ShowWindow(Result, SW_SHOWNA);
end;

destructor TSearchWindow.Destroy;
begin
  FWorker.Free;
  if FFont <> 0 then
    DeleteObject(FFont);
  if FFixed <> 0 then
    DeleteObject(FFixed);
  if FBack <> 0 then
    DeleteObject(FBack);
  ClearViews;
  inherited;
end;

function TSearchWindow.Colour(Back: Boolean): COLORREF;
begin
  if FDark then
    if Back then
      Result := RGB(32, 32, 32)
    else
      Result := RGB(230, 230, 230)
  else if Back then
    Result := GetSysColor(COLOR_WINDOW)
  else
    Result := GetSysColor(COLOR_WINDOWTEXT);
end;

procedure TSearchWindow.MakeControls;
const
  CLASSES: array [TControl] of PChar = ('EDIT', 'BUTTON', 'EDIT', 'BUTTON', WC_LISTVIEW, 'RICHEDIT50W', 'STATIC');
  STYLES: array [TControl] of DWORD = (ES_AUTOHSCROLL, BS_AUTOCHECKBOX, ES_AUTOHSCROLL, BS_PUSHBUTTON,
    LVS_REPORT or LVS_OWNERDATA or LVS_SINGLESEL or LVS_SHOWSELALWAYS or WS_VSCROLL, ES_MULTILINE or ES_READONLY or ES_NOHIDESEL or WS_VSCROLL or WS_HSCROLL or
    ES_AUTOHSCROLL, SS_NOPREFIX or SS_ENDELLIPSIS);
  EDGES: array [TControl] of DWORD = (WS_EX_CLIENTEDGE, 0, WS_EX_CLIENTEDGE, 0, 0, 0, 0);
  THEMES: array [TControl] of PChar = ('DarkMode_CFD', 'DarkMode_Explorer', 'DarkMode_CFD', 'DarkMode_Explorer', 'DarkMode_Explorer',
    'DarkMode_Explorer', nil);
  WIDTHS: array [TColumn] of Integer = (15, 5, 24, 7, 9);
  NAMES: array [TColumn] of TText = (tName, tTimes, tFolder, tSize, tDate);
var
  Metrics: TNonClientMetrics;
  Font: TLogFont;
  Screen: HDC;
  Old: HGDIOBJ;
  Size: TTextMetric;
  K: TControl;
  C: TColumn;
  Column: TLVColumn;
begin
  Metrics := Default (TNonClientMetrics);
  Metrics.cbSize := SizeOf(Metrics);
  SystemParametersInfo(SPI_GETNONCLIENTMETRICS, SizeOf(Metrics), @Metrics, 0);
  FFont := CreateFontIndirect(Metrics.lfMessageFont);
  Font := Metrics.lfMessageFont;
  StrCopy(Font.lfFaceName, 'Consolas');
  FFixed := CreateFontIndirect(Font);
  FBack := CreateSolidBrush(Colour(True));
  Screen := GetDC(FWindow);
  Old := SelectObject(Screen, FFont);
  GetTextMetrics(Screen, Size);
  SelectObject(Screen, Old);
  ReleaseDC(FWindow, Screen);
  FUnit := Size.tmHeight;

  for K := Low(TControl) to High(TControl) do
  begin
    FControls[K] := CreateWindowEx(EDGES[K], CLASSES[K], nil, WS_CHILD or WS_VISIBLE or WS_TABSTOP or STYLES[K], 0, 0, 0, 0, FWindow, HMENU(Ord(K) + 100),
      HInstance, nil);
    SendMessage(FControls[K], WM_SETFONT, WPARAM(FFont), 0);
    if FDark and (THEMES[K] <> nil) then
      SetWindowTheme(FControls[K], THEMES[K], nil);
    SetWindowSubclass(FControls[K], @ControlProc, Ord(K), DWORD_PTR(Self));
  end;
  // with a theme its text is black, whatever the window says
  if FDark then
    SetWindowTheme(FControls[kCase], '', '');
  SendMessage(FControls[kPhrase], EM_SETCUEBANNER, 1, LPARAM(PChar(T(tPhrase))));
  SendMessage(FControls[kMask], EM_SETCUEBANNER, 1, LPARAM(PChar(T(tMask))));
  SendMessage(FControls[kPhrase], EM_LIMITTEXT, 1000, 0);
  SetWindowText(FControls[kCase], PChar(T(tCase)));
  SetWindowText(FControls[kGo], PChar(T(tGo)));
  SetWindowText(FControls[kPhrase], PChar(LastQuery.Phrase));
  SetWindowText(FControls[kMask], PChar(LastQuery.Mask));
  if LastQuery.Flags and FIND_MATCH_CASE <> 0 then
    SendMessage(FControls[kCase], BM_SETCHECK, BST_CHECKED, 0);

  ListView_SetExtendedListViewStyle(FControls[kList], LVS_EX_FULLROWSELECT or LVS_EX_DOUBLEBUFFER or LVS_EX_LABELTIP);
  ListView_SetBkColor(FControls[kList], Colour(True));
  ListView_SetTextBkColor(FControls[kList], Colour(True));
  ListView_SetTextColor(FControls[kList], Colour(False));
  if FDark then
    SetWindowTheme(ListView_GetHeader(FControls[kList]), 'DarkMode_ItemsView', nil);
  for C := Low(TColumn) to High(TColumn) do
  begin
    Column := Default (TLVColumn);
    Column.mask := LVCF_TEXT or LVCF_WIDTH or LVCF_FMT;
    Column.pszText := PChar(T(NAMES[C]));
    Column.cx := WIDTHS[C] * FUnit;
    if C in [cTimes, cSize] then
      Column.fmt := LVCFMT_RIGHT;
    ListView_InsertColumn(FControls[kList], Ord(C), Column);
  end;
  SendMessage(FControls[kLines], EM_SETBKGNDCOLOR, 0, Colour(True));
  SendMessage(FControls[kLines], EM_EXLIMITTEXT, 0, 64 shl 20);
end;

/// Where the list ends and the lines begin, between these two.
function TSearchWindow.SplitAt(out Top, Bottom: Integer): Integer;
var
  R: TRect;
begin
  GetClientRect(FWindow, R);
  Top := FUnit * 9 div 4;
  // a narrow quick view: the mask and the button go below the phrase
  if R.Width < FUnit * 45 then
    Top := Top + FUnit * 7 div 4;
  Bottom := R.Height - FUnit * 5 div 4;
  if Bottom < Top then
    Bottom := Top;
  Result := Top + (Bottom - Top) * FSplit div 1000;
end;

procedure TSearchWindow.Arrange;
var
  R: TRect;
  Top, Bottom, Split, Gap, High_, X, Y, CaseWidth, GoWidth, MaskWidth: Integer;
  C: TColumn;

  procedure Put(K: TControl; X, Y, W, H: Integer);
  begin
    if W < 0 then
      W := 0;
    if H < 0 then
      H := 0;
    MoveWindow(FControls[K], X, Y, W, H, True);
  end;

begin
  GetClientRect(FWindow, R);
  Split := SplitAt(Top, Bottom);
  Gap := FUnit div 3;
  High_ := FUnit * 3 div 2;
  CaseWidth := FUnit * 10;
  GoWidth := FUnit * 6;
  Y := Gap;
  if R.Width < FUnit * 45 then
  begin
    Put(kPhrase, Gap, Y, R.Width - GoWidth - 3 * Gap, High_);
    Put(kGo, R.Width - GoWidth - Gap, Y, GoWidth, High_);
    Inc(Y, FUnit * 7 div 4);
    MaskWidth := R.Width - CaseWidth - 3 * Gap;
    Put(kMask, Gap, Y, MaskWidth, High_);
    Put(kCase, MaskWidth + 2 * Gap, Y, CaseWidth, High_);
  end
  else
  begin
    MaskWidth := FUnit * 13;
    X := R.Width - GoWidth - Gap;
    Put(kGo, X, Y, GoWidth, High_);
    Dec(X, CaseWidth + Gap);
    Put(kCase, X, Y, CaseWidth, High_);
    Dec(X, MaskWidth + Gap);
    Put(kMask, X, Y, MaskWidth, High_);
    Put(kPhrase, Gap, Y, X - 2 * Gap, High_);
  end;
  Put(kList, 0, Top, R.Width, Split - Top);
  // the folder gets the room that is left
  GetClientRect(FControls[kList], R);
  X := R.Width;
  if GetWindowLong(FControls[kList], GWL_STYLE) and WS_VSCROLL = 0 then
    Dec(X, GetSystemMetrics(SM_CXVSCROLL)); // there is none as long as the list is short
  for C := Low(TColumn) to High(TColumn) do
    if C <> cFolder then
      Dec(X, ListView_GetColumnWidth(FControls[kList], Ord(C)));
  if (X > FUnit * 12) and (R.Height > 0) then
    ListView_SetColumnWidth(FControls[kList], Ord(cFolder), X);
  GetClientRect(FWindow, R);
  Put(kLines, 0, Split + Gap, R.Width, Bottom - Split - Gap);
  Put(kStatus, Gap, Bottom + FUnit div 8, R.Width - 2 * Gap, FUnit);
end;

procedure TSearchWindow.Load(const Archive: string);
begin
  FArchive := Archive;
  Inc(FQuery.Number);
  FWorker.Load(Archive);
  FSearching := False;
  KillTimer(FWindow, TIMER);
  SetWindowText(FControls[kGo], PChar(T(tGo)));
  FRows := nil;
  ListView_SetItemCount(FControls[kList], 0);
  SetWindowText(FControls[kLines], '');
  Status(T(tReady));
end;

procedure TSearchWindow.Status(const Text: string);
begin
  SetWindowText(FControls[kStatus], PChar(Text));
end;

function TextOf(Window: HWND): string;
begin
  SetLength(Result, GetWindowTextLength(Window));
  if Result <> '' then // an empty string has no memory to write to
    SetLength(Result, GetWindowText(Window, PChar(Result), Length(Result) + 1));
end;

procedure TSearchWindow.Go;
begin
  if FSearching then
  begin
    FWorker.Stop;
    Exit;
  end;
  FQuery.Phrase := TextOf(FControls[kPhrase]);
  FQuery.Mask := TextOf(FControls[kMask]);
  FQuery.Flags := 0;
  if SendMessage(FControls[kCase], BM_GETCHECK, 0, 0) = BST_CHECKED then
    FQuery.Flags := FIND_MATCH_CASE;
  if FQuery.Phrase = '' then
  begin
    SetFocus(FControls[kPhrase]);
    Exit;
  end;
  LastQuery := FQuery;
  Inc(FQuery.Number);
  FRows := nil;
  FTimes := 0;
  ListView_SetItemCount(FControls[kList], 0);
  SetWindowText(FControls[kLines], '');
  SetWindowText(FControls[kGo], PChar(T(tStop)));
  FSearching := True;
  FBegun := GetTickCount64;
  Status(Format(T(tSearching), [0, '0']));
  FWorker.StartFind(FQuery);
  SetTimer(FWindow, TIMER, 150, nil);
end;

procedure TSearchWindow.TakeRows;
var
  New: TArray<TRow>;
  R: TRow;
begin
  New := FWorker.TakeRows;
  if New = nil then
    Exit;
  for R in New do
    Inc(FTimes, R.Times);
  FRows := FRows + New;
  ListView_SetItemCountEx(FControls[kList], Length(FRows), LVSICF_NOINVALIDATEALL or LVSICF_NOSCROLL);
end;

procedure TSearchWindow.Finished(const Outcome: TOutcome);
var
  Password, Seconds: string;
  Save: Boolean;
begin
  // the answer to a search that nobody waits for any more
  if not FSearching then
    Exit;
  if Outcome.Code in [FURL_NEEDS_PASSWORD, FURL_WRONG_PASSWORD] then
  begin
    KillTimer(FWindow, TIMER);
    if AskPassword(FArchive, Outcome.Code = FURL_WRONG_PASSWORD, False, False, Password, Save) then
    begin
      FWorker.UsePassword(Password);
      FBegun := GetTickCount64;
      FWorker.StartFind(FQuery);
      SetTimer(FWindow, TIMER, 150, nil);
      Exit;
    end;
  end;
  KillTimer(FWindow, TIMER);
  FSearching := False;
  SetWindowText(FControls[kGo], PChar(T(tGo)));
  TakeRows;
  SortRows;
  Seconds := FormatFloat('0.0', (GetTickCount64 - FBegun) / 1000);
  case Outcome.Code of
    FURL_OK, FURL_LEFT_OUT:
      begin
        if FRows = nil then
          Status(Format(T(tNothing), [Seconds]))
        else
          Status(Format(T(tFound), [Grouped(Length(FRows)), Grouped(FTimes), Seconds]));
        if Outcome.Code = FURL_LEFT_OUT then
          Dialogs.Tell(T(tLeftOut) + sLineBreak + Outcome.Text);
      end;
    FURL_CANCELLED: Status(Format(T(tCancelled), [Grouped(Length(FRows)), Grouped(FTimes)]));
    FURL_NEEDS_PASSWORD, FURL_WRONG_PASSWORD: Status(T(tReady));
    FURL_NO_BRIDGE:
      begin
        Status('furl-bridge.exe: ' + Outcome.Text);
        Dialogs.Tell(Trim(Say(wNoBridge) + sLineBreak + sLineBreak + Outcome.Text));
      end;
  else
    Status(Outcome.Text);
  end;
  if (FRows <> nil) and (Chosen < 0) then
    Choose(0);
end;

procedure TSearchWindow.SortRows;
var
  Row, I: Integer;
  Index: Cardinal;
begin
  Row := Chosen;
  Index := 0;
  if Row >= 0 then
    Index := FRows[Row].Index;
  TArray.Sort<TRow>(FRows, TComparer<TRow>.Construct(
    function(const A, B: TRow): Integer

      function Of_(X, Y: UInt64): Integer;
      begin
        Result := Ord(X > Y) - Ord(X < Y);
      end;

    begin
      case FSort of
        cName: Result := CompareText(ExtractFileName(A.Name), ExtractFileName(B.Name));
        cTimes: Result := Of_(A.Times, B.Times);
        cSize: Result := Of_(A.Size, B.Size);
        cDate: Result := Of_(A.Modified, B.Modified);
      else
        Result := 0;
      end;
      if FDown then
        Result := -Result;
      if Result = 0 then
        Result := Of_(A.Index, B.Index); // that is the order of paths
      if FDown and (FSort = cFolder) then
        Result := -Result;
    end));
  if Row >= 0 then
    for I := 0 to High(FRows) do
      if FRows[I].Index = Index then
      begin
        FFilling := True; // it is the same file, only in another place
        Choose(I);
        FFilling := False;
        Break;
      end;
  InvalidateRect(FControls[kList], nil, False);
end;

function TSearchWindow.Chosen: Integer;
begin
  Result := ListView_GetNextItem(FControls[kList], -1, LVNI_SELECTED);
  if Result > High(FRows) then
    Result := -1;
end;

procedure TSearchWindow.Choose(Row: Integer);
begin
  if (Row < 0) or (Row > High(FRows)) then
    Exit;
  ListView_SetItemState(FControls[kList], Row, LVIS_SELECTED or LVIS_FOCUSED, LVIS_SELECTED or LVIS_FOCUSED);
  ListView_EnsureVisible(FControls[kList], Row, False);
end;

procedure TSearchWindow.NextFile;
begin
  Choose(Chosen + 1);
end;

procedure TSearchWindow.FocusPhrase;
begin
  SetFocus(FControls[kPhrase]);
  SendMessage(FControls[kPhrase], EM_SETSEL, 0, -1);
end;

/// The lines go in as RTF, which is much quicker than to colour them one by one.
procedure TSearchWindow.ShowLines(const Outcome: TOutcome);
var
  Rtf: TStringBuilder;
  Line: TFurlLine;
  Mark: TPoint;
  At, Width: Integer;
  Lines: TArray<TFurlLine>;
  How: TSetTextEx;
  Bytes: AnsiString;

  procedure Add(const Text: string);
  var
    C: Char;
  begin
    for C in Text do
      case C of
        '\', '{', '}': Rtf.Append('\').Append(C);
        ' ' .. '[', ']' .. 'z', '|', '~': Rtf.Append(C);
      else
        Rtf.Append('\u').Append(Integer(SmallInt(Ord(C)))).Append(' ');
      end;
  end;

  function InRtf(C: COLORREF): string;
  begin
    Result := Format('\red%d\green%d\blue%d;', [GetRValue(C), GetGValue(C), GetBValue(C)]);
  end;

begin
  Lines := FWorker.TakeLines;
  if FSearching or (Chosen < 0) then
    Exit;
  if not Outcome.Ok then
  begin
    SetWindowText(FControls[kLines], PChar(Outcome.Text));
    Exit;
  end;
  Width := 1;
  if Lines <> nil then
    Width := Length(UIntToStr(Lines[High(Lines)].Number));
  Rtf := TStringBuilder.Create;
  try
    Rtf.Append('{\rtf1\ansi\uc0\deff0{\fonttbl{\f0\fmodern Consolas;}}{\colortbl;');
    Rtf.Append(InRtf(Colour(False))).Append(InRtf(RGB(128, 128, 128))).Append(InRtf(RGB(255, 214, 80))).Append(InRtf(0));
    Rtf.Append('}\f0\fs19 ');
    for Line in Lines do
    begin
      Rtf.Append('\cf2 ');
      Add(UIntToStr(Line.Number).PadLeft(Width) + '  ');
      Rtf.Append('\cf1 ');
      // without the spaces in front
      At := Length(Line.Text) - Length(Line.Text.TrimLeft);
      if (Line.Marks <> nil) and (At > Line.Marks[0].X) then
        At := Line.Marks[0].X;
      for Mark in Line.Marks do
      begin
        Add(Line.Text.Substring(At, Mark.X - At));
        Rtf.Append('\cf4\highlight3 ');
        Add(Line.Text.Substring(Mark.X, Mark.Y));
        Rtf.Append('\cf1\highlight0 ');
        At := Mark.X + Mark.Y;
      end;
      Add(Line.Text.Substring(At));
      Rtf.Append('\par ');
    end;
    if Outcome.Text <> '' then
    begin
      Rtf.Append('\cf2 ');
      Add(T(tMore));
    end;
    Rtf.Append('}');
    Bytes := AnsiString(Rtf.ToString); // all of it is ASCII
  finally
    Rtf.Free;
  end;
  How.Flags := 0; // instead of all that was there
  How.CodePage := CP_ACP;
  SendMessage(FControls[kLines], EM_SETTEXTEX, WPARAM(@How), LPARAM(PAnsiChar(Bytes)));
  SendMessage(FControls[kLines], EM_SETSEL, 0, 0);
end;

procedure TSearchWindow.ViewChosen;
var
  Row: Integer;
begin
  Row := Chosen;
  if (Row >= 0) and not FSearching then
    FWorker.StartView(FRows[Row].Index);
end;

/// Total Commander goes into the archive, to that file. It may close this window while it does: nothing here may be touched afterwards.
procedure TSearchWindow.GoToChosen;
var
  Main: HWND;
  Process: DWORD;
  Data: TCopyDataStruct;
  Text: RawByteString;
  Answer: DWORD_PTR;
begin
  if Chosen < 0 then
    Exit;
  Main := 0;
  repeat
    Main := FindWindowEx(0, Main, 'TTOTAL_CMD', nil);
    Process := 0;
    GetWindowThreadProcessId(Main, Process);
  until (Main = 0) or (Process = GetCurrentProcessId);
  if Main = 0 then
    Main := FindWindow('TTOTAL_CMD', nil); // the viewer is a program of its own then
  if Main = 0 then
    Exit;
  Text := #$EF#$BB#$BF + UTF8Encode(FArchive + '\' + FRows[Chosen].Name) + #13#0'S'#0;
  Data.dwData := Ord('C') + 256 * Ord('D');
  Data.cbData := Length(Text);
  Data.lpData := Pointer(Text);
  SetForegroundWindow(Main);
  SendMessageTimeout(Main, WM_COPYDATA, 0, LPARAM(@Data), SMTO_NORMAL, 10000, @Answer);
end;

procedure TSearchWindow.CopyText(const Text: string);
var
  Memory: HGLOBAL;
begin
  if not OpenClipboard(FWindow) then
    Exit;
  EmptyClipboard;
  Memory := GlobalAlloc(GMEM_MOVEABLE, (Length(Text) + 1) * SizeOf(Char));
  if Memory <> 0 then
  begin
    Move(PChar(Text)^, GlobalLock(Memory)^, (Length(Text) + 1) * SizeOf(Char));
    GlobalUnlock(Memory);
    SetClipboardData(CF_UNICODETEXT, Memory);
  end;
  CloseClipboard;
end;

procedure TSearchWindow.Copy;
begin
  if (GetFocus = FControls[kList]) and (Chosen >= 0) then
    CopyText(FRows[Chosen].Name)
  else
    SendMessage(GetFocus, WM_COPY, 0, 0);
end;

procedure TSearchWindow.Menu(X, Y: Integer);
var
  M: HMENU;
  Command: Integer;
  R: TRect;
begin
  if Chosen < 0 then
    Exit;
  if X = -1 then // by the keyboard
  begin
    ListView_GetItemRect(FControls[kList], Chosen, R, LVIR_LABEL);
    MapWindowPoints(FControls[kList], 0, R, 2);
    X := R.Left;
    Y := R.Bottom;
  end;
  M := CreatePopupMenu;
  AppendMenu(M, MF_STRING, CMD_VIEW, PChar(T(tView)));
  AppendMenu(M, MF_STRING, CMD_GOTO, PChar(T(tGoTo)));
  AppendMenu(M, MF_STRING, CMD_COPY, PChar(T(tCopy)));
  Command := Integer(TrackPopupMenu(M, TPM_RETURNCMD or TPM_RIGHTBUTTON, X, Y, 0, FWindow, nil));
  DestroyMenu(M);
  case Command of
    CMD_VIEW: ViewChosen;
    CMD_COPY: CopyText(FRows[Chosen].Name);
    CMD_GOTO: GoToChosen;
  end;
end;

procedure TSearchWindow.FillCell(var Item: TLVItem);
var
  Text: string;
begin
  if (Item.mask and LVIF_TEXT = 0) or (Item.iItem < 0) or (Item.iItem > High(FRows)) then
    Exit;
  with FRows[Item.iItem] do
    case TColumn(Item.iSubItem) of
      cName: Text := Name.Substring(Name.LastIndexOf('\') + 1);
      cTimes: Text := Grouped(Times);
      cFolder: Text := Name.Substring(0, Name.LastIndexOf('\') + 1);
      cSize: Text := Grouped(Size);
      cDate: Text := DateOf(Modified);
    end;
  StrLCopy(Item.pszText, PChar(Text), Item.cchTextMax - 1);
end;

/// Whether that was all there is to it.
function TSearchWindow.Key(Control: TControl; Code: Word): Boolean;

  procedure Walk(Back: Boolean);
  var
    K: TControl;
  begin
    K := Control;
    repeat
      if Back then
        if K = Low(TControl) then
          K := kLines
        else
          Dec(K)
      else if K >= kLines then
        K := Low(TControl)
      else
        Inc(K);
    until IsWindowVisible(FControls[K]);
    SetFocus(FControls[K]);
    if K in [kPhrase, kMask] then
      SendMessage(FControls[K], EM_SETSEL, 0, -1);
  end;

var
  Ctrl: Boolean;
begin
  Result := True;
  Ctrl := GetKeyState(VK_CONTROL) < 0;
  case Code of
    VK_TAB:
      if not Ctrl then
        Walk(GetKeyState(VK_SHIFT) < 0);
    VK_RETURN:
      if Control = kList then
        if Ctrl then
          GoToChosen
        else
          ViewChosen
      else
        Go;
    VK_ESCAPE:
      if FSearching then
        FWorker.Stop
      else
        PostMessage(FParent, WM_KEYDOWN, VK_ESCAPE, 0);
    VK_F3:
      ViewChosen;
    VK_F7:
      FocusPhrase;
    VK_DOWN:
      if Control in [kPhrase, kMask] then
        SetFocus(FControls[kList])
      else
        Result := False;
    Ord('C'):
      if Ctrl and (Control = kList) then
        Copy
      else
        Result := False;
    Ord('Q'):
      if Ctrl then
        PostMessage(FParent, WM_KEYDOWN, Code, 0) // the end of the quick view
      else
        Result := False;
    Ord('N'), Ord('P'): // the next and the previous file for the viewer
      if (Control in [kList, kLines]) and not Ctrl then
        PostMessage(FParent, WM_KEYDOWN, Code, 0)
      else
        Result := False;
  else
    Result := False;
  end;
end;

function TSearchWindow.Handle(Msg: UINT; W: WPARAM; L: LPARAM): LRESULT;
var
  Top, Bottom, Split: Integer;
  P: TPoint;
  R: TRect;
  Outcome: TOutcome;
  Column: TColumn;

  function IsOnSplit: Boolean;
  begin
    GetCursorPos(P);
    ScreenToClient(FWindow, P);
    Split := SplitAt(Top, Bottom);
    Result := (P.Y >= Split) and (P.Y <= Split + FUnit div 3);
  end;

begin
  Result := 0;
  case Msg of
    WM_FINISHED, WM_LINES, WM_VIEWED:
      begin
        Outcome := POutcome(L)^;
        Dispose(POutcome(L));
        case Msg of
          WM_FINISHED:
            if Integer(W) = FQuery.Number then
              Finished(Outcome);
          WM_LINES:
            if Integer(W) = FQuery.Number then
              ShowLines(Outcome);
        else
          if not Outcome.Ok and (Outcome.Code <> FURL_CANCELLED) then
            Dialogs.Tell(Outcome.Text);
        end;
        Exit;
      end;
    WM_SIZE:
      begin
        Arrange;
        Exit;
      end;
    WM_SETFOCUS:
      begin
        FocusPhrase;
        Exit;
      end;
    WM_ERASEBKGND:
      begin
        GetClientRect(FWindow, R);
        FillRect(HDC(W), R, FBack);
        Exit(1);
      end;
    WM_CTLCOLOREDIT, WM_CTLCOLORSTATIC, WM_CTLCOLORBTN:
      begin
        SetTextColor(HDC(W), Colour(False));
        SetBkColor(HDC(W), Colour(True));
        Exit(LRESULT(FBack));
      end;
    WM_TIMER:
      begin
        TakeRows;
        if FSearching then
          Status(Format(T(tSearching), [FWorker.Percent, Grouped(Length(FRows))]));
        Exit;
      end;
    WM_COMMAND:
      if (LoWord(W) = Ord(kGo) + 100) and (HiWord(W) = BN_CLICKED) then
      begin
        Go;
        Exit;
      end;
    WM_CONTEXTMENU:
      if HWND(W) = FControls[kList] then
      begin
        Menu(SmallInt(LoWord(L)), SmallInt(HiWord(L)));
        Exit;
      end;
    WM_SETCURSOR:
      if (HWND(W) = FWindow) and IsOnSplit then
      begin
        SetCursor(LoadCursor(0, IDC_SIZENS));
        Exit(1);
      end;
    WM_LBUTTONDOWN:
      if IsOnSplit then
      begin
        FDragging := True;
        SetCapture(FWindow);
        Exit;
      end;
    WM_MOUSEMOVE:
      if FDragging then
      begin
        SplitAt(Top, Bottom);
        if Bottom > Top then
        begin
          FSplit := (SmallInt(HiWord(L)) - Top) * 1000 div (Bottom - Top);
          if FSplit < 100 then
            FSplit := 100
          else if FSplit > 900 then
            FSplit := 900;
          Arrange;
        end;
        Exit;
      end;
    WM_LBUTTONUP:
      ReleaseCapture;
    WM_CAPTURECHANGED:
      FDragging := False;
    WM_NOTIFY:
      if PNMHdr(L).hwndFrom = FControls[kList] then
        case PNMHdr(L).code of
          LVN_GETDISPINFO:
            FillCell(PLVDispInfo(L).item);
          LVN_ITEMCHANGED:
            with PNMListView(L)^ do
              if not FFilling and (uNewState and LVIS_SELECTED <> 0) and (uOldState and LVIS_SELECTED = 0) and (Chosen >= 0) then
              begin
                SetWindowText(FControls[kLines], PChar(T(tReading)));
                FWorker.StartShow(FRows[Chosen].Index);
              end;
          LVN_COLUMNCLICK:
            begin
              Column := TColumn(PNMListView(L).iSubItem);
              // the largest first
              FDown := (Column = FSort) and not FDown or (Column <> FSort) and (Column in [cTimes, cSize, cDate]);
              FSort := Column;
              SortRows;
            end;
          NM_DBLCLK:
            ViewChosen;
          NM_CUSTOMDRAW:
            // the row that is chosen would be white in the dark
            if FDark then
              with PNMLVCustomDraw(L)^ do
                case nmcd.dwDrawStage of
                  CDDS_PREPAINT:
                    Exit(CDRF_NOTIFYITEMDRAW);
                  CDDS_ITEMPREPAINT:
                    if ListView_GetItemState(FControls[kList], nmcd.dwItemSpec, LVIS_SELECTED) <> 0 then
                    begin
                      nmcd.uItemState := nmcd.uItemState and not(CDIS_SELECTED or CDIS_FOCUS or CDIS_HOT);
                      clrText := Cardinal(RGB(255, 255, 255));
                      clrTextBk := Cardinal(RGB(75, 75, 75));
                      Exit(CDRF_NEWFONT);
                    end;
                end;
        end;
  end;
  Result := DefWindowProc(FWindow, Msg, W, L);
end;

initialization
  Viewers := TDictionary<string, THandle>.Create;
  ViewersLock := TCriticalSection.Create;

finalization
  if Registered then
    Winapi.Windows.UnregisterClass(CLASS_NAME, HInstance);
  Viewers.Free;
  ViewersLock.Free;

end.
