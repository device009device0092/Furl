/// The few windows of the plugin, in Ukrainian or English, as Windows is.
unit Dialogs;

interface

uses
  Winapi.Windows;

type
  TWord = (wPassword, wWrong, wNewPassword, wRepeat, wDiffer, wSave, wCancel, wLevel, wStore, wFast, wBalanced, wMaximum, wUltra,
    wNoBridge, wNotEncrypted, wLeftOut);

function Say(W: TWord): string;
/// Nothing is shown when the variable FURL_WCX_SILENT is set, for tests.
procedure Tell(const Text: string);
/// False if somebody has cancelled. New: it is asked for twice.
function AskPassword(const Archive: string; Wrong, New, CanSave: Boolean; var Password: string; var Save: Boolean): Boolean;
function AskOptions(Parent: HWND; const Version: string; var Level: Integer): Boolean;

implementation

uses
  Winapi.Messages, System.SysUtils;

{$R furl.res}

const
  LANG_UKRAINIAN = $22;
  WORDS: array [Boolean, TWord] of string = (
    ('Password for "%s":', 'This password is not correct. Password for "%s":',
     'Password for the new archive "%s", twice. File names are encrypted as well:', '', 'The two passwords are not the same.',
     'Save in the password manager of Total Commander', 'Cancel', 'Compression:', 'Store only', 'Fast', 'Balanced (default)',
     'Maximum', 'Ultra (smallest, slow, only for .furl)', 'furl-bridge.exe does not work. It has to lie in the folder of the plugin, and needs a 64-bit Windows and a processor with AVX.',
     'The archive has no password, so new files in it would not be encrypted either. Nothing was added. Make a new archive for them.',
     'Not everything was done:'),
    ('Пароль до «%s»:', 'Пароль неправильний. Пароль до «%s»:',
     'Пароль для нового архіву «%s», двічі. Імена файлів теж буде зашифровано:', '', 'Паролі не збігаються.',
     'Зберегти в менеджері паролів Total Commander', 'Скасувати', 'Стиснення:', 'Без стиснення', 'Швидке',
     'Збалансоване (типове)', 'Максимальне', 'Ультра (найменше, повільне, лише для .furl)',
     'furl-bridge.exe не працює. Він має лежати в папці плагіна й потребує 64-бітної Windows і процесора з AVX.',
     'Архів не має пароля, тож і нові файли в ньому не були б зашифровані. Нічого не додано. Створіть для них новий архів.',
     'Виконано не все:'));

function Say(W: TWord): string;
begin
  Result := WORDS[GetUserDefaultUILanguage and $3FF = LANG_UKRAINIAN, W];
end;

function IsSilent: Boolean;
begin
  Result := GetEnvironmentVariable('FURL_WCX_SILENT') <> '';
end;

/// The window of Total Commander that is in front, or else its main window, also when somebody is working in another program just now. A dialog without an
/// owner would leave that window open for commands, and the plugin would be called again in the middle of a call.
function Owner: HWND;

  function IsOurs(Window: HWND): Boolean;
  var
    Process: DWORD;
  begin
    Process := 0;
    GetWindowThreadProcessId(Window, Process);
    Result := Process = GetCurrentProcessId;
  end;

begin
  Result := GetForegroundWindow;
  if (Result <> 0) and IsOurs(Result) then
    Exit;
  Result := GetActiveWindow;
  if Result <> 0 then
    Exit;
  repeat
    Result := FindWindowEx(0, Result, 'TTOTAL_CMD', nil);
  until (Result = 0) or IsOurs(Result);
end;

procedure Tell(const Text: string);
begin
  if not IsSilent then
    MessageBox(Owner, PChar(Text), 'Furl', MB_OK or MB_ICONWARNING or MB_SETFOREGROUND);
end;

type
  PPasswordTask = ^TPasswordTask;

  TPasswordTask = record
    Prompt, Password: string;
    New, CanSave, Save: Boolean;
  end;

  POptionsTask = ^TOptionsTask;

  TOptionsTask = record
    Version: string;
    Level: Integer;
  end;

function TextOf(Window: HWND; Id: Integer): string;
var
  Text: array [0 .. 1023] of Char;
begin
  SetString(Result, Text, GetDlgItemText(Window, Id, Text, Length(Text)));
  FillChar(Text, SizeOf(Text), 0);
