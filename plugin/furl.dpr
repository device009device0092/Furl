/// Furl archives (.furl) in Total Commander: a packer plugin (WCX).
library furl;

{$IFDEF WIN64}
{$E wcx64}
{$ELSE}
{$E wcx}
{$ENDIF}
{$WEAKLINKRTTI ON}
{$RTTI EXPLICIT METHODS([]) PROPERTIES([]) FIELDS([])}

uses
  WcxApi in 'WcxApi.pas',
  Bridge in 'Bridge.pas',
  Dialogs in 'Dialogs.pas',
  Passwords in 'Passwords.pas',
  Plugin in 'Plugin.pas';

exports
  OpenArchive,
  OpenArchiveW,
  ReadHeader,
  ReadHeaderEx,
  ReadHeaderExW,
  ProcessFile,
  ProcessFileW,
  CloseArchive,
  SetChangeVolProc,
  SetChangeVolProcW,
  SetProcessDataProc,
  SetProcessDataProcW,
  PackFiles,
  PackFilesW,
  DeleteFiles,
  DeleteFilesW,
  CanYouHandleThisFile,
  CanYouHandleThisFileW,
  GetPackerCaps,
  GetBackgroundFlags,
  ConfigurePacker,
  PackSetDefaultParams,
  PkSetCryptCallbackW;

begin
end.
