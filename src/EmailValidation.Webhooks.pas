{ Webhook verification and signing (the Standard Webhooks scheme): HMAC-SHA256 over "<id>.<timestamp>.<raw body>",
  compared in constant time. Pass the raw request body exactly as received. }
unit EmailValidation.Webhooks;

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, DateUtils, fpjson,
  EmailValidation.Errors, EmailValidation.Models, EmailValidation.Transport, EmailValidation.Crypto,
  EmailValidation.Vocabulary;

const
  MSG_MISSING_HEADERS = 'Missing webhook headers.';
  MSG_BAD_TIMESTAMP = 'Invalid webhook timestamp.';
  MSG_OUTSIDE_TOLERANCE = 'Webhook timestamp is outside the allowed tolerance.';
  MSG_MISSING_SECRET = 'Missing webhook secret.';
  MSG_BAD_SECRET = 'The webhook secret is not valid (expected whsec_ followed by base64).';
  MSG_BODY_NOT_JSON = 'The webhook body is not JSON.';
  MSG_NO_MATCH = 'No webhook signature matched.';

type
  { A verified delivery. EventType is empty and HasType False when the body has no string "type" (any JSON object is
    returned: a new event type can arrive before this SDK knows it). Data is the "data" object as JSON text ('' when
    absent); Body is the raw body. }
  TEVWebhookEvent = record
    HasType: Boolean;
    EventType: string;
    Timestamp: string;
    Data: string;
    Body: RawByteString;
  end;

{ Verifies a delivery. Headers are looked up ignoring case; the values of a name given several times are joined with a
  space. Tolerance is in seconds; Now is Unix seconds (-1: the current time). Raises EWebhookVerificationError. }
function VerifyWebhook(const Payload: RawByteString; const Headers: TEVHeaders; const Secret: string;
  Tolerance: Int64 = DEFAULT_WEBHOOK_TOLERANCE; Now: Int64 = -1): TEVWebhookEvent; overload;
{ The same with headers as Name=Value lines (Name: Value lines work too), e.g. from a web framework. }
function VerifyWebhook(const Payload: RawByteString; Headers: TStrings; const Secret: string;
  Tolerance: Int64 = DEFAULT_WEBHOOK_TOLERANCE; Now: Int64 = -1): TEVWebhookEvent; overload;
{ The same with the body as bytes. }
function VerifyWebhook(const Payload: TBytes; const Headers: TEVHeaders; const Secret: string;
  Tolerance: Int64 = DEFAULT_WEBHOOK_TOLERANCE; Now: Int64 = -1): TEVWebhookEvent; overload;
{ The webhook-signature value ("v1,<base64>") for a delivery, for local tests. }
function SignWebhook(const MsgId: string; Timestamp: Int64; const Payload: RawByteString;
  const Secret: string): string;

implementation

function JoinedHeader(const Headers: TEVHeaders; const Name: string): string;
var
  H: TEVHeader;
begin
  Result := '';
  for H in Headers do
    if SameText(Trim(H.Name), Name) then
    begin
      if Result <> '' then
        Result := Result + ' ';
      Result := Result + H.Value;
    end;
end;

function SecretKey(const Secret: string): RawByteString;
var
  S: string;
begin
  if Secret = '' then
    raise EWebhookVerificationError.Create(MSG_MISSING_SECRET);
  S := Secret;
  if Copy(S, 1, 6) = 'whsec_' then
    Delete(S, 1, 6);
  if not Base64DecodeStrict(S, Result) or (Result = '') then
    raise EWebhookVerificationError.Create(MSG_BAD_SECRET);
end;

function SignWebhook(const MsgId: string; Timestamp: Int64; const Payload: RawByteString;
  const Secret: string): string;
var
  Signed: RawByteString;
begin
  Signed := RawByteString(MsgId) + '.' + RawByteString(IntToStr(Timestamp)) + '.' + Payload;
  Result := 'v1,' + Base64Encode(HmacSha256(SecretKey(Secret), Signed));
end;

function IsDigits(const S: string): Boolean;
var
  C: Char;
begin
  for C in S do
    if not (C in ['0'..'9']) then
      Exit(False);
  Result := S <> '';
end;

function ParseEvent(const Payload: RawByteString): TEVWebhookEvent;
var
  Data: TJSONData;
  Obj: TJSONObject;
  Item: TJSONData;
