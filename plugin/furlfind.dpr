/// Looks for text in the files of an archive without extracting it: a lister plugin (WLX) for Total Commander.
library furlfind;

{$IFDEF WIN64}
{$E wlx64}
{$ELSE}
{$E wlx}
{$ENDIF}
{$WEAKLINKRTTI ON}
{$RTTI EXPLICIT METHODS([]) PROPERTIES([]) FIELDS([])}

uses
  Bridge in 'Bridge.pas',
  Dialogs in 'Dialogs.pas',
  Search in 'Search.pas',
  Lister in 'Lister.pas';

exports
  ListLoad,
  ListLoadW,
  ListLoadNext,
  ListLoadNextW,
  ListCloseWindow,
  ListGetDetectString,
  ListSearchDialog,
  ListSendCommand;

begin
end.
