/// What Total Commander expects of a packer plugin, after "wcxhead.h" of its plugin guide.
unit WcxApi;

interface

uses
  Winapi.Windows;

const
  E_SUCCESS = 0;
  E_END_ARCHIVE = 10;
  E_NO_MEMORY = 11;
  E_BAD_DATA = 12;
  E_BAD_ARCHIVE = 13;
  E_UNKNOWN_FORMAT = 14;
  E_EOPEN = 15;
  E_ECREATE = 16;
  E_ECLOSE = 17;
  E_EREAD = 18;
  E_EWRITE = 19;
  E_SMALL_BUF = 20;
  E_EABORTED = 21;
  E_NO_FILES = 22;
  E_TOO_MANY_FILES = 23;
  E_NOT_SUPPORTED = 24;

  PK_OM_LIST = 0;
  PK_OM_EXTRACT = 1;

  PK_SKIP = 0;
  PK_TEST = 1;
  PK_EXTRACT = 2;

  PK_PACK_MOVE_FILES = 1;
  PK_PACK_SAVE_PATHS = 2;
  PK_PACK_ENCRYPT = 4;

  PK_CAPS_NEW = 1;
  PK_CAPS_MODIFY = 2;
  PK_CAPS_MULTIPLE = 4;
  PK_CAPS_DELETE = 8;
  PK_CAPS_OPTIONS = 16;
  PK_CAPS_BY_CONTENT = 64;
  PK_CAPS_SEARCHTEXT = 128;
  PK_CAPS_ENCRYPT = 512;

  BACKGROUND_UNPACK = 1;
  BACKGROUND_PACK = 2;

  PK_CRYPT_SAVE_PASSWORD = 1;
  PK_CRYPT_LOAD_PASSWORD = 2;
  PK_CRYPT_LOAD_PASSWORD_NO_UI = 3;

type
  TOpenArchiveData = packed record
    ArcName: PAnsiChar;
    OpenMode: Integer;
    OpenResult: Integer;
    CmtBuf: PAnsiChar;
    CmtBufSize, CmtSize, CmtState: Integer;
  end;

  TOpenArchiveDataW = packed record
    ArcName: PWideChar;
    OpenMode: Integer;
    OpenResult: Integer;
    CmtBuf: PWideChar;
    CmtBufSize, CmtSize, CmtState: Integer;
  end;

  // Of all three only what stands before CmtBuf is written: behind that their layout depends on the compiler.
  THeaderData = packed record
    ArcName: array [0 .. 259] of AnsiChar;
    FileName: array [0 .. 259] of AnsiChar;
    Flags, PackSize, UnpSize, HostOS, FileCRC, FileTime, UnpVer, Method, FileAttr: Integer;
  end;

  THeaderDataEx = packed record
    ArcName: array [0 .. 1023] of AnsiChar;
    FileName: array [0 .. 1023] of AnsiChar;
    Flags: Integer;
    PackSize, PackSizeHigh, UnpSize, UnpSizeHigh: Cardinal;
    HostOS, FileCRC, FileTime, UnpVer, Method, FileAttr: Integer;
  end;

  THeaderDataExW = packed record
    ArcName: array [0 .. 1023] of WideChar;
    FileName: array [0 .. 1023] of WideChar;
    Flags: Integer;
    PackSize, PackSizeHigh, UnpSize, UnpSizeHigh: Cardinal;
    HostOS, FileCRC, FileTime, UnpVer, Method, FileAttr: Integer;
  end;

  TChangeVolProc = function(ArcName: PAnsiChar; Mode: Integer): Integer; stdcall;
  TChangeVolProcW = function(ArcName: PWideChar; Mode: Integer): Integer; stdcall;
  TProcessDataProc = function(FileName: PAnsiChar; Size: Integer): Integer; stdcall;
  TProcessDataProcW = function(FileName: PWideChar; Size: Integer): Integer; stdcall;
  TPkCryptProcW = function(CryptoNr, Mode: Integer; ArchiveName, Password: PWideChar; MaxLen: Integer): Integer; stdcall;

  TPackDefaultParams = packed record
    Size: Integer;
    PluginInterfaceVersionLow, PluginInterfaceVersionHi: Cardinal;
    DefaultIniName: array [0 .. MAX_PATH - 1] of AnsiChar;
  end;

implementation

end.
