# email-validation.org Pascal SDK

The official Object Pascal client for the [email-validation.org](https://email-validation.org) API: validate
addresses, read credits, usage and service status, run bulk jobs and verify webhooks. It uses only Free Pascal's own
units (its own HTTP/1.1 client on the system's sockets, `fpjson`, its own SHA-256) and loads the system's OpenSSL
(1.1, 3 or 4) at run time for HTTPS. It needs Free Pascal 3.2 (tested on 3.2.2, macOS); the units are written in
`{$mode delphi}`, but Delphi itself would need another transport and JSON layer.

Documentation: https://email-validation.org/docs/

## Install

Get the release and add its folder `src` to the compiler's unit path:

```sh
git clone --depth 1 --branch v1.0.0 https://github.com/email-validation-dev/email-validation-pascal.git
fpc -Fuemail-validation-pascal/src app.pas
```

Programs that
use threads list `cthreads` first in their `uses`, as every Free Pascal program on Unix does.

## Quick start

```pascal
procedure QuickStart;
var
  Client: TEmailValidationClient;
  R: TEVValidationResult;
begin
  Client := TEmailValidationClient.Create(GetEnvironmentVariable('EV_API_KEY'));
  try
    R := Client.Validate('accepted@sandbox.email-validation.org');
    WriteLn(R.Status, ' ', R.Reason, ' ', R.Action);
  finally
    Client.Free;
  end;
end;
```

Every result has one of five statuses: `valid`, `invalid`, `catch_all`, `unknown` and `disposable`, with a reason
and the action to take (`send`, `send_with_caution`, `remove`, `retry_later`).

## Client options

```pascal
function EuClient: TEmailValidationClient;
var
  Opts: TEVClientOptions;
begin
  Opts := DefaultClientOptions;
  Opts.BaseUrl := EU_BASE_URL;
  Opts.Timeout := 20;
  Opts.MaxRetries := 3;
  Opts.MaxRetryWait := 5;
  Result := TEmailValidationClient.Create(GetEnvironmentVariable('EV_API_KEY'), Opts);
end;
```

- `BaseUrl`: `DEFAULT_BASE_URL`, or `EU_BASE_URL` for EU data residency. It must be `https://`; plain `http://` is
  accepted only for `localhost`, `127.0.0.1` and `[::1]`.
- `Timeout` (seconds, default 30) bounds each attempt: a JSON call as a whole; for transfers (file uploads, results,
  downloads) it is an idle bound, so a slow but moving transfer is never cut.
- `RequestTimeout` in any call's options replaces `Timeout` for that one call.
- `MaxRetries` (default 2) and `MaxRetryWait` (seconds, default 10): see below.
- `Transport`: your own `TEVTransport`; nil uses the built-in one. The client frees only a transport it made.

Construct one client and share it between threads.

## Validate an address

```pascal
procedure ValidateWithOptions(Client: TEmailValidationClient);
var
  O: TEVValidateOptions;
  R: TEVValidationResult;
begin
  O := Default(TEVValidateOptions);
  O.Timeout := SomeInt(10);
  O.Fresh := SomeBool(True);
  R := Client.Validate('accepted@sandbox.email-validation.org', O);
  if R.DidYouMean.HasValue then
    WriteLn('Did you mean ', R.DidYouMean.Value);
end;
```

The address always travels in a POST body, never in a URL. Values the API may send as null are `TEVNullable`
records (`HasValue`, `Value`); `Status`, `Reason` and the other closed lists stay the API's strings, so a new value
never breaks decoding.

## Credits, usage and status

```pascal
procedure Account(Client: TEmailValidationClient);
var
  U: TEVUsageOptions;
begin
  WriteLn(Client.Credits.Balance);
  U := Default(TEVUsageOptions);
  U.FromDate := SomeStr('2026-11-01');
  U.GroupBy := SomeStr('key');
  WriteLn(Length(Client.Usage(U).Keys));
  WriteLn(Client.Status.Status);
end;
```

## Bulk jobs

```pascal
procedure RunBulk(Client: TEmailValidationClient);
var
  Job: TEVBulkJob;
  W: TEVWaitOptions;
  D: TEVDownloadOptions;
begin
  Job := Client.Bulk.CreateJob(BulkEmails(['accepted@sandbox.email-validation.org']));
  W := Default(TEVWaitOptions);
  W.Interval := SomeDouble(5);
  Job := Client.Bulk.Wait(Job.Id, W);
  if Job.Status = 'completed' then
  begin
    D := Default(TEVDownloadOptions);
    D.Filter := FilterStatuses(['valid', 'catch_all']);
    Client.Bulk.Download(Job.Id, 'results.csv', D);
  end;
end;
```

- Create from a list (`BulkEmails`, sent as JSON), text (`BulkText`: a string is always content), bytes
  (`BulkBytes`), a file path (`BulkFromFile`) or a stream (`BulkFromStream`, read to the end first). Options:
  `ContentType` (`text/csv` or `text/plain`), `Column`, `HasHeader`, `Start`, `WebhookEndpointId`.
- A job created with `Start` False is analyzed first and then waits in `ready`: call `Client.Bulk.Start` once the job
  is `ready` (poll `Client.Bulk.Get` while it is `analyzing`; a start before then answers `409`), then `Wait`. `Wait`
  also returns a job that waits in `ready` with an error code. Check `Job.Status` before fetching results.
- Results: `Results` returns the whole CSV, `ResultsTo` streams it into a `TStream`, and `Range` fetches a part.
- `Download` writes into `<path>.<job id>.<shape>.part` and moves it onto the path when it is complete; a failed
  call keeps the part file, and the next call with `Resume` (the default) continues it. A file already at the path is
  never resumed and is replaced at the end, keeping its permission bits; a symbolic link is followed. Run one download
  per path at a time; leftover `*.part` files can be deleted. If a call fails because the partial file does not
  match, call again with `Resume` False. The partial file is never opened through a link: a symbolic link or other
  non-file at its name is an `EInOutError` before any request, and only your own partial file with one name is
  continued (any other is replaced). A new partial file is readable only by its owner (`0600`), and so is a new file
  at the path; one replaced during the download is an `EInOutError`. The unit carries the `O_NOFOLLOW` value of macOS
  and of Linux on x86 and ARM, and does not compile for other systems.

## Handle errors

```pascal
procedure HandleErrors(Client: TEmailValidationClient);
begin
  try
    Client.Validate('accepted@sandbox.email-validation.org');
  except
    on E: ERateLimitError do
      if E.Code = 'key_daily_cap' then
        WriteLn('the key''s daily cap is used: wait until 00:00 UTC or raise it')
      else if E.HasRetryAfter then
        WriteLn('rate limited, retry after ', E.RetryAfter)
      else
        WriteLn('rate limited; no Retry-After: wait a few seconds, then retry');
    on E: EEmailValidationError do
      WriteLn(E.ToString);
  end;
end;
```

Every failure of a call is an `EEmailValidationError`: `EInvalidRequestError`, `EAuthenticationError`,
`EInsufficientCreditsError`, `EPermissionDeniedError`, `ENotFoundError`, `EConflictError`, `ERateLimitError`,
`EServiceUnavailableError`, `EServerError` and `EConnectionError` (no answer). Each has `Status`, `Code`, `Message`,
`RequestId` and `HasRetryAfter` / `RetryAfter`. Branch on the class or on `Code`, never on `Message`. An argument the
API would refuse raises `EEmailValidationArgumentError` before any request; `Download` raises `EInOutError` for a
path it cannot write to.

## Retries, timeouts and cancellation

- The API's `429` and `503` answers are never charged, so they are retried for every call, waiting `Retry-After`
  (seconds or an HTTP date) or a backoff (0.25 to 0.5 s, then 0.5 to 1 s, doubling up to 4 to 8 s), up to `MaxRetries`
  times and only while the wait is at most `MaxRetryWait`. `key_daily_cap` is not retried (the cap resets the next day).
- A `429` or `503` of something in between (a proxy, a gateway) does not say whether the API got the request: after it
  only a read, and a list with its `Idempotency-Key`, are sent again. A check sent twice could be charged twice.
  Starting a list again yourself is safe: a list that has begun is returned as it is and charged once, so do not cancel
  it because of such an answer.
- Results are taken only from an answer that says `text/csv`. A web page in its place (a company proxy, the sign-in page
  of a hotel network) is an error that names the status and the type, and an older results file stays as it was. If you
  put an HTTP client of your own into the SDK, it has to pass the answer's `Content-Type` on: without it, results are
  refused.
- Network failures and timeouts are retried only for `GET` requests and `CreateJob`. A validation, start or cancel that
  got no answer is never sent again: it may already have been charged or applied. Nothing else is retried.
- `CreateJob` sends an `Idempotency-Key`, the same on every attempt of one call, so a list whose answer was lost is
  sent again and still makes one job, charged once. That key is random and ends with the call. **If your program may
  run twice** (a cron job, a queue, a restart), pass your own `IdempotencyKey`, the same for the same list, such as
  the SHA-256 of the file: within 24 hours the API answers with the first job, also when that one failed or was
  canceled. The API does not compare the content: another list of the same size under the same key gets the first job.
  The same key with another size, type or option is a conflict (`409`). A conflict with a `Retry-After` means the
  first upload is still being stored: look for its job before you send the list without that key.
- A `CreateJob` that still ends in an `EConnectionError` (`timeout` or `connection_error`) may still have created the
  job (with `Start` True it runs and is charged). Call it again with the same key of your own; without one, look first
  under **Bulk lists** in the dashboard (`/app/bulk/`, where an API job is an "Untitled list" with its upload time). A
  webhook cannot tell you: an API job sends `bulk.completed` / `bulk.failed` only to the endpoint passed as
  `WebhookEndpointId`, and only when it ends.
- Timeouts: see `Timeout` and `RequestTimeout` in [Client options](#client-options).
- Limits of the built-in transport: the host name lookup (`getaddrinfo`) is not bounded by the timeout, so a hung
  resolver can hold a call longer; when a host has several addresses, the first one gets the whole connect budget;
  and addresses of a family the machine has no route for are tried too (no `AI_ADDRCONFIG`).
- Cancellation is not available in this SDK: calls are synchronous; bound them with `RequestTimeout`.

## Verify webhooks

```pascal
function OnDelivery(const RawBody: RawByteString; Headers: TStrings): string;
var
  Event: TEVWebhookEvent;
begin
  Event := VerifyWebhook(RawBody, Headers, GetEnvironmentVariable('EV_WEBHOOK_SECRET'));
  Result := Event.EventType;
end;
```

Pass the raw body exactly as received. Headers come as `Name=Value` (or `Name: Value`) lines or as a `TEVHeaders`
array; names are matched ignoring case. A delivery more than `DEFAULT_WEBHOOK_TOLERANCE` (300 s) from now is
refused. Retries reuse `webhook-id`: deduplicate on it, and answer 2xx quickly. `webhook.test` events come from "Send
test" in the dashboard. Failures raise `EWebhookVerificationError`. `SignWebhook` makes a signature for local tests.

## Constants

`EmailValidation.Vocabulary` exports `STATUSES`, `REASONS` (with `REASON_STATUSES` and `REASON_ACTIONS`), the
reasons by status, `ACTIONS`, `SMTP_PROVIDERS`, `BULK_JOB_STATUSES`, `TERMINAL_BULK_JOB_STATUSES`, `ERROR_CODES`,
`WEBHOOK_EVENTS`, `DEFAULT_BASE_URL`, `EU_BASE_URL`, `SANDBOX_DOMAIN`, `DEFAULT_WEBHOOK_TOLERANCE`, `SDK_VERSION`,
`IsStatus`, `IsReason` and `SandboxAddress('no_mailbox')`. Sandbox addresses are free and answer their reason.

## Bring your own HTTP client

```pascal
type
  TLoggingTransport = class(TEVTransport)
  private
    FInner: TEVHttpTransport;
  public
    constructor Create;
    destructor Destroy; override;
    function Send(const Request: TEVTransportRequest): TEVTransportResponse; override;
  end;

constructor TLoggingTransport.Create;
begin
  inherited Create;
  FInner := TEVHttpTransport.Create;
end;

destructor TLoggingTransport.Destroy;
begin
  FInner.Free;
  inherited Destroy;
end;

function TLoggingTransport.Send(const Request: TEVTransportRequest): TEVTransportResponse;
begin
  WriteLn(Request.ToString);
  Result := FInner.Send(Request);
end;
```

A transport gets a `TEVTransportRequest` and returns the status, headers and a body reader, or raises
`ETransportError` (`IsTimeout` for a timeout). It must never follow a redirect (the key would travel to another
host), never resend a request by itself, send every request on a fresh connection that is not reused, close a
connection whose answer was not read to the end (the SDK frees the body), and honour `Timeout`, `Deadline` and
`DrainAllowance`: the SDK checks the deadline between reads, but cannot interrupt a read that never returns.
`TEVHttpTransport.Create(CAFile)` trusts an extra PEM file beside the system's store (e.g. a company proxy's), and
`EmailValidation.Tls.OpenSSLLibraryPath` names the libssl to load when it is not in the usual places.

## Privacy

The API key travels only in the `Authorization` header: never in a URL, a log line, an error message or the
`ToString` of the client or a request. The SDK writes nothing to stdout or stderr and has no telemetry. On Linux it
ignores `SIGPIPE` when the program has not set a handler (a TLS write to a closed connection would otherwise stop
the program).

## Licence

MIT, see `LICENSE`.
