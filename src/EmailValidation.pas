{ The email-validation.org API client: validate addresses, read credits, usage and service status, and run bulk jobs.
  Construct one TEmailValidationClient and share it; every call is synchronous and raises an EEmailValidationError
  subclass (EmailValidation.Errors) on failure. Records come from EmailValidation.Models, constants from
  EmailValidation.Vocabulary, webhook checks from EmailValidation.Webhooks. }
unit EmailValidation;

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, Math, DateUtils, BaseUnix, fpjson,
  EmailValidation.Vocabulary, EmailValidation.Errors, EmailValidation.Models, EmailValidation.Transport,
  EmailValidation.Http;

const
  USER_AGENT = 'email-validation-pascal/' + SDK_VERSION + ' (fpc ' + {$I %FPCVERSION%} + ')';
  { The most of an error answer's body that is read: enough for any error JSON, never a whole file. }
  ERROR_BODY_CAP = 64 * 1024;

type
  TEVNullableDouble = TEVNullable<Double>;
  { Waits Seconds (injectable so tests record waits instead of sleeping). }
  TEVSleepProc = procedure(Seconds: Double) of object;
  { The current time in UTC (injectable so tests read Retry-After dates against a fixed now). }
  TEVClockFunc = function: TDateTime of object;

  { Client options; start from DefaultClientOptions. Timeout is in seconds per attempt: it bounds a JSON call as a
    whole and is an idle bound for transfers (file uploads, results, downloads). Transport: nil for the built-in one;
    one you pass stays yours (the client never frees it). }
  TEVClientOptions = record
    BaseUrl: string;
    Timeout: Double;
    MaxRetries: Integer;
    MaxRetryWait: Double;
    Transport: TEVTransport;
    Sleep: TEVSleepProc;
    Clock: TEVClockFunc;
  end;

  { RequestTimeout (seconds, > 0) replaces the client's Timeout for one call; unset: the client's. }
  TEVCallOptions = record
    RequestTimeout: TEVNullableDouble;
  end;

  { Timeout is the time in seconds the service may spend on the check (5 to 15, server default 10); keep the
    client's Timeout a few seconds above it. }
  TEVValidateOptions = record
    IpAddress: TEVNullableString;
    Timeout: TEVNullableInt;
    Fresh: TEVNullableBool;
    RequestTimeout: TEVNullableDouble;
  end;

  { FromDate and ToDate as YYYY-MM-DD (UTC); GroupBy 'day' (default) or 'key'. }
  TEVUsageOptions = record
    FromDate: TEVNullableString;
    ToDate: TEVNullableString;
    GroupBy: TEVNullableString;
    RequestTimeout: TEVNullableDouble;
  end;

  TEVBulkInputKind = (bikNone, bikEmails, bikFile);

  { What a bulk job checks: a list of addresses (sent as JSON) or a file body (sent as it is). Make one with
    BulkEmails, BulkText, BulkBytes, BulkFromFile or BulkFromStream. }
  TEVBulkInput = record
    Kind: TEVBulkInputKind;
    Emails: array of string;
    Body: RawByteString;
  end;

  { Column: the address column, a number from 1 to 512 or a header name. ContentType of a file: text/csv (default)
    or text/plain. Start: the server default is True. IdempotencyKey (1 to 255 visible ASCII characters, no personal
    data): your own key for this list, the same each time you send the same list, such as the SHA-256 of the file;
    within 24 hours the API answers with the first job and charges nothing again. Unset, each call sends a new random
    key, which protects only that call's own retries. }
  TEVBulkCreateOptions = record
    ContentType: TEVNullableString;
    Column: TEVNullableString;
    HasHeader: TEVNullableBool;
    Start: TEVNullableBool;
    WebhookEndpointId: TEVNullableString;
    RequestTimeout: TEVNullableDouble;
    IdempotencyKey: TEVNullableString;
  end;

  TEVResultsFilterKind = (rfkUnset, rfkAll, rfkStatus, rfkStatuses);

  { Which rows of the results: FilterAll, FilterStatus('valid') or FilterStatuses(['valid', 'catch_all']). }
  TEVResultsFilter = record
    Kind: TEVResultsFilterKind;
    Values: array of string;
  end;

  { Columns: 'original' (default) or 'email_only'. EscapeFormulas: the server default is True. Range: e.g.
    'bytes=0-1048575' (only for the shapes the API serves in parts). }
  TEVResultsOptions = record
    Filter: TEVResultsFilter;
    Columns: TEVNullableString;
    EscapeFormulas: TEVNullableBool;
    Range: TEVNullableString;
    RequestTimeout: TEVNullableDouble;
  end;

  { Resume (default True): continue this job's partial file beside Path. }
  TEVDownloadOptions = record
    Filter: TEVResultsFilter;
    Columns: TEVNullableString;
    EscapeFormulas: TEVNullableBool;
    Resume: TEVNullableBool;
    RequestTimeout: TEVNullableDouble;
  end;

  TEVProgressProc = procedure(const Job: TEVBulkJob) of object;

  { Interval between polls in seconds (default 5, at least 1); Timeout: give up after this many seconds (default:
    never). }
  TEVWaitOptions = record
    Interval: TEVNullableDouble;
    Timeout: TEVNullableDouble;
    OnProgress: TEVProgressProc;
    RequestTimeout: TEVNullableDouble;
  end;

  TEmailValidationClient = class;

  { Bulk jobs: Client.Bulk. }
  TEVBulk = class
  private
    FClient: TEmailValidationClient;
    function JobPath(const JobId, Suffix: string): string;
    function ResultsQuery(const Filter: TEVResultsFilter; const Columns: TEVNullableString;
      const Escape: TEVNullableBool): string;
    function OpenResults(const JobId: string; const Options: TEVResultsOptions;
      Accept416: Boolean): TEVTransportResponse;
  public
    constructor Create(AClient: TEmailValidationClient);
    { Uploads a list or a file and creates the job (HTTP 202). }
    function CreateJob(const Input: TEVBulkInput): TEVBulkJob; overload;
    function CreateJob(const Input: TEVBulkInput; const Options: TEVBulkCreateOptions): TEVBulkJob; overload;
    function Get(const JobId: string): TEVBulkJob; overload;
    function Get(const JobId: string; const Options: TEVCallOptions): TEVBulkJob; overload;
    function Start(const JobId: string): TEVBulkJob; overload;
    function Start(const JobId: string; const Options: TEVCallOptions): TEVBulkJob; overload;
    function Cancel(const JobId: string): TEVBulkJob; overload;
    function Cancel(const JobId: string; const Options: TEVCallOptions): TEVBulkJob; overload;
    { Polls until the job ends (or waits in ready with an error code). Call Start first for a job created with
      Start False. }
    function Wait(const JobId: string): TEVBulkJob; overload;
    function Wait(const JobId: string; const Options: TEVWaitOptions): TEVBulkJob; overload;
    { The results CSV, byte for byte. }
    function Results(const JobId: string): RawByteString; overload;
    function Results(const JobId: string; const Options: TEVResultsOptions): RawByteString; overload;
    { Streams the results CSV into Dest as it arrives; returns the number of bytes written. }
    function ResultsTo(const JobId: string; Dest: TStream; const Options: TEVResultsOptions): Int64;
    { Downloads the results into the file Path (through a partial file beside it that a later call resumes);
      returns the file's length. }
    function Download(const JobId, Path: string): Int64; overload;
    function Download(const JobId, Path: string; const Options: TEVDownloadOptions): Int64; overload;
  end;

  TEmailValidationClient = class
  private
    FApiKey: string;
    FBaseUrl: string;
    FTimeout: Double;
    FMaxRetries: Integer;
    FMaxRetryWait: Double;
    FTransport: TEVTransport;
    FOwnsTransport: Boolean;
    FSleep: TEVSleepProc;
    FClock: TEVClockFunc;
    FBulk: TEVBulk;
    procedure RealSleep(Seconds: Double);
    function RealClock: TDateTime;
    function AttemptTimeout(const RequestTimeout: TEVNullableDouble): Double;
    function Execute(const Method, PathQuery: string; HasBody: Boolean; const Body: RawByteString;
      const ContentType, Accept: string; const Extra: TEVHeaders; Transfer: Boolean;
      const RequestTimeout: TEVNullableDouble; Accept416: Boolean; var Attempt: Integer;
      out Deadline: Double): TEVTransportResponse;
    function ReadAll(var Response: TEVTransportResponse; Deadline: Double; Limit: Int64 = 0): RawByteString;
    function JsonCall(const Method, PathQuery: string; HasBody: Boolean; const Body: RawByteString;
      const ContentType: string; Transfer: Boolean; const RequestTimeout: TEVNullableDouble;
      const Extra: TEVHeaders = nil): TJSONObject;
    function BuildError(const Response: TEVTransportResponse; const Body: RawByteString): EEmailValidationError;
    function QuotesRequest(const Text: string): Boolean;
    function WithoutKey(const Headers: TEVHeaders): TEVHeaders;
  public
    constructor Create(const ApiKey: string); overload;
    constructor Create(const ApiKey: string; const Options: TEVClientOptions); overload;
    destructor Destroy; override;
    { The base URL and options; never the key. }
    function ToString: string; override;
    { Validates one address (always a POST: the address never goes in a URL). }
    function Validate(const Email: string): TEVValidationResult; overload;
    function Validate(const Email: string; const Options: TEVValidateOptions): TEVValidationResult; overload;
    function Credits: TEVCredits; overload;
    function Credits(const Options: TEVCallOptions): TEVCredits; overload;
    function Usage: TEVUsage; overload;
    function Usage(const Options: TEVUsageOptions): TEVUsage; overload;
    function Status: TEVServiceStatus; overload;
    function Status(const Options: TEVCallOptions): TEVServiceStatus; overload;
    property Bulk: TEVBulk read FBulk;
  end;

function DefaultClientOptions: TEVClientOptions;
function SomeStr(const Value: string): TEVNullableString;
function SomeInt(Value: Int64): TEVNullableInt;
function SomeBool(Value: Boolean): TEVNullableBool;
function SomeDouble(Value: Double): TEVNullableDouble;
function BulkEmails(const Emails: array of string): TEVBulkInput;
{ File content as text (sent as UTF-8 bytes). A string is always content, never a path: see BulkFromFile. }
function BulkText(const Content: RawByteString): TEVBulkInput;
function BulkBytes(const Content: TBytes): TEVBulkInput;
{ Reads the file at Path now. }
function BulkFromFile(const Path: string): TEVBulkInput;
{ Reads Stream to its end now (the upload needs a known length and is re-sent as is on a retry). }
function BulkFromStream(Stream: TStream): TEVBulkInput;
function FilterAll: TEVResultsFilter;
function FilterStatus(const Status: string): TEVResultsFilter;
function FilterStatuses(const Statuses: array of string): TEVResultsFilter;
{ Whole seconds from a Retry-After value (digits, or an HTTP date against NowUtc); False when it is neither. }
function ParseRetryAfter(const Value: string; NowUtc: TDateTime; out Seconds: Int64): Boolean;
{ Raises EEmailValidationArgumentError when a base URL would be refused. }
procedure CheckBaseUrl(const Url: string);
{ Whether a partial file Download found (its lstat) may be continued: a regular file with one name, owned by EUid.
  Used by Download with the process's effective user id. }
function PartContinuable(const St: Stat; EUid: TUid): Boolean;

implementation

function realpath(Path: PAnsiChar; Resolved: PAnsiChar): PAnsiChar; cdecl; external 'c';
function fchmod(Fd: cint; Mode: TMode): cint; cdecl; external 'c';

{ open(2) flags BaseUnix does not name (POSIX.1-2008) }
const
{$if defined(DARWIN)}
  OPEN_NOFOLLOW = $100;
  OPEN_CLOEXEC = $1000000;
{$elseif defined(LINUX) and (defined(CPUX86_64) or defined(CPUI386))}
  OPEN_NOFOLLOW = $20000;
  OPEN_CLOEXEC = $80000;
{$elseif defined(LINUX) and (defined(CPUAARCH64) or defined(CPUARM))}
  OPEN_NOFOLLOW = $8000;
  OPEN_CLOEXEC = $80000;
{$else}
  {$error The bulk download needs the O_NOFOLLOW and O_CLOEXEC values of this system.}
{$endif}

procedure ArgError(const Msg: string);
begin
  raise EEmailValidationArgumentError.Create(Msg);
end;

function SomeStr(const Value: string): TEVNullableString;
begin
  Result.HasValue := True;
  Result.Value := Value;
end;

function SomeInt(Value: Int64): TEVNullableInt;
begin
  Result.HasValue := True;
  Result.Value := Value;
end;

function SomeBool(Value: Boolean): TEVNullableBool;
begin
  Result.HasValue := True;
  Result.Value := Value;
end;

function SomeDouble(Value: Double): TEVNullableDouble;
begin
  Result.HasValue := True;
  Result.Value := Value;
end;

function DefaultClientOptions: TEVClientOptions;
begin
  Result := Default(TEVClientOptions);
  Result.BaseUrl := DEFAULT_BASE_URL;
  Result.Timeout := 30;
  Result.MaxRetries := 2;
  Result.MaxRetryWait := 10;
end;

function BulkEmails(const Emails: array of string): TEVBulkInput;
var
  I: Integer;
begin
  Result := Default(TEVBulkInput);
  Result.Kind := bikEmails;
  SetLength(Result.Emails, Length(Emails));
  for I := 0 to High(Emails) do
    Result.Emails[I] := Emails[I];
end;

function BulkText(const Content: RawByteString): TEVBulkInput;
begin
  Result := Default(TEVBulkInput);
  Result.Kind := bikFile;
  Result.Body := Content;
end;

function BulkBytes(const Content: TBytes): TEVBulkInput;
begin
  Result := Default(TEVBulkInput);
  Result.Kind := bikFile;
  SetLength(Result.Body, Length(Content));
  if Length(Content) > 0 then
    Move(Content[0], Result.Body[1], Length(Content));
end;

function BulkFromStream(Stream: TStream): TEVBulkInput;
var
  Buf: array[0..65535] of Byte;
  N: LongInt;
  Mem: TMemoryStream;
begin
  if Stream = nil then
    ArgError('BulkFromStream needs a stream');
  Mem := TMemoryStream.Create;
  try
    repeat
      N := Stream.Read(Buf, SizeOf(Buf));
      if N > 0 then
        Mem.WriteBuffer(Buf, N);
    until N <= 0;
    Result := Default(TEVBulkInput);
    Result.Kind := bikFile;
    SetLength(Result.Body, Mem.Size);
    if Mem.Size > 0 then
      Move(Mem.Memory^, Result.Body[1], Mem.Size);
  finally
    Mem.Free;
  end;
end;

function BulkFromFile(const Path: string): TEVBulkInput;
var
  F: TFileStream;
begin
  F := TFileStream.Create(Path, fmOpenRead or fmShareDenyWrite);
  try
    Result := BulkFromStream(F);
  finally
    F.Free;
  end;
end;

function FilterAll: TEVResultsFilter;
begin
  Result := Default(TEVResultsFilter);
  Result.Kind := rfkAll;
  Result.Values := ['all'];
end;

function FilterStatus(const Status: string): TEVResultsFilter;
begin
  Result := Default(TEVResultsFilter);
  Result.Kind := rfkStatus;
  Result.Values := [Status];
end;

function FilterStatuses(const Statuses: array of string): TEVResultsFilter;
var
  I: Integer;
begin
  Result := Default(TEVResultsFilter);
  Result.Kind := rfkStatuses;
  SetLength(Result.Values, Length(Statuses));
  for I := 0 to High(Statuses) do
    Result.Values[I] := Statuses[I];
end;

{ --- checks --- }

function IsHex(C: Char): Boolean;
begin
  Result := C in ['0'..'9', 'a'..'f', 'A'..'F'];
end;

procedure CheckBaseUrl(const Url: string);
const
  BAD = 'base_url must start with https:// (or http:// to localhost, 127.0.0.1 or [::1]) and name a host';
  LOOPBACK: array[0..2] of string = ('localhost', '127.0.0.1', '[::1]');
var
  Rest, Authority, Host, Decoded, LocalHost: string;
  I, Cut, At, Close: Integer;
  HasReal: Boolean;
  C: Char;
begin
  { no space or control character anywhere: the path and query go on the request line as they are }
  for C in Url do
    if (Ord(C) <= $20) or (Ord(C) = $7F) then
      ArgError(BAD);
  if Copy(Url, 1, 8) = 'https://' then
    Rest := Copy(Url, 9, MaxInt)
  else if Copy(Url, 1, 7) = 'http://' then
  begin
    Rest := Copy(Url, 8, MaxInt);
    LocalHost := '';
    for Host in LOOPBACK do
      if Copy(Rest, 1, Length(Host)) = Host then
        LocalHost := Host;
    if LocalHost = '' then
      ArgError(BAD);
    I := Length(LocalHost) + 1;
    if (I <= Length(Rest)) and (Rest[I] = ':') then
    begin
      Inc(I);
      while (I <= Length(Rest)) and (Rest[I] in ['0'..'9']) do
        Inc(I);
    end;
    if (I <= Length(Rest)) and (Rest[I] <> '/') then
      ArgError(BAD);
  end
  else
    ArgError(BAD);
  Cut := Length(Rest) + 1;
  for I := 1 to Length(Rest) do
    if Rest[I] in ['/', '\', '?', '#'] then
    begin
      Cut := I;
      Break;
    end;
  Authority := Copy(Rest, 1, Cut - 1);
  At := 0;
  for I := 1 to Length(Authority) do
    if Authority[I] = '@' then
      At := I;
  Authority := Copy(Authority, At + 1, MaxInt);
  if (Authority <> '') and (Authority[1] = '[') then
  begin
    Close := Pos(']', Authority);
    if Close = 0 then
      ArgError(BAD);
    Host := Copy(Authority, 2, Close - 2);
  end
  else
  begin
    Close := Pos(':', Authority);
    if Close > 0 then
      Host := Copy(Authority, 1, Close - 1)
    else
      Host := Authority;
  end;
  Decoded := '';
  I := 1;
  while I <= Length(Host) do
  begin
    if Host[I] = '%' then
    begin
      if (I + 2 > Length(Host)) or not IsHex(Host[I + 1]) or not IsHex(Host[I + 2]) then
        ArgError(BAD);
      Decoded := Decoded + Chr(StrToInt('$' + Copy(Host, I + 1, 2)));
      Inc(I, 3);
    end
    else
    begin
      Decoded := Decoded + Host[I];
      Inc(I);
    end;
  end;
  HasReal := False;
  for C in Decoded do
  begin
    if (Ord(C) <= $20) or (Ord(C) = $7F) then
      ArgError(BAD);
    if not (C in ['.', ':']) then
      HasReal := True;
  end;
  if not HasReal then
    ArgError(BAD);
end;

procedure CheckApiKey(const Key: string);
var
  C: Char;
begin
  if Key = '' then
    ArgError('api_key is required');
  for C in Key do
    if (C < '!') or (C > '~') then
      ArgError('api_key must hold visible ASCII characters only, without whitespace');
end;

procedure CheckSeconds(const Name: string; Value: Double);
begin
  if IsNan(Value) or IsInfinite(Value) or (Value <= 0) then
    ArgError(Name + ' must be a finite number of seconds above 0');
end;

procedure CheckJobId(const JobId: string);
var
  I: Integer;
begin
  if (Length(JobId) <> 26) or (Copy(JobId, 1, 4) <> 'job_') then
    raise EInvalidRequestError.CreateError(0, 'invalid_request', MSG_BAD_JOB_ID, '');
  for I := 5 to 26 do
    if not (JobId[I] in ['0'..'9', 'A'..'Z', 'a'..'z']) then
      raise EInvalidRequestError.CreateError(0, 'invalid_request', MSG_BAD_JOB_ID, '');
end;

procedure CheckFilter(const F: TEVResultsFilter);
var
  S: string;
begin
  case F.Kind of
    rfkUnset, rfkAll: ;
    rfkStatus:
      if (Length(F.Values) <> 1) or not IsStatus(F.Values[0]) then
        ArgError('filter must be all or one of the five statuses');
    rfkStatuses:
      begin
        if Length(F.Values) = 0 then
          ArgError('filter must list at least one status');
        for S in F.Values do
          if not IsStatus(S) then
            ArgError('filter lists only the five statuses (all stands alone)');
      end;
  end;
end;

function Encode(const S: string): string;
var
  C: Char;
begin
  Result := '';
  for C in S do
    if C in ['A'..'Z', 'a'..'z', '0'..'9', '-', '.', '_', '~'] then
      Result := Result + C
    else
      Result := Result + '%' + IntToHex(Ord(C), 2);
end;

procedure AddQuery(var Q: string; const Name, Value: string);
begin
  if Q = '' then
    Q := '?'
  else
    Q := Q + '&';
  Q := Q + Name + '=' + Encode(Value);
end;

function BoolText(B: Boolean): string;
begin
  if B then
    Result := 'true'
  else
    Result := 'false';
end;

function Compact(Obj: TJSONData): RawByteString;
begin
  Result := Obj.FormatJSON([foSingleLineArray, foSingleLineObject, foSkipWhiteSpace]);
end;

{ --- Retry-After --- }

function MonthIndex(const S: string): Integer;
const
  MONTHS: array[1..12] of string = ('Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov',
    'Dec');
var
  I: Integer;
begin
  for I := 1 to 12 do
    if MONTHS[I] = S then
      Exit(I);
  Result := 0;
end;

function AllDigits(const S: string): Boolean;
var
  C: Char;
begin
  for C in S do
    if not (C in ['0'..'9']) then
      Exit(False);
  Result := S <> '';
end;

function ParseClock(const S: string; out H, M, Sec: Integer): Boolean;
begin
  Result := (Length(S) = 8) and (S[3] = ':') and (S[6] = ':') and AllDigits(Copy(S, 1, 2)) and
    AllDigits(Copy(S, 4, 2)) and AllDigits(Copy(S, 7, 2));
  if Result then
  begin
    H := StrToInt(Copy(S, 1, 2));
    M := StrToInt(Copy(S, 4, 2));
    Sec := StrToInt(Copy(S, 7, 2));
  end;
end;

function HttpDate(const Value: string; NowUtc: TDateTime; out When: TDateTime): Boolean;
var
  P, D: TStringArray;
  Day, Mon, Year, H, M, S, N: Integer;
begin
  Result := False;
  P := Value.Split([' '], TStringSplitOptions.ExcludeEmpty);
  N := Length(P);
  if (N >= 5) and (N <= 6) and (Length(P[0]) = 4) and (P[0][4] = ',') then
  begin
    { IMF-fixdate: Sun, 06 Nov 1994 08:49:37 GMT }
    if (N = 6) and (P[5] <> 'GMT') then
      Exit;
    if (Length(P[1]) <> 2) or not AllDigits(P[1]) or (Length(P[3]) <> 4) or not AllDigits(P[3]) then
      Exit;
    Day := StrToInt(P[1]);
    Mon := MonthIndex(P[2]);
    Year := StrToInt(P[3]);
    if not ParseClock(P[4], H, M, S) then
      Exit;
  end
  else if (N >= 3) and (N <= 4) and (Length(P[0]) > 4) and (P[0][Length(P[0])] = ',') then
  begin
    { RFC 850: Sunday, 06-Nov-94 08:49:37 GMT }
    if (N = 4) and (P[3] <> 'GMT') then
      Exit;
    D := P[1].Split(['-']);
    if (Length(D) <> 3) or (Length(D[0]) <> 2) or not AllDigits(D[0]) or (Length(D[2]) <> 2) or
      not AllDigits(D[2]) then
      Exit;
    Day := StrToInt(D[0]);
    Mon := MonthIndex(D[1]);
    Year := 1900 + StrToInt(D[2]);
    while Year < YearOf(NowUtc) - 50 do
      Inc(Year, 100);
    if not ParseClock(P[2], H, M, S) then
      Exit;
  end
  else if (N = 5) and (Length(P[0]) = 3) then
  begin
    { asctime: Sun Nov  6 08:49:37 1994 }
    if (Length(P[2]) > 2) or not AllDigits(P[2]) or (Length(P[4]) <> 4) or not AllDigits(P[4]) then
      Exit;
    Mon := MonthIndex(P[1]);
    Day := StrToInt(P[2]);
    Year := StrToInt(P[4]);
    if not ParseClock(P[3], H, M, S) then
      Exit;
  end
  else
    Exit;
  if (Mon = 0) or not IsValidDate(Year, Mon, Day) or (H > 23) or (M > 59) or (S > 60) then
    Exit;
  if S = 60 then
    S := 59;
  When := EncodeDateTime(Year, Mon, Day, H, M, S, 0);
  Result := True;
end;

function ParseRetryAfter(const Value: string; NowUtc: TDateTime; out Seconds: Int64): Boolean;
var
  V: string;
  C: Char;
  When: TDateTime;
  Ms: Int64;
begin
  Seconds := 0;
  V := Trim(Value);
  if V = '' then
    Exit(False);
  if AllDigits(V) then
  begin
    Seconds := 0;
    for C in V do
    begin
      if Seconds > (High(Int64) - 9) div 10 then
      begin
        Seconds := High(Int64);
        Exit(True);
      end;
      Seconds := Seconds * 10 + (Ord(C) - Ord('0'));
    end;
    Exit(True);
  end;
  if not HttpDate(V, NowUtc, When) then
    Exit(False);
  Ms := Round((When - NowUtc) * MSecsPerDay);
  if Ms <= 0 then
    Seconds := 0
  else
    Seconds := (Ms + 999) div 1000;
  Result := True;
end;

{ --- client --- }

constructor TEmailValidationClient.Create(const ApiKey: string);
begin
  Create(ApiKey, DefaultClientOptions);
end;

constructor TEmailValidationClient.Create(const ApiKey: string; const Options: TEVClientOptions);
begin
  inherited Create;
  CheckApiKey(ApiKey);
  CheckBaseUrl(Options.BaseUrl);
  CheckSeconds('timeout', Options.Timeout);
  if IsNan(Options.MaxRetryWait) then
    ArgError('max_retry_wait must be a number of seconds');
  FApiKey := ApiKey;
  FBaseUrl := Options.BaseUrl;
  while (FBaseUrl <> '') and (FBaseUrl[Length(FBaseUrl)] = '/') do
    SetLength(FBaseUrl, Length(FBaseUrl) - 1);
  FTimeout := Options.Timeout;
  FMaxRetries := Max(0, Options.MaxRetries);
  FMaxRetryWait := Max(0.0, Options.MaxRetryWait);
  FTransport := Options.Transport;
  FOwnsTransport := FTransport = nil;
  if FOwnsTransport then
    FTransport := TEVHttpTransport.Create;
  FSleep := Options.Sleep;
  if not Assigned(FSleep) then
    FSleep := RealSleep;
  FClock := Options.Clock;
  if not Assigned(FClock) then
    FClock := RealClock;
  FBulk := TEVBulk.Create(Self);
end;

destructor TEmailValidationClient.Destroy;
begin
  FBulk.Free;
  if FOwnsTransport then
    FTransport.Free;
  inherited Destroy;
end;

function TEmailValidationClient.ToString: string;
begin
  Result := Format('TEmailValidationClient(base_url=%s, timeout=%g, max_retries=%d, max_retry_wait=%g, ' +
    'api_key=[redacted])', [FBaseUrl, FTimeout, FMaxRetries, FMaxRetryWait]);
end;

procedure TEmailValidationClient.RealSleep(Seconds: Double);
begin
  if Seconds > 0 then
    SysUtils.Sleep(Round(Seconds * 1000));
end;

function TEmailValidationClient.RealClock: TDateTime;
begin
  Result := LocalTimeToUniversal(Now);
end;

function TEmailValidationClient.AttemptTimeout(const RequestTimeout: TEVNullableDouble): Double;
begin
  Result := FTimeout;
  if RequestTimeout.HasValue then
  begin
    CheckSeconds('request_timeout', RequestTimeout.Value);
    Result := RequestTimeout.Value;
  end;
end;

function Backoff(Attempt: Integer): Double;
var
  Base: Double;
begin
  Base := Min(8.0, 0.5 * Power(2, Attempt));
  Result := Base / 2 + Random * Base / 2;
end;

{ The whole body (Limit > 0: at most its first Limit bytes, the rest left unread), by Deadline when it is set. The
  buffer grows by doubling and is trimmed once at the end. }
function TEmailValidationClient.ReadAll(var Response: TEVTransportResponse; Deadline: Double;
  Limit: Int64): RawByteString;
var
  Buf: array[0..16383] of Byte;
  N, Want: LongInt;
  Len: Int64;
begin
  Result := '';
  Len := 0;
  repeat
    if (Limit > 0) and (Len >= Limit) then
      Break;
    if (Deadline > 0) and (MonotonicSeconds > Deadline) then
      raise ETransportError.CreateKind(True, 'timed out');
    Want := SizeOf(Buf);
    if (Limit > 0) and (Limit - Len < Want) then
      Want := Limit - Len;
    N := Response.Body.Read(Buf, Want);
    if N > 0 then
    begin
      if Len + N > Length(Result) then
        SetLength(Result, Max(Len + N, Max(Int64(SizeOf(Buf)), 2 * Int64(Length(Result)))));
      Move(Buf, Result[Len + 1], N);
      Inc(Len, N);
    end;
  until N <= 0;
  SetLength(Result, Len);
end;

{ Whether a text holds 12 characters of the key in a row, a shorter key as a whole, or an address (@, or the %40 a URL
  has for it): a proxy in front of the API can repeat the request, and an error's text ends in logs. }
function TEmailValidationClient.QuotesRequest(const Text: string): Boolean;
var
  I, Run: Integer;
begin
  if (Pos('@', Text) > 0) or (Pos('%40', Text) > 0) then
    Exit(True);
  Run := Min(12, Length(FApiKey));
  for I := 1 to Length(FApiKey) - Run + 1 do
    if Pos(Copy(FApiKey, I, Run), Text) > 0 then
      Exit(True);
  Result := False;
end;

{ The headers that quote neither the key nor an address: a request id goes into errors. }
function TEmailValidationClient.WithoutKey(const Headers: TEVHeaders): TEVHeaders;
var
  H: TEVHeader;
begin
  Result := nil;
  for H in Headers do
    if not QuotesRequest(H.Value) then
      Result := Result + [H];
end;

{ A message or request id that quotes the key or an address is left out. }
function TEmailValidationClient.BuildError(const Response: TEVTransportResponse;
  const Body: RawByteString): EEmailValidationError;
var
  Data: TJSONData;
  Err, Item: TJSONData;
  Code, Msg, RequestId: string;
  HasRetry: Boolean;
  Retry: Int64;
  I: Integer;
  Known: Boolean;
begin
  Code := 'unexpected_response';
  Msg := Format('Unexpected HTTP %d from the API.', [Response.Status]);
  RequestId := HeaderValue(Response.Headers, 'x-request-id');
  Data := ParseStrictJSON(Body);
  try
    if (Data <> nil) and (Data.JSONType = jtObject) then
    begin
      Err := TJSONObject(Data).Find('error');
      if (Err <> nil) and (Err.JSONType = jtObject) then
      begin
        Item := TJSONObject(Err).Find('code');
        Known := False;
        if (Item <> nil) and (Item.JSONType = jtString) then
          for I := 0 to High(ERROR_CODES) do
            if ERROR_CODES[I] = Item.AsString then
              Known := True;
        if Known then
        begin
          Code := Item.AsString;
          Msg := Code;
          Item := TJSONObject(Err).Find('message');
          if (Item <> nil) and (Item.JSONType = jtString) and not QuotesRequest(Item.AsString) then
            Msg := Item.AsString;
        end;
        Item := TJSONObject(Err).Find('request_id');
        if (Item <> nil) and (Item.JSONType = jtString) and not QuotesRequest(Item.AsString) then
          RequestId := Item.AsString;
      end;
    end;
  finally
    Data.Free;
  end;
  HasRetry := ParseRetryAfter(HeaderValue(Response.Headers, 'retry-after'), FClock(), Retry);
  Result := ErrorClassForStatus(Response.Status).CreateError(Response.Status, Code, Msg, RequestId, HasRetry,
    Retry);
end;

{ Refuses a 2xx that is not CSV, unread: a proxy's web page must never be taken for the results file. }
procedure OnlyCsv(var Response: TEVTransportResponse);
var
  Kind, Said: string;
begin
  Kind := HeaderValue(Response.Headers, 'content-type');
  if Pos(';', Kind) > 0 then
    Kind := Copy(Kind, 1, Pos(';', Kind) - 1);
  Kind := LowerCase(Trim(Kind));
  if Kind = 'text/csv' then
    Exit;
  FreeAndNil(Response.Body);
  { any other header text is a stranger's and is not quoted }
  if (Kind = 'text/html') or (Kind = 'text/plain') or (Kind = 'application/json') then
    Said := Kind
  else if Kind = '' then
    Said := 'no content type'
  else
    Said := 'another type';
  raise EEmailValidationError.CreateError(Response.Status, 'unexpected_response',
    'The API answered with something other than CSV (HTTP ' + IntToStr(Response.Status) + ', ' + Said + ').',
    HeaderValue(Response.Headers, 'x-request-id'));
end;

function TEmailValidationClient.Execute(const Method, PathQuery: string; HasBody: Boolean;
  const Body: RawByteString; const ContentType, Accept: string; const Extra: TEVHeaders; Transfer: Boolean;
  const RequestTimeout: TEVNullableDouble; Accept416: Boolean; var Attempt: Integer;
  out Deadline: Double): TEVTransportResponse;
var
  Req: TEVTransportRequest;
  H: TEVHeader;
  Kept: TEVHeaders;
  Err: EEmailValidationError;
  ErrBody: RawByteString;
  Wait: Double;
  Keyed, Repeatable: Boolean;
begin
  Req := Default(TEVTransportRequest);
  Req.Method := Method;
  Req.URL := FBaseUrl + PathQuery;
  Req.HasBody := HasBody;
  Req.Body := Body;
  Req.Transfer := Transfer;
  Req.Timeout := AttemptTimeout(RequestTimeout);
  if HasBody then
    Req.DrainAllowance := Min(Length(Body), 4 * 1024 * 1024) / 131072;
  Req.Headers := [MakeHeader('Authorization', 'Bearer ' + FApiKey), MakeHeader('Accept', Accept),
    MakeHeader('User-Agent', USER_AGENT)];
  if HasBody then
    Req.Headers := Req.Headers + [MakeHeader('Content-Type', ContentType)];
  for H in Extra do
    Req.Headers := Req.Headers + [H];
  { only bulk create sends a key, which makes sending the request again safe }
  Keyed := HeaderValue(Extra, 'idempotency-key') <> '';
  repeat
    if Transfer then
      Req.Deadline := 0
    else
      Req.Deadline := MonotonicSeconds + Req.Timeout + Req.DrainAllowance;
    try
      Result := FTransport.Send(Req);
    except
      on E: ETransportError do
      begin
        if ((Method = 'GET') or Keyed) and (Attempt < FMaxRetries) then
        begin
          FSleep(Backoff(Attempt));
          Inc(Attempt);
          Continue;
        end;
        if E.IsTimeout then
          raise EConnectionError.CreateError(0, 'timeout', MSG_TIMEOUT, '')
        else
          raise EConnectionError.CreateError(0, 'connection_error', MSG_UNREACHABLE, '');
      end;
    end;
    { through a variable of its own: the function's result must not be the array it reads }
    Kept := WithoutKey(Result.Headers);
    Result.Headers := Kept;
    { the attempt's deadline goes back with the answer: reading its body is part of the same attempt }
    Deadline := Req.Deadline;
    if (Result.Status >= 200) and (Result.Status < 300) then
    begin
      if Accept = 'text/csv' then
        OnlyCsv(Result);
      Exit;
    end;
    if Accept416 and (Result.Status = 416) then
      Exit;
    try
      try
        ErrBody := ReadAll(Result, Req.Deadline, ERROR_BODY_CAP);
      except
        on ETransportError do
          ErrBody := '';
      end;
    finally
      FreeAndNil(Result.Body);
    end;
    Err := BuildError(Result, ErrBody);
    { a 409 with Retry-After: the first upload with this key is still being stored }
    { a 429 or 503 of a proxy or gateway does not say whether the API got the request: like no answer }
    Repeatable := ((Err.Code <> 'unexpected_response') and (Copy(Err.RequestId, 1, 4) = 'req_')) or
      (Method = 'GET') or Keyed;
    if ((((Result.Status = 429) or (Result.Status = 503)) and (Err.Code <> 'key_daily_cap') and Repeatable) or
      (Keyed and (Result.Status = 409) and Err.HasRetryAfter)) and (Attempt < FMaxRetries) then
    begin
      if Err.HasRetryAfter then
        Wait := Err.RetryAfter
      else
        Wait := Backoff(Attempt);
      if Wait <= FMaxRetryWait then
      begin
        Err.Free;
        FSleep(Wait);
        Inc(Attempt);
        Continue;
      end;
    end;
    raise Err;
  until False;
end;

function TEmailValidationClient.JsonCall(const Method, PathQuery: string; HasBody: Boolean;
  const Body: RawByteString; const ContentType: string; Transfer: Boolean;
  const RequestTimeout: TEVNullableDouble; const Extra: TEVHeaders): TJSONObject;
var
  Resp: TEVTransportResponse;
  Text: RawByteString;
  Data: TJSONData;
  Attempt: Integer;
  Deadline: Double;
begin
  Attempt := 0;
  repeat
    { Deadline is the attempt's own (0 for a transfer): the head's arrival never restarts it }
    Resp := Execute(Method, PathQuery, HasBody, Body, ContentType, 'application/json', Extra, Transfer,
      RequestTimeout, False, Attempt, Deadline);
    try
      try
        Text := ReadAll(Resp, Deadline);
      except
        on E: ETransportError do
        begin
          { no full answer: for a GET or a list with its key, another attempt (the same count as Execute's) }
          if ((Method = 'GET') or (HeaderValue(Extra, 'idempotency-key') <> '')) and (Attempt < FMaxRetries) then
          begin
            FSleep(Backoff(Attempt));
            Inc(Attempt);
            Continue;
          end;
          if E.IsTimeout then
            raise EConnectionError.CreateError(0, 'timeout', MSG_TIMEOUT, '')
          else
            raise EConnectionError.CreateError(0, 'connection_error', MSG_UNREACHABLE, '');
        end;
      end;
    finally
      FreeAndNil(Resp.Body);
    end;
    Data := ParseStrictJSON(Text);
    if (Data = nil) or (Data.JSONType <> jtObject) then
    begin
      Data.Free;
      raise EEmailValidationError.CreateError(Resp.Status, 'unexpected_response', MSG_NOT_JSON,
        HeaderValue(Resp.Headers, 'x-request-id'));
    end;
    Exit(TJSONObject(Data));
  until False;
end;

function TEmailValidationClient.Validate(const Email: string): TEVValidationResult;
begin
  Result := Validate(Email, Default(TEVValidateOptions));
end;

function TEmailValidationClient.Validate(const Email: string; const Options: TEVValidateOptions):
  TEVValidationResult;
var
  Req, Obj: TJSONObject;
  Body: RawByteString;
begin
  Req := TJSONObject.Create;
  try
    Req.Add('email', Email);
    if Options.IpAddress.HasValue then
      Req.Add('ip_address', Options.IpAddress.Value);
    if Options.Timeout.HasValue then
      Req.Add('timeout', Options.Timeout.Value);
    if Options.Fresh.HasValue then
      Req.Add('fresh', Options.Fresh.Value);
    Body := Compact(Req);
  finally
    Req.Free;
  end;
  Obj := JsonCall('POST', '/v1/validate', True, Body, 'application/json', False, Options.RequestTimeout);
  try
    Result := DecodeValidationResult(Obj);
  finally
    Obj.Free;
  end;
end;

function TEmailValidationClient.Credits: TEVCredits;
begin
  Result := Credits(Default(TEVCallOptions));
end;

function TEmailValidationClient.Credits(const Options: TEVCallOptions): TEVCredits;
var
  Obj: TJSONObject;
begin
  Obj := JsonCall('GET', '/v1/credits', False, '', '', False, Options.RequestTimeout);
  try
    Result := DecodeCredits(Obj);
  finally
    Obj.Free;
  end;
end;

function TEmailValidationClient.Usage: TEVUsage;
begin
  Result := Usage(Default(TEVUsageOptions));
end;

function TEmailValidationClient.Usage(const Options: TEVUsageOptions): TEVUsage;
var
  Q: string;
  Obj: TJSONObject;
begin
  Q := '';
  if Options.FromDate.HasValue then
    AddQuery(Q, 'from', Options.FromDate.Value);
  if Options.ToDate.HasValue then
    AddQuery(Q, 'to', Options.ToDate.Value);
  if Options.GroupBy.HasValue then
    AddQuery(Q, 'group_by', Options.GroupBy.Value);
  Obj := JsonCall('GET', '/v1/usage' + Q, False, '', '', False, Options.RequestTimeout);
  try
    Result := DecodeUsage(Obj);
  finally
    Obj.Free;
  end;
end;

function TEmailValidationClient.Status: TEVServiceStatus;
begin
  Result := Status(Default(TEVCallOptions));
end;

function TEmailValidationClient.Status(const Options: TEVCallOptions): TEVServiceStatus;
var
  Obj: TJSONObject;
begin
  Obj := JsonCall('GET', '/v1/status', False, '', '', False, Options.RequestTimeout);
  try
    Result := DecodeServiceStatus(Obj);
  finally
    Obj.Free;
  end;
end;

{ --- bulk --- }

constructor TEVBulk.Create(AClient: TEmailValidationClient);
begin
  inherited Create;
  FClient := AClient;
end;

function TEVBulk.JobPath(const JobId, Suffix: string): string;
begin
  CheckJobId(JobId);
  Result := '/v1/bulk/' + JobId + Suffix;
end;

{ The caller's Idempotency-Key, checked, or a new random one for this call. }
function ListKey(const Given: TEVNullableString): string;
var
  C: Char;
  B: Byte;
  Bytes: array[0..15] of Byte;
  Fd: cint;
  Got: TsSize;
begin
  if Given.HasValue then
  begin
    Result := Given.Value;
    if (Result = '') or (Length(Result) > 255) then
      ArgError('idempotency_key must be 1 to 255 visible ASCII characters without spaces');
    for C in Result do
      if (C < '!') or (C > '~') then
        ArgError('idempotency_key must be 1 to 255 visible ASCII characters without spaces');
    Exit;
  end;
  Got := -1;
  Fd := FpOpen('/dev/urandom', O_RDONLY or OPEN_CLOEXEC);
  if Fd >= 0 then
  begin
    Got := FpRead(Fd, Bytes, SizeOf(Bytes));
    FpClose(Fd);
  end;
  if Got <> SizeOf(Bytes) then
    ArgError('no secure random source for the Idempotency-Key: set your own idempotency_key');
  Result := '';
  for B in Bytes do
    Result := Result + LowerCase(IntToHex(B, 2));
end;

function TEVBulk.CreateJob(const Input: TEVBulkInput): TEVBulkJob;
begin
  Result := CreateJob(Input, Default(TEVBulkCreateOptions));
end;

function TEVBulk.CreateJob(const Input: TEVBulkInput; const Options: TEVBulkCreateOptions): TEVBulkJob;
var
  Q, CType: string;
  Body: RawByteString;
  Req, Obj: TJSONObject;
  Arr: TJSONArray;
  E: string;
  Extra: TEVHeaders;
begin
  CType := 'text/csv';
  if Options.ContentType.HasValue then
  begin
    CType := Options.ContentType.Value;
    if (CType <> 'text/csv') and (CType <> 'text/plain') then
      ArgError('content_type must be text/csv or text/plain');
  end;
  if Options.RequestTimeout.HasValue then
    CheckSeconds('request_timeout', Options.RequestTimeout.Value);
  Q := '';
  if Options.Column.HasValue then
    AddQuery(Q, 'column', Options.Column.Value);
  if Options.HasHeader.HasValue then
    AddQuery(Q, 'has_header', BoolText(Options.HasHeader.Value));
  if Options.Start.HasValue then
    AddQuery(Q, 'start', BoolText(Options.Start.Value));
  if Options.WebhookEndpointId.HasValue then
    AddQuery(Q, 'webhook_endpoint_id', Options.WebhookEndpointId.Value);
  Extra := [MakeHeader('Idempotency-Key', ListKey(Options.IdempotencyKey))];
  case Input.Kind of
    bikEmails:
      begin
        if Options.ContentType.HasValue then
          ArgError('content_type applies to a file, not to a list of addresses');
        Req := TJSONObject.Create;
        try
          Arr := TJSONArray.Create;
          for E in Input.Emails do
            Arr.Add(E);
          Req.Add('emails', Arr);
          Body := Compact(Req);
        finally
          Req.Free;
        end;
        Obj := FClient.JsonCall('POST', '/v1/bulk' + Q, True, Body, 'application/json', False,
          Options.RequestTimeout, Extra);
      end;
    bikFile:
      Obj := FClient.JsonCall('POST', '/v1/bulk' + Q, True, Input.Body, CType, True, Options.RequestTimeout, Extra);
  else
    ArgError('give exactly one of a list of addresses or a file (BulkEmails, BulkText, BulkFromFile, ...)');
    Obj := nil;
  end;
  try
    Result := DecodeBulkJob(Obj);
  finally
    Obj.Free;
  end;
end;

function TEVBulk.Get(const JobId: string): TEVBulkJob;
begin
  Result := Get(JobId, Default(TEVCallOptions));
end;

function TEVBulk.Get(const JobId: string; const Options: TEVCallOptions): TEVBulkJob;
var
  Obj: TJSONObject;
begin
  Obj := FClient.JsonCall('GET', JobPath(JobId, ''), False, '', '', False, Options.RequestTimeout);
  try
    Result := DecodeBulkJob(Obj);
  finally
    Obj.Free;
  end;
end;

function TEVBulk.Start(const JobId: string): TEVBulkJob;
begin
  Result := Start(JobId, Default(TEVCallOptions));
end;

function TEVBulk.Start(const JobId: string; const Options: TEVCallOptions): TEVBulkJob;
var
  Obj: TJSONObject;
begin
  Obj := FClient.JsonCall('POST', JobPath(JobId, '/start'), False, '', '', False, Options.RequestTimeout);
  try
    Result := DecodeBulkJob(Obj);
  finally
    Obj.Free;
  end;
end;

function TEVBulk.Cancel(const JobId: string): TEVBulkJob;
begin
  Result := Cancel(JobId, Default(TEVCallOptions));
end;

function TEVBulk.Cancel(const JobId: string; const Options: TEVCallOptions): TEVBulkJob;
var
  Obj: TJSONObject;
begin
  Obj := FClient.JsonCall('DELETE', JobPath(JobId, ''), False, '', '', False, Options.RequestTimeout);
  try
    Result := DecodeBulkJob(Obj);
  finally
    Obj.Free;
  end;
end;

function TEVBulk.Wait(const JobId: string): TEVBulkJob;
begin
  Result := Wait(JobId, Default(TEVWaitOptions));
end;

function TEVBulk.Wait(const JobId: string; const Options: TEVWaitOptions): TEVBulkJob;
var
  Interval, Deadline: Double;
  Call: TEVCallOptions;
  Known, State: string;
begin
  CheckJobId(JobId);
  Interval := 5;
  if Options.Interval.HasValue and not IsNan(Options.Interval.Value) then
    Interval := Options.Interval.Value;
  Interval := Max(1.0, Interval);
  Deadline := 0;
  if Options.Timeout.HasValue then
  begin
    if IsNan(Options.Timeout.Value) or (Options.Timeout.Value < 0) then
      ArgError('timeout must be a number of seconds');
    Deadline := MonotonicSeconds + Options.Timeout.Value;
  end;
  Call.RequestTimeout := Options.RequestTimeout;
  repeat
    Result := Get(JobId, Call);
    if Assigned(Options.OnProgress) then
      Options.OnProgress(Result);
    if IsTerminalBulkJobStatus(Result.Status) then
      Exit;
    if (Result.Status = 'ready') and Result.ErrorCode.HasValue and (Result.ErrorCode.Value <> '') then
      Exit;
    if Options.Timeout.HasValue and (MonotonicSeconds + Interval > Deadline) then
    begin
      { the status only when it is one of ours: the answer could quote the key }
      State := 'in an unknown state';
      for Known in BULK_JOB_STATUSES do
        if Result.Status = Known then
          State := Known;
      raise EConnectionError.CreateError(0, 'timeout', Format('Bulk job %s is still %s.', [JobId, State]), '');
    end;
    FClient.FSleep(Interval);
  until False;
end;

function TEVBulk.ResultsQuery(const Filter: TEVResultsFilter; const Columns: TEVNullableString;
  const Escape: TEVNullableBool): string;
begin
  CheckFilter(Filter);
  Result := '';
  if Filter.Kind <> rfkUnset then
    AddQuery(Result, 'filter', string.Join(',', Filter.Values));
  if Columns.HasValue then
    AddQuery(Result, 'columns', Columns.Value);
  if Escape.HasValue then
    AddQuery(Result, 'escape_formulas', BoolText(Escape.Value));
end;

function TEVBulk.OpenResults(const JobId: string; const Options: TEVResultsOptions;
  Accept416: Boolean): TEVTransportResponse;
var
  Path, Q: string;
  Extra: TEVHeaders;
  C: Char;
  Attempt: Integer;
  Deadline: Double;
begin
  Attempt := 0;
  Path := JobPath(JobId, '/results');
  Q := ResultsQuery(Options.Filter, Options.Columns, Options.EscapeFormulas);
  Extra := nil;
  if Options.Range.HasValue then
  begin
    for C in Options.Range.Value do
      if Ord(C) < 32 then
        ArgError('range must not contain control characters');
    Extra := [MakeHeader('Range', Options.Range.Value)];
  end;
  Result := FClient.Execute('GET', Path + Q, False, '', '', 'text/csv', Extra, True, Options.RequestTimeout,
    Accept416, Attempt, Deadline);
  if Options.Range.HasValue and (Result.Status <> 206) and (Result.Status <> 416) then
  begin
    { the whole file instead of a part: refuse it without reading the body }
    FreeAndNil(Result.Body);
    raise EInvalidRequestError.CreateError(Result.Status, 'invalid_request', MSG_RANGE_REFUSED,
      HeaderValue(Result.Headers, 'x-request-id'));
  end;
end;

function TEVBulk.Results(const JobId: string): RawByteString;
begin
  Result := Results(JobId, Default(TEVResultsOptions));
end;

function TEVBulk.Results(const JobId: string; const Options: TEVResultsOptions): RawByteString;
var
  Resp: TEVTransportResponse;
begin
  Resp := OpenResults(JobId, Options, False);
  try
    try
      Result := FClient.ReadAll(Resp, 0);
    except
      on E: ETransportError do
        if E.IsTimeout then
          raise EConnectionError.CreateError(0, 'timeout', MSG_TIMEOUT, '')
        else
          raise EConnectionError.CreateError(0, 'connection_error', MSG_UNREACHABLE, '');
    end;
  finally
    FreeAndNil(Resp.Body);
  end;
end;

function CopyBody(Body: TEVResponseBody; Dest: TStream): Int64;
var
  Buf: array[0..65535] of Byte;
  N: LongInt;
begin
  Result := 0;
  try
    repeat
      N := Body.Read(Buf, SizeOf(Buf));
      if N > 0 then
      begin
        Dest.WriteBuffer(Buf, N);
        Inc(Result, N);
      end;
    until N <= 0;
  except
    on E: ETransportError do
      if E.IsTimeout then
        raise EConnectionError.CreateError(0, 'timeout', MSG_TIMEOUT, '')
      else
        raise EConnectionError.CreateError(0, 'connection_error', MSG_UNREACHABLE, '');
  end;
end;

function TEVBulk.ResultsTo(const JobId: string; Dest: TStream; const Options: TEVResultsOptions): Int64;
var
  Resp: TEVTransportResponse;
begin
  if Dest = nil then
    ArgError('ResultsTo needs a stream');
  Resp := OpenResults(JobId, Options, False);
  try
    Result := CopyBody(Resp.Body, Dest);
  finally
    FreeAndNil(Resp.Body);
  end;
end;

function TEVBulk.Download(const JobId, Path: string): Int64;
begin
  Result := Download(JobId, Path, Default(TEVDownloadOptions));
end;

function ShapeKey(const Filter: TEVResultsFilter; const Columns: TEVNullableString;
  const Escape: TEVNullableBool): string;
begin
  if Filter.Kind in [rfkUnset, rfkAll] then
    Result := 'all'
  else
    Result := string.Join('+', Filter.Values);
  if Columns.HasValue and (Columns.Value <> 'original') then
    Result := Result + '-email_only'
  else
    Result := Result + '-original';
  if Escape.HasValue and not Escape.Value then
    Result := Result + '-raw'
  else
    Result := Result + '-escaped';
end;

{ The destination after every symbolic link is resolved; a file error for a dangling link or a path that is not a
  regular file. }
function Destination(const Path: string; out Exists: Boolean): string;
var
  Buf: array[0..4096] of AnsiChar;
  St: Stat;
begin
  Exists := False;
  if realpath(PAnsiChar(AnsiString(Path)), @Buf[0]) <> nil then
    Result := StrPas(PAnsiChar(@Buf[0]))
  else
  begin
    if FpLstat(Path, St) = 0 then
      raise EInOutError.Create('The download path is a symbolic link that does not resolve.');
    Exit(Path);
  end;
  if FpStat(Result, St) = 0 then
  begin
    if not FPS_ISREG(St.st_mode) then
      raise EInOutError.Create('The download path exists and is not a regular file.');
    Exists := True;
  end;
end;

{ ---- the partial file: never opened through a link ----

  Download's own partial file, <path>.<job id>.<shape>.part, is checked with lstat before any request: a symbolic
  link, directory, FIFO or anything else but a regular file at its name is refused (and left there), and nothing it
  points to is read or written. Only a partial file this user owns with one name (one hard link) is continued; any
  other regular file there is replaced (its name removed: a link itself, never what it points to). Every open carries
  O_NOFOLLOW; a new partial file is created by this call alone (O_CREAT | O_EXCL, mode 0600), one left by an older
  version is set to 0600 through its open descriptor, and every later step checks it is still that same file (device
  and inode, one name, length): the open file before any byte is written, after the body and before the move, and its
  name once more just before the move. }

const
  MSG_PART_NOT_REGULAR = 'The partial download file is not a regular file: remove it.';
  MSG_PART_REPLACED = 'The partial download file was replaced during the download.';

type
  TPartFile = record
    Fd: cint; { -1 when closed }
    Id: Stat; { the device and inode it must keep }
  end;

function PartContinuable(const St: Stat; EUid: TUid): Boolean;
begin
  Result := FPS_ISREG(St.st_mode) and (St.st_nlink = 1) and (St.st_uid = EUid);
end;

function SamePart(const F: TPartFile; const St: Stat): Boolean;
begin
  Result := FPS_ISREG(St.st_mode) and (St.st_nlink = 1) and (St.st_dev = F.Id.st_dev) and
    (St.st_ino = F.Id.st_ino);
end;

{ The partial file's own lstat before any request (False when there is none); anything but a regular file at its
  name is refused. }
function FindPart(const Part: string; out St: Stat): Boolean;
begin
  St := Default(Stat);
  if FpLstat(Part, St) <> 0 then
  begin
    if fpgeterrno = ESysENOENT then
      Exit(False);
    raise EInOutError.Create('The partial download file could not be read.');
  end;
  if not FPS_ISREG(St.st_mode) then
    raise EInOutError.Create(MSG_PART_NOT_REGULAR);
  Result := True;
end;

procedure ClosePart(var F: TPartFile);
begin
  if F.Fd >= 0 then
    FpClose(F.Fd);
  F.Fd := -1;
end;

procedure FailPart(var F: TPartFile; const Msg: string);
begin
  ClosePart(F);
  raise EInOutError.Create(Msg);
end;

{ The open file's permission bits set to Mode, through its descriptor (never by name). }
procedure Tighten(var F: TPartFile; const St: Stat; Mode: TMode);
begin
  if ((St.st_mode and &7777) <> Mode) and (fchmod(F.Fd, Mode) <> 0) then
    FailPart(F, 'The permissions of the partial download file could not be set.');
end;

{ The partial file found before the request, opened to continue it: only the very file checked (same device and
  inode, one name, same length), never through a link (O_NOFOLLOW; O_NONBLOCK so a FIFO put there cannot block the
  open), set to 0600. }
function ContinuePart(const Part: string; const Found: Stat): TPartFile;
var
  St: Stat;
begin
  Result.Id := Found;
  Result.Fd := FpOpen(Part, O_WRONLY or O_APPEND or O_NONBLOCK or OPEN_NOFOLLOW or OPEN_CLOEXEC);
  if Result.Fd < 0 then
    raise EInOutError.Create(MSG_PART_REPLACED);
  if (FpFStat(Result.Fd, St) <> 0) or not SamePart(Result, St) or (St.st_size <> Found.st_size) then
    FailPart(Result, MSG_PART_REPLACED);
  { a partial file left by an older version: readable by its owner only from now on }
  Tighten(Result, St, &600);
end;

{ A new partial file of this call's own, readable by its owner only: whatever sits at its name is removed first (a
  link itself, never what it points to), and the exclusive create fails rather than open a name that came back. }
function CreatePart(const Part: string): TPartFile;
var
  St: Stat;
begin
  if (FpUnlink(Part) <> 0) and (fpgeterrno <> ESysENOENT) then
    raise EInOutError.Create('The partial download file could not be replaced.');
  Result.Fd := FpOpen(Part, O_WRONLY or O_CREAT or O_EXCL or OPEN_NOFOLLOW or OPEN_CLOEXEC, &600);
  if Result.Fd < 0 then
    raise EInOutError.Create('The partial download file could not be created.');
  if (FpFStat(Result.Fd, St) <> 0) or not FPS_ISREG(St.st_mode) or (St.st_nlink <> 1) or (St.st_size <> 0) then
    FailPart(Result, MSG_PART_REPLACED);
  Result.Id := St;
  Tighten(Result, St, &600);
end;

{ The open file's length (still the same file). }
function PartSize(var F: TPartFile): Int64;
var
  St: Stat;
begin
  if (FpFStat(F.Fd, St) <> 0) or not SamePart(F, St) then
    FailPart(F, MSG_PART_REPLACED);
  Result := St.st_size;
end;

{ Streams the body into the open partial file. }
procedure WritePart(Body: TEVResponseBody; var F: TPartFile);
var
  S: THandleStream;
begin
  S := THandleStream.Create(F.Fd);
  try
    CopyBody(Body, S);
  finally
    S.Free;
  end;
end;

{ After the body: still the file this call wrote or checked, Length bytes long. It gets the permission bits of a
  regular file at Dest (never a setuid, setgid or sticky bit; a new file there stays 0600), is closed, checked by
  name once more and moved onto Dest. }
procedure FinishPart(var F: TPartFile; const Part, Dest: string; Length: Int64);
var
  St, There: Stat;
  Closed: cint;
begin
  if (FpFStat(F.Fd, St) <> 0) or not SamePart(F, St) or (St.st_size <> Length) then
    FailPart(F, MSG_PART_REPLACED);
  if (FpStat(Dest, There) = 0) and FPS_ISREG(There.st_mode) then
    Tighten(F, St, There.st_mode and &777);
  Closed := FpClose(F.Fd);
  F.Fd := -1;
  if Closed <> 0 then
    raise EInOutError.Create('The partial download file could not be written.');
  if (FpLstat(Part, St) <> 0) or not SamePart(F, St) or (St.st_size <> Length) then
    raise EInOutError.Create(MSG_PART_REPLACED);
  if FpRename(Part, Dest) <> 0 then
    raise EInOutError.Create('The download could not be moved onto its path.');
end;

{ Of the single statuses the API serves only valid, invalid and unknown in parts: catch_all and disposable share one
  stored file, so either alone is answered with the whole file, built on the fly. }
function RangedStatus(const Status: string): Boolean;
begin
  Result := (Status = 'valid') or (Status = 'invalid') or (Status = 'unknown');
end;

function TEVBulk.Download(const JobId, Path: string; const Options: TEVDownloadOptions): Int64;
var
  Dest, Part, Range, Expected: string;
  Exists, Resumable, Resume, Complete: Boolean;
  Size, Start, Last, Total: Int64;
  R: TEVResultsOptions;
  Resp: TEVTransportResponse;
  F: TFileStream;
  Parts: TStringArray;
  Err: EEmailValidationError;
  ErrBody: RawByteString;
  Attempt: Integer;
  Deadline: Double;
  Found: Stat;
  PF: TPartFile;
begin
  Attempt := 0;
  CheckJobId(JobId);
  CheckFilter(Options.Filter);
  Dest := Destination(Path, Exists);
  Part := Dest + '.' + JobId + '.' + ShapeKey(Options.Filter, Options.Columns, Options.EscapeFormulas) + '.part';
  Resumable := (not Options.Columns.HasValue or (Options.Columns.Value = 'original')) and
    ((Options.Filter.Kind in [rfkUnset, rfkAll]) or
    ((Options.Filter.Kind = rfkStatus) and RangedStatus(Options.Filter.Values[0]) and
    Options.EscapeFormulas.HasValue and not Options.EscapeFormulas.Value));
  Resume := not Options.Resume.HasValue or Options.Resume.Value;
  { before any request: a link or other non-file at the partial file's name is refused (and left there) }
  Size := 0;
  if FindPart(Part, Found) and Resume and Resumable and (Found.st_size > 0) and
    PartContinuable(Found, FpGetEUid) then
    Size := Found.st_size;
  R := Default(TEVResultsOptions);
  R.Filter := Options.Filter;
  R.Columns := Options.Columns;
  R.EscapeFormulas := Options.EscapeFormulas;
  R.RequestTimeout := Options.RequestTimeout;
  PF.Fd := -1;
  Complete := False;
  try
    if Size > 0 then
    begin
      R.Range := SomeStr(Format('bytes=%d-', [Size]));
      Resp := FClient.Execute('GET', JobPath(JobId, '/results') + ResultsQuery(R.Filter, R.Columns,
        R.EscapeFormulas), False, '', '', 'text/csv', [MakeHeader('Range', R.Range.Value)], True, R.RequestTimeout,
        True, Attempt, Deadline);
    end
    else
      Resp := OpenResults(JobId, R, False);
    try
      if (Size > 0) and (Resp.Status = 416) then
      begin
        if HeaderValue(Resp.Headers, 'content-range') <> Format('bytes */%d', [Size]) then
        begin
          try
            ErrBody := FClient.ReadAll(Resp, 0, ERROR_BODY_CAP);
          except
            on ETransportError do
              ErrBody := '';
          end;
          Err := FClient.BuildError(Resp, ErrBody);
          FpUnlink(Part);
          raise Err;
        end;
        { already complete: still the very file checked }
        PF := ContinuePart(Part, Found);
      end
      else if (Size > 0) and (Resp.Status = 206) then
      begin
        { Content-Range must be exactly bytes <size>-<last>/<total> before a byte is written }
        Range := HeaderValue(Resp.Headers, 'content-range');
        Expected := Format('bytes %d-', [Size]);
        Total := -1;
        if Copy(Range, 1, Length(Expected)) = Expected then
        begin
          Range := Copy(Range, Length(Expected) + 1, MaxInt);
          Parts := Range.Split(['/']);
          if (Length(Parts) = 2) and AllDigits(Parts[0]) and AllDigits(Parts[1]) and
            (Length(Parts[0]) < 19) and (Length(Parts[1]) < 19) then
          begin
            Start := Size;
            Last := StrToInt64(Parts[0]);
            Total := StrToInt64(Parts[1]);
            if (Last < Start) or (Total <= Last) then
              Total := -1;
          end;
        end;
        if Total < 0 then
          raise EEmailValidationError.CreateError(Resp.Status, 'unexpected_response', MSG_PART_MISMATCH,
            HeaderValue(Resp.Headers, 'x-request-id'));
        { the very file checked before the request (never a link put there meanwhile) }
        PF := ContinuePart(Part, Found);
        WritePart(Resp.Body, PF);
        if PartSize(PF) <> Total then
          raise EEmailValidationError.CreateError(Resp.Status, 'unexpected_response', MSG_PART_MISMATCH,
            HeaderValue(Resp.Headers, 'x-request-id'));
      end
      else
      begin
        { a fresh download, or the whole file answered to the range: written into a new partial file }
        PF := CreatePart(Part);
        WritePart(Resp.Body, PF);
      end;
    finally
      FreeAndNil(Resp.Body);
    end;
    FinishPart(PF, Part, Dest, PartSize(PF));
    Complete := True;
  finally
    ClosePart(PF);
    { best effort: a partial file of a shape that cannot be resumed is of no use }
    if not Complete and not Resumable then
      FpUnlink(Part);
  end;
  F := TFileStream.Create(Dest, fmOpenRead);
  try
    Result := F.Size;
  finally
    F.Free;
  end;
end;

initialization
  Randomize;

end.