end;

function PasswordProc(Window: HWND; Msg: UINT; W: WPARAM; L: LPARAM): INT_PTR; stdcall;
var
  Task: PPasswordTask;
begin
  Result := 0;
  case Msg of
    WM_INITDIALOG:
      begin
        SetWindowLongPtr(Window, GWLP_USERDATA, L);
        Task := PPasswordTask(L);
        SetDlgItemText(Window, 100, PChar(Task.Prompt));
        SetDlgItemText(Window, 103, PChar(Say(wSave)));
        SetDlgItemText(Window, IDCANCEL, PChar(Say(wCancel)));
        if not Task.New then
          ShowWindow(GetDlgItem(Window, 102), SW_HIDE);
        if not Task.CanSave then
          ShowWindow(GetDlgItem(Window, 103), SW_HIDE);
        SetForegroundWindow(Window);
        Result := 1;
      end;
    WM_COMMAND:
      case LoWord(W) of
        IDOK:
          begin
            Task := PPasswordTask(GetWindowLongPtr(Window, GWLP_USERDATA));
            Task.Password := TextOf(Window, 101);
            Task.Save := IsDlgButtonChecked(Window, 103) = BST_CHECKED;
            if Task.Password = '' then
              SetFocus(GetDlgItem(Window, 101))
            else if Task.New and (Task.Password <> TextOf(Window, 102)) then
            begin
              MessageBox(Window, PChar(Say(wDiffer)), 'Furl', MB_OK or MB_ICONWARNING);
              SetFocus(GetDlgItem(Window, 102));
            end
            else
              EndDialog(Window, IDOK);
            Result := 1;
          end;
        IDCANCEL:
          begin
            EndDialog(Window, IDCANCEL);
            Result := 1;
          end;
      end;
  end;
end;

function AskPassword(const Archive: string; Wrong, New, CanSave: Boolean; var Password: string; var Save: Boolean): Boolean;
var
  Task: TPasswordTask;
  W: TWord;
begin
  if IsSilent then
    Exit(False);
  W := wPassword;
  if New then
    W := wNewPassword
  else if Wrong then
    W := wWrong;
  Task := Default (TPasswordTask);
  Task.Prompt := Format(Say(W), [ExtractFileName(Archive)]);
  Task.New := New;
  Task.CanSave := CanSave;
  Result := DialogBoxParam(HInstance, 'PASSWORD', Owner, @PasswordProc, LPARAM(@Task)) = IDOK;
  if Result then
  begin
    Password := Task.Password;
    Save := Task.Save;
  end;
end;

function OptionsProc(Window: HWND; Msg: UINT; W: WPARAM; L: LPARAM): INT_PTR; stdcall;
var
  Task: POptionsTask;
  Level: TWord;
begin
  Result := 0;
  case Msg of
    WM_INITDIALOG:
      begin
        SetWindowLongPtr(Window, GWLP_USERDATA, L);
        Task := POptionsTask(L);
        SetDlgItemText(Window, 100, PChar(Say(wLevel)));
        SetDlgItemText(Window, 102, PChar(Task.Version));
        SetDlgItemText(Window, IDCANCEL, PChar(Say(wCancel)));
        for Level := wStore to wUltra do
          SendDlgItemMessage(Window, 101, CB_ADDSTRING, 0, LPARAM(PChar(Say(Level))));
        SendDlgItemMessage(Window, 101, CB_SETCURSEL, Task.Level, 0);
        Result := 1;
      end;
    WM_COMMAND:
      case LoWord(W) of
        IDOK, IDCANCEL:
          begin
            Task := POptionsTask(GetWindowLongPtr(Window, GWLP_USERDATA));
            Task.Level := SendDlgItemMessage(Window, 101, CB_GETCURSEL, 0, 0);
            EndDialog(Window, LoWord(W));
            Result := 1;
          end;
      end;
  end;
end;

function AskOptions(Parent: HWND; const Version: string; var Level: Integer): Boolean;
var
  Task: TOptionsTask;
begin
  Task.Version := Version;
  Task.Level := Level;
  Result := DialogBoxParam(HInstance, 'OPTIONS', Parent, @OptionsProc, LPARAM(@Task)) = IDOK;
  if Result then
    Level := Task.Level;
end;

end.
