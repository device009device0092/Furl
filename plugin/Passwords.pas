/// Passwords that have been typed, for as long as Total Commander runs, and its password manager.
unit Passwords;

interface

uses
  WcxApi;

/// What is known for this archive without asking anybody, or ''.
function Known(const Archive: string): string;
procedure Remember(const Archive, Password: string; Save: Boolean);
procedure Forget(const Archive: string);
/// Whether the password manager can be used from here.
function CanSave: Boolean;
procedure UseManager(Proc: TPkCryptProcW; Number: Integer);

implementation

uses
  Winapi.Windows, System.SysUtils, System.SyncObjs, System.Generics.Collections;

var
  Lock: TCriticalSection;
  Typed: TDictionary<string, string>;
  Manager: TPkCryptProcW;
  ManagerNumber: Integer;
  ManagerThread: DWORD;

function CanSave: Boolean;
begin
  Result := Assigned(Manager) and (GetCurrentThreadId = ManagerThread);
end;

procedure UseManager(Proc: TPkCryptProcW; Number: Integer);
begin
  Manager := Proc;
  ManagerNumber := Number;
  ManagerThread := GetCurrentThreadId;
end;

function Known(const Archive: string): string;
var
  Password: array [0 .. 1023] of Char;
  Answer: Integer;
begin
  Lock.Enter;
  try
    if Typed.TryGetValue(AnsiLowerCase(Archive), Result) then
      Exit;
  finally
    Lock.Leave;
  end;
  Result := '';
  if not CanSave then
    Exit;
  FillChar(Password, SizeOf(Password), 0);
  Answer := Manager(ManagerNumber, PK_CRYPT_LOAD_PASSWORD_NO_UI, PChar(Archive), Password, Length(Password));
  if Answer = E_NO_FILES then // there is one, but nobody has typed the master password yet
    Answer := Manager(ManagerNumber, PK_CRYPT_LOAD_PASSWORD, PChar(Archive), Password, Length(Password));
  if Answer = E_SUCCESS then
    Result := Password;
  FillChar(Password, SizeOf(Password), 0);
end;

procedure Remember(const Archive, Password: string; Save: Boolean);
begin
  Lock.Enter;
  try
    Typed.AddOrSetValue(AnsiLowerCase(Archive), Password);
  finally
    Lock.Leave;
  end;
  if Save and CanSave then
    Manager(ManagerNumber, PK_CRYPT_SAVE_PASSWORD, PChar(Archive), PChar(Password), Length(Password) + 1);
end;

procedure Forget(const Archive: string);
begin
  Lock.Enter;
  try
    Typed.Remove(AnsiLowerCase(Archive));
  finally
    Lock.Leave;
  end;
end;

initialization
  Lock := TCriticalSection.Create;
  Typed := TDictionary<string, string>.Create;

finalization
  Typed.Free;
  Lock.Free;

end.
