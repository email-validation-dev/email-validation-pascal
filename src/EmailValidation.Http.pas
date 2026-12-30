{ The built-in transport: its own HTTP/1.1 client on non-blocking sockets (the system resolver, IPv4 and IPv6) and
  OpenSSL for HTTPS (EmailValidation.Tls). Every request goes on a fresh connection that is closed afterwards
  ("Connection: close"), so no request can be resent on a dead kept-alive connection; redirects are returned, never
  followed; every wait is bounded by the request's Timeout and Deadline; bodies are sent with a Content-Length, in
  pieces of 64 KiB. }
unit EmailValidation.Http;

{$mode delphi}{$H+}
{$packrecords c}

interface

uses
  SysUtils, ctypes, BaseUnix, Sockets,
  EmailValidation.Transport, EmailValidation.Tls;

type
  TEVHttpTransport = class(TEVTransport)
  private
    FCAFile: string;
  public
    { CAFile: a PEM file of extra certificates to trust (e.g. a company proxy's), beside the system's store. }
    constructor Create(const ACAFile: string = '');
    function Send(const Request: TEVTransportRequest): TEVTransportResponse; override;
  end;

implementation

const
  CR = #13;
  LF = #10;
  POLL_IN = 1;
  POLL_OUT = 4;
  PIECE = 65536;
  MAX_HEAD = 65536;
{$ifdef darwin}
  SO_NOSIGPIPE_OPT = $1022;
  SEND_FLAGS = 0;
{$else}
  SEND_FLAGS = $4000; { MSG_NOSIGNAL }
{$endif}

type
  PAddrInfo = ^TAddrInfo;
  PPAddrInfo = ^PAddrInfo;
  TAddrInfo = record
    ai_flags: cint;
    ai_family: cint;
    ai_socktype: cint;
    ai_protocol: cint;
    ai_addrlen: TSocklen;
{$ifdef darwin}
    ai_canonname: PAnsiChar;
    ai_addr: psockaddr;
{$else}
    ai_addr: psockaddr;
    ai_canonname: PAnsiChar;
{$endif}
    ai_next: PAddrInfo;
  end;

function getaddrinfo(Node, Service: PAnsiChar; Hints: PAddrInfo; Res: PPAddrInfo): cint; cdecl; external 'c';
procedure freeaddrinfo(Res: PAddrInfo); cdecl; external 'c';

type
  { One connection: the socket, its TLS session when HTTPS, and the bytes read past the response head. }
  TEVConnection = class
  private
    FFd: cint;
    FCtx: Pointer;
    FSsl: Pointer;
    FTimeout: Double;
    FDeadline: Double;
    FPending: RawByteString;
    procedure Wait(ForWrite: Boolean; Idle: Double);
    procedure Connect(const Host, Port: string);
    procedure StartTls(const Host, CAFile: string);
  public
    constructor Create(const Request: TEVTransportRequest);
    destructor Destroy; override;
    function RawRead(var Buffer; Count: LongInt; Idle: Double): LongInt;
    procedure WriteAll(const Data: RawByteString; Offset, Count: Integer; Idle: Double);
    function Read(var Buffer; Count: LongInt; Idle: Double): LongInt;
  end;

  TBodyMode = (bmNone, bmLength, bmChunked, bmClose);

  TEVSocketBody = class(TEVResponseBody)
  private
    FConn: TEVConnection;
    FMode: TBodyMode;
    FRemaining: Int64;
    FDone: Boolean;
    function ReadLine: string;
  public
    constructor Create(AConn: TEVConnection; AMode: TBodyMode; ALength: Int64);
    destructor Destroy; override;
    function Read(var Buffer; Count: LongInt): LongInt; override;
  end;

{ Decimal digits only (no sign, no prefix, no space), at most 18 of them, so the value always fits. }
function ParseDecimal(const S: string; out V: Int64): Boolean;
var
  C: Char;
begin
  V := 0;
  if (S = '') or (Length(S) > 18) then
    Exit(False);
  for C in S do
  begin
    if not (C in ['0'..'9']) then
      Exit(False);
    V := V * 10 + (Ord(C) - Ord('0'));
  end;
  Result := True;
end;

{ Hex digits only (no sign, no prefix, no space), at most 15 of them. }
function ParseHex(const S: string; out V: Int64): Boolean;
var
  C: Char;
  D: Integer;
begin
  V := 0;
  if (S = '') or (Length(S) > 15) then
    Exit(False);
  for C in S do
  begin
    case C of
      '0'..'9': D := Ord(C) - Ord('0');
      'a'..'f': D := Ord(C) - Ord('a') + 10;
      'A'..'F': D := Ord(C) - Ord('A') + 10;
    else
      Exit(False);
    end;
    V := V * 16 + D;
  end;
  Result := True;
end;

procedure Fail(Timeout: Boolean; const Msg: string);
begin
  raise ETransportError.CreateKind(Timeout, Msg);
end;

var
  PipeChecked: Boolean = False;

{ TLS writes go through write(2), which raises SIGPIPE on a closed peer: ignore it unless the program set a handler.
  Called on Linux only (macOS sockets get SO_NOSIGPIPE), but compiled on every target so the macOS build checks it.
  sa_handler is a procedure variable: Assigned reads it without calling it in every mode (SIG_DFL is nil). }
procedure IgnoreSigPipe;
var
  Old, Act: SigActionRec;
begin
  if PipeChecked then
    Exit;
  PipeChecked := True;
  FillChar(Old, SizeOf(Old), 0);
  if (FpSigAction(SIGPIPE, nil, @Old) = 0) and not Assigned(Old.sa_handler) then
  begin
    FillChar(Act, SizeOf(Act), 0);
    Act.sa_handler := SigActionHandler(Pointer(SIG_IGN));
    FpSigAction(SIGPIPE, @Act, nil);
  end;
end;

constructor TEVConnection.Create(const Request: TEVTransportRequest);
begin
  inherited Create;
  FFd := -1;
  FTimeout := Request.Timeout;
  FDeadline := Request.Deadline;
end;

destructor TEVConnection.Destroy;
begin
  if FSsl <> nil then
    SSL_free(FSsl);
  if FCtx <> nil then
    SSL_CTX_free(FCtx);
  if FFd >= 0 then
    CloseSocket(FFd);
  inherited Destroy;
end;

procedure TEVConnection.Wait(ForWrite: Boolean; Idle: Double);
var
  Ms: Double;
  P: pollfd;
  R: cint;
begin
  Ms := Idle * 1000;
  if FDeadline > 0 then
    if (FDeadline - MonotonicSeconds) * 1000 < Ms then
      Ms := (FDeadline - MonotonicSeconds) * 1000;
  if Ms <= 0 then
    Fail(True, 'timed out');
  P.fd := FFd;
  if ForWrite then
    P.events := POLL_OUT
  else
    P.events := POLL_IN;
  P.revents := 0;
  repeat
    R := FpPoll(@P, 1, Round(Ms) + 1);
  until (R >= 0) or (fpgeterrno <> ESysEINTR);
  if R = 0 then
    Fail(True, 'timed out');
  if R < 0 then
    Fail(False, 'poll failed');
end;

procedure TEVConnection.Connect(const Host, Port: string);
var
  Hints: TAddrInfo;
  List, A: PAddrInfo;
  Flags, Err, Opt: cint;
  Len: TSocklen;
  Started: Double;
begin
  FillChar(Hints, SizeOf(Hints), 0);
  Hints.ai_family := AF_UNSPEC;
  Hints.ai_socktype := SOCK_STREAM;
  List := nil;
  if getaddrinfo(PAnsiChar(AnsiString(Host)), PAnsiChar(AnsiString(Port)), @Hints, @List) <> 0 then
    Fail(False, 'host not found');
  try
    Started := MonotonicSeconds;
    A := List;
    while A <> nil do
    begin
      FFd := FpSocket(A^.ai_family, SOCK_STREAM, 0);
      if FFd >= 0 then
      begin
{$ifdef darwin}
        Opt := 1;
        FpSetSockOpt(FFd, SOL_SOCKET, SO_NOSIGPIPE_OPT, @Opt, SizeOf(Opt));
{$endif}
        Opt := 1;
        FpSetSockOpt(FFd, IPPROTO_TCP, TCP_NODELAY, @Opt, SizeOf(Opt));
        Flags := FpFcntl(FFd, F_GETFL, 0);
        FpFcntl(FFd, F_SETFL, Flags or O_NONBLOCK);
        if FpConnect(FFd, A^.ai_addr, A^.ai_addrlen) = 0 then
          Exit;
        if SocketError = ESysEINPROGRESS then
        begin
          Wait(True, FTimeout - (MonotonicSeconds - Started));
          Err := 0;
          Len := SizeOf(Err);
          if (FpGetSockOpt(FFd, SOL_SOCKET, SO_ERROR, @Err, @Len) = 0) and (Err = 0) then
            Exit;
        end;
        CloseSocket(FFd);
        FFd := -1;
      end;
      A := A^.ai_next;
    end;
    Fail(False, 'connection failed');
  finally
    freeaddrinfo(List);
  end;
end;

procedure TEVConnection.StartTls(const Host, CAFile: string);
var
  R, E: cint;
begin
{$ifdef linux}
  IgnoreSigPipe;
{$endif}
  if not LoadOpenSSL then
    Fail(False, 'no usable OpenSSL library');
  FCtx := SSL_CTX_new(TLS_client_method());
  if FCtx = nil then
    Fail(False, 'TLS setup failed');
  { fail closed: a library that cannot hold TLS 1.2 as the minimum gets no request }
  if SSL_CTX_ctrl(FCtx, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION, nil) <> 1 then
    Fail(False, 'TLS setup failed');
  SSL_CTX_set_verify(FCtx, SSL_VERIFY_PEER, nil);
  SSL_CTX_set_default_verify_paths(FCtx);
  if CAFile <> '' then
    if SSL_CTX_load_verify_locations(FCtx, PAnsiChar(AnsiString(CAFile)), nil) <> 1 then
      Fail(False, 'TLS trust file not usable');
  FSsl := SSL_new(FCtx);
  if (FSsl = nil) or (SSL_set_fd(FSsl, FFd) <> 1) then
    Fail(False, 'TLS setup failed');
  SSL_ctrl(FSsl, SSL_CTRL_SET_TLSEXT_HOSTNAME, 0, PAnsiChar(AnsiString(Host)));
  if SSL_set1_host(FSsl, PAnsiChar(AnsiString(Host))) <> 1 then
    Fail(False, 'TLS setup failed');
  repeat
    if Assigned(ERR_clear_error) then
      ERR_clear_error();
    R := SSL_connect(FSsl);
    if R = 1 then
      Exit;
    E := SSL_get_error(FSsl, R);
    if E = SSL_ERROR_WANT_READ then
      Wait(False, FTimeout)
    else if E = SSL_ERROR_WANT_WRITE then
      Wait(True, FTimeout)
    else
      Fail(False, 'TLS handshake failed');
  until False;
end;

function TEVConnection.RawRead(var Buffer; Count: LongInt; Idle: Double): LongInt;
var
  E: cint;
begin
  repeat
    if FSsl <> nil then
    begin
      if Assigned(ERR_clear_error) then
        ERR_clear_error();
      Result := SSL_read(FSsl, @Buffer, Count);
      if Result > 0 then
        Exit;
      E := SSL_get_error(FSsl, Result);
      if E = SSL_ERROR_WANT_READ then
        Wait(False, Idle)
      else if E = SSL_ERROR_WANT_WRITE then
        Wait(True, Idle)
      else if E = SSL_ERROR_ZERO_RETURN then
        Exit(0)
      else
        Fail(False, 'TLS read failed');
    end
    else
    begin
      Result := FpRecv(FFd, @Buffer, Count, 0);
      if Result >= 0 then
        Exit;
      E := SocketError;
      if (E = ESysEAGAIN) or (E = ESysEWOULDBLOCK) or (E = ESysEINTR) then
        Wait(False, Idle)
      else
        Fail(False, 'read failed');
    end;
  until False;
end;

function TEVConnection.Read(var Buffer; Count: LongInt; Idle: Double): LongInt;
begin
  if FPending <> '' then
  begin
    Result := Length(FPending);
    if Result > Count then
      Result := Count;
    Move(FPending[1], Buffer, Result);
    Delete(FPending, 1, Result);
    Exit;
  end;
  Result := RawRead(Buffer, Count, Idle);
end;

procedure TEVConnection.WriteAll(const Data: RawByteString; Offset, Count: Integer; Idle: Double);
var
  N, E: cint;
begin
  while Count > 0 do
  begin
    if FSsl <> nil then
    begin
      if Assigned(ERR_clear_error) then
        ERR_clear_error();
      N := SSL_write(FSsl, @Data[Offset + 1], Count);
      if N <= 0 then
      begin
        E := SSL_get_error(FSsl, N);
        if E = SSL_ERROR_WANT_WRITE then
          Wait(True, Idle)
        else if E = SSL_ERROR_WANT_READ then
          Wait(False, Idle)
        else
          Fail(False, 'TLS write failed');
        Continue;
      end;
    end
    else
    begin
      N := FpSend(FFd, @Data[Offset + 1], Count, SEND_FLAGS);
      if N < 0 then
      begin
        E := SocketError;
        if (E = ESysEAGAIN) or (E = ESysEWOULDBLOCK) or (E = ESysEINTR) then
          Wait(True, Idle)
        else
          Fail(False, 'write failed');
        Continue;
      end;
    end;
    Inc(Offset, N);
    Dec(Count, N);
  end;
end;

constructor TEVSocketBody.Create(AConn: TEVConnection; AMode: TBodyMode; ALength: Int64);
begin
  inherited Create;
  FConn := AConn;
  FMode := AMode;
  FRemaining := ALength;
  FDone := AMode = bmNone;
  if (AMode = bmLength) and (ALength = 0) then
    FDone := True;
  if AMode = bmChunked then
    FRemaining := 0;
end;

destructor TEVSocketBody.Destroy;
begin
  FConn.Free;
  inherited Destroy;
end;

function TEVSocketBody.ReadLine: string;
var
  C: AnsiChar;
begin
  Result := '';
  repeat
    if FConn.Read(C, 1, FConn.FTimeout) <> 1 then
      Fail(False, 'connection closed in a chunked body');
    if C = #10 then
      Break;
    if C <> #13 then
      Result := Result + C;
    if Length(Result) > 1024 then
      Fail(False, 'malformed chunked body');
  until False;
end;

function TEVSocketBody.Read(var Buffer; Count: LongInt): LongInt;
var
  Line: string;
  Semi: Integer;
  Size: Int64;
begin
  Result := 0;
  if FDone or (Count <= 0) then
    Exit;
  case FMode of
    bmClose:
      begin
        Result := FConn.Read(Buffer, Count, FConn.FTimeout);
        if Result = 0 then
          FDone := True;
      end;
    bmLength:
      begin
        if Count > FRemaining then
          Count := FRemaining;
        Result := FConn.Read(Buffer, Count, FConn.FTimeout);
        if Result = 0 then
          Fail(False, 'connection closed before the end of the body');
        Dec(FRemaining, Result);
        if FRemaining = 0 then
          FDone := True;
      end;
    bmChunked:
      begin
        if FRemaining = 0 then
        begin
          Line := ReadLine;
          Semi := Pos(';', Line);
          if Semi > 0 then
            SetLength(Line, Semi - 1);
          if not ParseHex(TrimRight(Line), Size) then
            Fail(False, 'malformed chunked body');
          if Size = 0 then
          begin
            repeat
              Line := ReadLine;
            until Line = '';
            FDone := True;
            Exit(0);
          end;
          FRemaining := Size;
        end;
        if Count > FRemaining then
          Count := FRemaining;
        Result := FConn.Read(Buffer, Count, FConn.FTimeout);
        if Result = 0 then
          Fail(False, 'connection closed in a chunked body');
        Dec(FRemaining, Result);
        if FRemaining = 0 then
          ReadLine;
      end;
  end;
end;

constructor TEVHttpTransport.Create(const ACAFile: string);
begin
  inherited Create;
  FCAFile := ACAFile;
end;

procedure SplitUrl(const Url: string; out Tls: Boolean; out Host, Port, HostHeader, Target: string);
var
  Rest, Authority: string;
  Slash, Colon, Close: Integer;
begin
  if Copy(Url, 1, 8) = 'https://' then
  begin
    Tls := True;
    Rest := Copy(Url, 9, MaxInt);
    Port := '443';
  end
  else if Copy(Url, 1, 7) = 'http://' then
  begin
    Tls := False;
    Rest := Copy(Url, 8, MaxInt);
    Port := '80';
  end
  else
    Fail(False, 'unsupported URL');
  Slash := Pos('/', Rest);
  if Slash = 0 then
  begin
    Authority := Rest;
    Target := '/';
  end
  else
  begin
    Authority := Copy(Rest, 1, Slash - 1);
    Target := Copy(Rest, Slash, MaxInt);
  end;
  HostHeader := Authority;
  if (Authority <> '') and (Authority[1] = '[') then
  begin
    Close := Pos(']', Authority);
    Host := Copy(Authority, 2, Close - 2);
    if (Close < Length(Authority)) and (Authority[Close + 1] = ':') then
      Port := Copy(Authority, Close + 2, MaxInt);
  end
  else
  begin
    Colon := Pos(':', Authority);
    if Colon > 0 then
    begin
      Host := Copy(Authority, 1, Colon - 1);
      Port := Copy(Authority, Colon + 1, MaxInt);
    end
    else
      Host := Authority;
  end;
  if Host = '' then
    Fail(False, 'URL names no host');
end;

function HasCrLf(const S: string): Boolean;
begin
  Result := (Pos(CR, S) > 0) or (Pos(LF, S) > 0);
end;

function TEVHttpTransport.Send(const Request: TEVTransportRequest): TEVTransportResponse;
var
  Conn: TEVConnection;
  Tls: Boolean;
  Host, Port, HostHeader, Target, Head, Name, Value, Line, Lower: string;
  H: TEVHeader;
  Offset, Piece, Crlf, I, Sp, Colon: Integer;
  Buf: array[0..16383] of AnsiChar;
  N: LongInt;
  Raw: RawByteString;
  Idle, CLen, Code: Int64;
  Lines: TStringArray;
  Mode: TBodyMode;
  FirstWait: Double;
begin
  SplitUrl(Request.URL, Tls, Host, Port, HostHeader, Target);
  Head := Request.Method + ' ' + Target + ' HTTP/1.1'#13#10'Host: ' + HostHeader + #13#10;
  for H in Request.Headers do
  begin
    if HasCrLf(H.Name) or HasCrLf(H.Value) then
      Fail(False, 'a header holds a line break');
    Head := Head + H.Name + ': ' + H.Value + #13#10;
  end;
  if Request.HasBody or (Request.Method = 'POST') or (Request.Method = 'PUT') or (Request.Method = 'DELETE') then
    Head := Head + 'Content-Length: ' + IntToStr(Length(Request.Body)) + #13#10;
  Head := Head + 'Connection: close'#13#10#13#10;
  Conn := TEVConnection.Create(Request);
  try
    Conn.Connect(Host, Port);
    if Tls then
      Conn.StartTls(Host, FCAFile);
    Conn.WriteAll(Head, 0, Length(Head), Request.Timeout + Request.DrainAllowance);
    Offset := 0;
    while Offset < Length(Request.Body) do
    begin
      Piece := Length(Request.Body) - Offset;
      if Piece > PIECE then
        Piece := PIECE;
      Conn.WriteAll(Request.Body, Offset, Piece, Request.Timeout + Request.DrainAllowance);
      Inc(Offset, Piece);
    end;
    { the response head }
    Raw := '';
    FirstWait := Request.Timeout + Request.DrainAllowance;
    repeat
      N := Conn.RawRead(Buf, SizeOf(Buf), FirstWait);
      FirstWait := Request.Timeout;
      if N = 0 then
        Fail(False, 'connection closed before an answer');
      SetLength(Raw, Length(Raw) + N);
      Move(Buf, Raw[Length(Raw) - N + 1], N);
      Crlf := Pos(CR + LF + CR + LF, Raw);
      if Length(Raw) > MAX_HEAD then
        Fail(False, 'response head too large');
    until Crlf > 0;
    Conn.FPending := Copy(Raw, Crlf + 4, MaxInt);
    Line := Copy(Raw, 1, Crlf - 1);
    Lines := Line.Split([#13#10]);
    Line := Lines[0];
    Sp := Pos(' ', Line);
    if (Copy(Line, 1, 5) <> 'HTTP/') or (Sp = 0) or not ParseDecimal(Copy(Line, Sp + 1, 3), Code) or
      (Code < 100) or ((Length(Line) > Sp + 3) and (Line[Sp + 4] <> ' ')) then
      Fail(False, 'malformed status line');
    Result.Status := Code;
    Result.Headers := nil;
    Mode := bmClose;
    CLen := 0;
    for I := 1 to High(Lines) do
    begin
      Colon := Pos(':', Lines[I]);
      if Colon = 0 then
        Continue;
      Name := Trim(Copy(Lines[I], 1, Colon - 1));
      Value := Trim(Copy(Lines[I], Colon + 1, MaxInt));
      SetLength(Result.Headers, Length(Result.Headers) + 1);
      Result.Headers[High(Result.Headers)] := MakeHeader(Name, Value);
      Lower := LowerCase(Name);
      if (Lower = 'transfer-encoding') and (Pos('chunked', LowerCase(Value)) > 0) then
        Mode := bmChunked
      else if (Lower = 'content-length') and (Mode <> bmChunked) then
      begin
        if not ParseDecimal(Value, Idle) then
          Fail(False, 'malformed Content-Length');
        CLen := Idle;
        Mode := bmLength;
      end;
    end;
    if (Request.Method = 'HEAD') or (Result.Status = 204) or (Result.Status = 304) or
      (Result.Status div 100 = 1) then
      Mode := bmNone;
    Result.Body := TEVSocketBody.Create(Conn, Mode, CLen);
  except
    Conn.Free;
    raise;
  end;
end;

end.
