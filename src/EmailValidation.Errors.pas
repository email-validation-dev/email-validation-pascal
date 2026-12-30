{ One error family for every failure of an API call (branch on the class or on Code, never on Message), the argument
  error raised before any request, and the webhook verification error. No error ever holds the API key, a request
  body or a checked address. }
unit EmailValidation.Errors;

{$mode delphi}{$H+}

interface

uses
  SysUtils;

const
  MSG_NOT_JSON = 'The API answered with something other than JSON.';
  MSG_UNREACHABLE = 'The API could not be reached.';
  MSG_TIMEOUT = 'The request timed out.';
  MSG_BAD_NUMBER = 'The API answered with a number that is not a whole number this SDK can hold.';
  MSG_BAD_JOB_ID = 'Not a bulk job id (expected job_ followed by 22 letters and digits).';
  MSG_RANGE_REFUSED = 'This download cannot be fetched in parts: use filter "all" (or valid, invalid or ' +
    'unknown alone with EscapeFormulas False) and columns "original" with a range.';
  MSG_PART_MISMATCH = 'The partial download does not match the result file.';

type
  { Base of every API call failure; raised as itself only for a 2xx answer whose body is not JSON (and for a
    partial download that does not match the result file). }
  EEmailValidationError = class(Exception)
  private
    FStatus: Integer;
    FCode: string;
    FRequestId: string;
    FHasRetryAfter: Boolean;
    FRetryAfter: Int64;
  public
    constructor CreateError(AStatus: Integer; const ACode, AMessage, ARequestId: string;
      AHasRetryAfter: Boolean = False; ARetryAfter: Int64 = 0);
    { The canonical kind name, e.g. RateLimitError. }
    class function KindName: string; virtual;
    { Kind, status, code and request id (Message stays the bare message). }
    function ToString: string; override;
    { The HTTP status, or 0 when no answer arrived (or the call was refused before sending). }
    property Status: Integer read FStatus;
    { An API error code (ERROR_CODES) or a client code (CLIENT_ERROR_CODES). }
    property Code: string read FCode;
    { The request id from the error body or the X-Request-Id header; empty when there is none. }
    property RequestId: string read FRequestId;
    { Whole seconds from Retry-After, when the answer carried a usable one. }
    property HasRetryAfter: Boolean read FHasRetryAfter;
    property RetryAfter: Int64 read FRetryAfter;
  end;
  EEmailValidationErrorClass = class of EEmailValidationError;

  { 400, 411, 413 and any other 4xx without its own class; a malformed job id; a range answered without 206. }
  EInvalidRequestError = class(EEmailValidationError)
    class function KindName: string; override;
  end;
  { 401 }
  EAuthenticationError = class(EEmailValidationError)
    class function KindName: string; override;
  end;
  { 402: nothing was charged. }
  EInsufficientCreditsError = class(EEmailValidationError)
    class function KindName: string; override;
  end;
  { 403 }
  EPermissionDeniedError = class(EEmailValidationError)
    class function KindName: string; override;
  end;
  { 404 }
  ENotFoundError = class(EEmailValidationError)
    class function KindName: string; override;
  end;
  { 409 }
  EConflictError = class(EEmailValidationError)
    class function KindName: string; override;
  end;
  { 429 }
  ERateLimitError = class(EEmailValidationError)
    class function KindName: string; override;
  end;
  { 503 }
  EServiceUnavailableError = class(EEmailValidationError)
    class function KindName: string; override;
  end;
  { 500, any other status from 500 up, and any other non-2xx status (a redirect included). }
  EServerError = class(EEmailValidationError)
    class function KindName: string; override;
  end;
  { No HTTP answer: Code is connection_error or timeout (also the bulk wait deadline). }
  EConnectionError = class(EEmailValidationError)
    class function KindName: string; override;
  end;

  { An argument the API would never accept, refused before any request (also a refused client option). }
  EEmailValidationArgumentError = class(EArgumentException);

  { A webhook delivery that did not verify; Message says why. Not part of the API error family. }
  EWebhookVerificationError = class(Exception);

{ The error class of an HTTP status. }
function ErrorClassForStatus(Status: Integer): EEmailValidationErrorClass;

implementation

constructor EEmailValidationError.CreateError(AStatus: Integer; const ACode, AMessage, ARequestId: string;
  AHasRetryAfter: Boolean; ARetryAfter: Int64);
begin
  inherited Create(AMessage);
  FStatus := AStatus;
  FCode := ACode;
  FRequestId := ARequestId;
  FHasRetryAfter := AHasRetryAfter;
  FRetryAfter := ARetryAfter;
end;

class function EEmailValidationError.KindName: string;
begin
  Result := 'EmailValidationError';
end;

function EEmailValidationError.ToString: string;
begin
  Result := Format('%s (status %d, code %s, request id %s): %s', [KindName, FStatus, FCode, FRequestId, Message]);
  if FRequestId = '' then
    Result := Format('%s (status %d, code %s, no request id): %s', [KindName, FStatus, FCode, Message]);
end;

class function EInvalidRequestError.KindName: string;
begin
  Result := 'InvalidRequestError';
end;

class function EAuthenticationError.KindName: string;
begin
  Result := 'AuthenticationError';
end;

class function EInsufficientCreditsError.KindName: string;
begin
  Result := 'InsufficientCreditsError';
end;

class function EPermissionDeniedError.KindName: string;
begin
  Result := 'PermissionDeniedError';
end;

class function ENotFoundError.KindName: string;
begin
  Result := 'NotFoundError';
end;

class function EConflictError.KindName: string;
begin
  Result := 'ConflictError';
end;

class function ERateLimitError.KindName: string;
begin
  Result := 'RateLimitError';
end;

class function EServiceUnavailableError.KindName: string;
begin
  Result := 'ServiceUnavailableError';
end;

class function EServerError.KindName: string;
begin
  Result := 'ServerError';
end;

class function EConnectionError.KindName: string;
begin
  Result := 'ConnectionError';
end;

function ErrorClassForStatus(Status: Integer): EEmailValidationErrorClass;
begin
  case Status of
    401: Result := EAuthenticationError;
    402: Result := EInsufficientCreditsError;
    403: Result := EPermissionDeniedError;
    404: Result := ENotFoundError;
    409: Result := EConflictError;
    429: Result := ERateLimitError;
    503: Result := EServiceUnavailableError;
    400, 405..408, 410..428, 430..499: Result := EInvalidRequestError;
  else
    Result := EServerError;
  end;
end;

end.