begin
  Data := ParseStrictJSON(Payload);
  if Data = nil then
    raise EWebhookVerificationError.Create(MSG_BODY_NOT_JSON);
  try
    if not (Data is TJSONObject) then
      raise EWebhookVerificationError.Create(MSG_BODY_NOT_JSON);
    Obj := TJSONObject(Data);
    Result.Body := Payload;
    Item := Obj.Find('type');
    Result.HasType := (Item <> nil) and (Item.JSONType = jtString);
    Result.EventType := '';
    if Result.HasType then
      Result.EventType := Item.AsString;
    Item := Obj.Find('timestamp');
    Result.Timestamp := '';
    if (Item <> nil) and (Item.JSONType = jtString) then
      Result.Timestamp := Item.AsString;
    Item := Obj.Find('data');
    Result.Data := '';
    if Item <> nil then
      Result.Data := Item.AsJSON;
  finally
    Data.Free;
  end;
end;

function VerifyWebhook(const Payload: RawByteString; const Headers: TEVHeaders; const Secret: string;
  Tolerance: Int64; Now: Int64): TEVWebhookEvent;
var
  Id, Stamp, Sig, Entry, Version, Encoded: string;
  Key, Expected, Given: RawByteString;
  Ts: Int64;
  Parts: TStringArray;
  Comma: Integer;
begin
  Id := JoinedHeader(Headers, 'webhook-id');
  Stamp := JoinedHeader(Headers, 'webhook-timestamp');
  Sig := JoinedHeader(Headers, 'webhook-signature');
  if (Id = '') or (Stamp = '') or (Sig = '') then
    raise EWebhookVerificationError.Create(MSG_MISSING_HEADERS);
  if (Length(Stamp) > 12) or not IsDigits(Stamp) then
    raise EWebhookVerificationError.Create(MSG_BAD_TIMESTAMP);
  Ts := StrToInt64(Stamp);
  if Now < 0 then
    Now := DateTimeToUnix(LocalTimeToUniversal(SysUtils.Now));
  if Abs(Now - Ts) > Tolerance then
    raise EWebhookVerificationError.Create(MSG_OUTSIDE_TOLERANCE);
  Key := SecretKey(Secret);
  Expected := HmacSha256(Key, RawByteString(Id) + '.' + RawByteString(Stamp) + '.' + Payload);
  Parts := Sig.Split([' ']);
  for Entry in Parts do
  begin
    if Entry = '' then
      Continue;
    Comma := Pos(',', Entry);
    if Comma = 0 then
      Continue;
    Version := Copy(Entry, 1, Comma - 1);
    Encoded := Copy(Entry, Comma + 1, MaxInt);
    if (Encoded <> '') and (Encoded[Length(Encoded)] = ',') then
      SetLength(Encoded, Length(Encoded) - 1);
    if (Version <> 'v1') or not Base64DecodeStrict(Encoded, Given) then
      Continue;
    if ConstantTimeEquals(Given, Expected) then
      Exit(ParseEvent(Payload));
  end;
  raise EWebhookVerificationError.Create(MSG_NO_MATCH);
end;

function VerifyWebhook(const Payload: RawByteString; Headers: TStrings; const Secret: string;
  Tolerance: Int64; Now: Int64): TEVWebhookEvent;
var
  List: TEVHeaders;
  I, Eq, Colon: Integer;
  Line: string;
begin
  List := nil;
  if Headers <> nil then
    for I := 0 to Headers.Count - 1 do
    begin
      Line := Headers[I];
      Eq := Pos('=', Line);
      Colon := Pos(':', Line);
      if (Colon > 0) and ((Eq = 0) or (Colon < Eq)) then
        Eq := Colon;
      if Eq = 0 then
        Continue;
      SetLength(List, Length(List) + 1);
      List[High(List)] := MakeHeader(Trim(Copy(Line, 1, Eq - 1)), Trim(Copy(Line, Eq + 1, MaxInt)));
    end;
  Result := VerifyWebhook(Payload, List, Secret, Tolerance, Now);
end;

function VerifyWebhook(const Payload: TBytes; const Headers: TEVHeaders; const Secret: string;
  Tolerance: Int64; Now: Int64): TEVWebhookEvent;
var
  S: RawByteString;
begin
  SetLength(S, Length(Payload));
  if Length(Payload) > 0 then
    Move(Payload[0], S[1], Length(Payload));
  Result := VerifyWebhook(S, Headers, Secret, Tolerance, Now);
end;

end.
