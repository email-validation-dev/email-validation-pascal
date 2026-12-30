{ The transport seam: a request in, a status, headers and a body reader out, or an ETransportError that says whether
  it was a timeout. The built-in transport (EmailValidation.Http) implements it; tests and callers can replace it. }
unit EmailValidation.Transport;

{$mode delphi}{$H+}

interface

uses
  SysUtils, ctypes, BaseUnix;

type
  TEVHeader = record
    Name: string;
    Value: string;
  end;
  TEVHeaders = array of TEVHeader;

  { One HTTP request. Timeout is in seconds: for a JSON call it bounds the whole attempt (Deadline, on the
    MonotonicSeconds clock, is when it ends); for a transfer (Transfer True, Deadline 0) it is an idle bound:
    connecting, and every wait for the next byte to send or receive. DrainAllowance is added to a wait for room in
    the send buffer and to the wait for the answer after the last body byte was handed over. ToString shows the
    method and URL only: the headers carry the key and the body a checked address. }
  TEVTransportRequest = record
    Method: string;
    URL: string;
    Headers: TEVHeaders;
    HasBody: Boolean;
    Body: RawByteString;
    Timeout: Double;
    Deadline: Double;
    Transfer: Boolean;
    DrainAllowance: Double;
    function ToString: string;
  end;

  { A response body, read in pieces. Read returns 0 at the end and raises ETransportError on a failure. The SDK frees
    the body when it is done, also unread (which must close the connection). }
  TEVResponseBody = class
  public
    function Read(var Buffer; Count: LongInt): LongInt; virtual; abstract;
  end;

  TEVTransportResponse = record
    Status: Integer;
    Headers: TEVHeaders;
    Body: TEVResponseBody;
  end;

  { No HTTP answer: a network failure, or a timeout when IsTimeout. }
  ETransportError = class(Exception)
  private
    FIsTimeout: Boolean;
  public
    constructor CreateKind(ATimeout: Boolean; const AMessage: string);
    property IsTimeout: Boolean read FIsTimeout;
  end;

  { Sends one request per call. It must never follow a redirect, never resend a request by itself, send every request
    on a fresh connection that is not reused, and honour Timeout and Deadline. }
  TEVTransport = class
  public
    function Send(const Request: TEVTransportRequest): TEVTransportResponse; virtual; abstract;
  end;

  { A body held in memory (fake transports, tests). }
  TEVBytesBody = class(TEVResponseBody)
  private
    FData: RawByteString;
    FPos: Integer;
  public
    constructor Create(const AData: RawByteString);
    function Read(var Buffer; Count: LongInt): LongInt; override;
  end;

function MakeHeader(const Name, Value: string): TEVHeader;
{ The values of every header called Name (any case), joined with ', '; empty when there is none. }
function HeaderValue(const Headers: TEVHeaders; const Name: string): string;
function HasHeader(const Headers: TEVHeaders; const Name: string): Boolean;
{ Seconds on a clock that never goes back. }
function MonotonicSeconds: Double;

implementation

function TEVTransportRequest.ToString: string;
begin
  Result := Method + ' ' + URL;
end;

constructor ETransportError.CreateKind(ATimeout: Boolean; const AMessage: string);
begin
  inherited Create(AMessage);
  FIsTimeout := ATimeout;
end;

constructor TEVBytesBody.Create(const AData: RawByteString);
begin
  inherited Create;
  FData := AData;
  FPos := 0;
end;

function TEVBytesBody.Read(var Buffer; Count: LongInt): LongInt;
begin
  Result := Length(FData) - FPos;
  if Result > Count then
    Result := Count;
  if Result > 0 then
  begin
    Move(FData[FPos + 1], Buffer, Result);
    Inc(FPos, Result);
  end;
end;

function MakeHeader(const Name, Value: string): TEVHeader;
begin
  Result.Name := Name;
  Result.Value := Value;
end;

function HeaderValue(const Headers: TEVHeaders; const Name: string): string;
var
  H: TEVHeader;
begin
  Result := '';
  for H in Headers do
    if SameText(H.Name, Name) then
    begin
      if Result <> '' then
        Result := Result + ', ';
      Result := Result + H.Value;
    end;
end;

function HasHeader(const Headers: TEVHeaders; const Name: string): Boolean;
var
  H: TEVHeader;
begin
  for H in Headers do
    if SameText(H.Name, Name) then
      Exit(True);
  Result := False;
end;

const
  CLOCK_MONOTONIC_ID = {$ifdef darwin}6{$else}1{$endif};
  NANOSECOND: Double = 1e-9;

function clock_gettime(Clock: cint; Tp: PTimeSpec): cint; cdecl; external 'c';

function MonotonicSeconds: Double;
var
  Ts: TimeSpec;
begin
  clock_gettime(CLOCK_MONOTONIC_ID, @Ts);
  Result := Ts.tv_nsec;
  Result := Ts.tv_sec + Result * NANOSECOND;
end;

end.
