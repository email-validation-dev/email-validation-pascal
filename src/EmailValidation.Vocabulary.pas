{ The API's closed lists and fixed values: statuses, reasons, actions, providers, bulk job statuses, error codes,
  webhook events, base URLs and the sandbox domain. A new value can reach a client before this unit lists it, so
  models keep the raw string the API sent and never refuse an unknown value. }
unit EmailValidation.Vocabulary;

{$mode delphi}{$H+}

interface

const
  SDK_VERSION = '1.0.1';
  DEFAULT_BASE_URL = 'https://api.email-validation.org';
  { EU data residency: the same API, validated and stored in the EU. }
  EU_BASE_URL = 'https://api-eu.email-validation.org';
  SANDBOX_DOMAIN = 'sandbox.email-validation.org';
  { Seconds a webhook timestamp may differ from now. }
  DEFAULT_WEBHOOK_TOLERANCE = 300;

  STATUSES: array[0..4] of string = ('valid', 'invalid', 'catch_all', 'unknown', 'disposable');

  REASONS_VALID: array[0..12] of string = ('accepted', 'alias', 'normalized', 'low_engagement',
    'high_engagement', 'trusted_catch_all', 'ai_agent', 'role_account', 'abuse_linked', 'suppressed',
    'trap_pattern', 'spamtrap', 'complainer');
  REASONS_INVALID: array[0..7] of string = ('no_mailbox', 'no_inbound_mail', 'invalid_syntax', 'likely_typo',
    'no_dns', 'mailbox_full', 'unroutable', 'unspecified');
  REASONS_CATCH_ALL: array[0..2] of string = ('catch_all', 'role_catch_all', 'forwarding_domain');
  REASONS_DISPOSABLE: array[0..0] of string = ('disposable');
  REASONS_UNKNOWN: array[0..5] of string = ('server_unavailable', 'temporary_error', 'greylisted',
    'anti_spam_block', 'timeout', 'internal_error');

  { Every reason, by status in STATUSES order with unknown last; REASON_STATUSES and REASON_ACTIONS hold each one's
    status and fixed action. }
  REASONS: array[0..30] of string = ('accepted', 'alias', 'normalized', 'low_engagement', 'high_engagement',
    'trusted_catch_all', 'ai_agent', 'role_account', 'abuse_linked', 'suppressed', 'trap_pattern', 'spamtrap',
    'complainer', 'no_mailbox', 'no_inbound_mail', 'invalid_syntax', 'likely_typo', 'no_dns', 'mailbox_full',
    'unroutable', 'unspecified', 'catch_all', 'role_catch_all', 'forwarding_domain', 'disposable',
    'server_unavailable', 'temporary_error', 'greylisted', 'anti_spam_block', 'timeout', 'internal_error');
  REASON_STATUSES: array[0..30] of string = ('valid', 'valid', 'valid', 'valid', 'valid', 'valid', 'valid',
    'valid', 'valid', 'valid', 'valid', 'valid', 'valid', 'invalid', 'invalid', 'invalid', 'invalid', 'invalid',
    'invalid', 'invalid', 'invalid', 'catch_all', 'catch_all', 'catch_all', 'disposable', 'unknown', 'unknown',
    'unknown', 'unknown', 'unknown', 'unknown');
  REASON_ACTIONS: array[0..30] of string = ('send', 'send', 'send', 'send_with_caution', 'send', 'send',
    'send_with_caution', 'send_with_caution', 'remove', 'remove', 'remove', 'remove', 'remove', 'remove', 'remove',
    'remove', 'remove', 'remove', 'remove', 'remove', 'remove', 'send_with_caution', 'send_with_caution',
    'send_with_caution', 'remove', 'retry_later', 'retry_later', 'retry_later', 'retry_later', 'retry_later',
    'retry_later');

  ACTIONS: array[0..3] of string = ('send', 'send_with_caution', 'remove', 'retry_later');

  SMTP_PROVIDERS: array[0..14] of string = ('google', 'microsoft', 'yahoo', 'apple', 'zoho', 'proton', 'fastmail',
    'gmx', 'yandex', 'mailru', 'amazon', 'mimecast', 'proofpoint', 'barracuda', 'other');

  BULK_JOB_STATUSES: array[0..9] of string = ('analyzing', 'ready', 'queued', 'running', 'cancelling',
    'finalizing', 'completed', 'failed', 'cancelled', 'expired');
  TERMINAL_BULK_JOB_STATUSES: array[0..3] of string = ('completed', 'failed', 'cancelled', 'expired');

  { The API's error codes, each with its HTTP status; ERROR_CODE_AUTO_RETRY says which the client retries. }
  ERROR_CODES: array[0..14] of string = ('invalid_request', 'unauthorized', 'insufficient_credits', 'forbidden',
    'forbidden_origin', 'not_found', 'conflict', 'length_required', 'payload_too_large', 'rate_limited',
    'abuse_throttled', 'key_daily_cap', 'internal_error', 'service_unavailable', 'upstream_capacity');
  ERROR_CODE_STATUSES: array[0..14] of Integer = (400, 401, 402, 403, 403, 404, 409, 411, 413, 429, 429, 429, 500,
    503, 503);
  ERROR_CODE_AUTO_RETRY: array[0..14] of Boolean = (False, False, False, False, False, False, False, False, False,
    True, True, False, False, True, True);
  { Codes the client itself sets when no usable answer arrived. }
  CLIENT_ERROR_CODES: array[0..3] of string = ('connection_error', 'timeout', 'unexpected_response', 'aborted');

  WEBHOOK_EVENTS: array[0..4] of string = ('bulk.completed', 'bulk.failed', 'credits.low', 'credits.expiring',
    'webhook.test');

  { Values of the results filter: all, or statuses. }
  BULK_RESULTS_FILTERS: array[0..5] of string = ('all', 'valid', 'invalid', 'catch_all', 'unknown', 'disposable');

function IsStatus(const Value: string): Boolean;
function IsReason(const Value: string): Boolean;
function IsTerminalBulkJobStatus(const Value: string): Boolean;
{ The sandbox address that answers Reason, free of charge: <reason>@sandbox.email-validation.org. }
function SandboxAddress(const Reason: string): string;

implementation

function InList(const Value: string; const List: array of string): Boolean;
var
  S: string;
begin
  for S in List do
    if S = Value then
      Exit(True);
  Result := False;
end;

function IsStatus(const Value: string): Boolean;
begin
  Result := InList(Value, STATUSES);
end;

function IsReason(const Value: string): Boolean;
begin
  Result := InList(Value, REASONS);
end;

function IsTerminalBulkJobStatus(const Value: string): Boolean;
begin
  Result := InList(Value, TERMINAL_BULK_JOB_STATUSES);
end;

function SandboxAddress(const Reason: string): string;
begin
  Result := Reason + '@' + SANDBOX_DOMAIN;
end;

end.
