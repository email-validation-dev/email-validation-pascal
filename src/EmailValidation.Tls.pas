{ The few OpenSSL (1.1, 3 or 4) functions the built-in transport needs, loaded at run time from the system's libssl.
  Free Pascal's own openssl unit predates OpenSSL 3 and checks no host name, so the SDK binds these itself: TLS 1.2 or
  later, the peer verified against the system's trust store, and the certificate checked against the host name. }
unit EmailValidation.Tls;

{$mode delphi}{$H+}

interface

uses
  SysUtils, ctypes, dynlibs;

type
  TSslMethodFunc = function: Pointer; cdecl;
  TSslCtxNew = function(Method: Pointer): Pointer; cdecl;
  TSslCtxFree = procedure(Ctx: Pointer); cdecl;
  TSslCtxSetVerify = procedure(Ctx: Pointer; Mode: cint; Callback: Pointer); cdecl;
  TSslCtxInt = function(Ctx: Pointer): cint; cdecl;
  TSslCtxLoadVerify = function(Ctx: Pointer; CAFile, CAPath: PAnsiChar): cint; cdecl;
  TSslCtxCtrl = function(Ctx: Pointer; Cmd: cint; Larg: clong; Parg: Pointer): clong; cdecl;
  TSslCtxFile = function(Ctx: Pointer; FileName: PAnsiChar): cint; cdecl;
  TSslCtxKeyFile = function(Ctx: Pointer; FileName: PAnsiChar; FileType: cint): cint; cdecl;
  TSslNew = function(Ctx: Pointer): Pointer; cdecl;
  TSslFree = procedure(Ssl: Pointer); cdecl;
  TSslSetFd = function(Ssl: Pointer; Fd: cint): cint; cdecl;
  TSslCtrl = function(Ssl: Pointer; Cmd: cint; Larg: clong; Parg: Pointer): clong; cdecl;
  TSslSetHost = function(Ssl: Pointer; Host: PAnsiChar): cint; cdecl;
  TSslInt = function(Ssl: Pointer): cint; cdecl;
  TSslIo = function(Ssl: Pointer; Buf: Pointer; Num: cint): cint; cdecl;
  TSslGetError = function(Ssl: Pointer; Ret: cint): cint; cdecl;
  TErrClear = procedure; cdecl;

const
  SSL_VERIFY_PEER = 1;
  SSL_ERROR_WANT_READ = 2;
  SSL_ERROR_WANT_WRITE = 3;
  SSL_ERROR_ZERO_RETURN = 6;
  SSL_CTRL_SET_TLSEXT_HOSTNAME = 55;
  SSL_CTRL_SET_MIN_PROTO_VERSION = 123;
  TLS1_2_VERSION = $0303;
  SSL_FILETYPE_PEM = 1;

var
  { The full path of the libssl to load, set before the first HTTPS request; empty: the usual places. }
  OpenSSLLibraryPath: string = '';

  TLS_client_method: TSslMethodFunc;
  TLS_server_method: TSslMethodFunc;
  SSL_CTX_new: TSslCtxNew;
  SSL_CTX_free: TSslCtxFree;
  SSL_CTX_set_verify: TSslCtxSetVerify;
  SSL_CTX_set_default_verify_paths: TSslCtxInt;
  SSL_CTX_load_verify_locations: TSslCtxLoadVerify;
  SSL_CTX_ctrl: TSslCtxCtrl;
  SSL_CTX_use_certificate_chain_file: TSslCtxFile;
  SSL_CTX_use_PrivateKey_file: TSslCtxKeyFile;
  SSL_new: TSslNew;
  SSL_free: TSslFree;
  SSL_set_fd: TSslSetFd;
  SSL_ctrl: TSslCtrl;
  SSL_set1_host: TSslSetHost;
  SSL_connect: TSslInt;
  SSL_accept: TSslInt;
  SSL_shutdown: TSslInt;
  SSL_read: TSslIo;
  SSL_write: TSslIo;
  SSL_get_error: TSslGetError;
  ERR_clear_error: TErrClear;

{ Loads libssl once; False when no usable one was found (every HTTPS request then fails with connection_error). }
function LoadOpenSSL: Boolean;

implementation

var
  Loaded: Boolean = False;
  LoadResult: Boolean = False;
  Lock: TRTLCriticalSection;

function Candidates: TStringArray;
const
{$ifdef darwin}
  { Never an unversioned name: macOS stops a process that loads its own /usr/lib/libssl.dylib. }
  Dirs: array[0..6] of string = ('/opt/homebrew/opt/openssl@3/lib/', '/opt/homebrew/opt/openssl@4/lib/',
    '/opt/homebrew/opt/openssl@1.1/lib/', '/opt/homebrew/lib/', '/usr/local/opt/openssl@3/lib/',
    '/usr/local/opt/openssl@4/lib/', '/usr/local/lib/');
  Names: array[0..2] of string = ('libssl.3.dylib', 'libssl.4.dylib', 'libssl.1.1.dylib');
{$else}
  Dirs: array[0..0] of string = ('');
  Names: array[0..2] of string = ('libssl.so.3', 'libssl.so.4', 'libssl.so.1.1');
{$endif}
var
  D, N: string;
begin
  Result := nil;
  if OpenSSLLibraryPath <> '' then
  begin
    Result := [OpenSSLLibraryPath];
    Exit;
  end;
  for D in Dirs do
    for N in Names do
      Result := Result + [D + N];
end;

function TryLoad(const Path: string): Boolean;
var
  H: TLibHandle;

  function Sym(const Name: string): Pointer;
  begin
    Result := GetProcAddress(H, Name);
  end;

begin
  H := LoadLibrary(Path);
  if H = NilHandle then
    Exit(False);
  TLS_client_method := TSslMethodFunc(Sym('TLS_client_method'));
  TLS_server_method := TSslMethodFunc(Sym('TLS_server_method'));
  SSL_CTX_new := TSslCtxNew(Sym('SSL_CTX_new'));
  SSL_CTX_free := TSslCtxFree(Sym('SSL_CTX_free'));
  SSL_CTX_set_verify := TSslCtxSetVerify(Sym('SSL_CTX_set_verify'));
  SSL_CTX_set_default_verify_paths := TSslCtxInt(Sym('SSL_CTX_set_default_verify_paths'));
  SSL_CTX_load_verify_locations := TSslCtxLoadVerify(Sym('SSL_CTX_load_verify_locations'));
  SSL_CTX_ctrl := TSslCtxCtrl(Sym('SSL_CTX_ctrl'));
  SSL_CTX_use_certificate_chain_file := TSslCtxFile(Sym('SSL_CTX_use_certificate_chain_file'));
  SSL_CTX_use_PrivateKey_file := TSslCtxKeyFile(Sym('SSL_CTX_use_PrivateKey_file'));
  SSL_new := TSslNew(Sym('SSL_new'));
  SSL_free := TSslFree(Sym('SSL_free'));
  SSL_set_fd := TSslSetFd(Sym('SSL_set_fd'));
  SSL_ctrl := TSslCtrl(Sym('SSL_ctrl'));
  SSL_set1_host := TSslSetHost(Sym('SSL_set1_host'));
  SSL_connect := TSslInt(Sym('SSL_connect'));
  SSL_accept := TSslInt(Sym('SSL_accept'));
  SSL_shutdown := TSslInt(Sym('SSL_shutdown'));
  SSL_read := TSslIo(Sym('SSL_read'));
  SSL_write := TSslIo(Sym('SSL_write'));
  SSL_get_error := TSslGetError(Sym('SSL_get_error'));
  ERR_clear_error := TErrClear(Sym('ERR_clear_error'));
  Result := Assigned(TLS_client_method) and Assigned(SSL_CTX_new) and Assigned(SSL_CTX_free) and
    Assigned(SSL_CTX_set_verify) and Assigned(SSL_CTX_set_default_verify_paths) and
    Assigned(SSL_CTX_load_verify_locations) and Assigned(SSL_CTX_ctrl) and Assigned(SSL_new) and
    Assigned(SSL_free) and Assigned(SSL_set_fd) and Assigned(SSL_ctrl) and Assigned(SSL_set1_host) and
    Assigned(SSL_connect) and Assigned(SSL_shutdown) and Assigned(SSL_read) and Assigned(SSL_write) and
    Assigned(SSL_get_error);
  if not Result then
    UnloadLibrary(H);
end;

function LoadOpenSSL: Boolean;
var
  P: string;
begin
  EnterCriticalSection(Lock);
  try
    if not Loaded then
    begin
      Loaded := True;
      for P in Candidates do
        if TryLoad(P) then
        begin
          LoadResult := True;
          Break;
        end;
    end;
    Result := LoadResult;
  finally
    LeaveCriticalSection(Lock);
  end;
end;

initialization
  InitCriticalSection(Lock);

finalization
  DoneCriticalSection(Lock);

end.
