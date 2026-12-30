{ The API's answers as records (no memory to free), with the API's field order. Values such as Status and Reason
  keep the raw string the API sent, also one this SDK does not know yet; unknown fields are ignored. Each ...ToJSON
  function encodes a record back to the API's JSON, nulls included (the caller frees the object). }
unit EmailValidation.Models;

{$mode delphi}{$H+}

interface

uses
  SysUtils, fpjson, jsonparser, jsonscanner, EmailValidation.Errors;

type
  { A value the API may send as null. }
  TEVNullable<T> = record
    HasValue: Boolean;
    Value: T;
  end;
  TEVNullableString = TEVNullable<string>;
  TEVNullableBool = TEVNullable<Boolean>;
  TEVNullableInt = TEVNullable<Int64>;

  TEVValidationResult = record
    Email: string;
    Status: string;
    Reason: string;
    Action: string;
    Account: TEVNullableString;
    Domain: TEVNullableString;
    DidYouMean: TEVNullableString;
    FreeEmail: TEVNullableBool;
    RoleAccount: TEVNullableBool;
    Disposable: TEVNullableBool;
    CatchAllDomain: TEVNullableBool;
    MxFound: TEVNullableBool;
    MxRecord: TEVNullableString;
    SmtpProvider: TEVNullableString;
    DomainAgeDays: TEVNullableInt;
    ProcessedAt: string;
    CreditsUsed: Int64;
    RequestId: string;
  end;

  TEVCreditLot = record
    Remaining: Int64;
    ExpiresAt: string;
  end;

  TEVCredits = record
    Balance: Int64;
    Debt: Int64;
    Pending: Int64;
    Lots: array of TEVCreditLot;
  end;

  { One status and its count; a list keeps the keys exactly as the API sent them, a new status included. }
  TEVStatusCount = record
    Status: string;
    Count: Int64;
  end;
  TEVStatusCounts = array of TEVStatusCount;

  TEVUsageDay = record
    Date: string;
    CreditsUsed: Int64;
    ByStatus: TEVStatusCounts;
  end;

  TEVUsageByKey = record
    KeyId: string;
    Name: TEVNullableString;
    Last4: TEVNullableString;
    CreditsUsed: Int64;
  end;

  { Days holds the items when GroupBy is 'day', Keys when it is 'key'. }
  TEVUsage = record
    FromDate: string;
    ToDate: string;
    GroupBy: string;
    TotalCreditsUsed: Int64;
    TotalByStatus: TEVStatusCounts;
    Days: array of TEVUsageDay;
    Keys: array of TEVUsageByKey;
  end;

  TEVBulkJob = record
    Id: string;
    Status: string;
    Filename: TEVNullableString;
    TotalRows: TEVNullableInt;
    UniqueEmails: TEVNullableInt;
    Duplicates: TEVNullableInt;
    SyntaxInvalid: TEVNullableInt;
    LocalAnswered: TEVNullableInt;
    Processed: Int64;
    CreditsReserved: Int64;
    CreditsCharged: Int64;
    Counts: TEVStatusCounts;
    ErrorCode: TEVNullableString;
    WebhookEndpointId: TEVNullableString;
    CreatedAt: string;
    StartedAt: TEVNullableString;
    FinishedAt: TEVNullableString;
    ExpiresAt: string;
  end;

  TEVServiceStatus = record
    Status: string;
    Website: string;
    Api: string;
    Bulk: string;
    SignIn: string;
    Payments: string;
    Support: string;
    UpdatedAt: string;
  end;

{ Strict JSON (single quotes, bare keys, comments, trailing commas and anything after the value are refused), nested at
  most 200 deep (the parser calls itself for each level); nil for anything else. The caller frees it. }
function ParseStrictJSON(const Text: RawByteString): TJSONData;

{ The count of Status in Counts, 0 when absent. }
function CountOf(const Counts: TEVStatusCounts; const Status: string): Int64;

function DecodeValidationResult(Obj: TJSONObject): TEVValidationResult;
function DecodeCredits(Obj: TJSONObject): TEVCredits;
function DecodeUsage(Obj: TJSONObject): TEVUsage;
function DecodeBulkJob(Obj: TJSONObject): TEVBulkJob;
function DecodeServiceStatus(Obj: TJSONObject): TEVServiceStatus;

function ValidationResultToJSON(const R: TEVValidationResult): TJSONObject;
function CreditsToJSON(const R: TEVCredits): TJSONObject;
function UsageToJSON(const R: TEVUsage): TJSONObject;
function BulkJobToJSON(const R: TEVBulkJob): TJSONObject;
function ServiceStatusToJSON(const R: TEVServiceStatus): TJSONObject;

implementation

function ParseStrictJSON(const Text: RawByteString): TJSONData;
const
  MAX_DEPTH = 200;
var
  Parser: TJSONParser;
  I, Depth: Integer;
  InString: Boolean;
begin
  Result := nil;
  Depth := 0;
  InString := False;
  I := 1;
  while I <= Length(Text) do
  begin
    case Text[I] of
      '"': InString := not InString;
      '\':
        if InString then
          Inc(I);
      '[', '{':
        if not InString then
        begin
          Inc(Depth);
          if Depth > MAX_DEPTH then
            Exit;
        end;
      ']', '}':
        if not InString then
          Dec(Depth);
    end;
    Inc(I);
  end;
  try
    Parser := TJSONParser.Create(Text, [joUTF8, joStrict]);
    try
      Result := Parser.Parse;
    finally
      Parser.Free;
    end;
  except
    FreeAndNil(Result);
  end;
end;

function Item(Obj: TJSONObject; const Name: string): TJSONData;
begin
  Result := nil;
  if Obj <> nil then
    Result := Obj.Find(Name);
end;

function Str(Obj: TJSONObject; const Name: string): string;
var
  D: TJSONData;
begin
  D := Item(Obj, Name);
  if (D <> nil) and (D.JSONType = jtString) then
    Result := D.AsString
  else
    Result := '';
end;

{ A JSON number as an Int64: only a whole number from -2^63 to 2^63 - 1 (1e19, 2^63 or 1.5 raise
  unexpected_response, never a wrapped or rounded value). A number with a fraction or an exponent, or one too long
  for an integer, arrives as a double: accepted only when whole and below 2^53, where a double is still exact. }
function WholeNumber(D: TJSONData): Int64;
const
  TWO_53: Double = 9007199254740992.0;
var
  F: Double;
begin
  case TJSONNumber(D).NumberType of
    ntInteger, ntInt64:
      Exit(D.AsInt64);
    ntQWord:
      if D.AsQWord <= QWord(High(Int64)) then
        Exit(D.AsInt64);
    ntFloat:
      begin
        F := D.AsFloat;
        if (Abs(F) < TWO_53) and (Frac(F) = 0) then
          Exit(Trunc(F));
      end;
  end;
  raise EEmailValidationError.CreateError(0, 'unexpected_response', MSG_BAD_NUMBER, '');
end;

function Int(Obj: TJSONObject; const Name: string): Int64;
var
  D: TJSONData;
begin
  D := Item(Obj, Name);
  if (D <> nil) and (D.JSONType = jtNumber) then
    Result := WholeNumber(D)
  else
    Result := 0;
end;

function NStr(Obj: TJSONObject; const Name: string): TEVNullableString;
var
  D: TJSONData;
begin
  D := Item(Obj, Name);
  Result.HasValue := (D <> nil) and (D.JSONType = jtString);
  Result.Value := '';
  if Result.HasValue then
    Result.Value := D.AsString;
end;

function NBool(Obj: TJSONObject; const Name: string): TEVNullableBool;
var
  D: TJSONData;
begin
  D := Item(Obj, Name);
  Result.HasValue := (D <> nil) and (D.JSONType = jtBoolean);
  Result.Value := Result.HasValue and D.AsBoolean;
end;

function NInt(Obj: TJSONObject; const Name: string): TEVNullableInt;
var
  D: TJSONData;
begin
  D := Item(Obj, Name);
  Result.HasValue := (D <> nil) and (D.JSONType = jtNumber);
  Result.Value := 0;
  if Result.HasValue then
    Result.Value := WholeNumber(D);
end;

function SubObject(Obj: TJSONObject; const Name: string): TJSONObject;
var
  D: TJSONData;
begin
  D := Item(Obj, Name);
  if (D <> nil) and (D.JSONType = jtObject) then
    Result := TJSONObject(D)
  else
    Result := nil;
end;

function SubArray(Obj: TJSONObject; const Name: string): TJSONArray;
var
  D: TJSONData;
begin
  D := Item(Obj, Name);
  if (D <> nil) and (D.JSONType = jtArray) then
    Result := TJSONArray(D)
  else
    Result := nil;
end;

function Counts(Obj: TJSONObject): TEVStatusCounts;
var
  I: Integer;
begin
  Result := nil;
  if Obj = nil then
    Exit;
  SetLength(Result, Obj.Count);
  for I := 0 to Obj.Count - 1 do
  begin
    Result[I].Status := Obj.Names[I];
    if Obj.Items[I].JSONType = jtNumber then
      Result[I].Count := WholeNumber(Obj.Items[I])
    else
      Result[I].Count := 0;
  end;
end;

function CountOf(const Counts: TEVStatusCounts; const Status: string): Int64;
var
  C: TEVStatusCount;
begin
  for C in Counts do
    if C.Status = Status then
      Exit(C.Count);
  Result := 0;
end;

function DecodeValidationResult(Obj: TJSONObject): TEVValidationResult;
begin
  Result.Email := Str(Obj, 'email');
  Result.Status := Str(Obj, 'status');
  Result.Reason := Str(Obj, 'reason');
  Result.Action := Str(Obj, 'action');
  Result.Account := NStr(Obj, 'account');
  Result.Domain := NStr(Obj, 'domain');
  Result.DidYouMean := NStr(Obj, 'did_you_mean');
  Result.FreeEmail := NBool(Obj, 'free_email');
  Result.RoleAccount := NBool(Obj, 'role_account');
  Result.Disposable := NBool(Obj, 'disposable');
  Result.CatchAllDomain := NBool(Obj, 'catch_all_domain');
  Result.MxFound := NBool(Obj, 'mx_found');
  Result.MxRecord := NStr(Obj, 'mx_record');
  Result.SmtpProvider := NStr(Obj, 'smtp_provider');
  Result.DomainAgeDays := NInt(Obj, 'domain_age_days');
  Result.ProcessedAt := Str(Obj, 'processed_at');
  Result.CreditsUsed := Int(Obj, 'credits_used');
  Result.RequestId := Str(Obj, 'request_id');
end;

function DecodeCredits(Obj: TJSONObject): TEVCredits;
var
  Lots: TJSONArray;
  I: Integer;
begin
  Result.Balance := Int(Obj, 'balance');
  Result.Debt := Int(Obj, 'debt');
  Result.Pending := Int(Obj, 'pending');
  Result.Lots := nil;
  Lots := SubArray(Obj, 'lots');
  if Lots = nil then
    Exit;
  SetLength(Result.Lots, Lots.Count);
  for I := 0 to Lots.Count - 1 do
    if Lots[I].JSONType = jtObject then
    begin
      Result.Lots[I].Remaining := Int(TJSONObject(Lots[I]), 'remaining');
      Result.Lots[I].ExpiresAt := Str(TJSONObject(Lots[I]), 'expires_at');
    end;
end;

function DecodeUsage(Obj: TJSONObject): TEVUsage;
var
  Items: TJSONArray;
  Totals, It: TJSONObject;
  I: Integer;
begin
  Result.FromDate := Str(Obj, 'from');
  Result.ToDate := Str(Obj, 'to');
  Result.GroupBy := Str(Obj, 'group_by');
  Totals := SubObject(Obj, 'totals');
  Result.TotalCreditsUsed := Int(Totals, 'credits_used');
  Result.TotalByStatus := Counts(SubObject(Totals, 'by_status'));
  Result.Days := nil;
  Result.Keys := nil;
  Items := SubArray(Obj, 'items');
  if Items = nil then
    Exit;
  if Result.GroupBy = 'key' then
    SetLength(Result.Keys, Items.Count)
  else
    SetLength(Result.Days, Items.Count);
  for I := 0 to Items.Count - 1 do
  begin
    if Items[I].JSONType <> jtObject then
      Continue;
    It := TJSONObject(Items[I]);
    if Result.GroupBy = 'key' then
    begin
      Result.Keys[I].KeyId := Str(It, 'key_id');
      Result.Keys[I].Name := NStr(It, 'name');
      Result.Keys[I].Last4 := NStr(It, 'last4');
      Result.Keys[I].CreditsUsed := Int(It, 'credits_used');
    end
    else
    begin
      Result.Days[I].Date := Str(It, 'date');
      Result.Days[I].CreditsUsed := Int(It, 'credits_used');
      Result.Days[I].ByStatus := Counts(SubObject(It, 'by_status'));
    end;
  end;
end;

function DecodeBulkJob(Obj: TJSONObject): TEVBulkJob;
begin
  Result.Id := Str(Obj, 'id');
  Result.Status := Str(Obj, 'status');
  Result.Filename := NStr(Obj, 'filename');
  Result.TotalRows := NInt(Obj, 'total_rows');
  Result.UniqueEmails := NInt(Obj, 'unique_emails');
  Result.Duplicates := NInt(Obj, 'duplicates');
  Result.SyntaxInvalid := NInt(Obj, 'syntax_invalid');
  Result.LocalAnswered := NInt(Obj, 'local_answered');
  Result.Processed := Int(Obj, 'processed');
  Result.CreditsReserved := Int(Obj, 'credits_reserved');
  Result.CreditsCharged := Int(Obj, 'credits_charged');
  Result.Counts := Counts(SubObject(Obj, 'counts'));
  Result.ErrorCode := NStr(Obj, 'error_code');
  Result.WebhookEndpointId := NStr(Obj, 'webhook_endpoint_id');
  Result.CreatedAt := Str(Obj, 'created_at');
  Result.StartedAt := NStr(Obj, 'started_at');
  Result.FinishedAt := NStr(Obj, 'finished_at');
  Result.ExpiresAt := Str(Obj, 'expires_at');
end;

function DecodeServiceStatus(Obj: TJSONObject): TEVServiceStatus;
var
  C: TJSONObject;
begin
  Result.Status := Str(Obj, 'status');
  C := SubObject(Obj, 'components');
  Result.Website := Str(C, 'website');
  Result.Api := Str(C, 'api');
  Result.Bulk := Str(C, 'bulk');
  Result.SignIn := Str(C, 'sign_in');
  Result.Payments := Str(C, 'payments');
  Result.Support := Str(C, 'support');
  Result.UpdatedAt := Str(Obj, 'updated_at');
end;

procedure AddStr(Obj: TJSONObject; const Name: string; const V: TEVNullableString); overload;
begin
  if V.HasValue then
    Obj.Add(Name, V.Value)
  else
    Obj.Add(Name, TJSONNull.Create);
end;

procedure AddBool(Obj: TJSONObject; const Name: string; const V: TEVNullableBool);
begin
  if V.HasValue then
    Obj.Add(Name, V.Value)
  else
    Obj.Add(Name, TJSONNull.Create);
end;

procedure AddInt(Obj: TJSONObject; const Name: string; const V: TEVNullableInt);
begin
  if V.HasValue then
    Obj.Add(Name, V.Value)
  else
    Obj.Add(Name, TJSONNull.Create);
end;

function CountsToJSON(const C: TEVStatusCounts): TJSONObject;
var
  S: TEVStatusCount;
begin
  Result := TJSONObject.Create;
  for S in C do
    Result.Add(S.Status, S.Count);
end;

function ValidationResultToJSON(const R: TEVValidationResult): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('email', R.Email);
  Result.Add('status', R.Status);
  Result.Add('reason', R.Reason);
  Result.Add('action', R.Action);
  AddStr(Result, 'account', R.Account);
  AddStr(Result, 'domain', R.Domain);
  AddStr(Result, 'did_you_mean', R.DidYouMean);
  AddBool(Result, 'free_email', R.FreeEmail);
  AddBool(Result, 'role_account', R.RoleAccount);
  AddBool(Result, 'disposable', R.Disposable);
  AddBool(Result, 'catch_all_domain', R.CatchAllDomain);
  AddBool(Result, 'mx_found', R.MxFound);
  AddStr(Result, 'mx_record', R.MxRecord);
  AddStr(Result, 'smtp_provider', R.SmtpProvider);
  AddInt(Result, 'domain_age_days', R.DomainAgeDays);
  Result.Add('processed_at', R.ProcessedAt);
  Result.Add('credits_used', R.CreditsUsed);
  Result.Add('request_id', R.RequestId);
end;

function CreditsToJSON(const R: TEVCredits): TJSONObject;
var
  Lots: TJSONArray;
  L: TEVCreditLot;
begin
  Result := TJSONObject.Create;
  Result.Add('balance', R.Balance);
  Result.Add('debt', R.Debt);
  Result.Add('pending', R.Pending);
  Lots := TJSONArray.Create;
  for L in R.Lots do
    Lots.Add(TJSONObject.Create(['remaining', L.Remaining, 'expires_at', L.ExpiresAt]));
  Result.Add('lots', Lots);
end;

function UsageToJSON(const R: TEVUsage): TJSONObject;
var
  Items: TJSONArray;
  Totals, It: TJSONObject;
  D: TEVUsageDay;
  K: TEVUsageByKey;
begin
  Result := TJSONObject.Create;
  Result.Add('from', R.FromDate);
  Result.Add('to', R.ToDate);
  Result.Add('group_by', R.GroupBy);
  Totals := TJSONObject.Create;
  Totals.Add('credits_used', R.TotalCreditsUsed);
  Totals.Add('by_status', CountsToJSON(R.TotalByStatus));
  Result.Add('totals', Totals);
  Items := TJSONArray.Create;
  for D in R.Days do
  begin
    It := TJSONObject.Create;
    It.Add('date', D.Date);
    It.Add('credits_used', D.CreditsUsed);
    It.Add('by_status', CountsToJSON(D.ByStatus));
    Items.Add(It);
  end;
  for K in R.Keys do
  begin
    It := TJSONObject.Create;
    It.Add('key_id', K.KeyId);
    AddStr(It, 'name', K.Name);
    AddStr(It, 'last4', K.Last4);
    It.Add('credits_used', K.CreditsUsed);
    Items.Add(It);
  end;
  Result.Add('items', Items);
end;

function BulkJobToJSON(const R: TEVBulkJob): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', R.Id);
  Result.Add('status', R.Status);
  AddStr(Result, 'filename', R.Filename);
  AddInt(Result, 'total_rows', R.TotalRows);
  AddInt(Result, 'unique_emails', R.UniqueEmails);
  AddInt(Result, 'duplicates', R.Duplicates);
  AddInt(Result, 'syntax_invalid', R.SyntaxInvalid);
  AddInt(Result, 'local_answered', R.LocalAnswered);
  Result.Add('processed', R.Processed);
  Result.Add('credits_reserved', R.CreditsReserved);
  Result.Add('credits_charged', R.CreditsCharged);
  Result.Add('counts', CountsToJSON(R.Counts));
  AddStr(Result, 'error_code', R.ErrorCode);
  AddStr(Result, 'webhook_endpoint_id', R.WebhookEndpointId);
  Result.Add('created_at', R.CreatedAt);
  AddStr(Result, 'started_at', R.StartedAt);
  AddStr(Result, 'finished_at', R.FinishedAt);
  Result.Add('expires_at', R.ExpiresAt);
end;

function ServiceStatusToJSON(const R: TEVServiceStatus): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('status', R.Status);
  Result.Add('components', TJSONObject.Create(['website', R.Website, 'api', R.Api, 'bulk', R.Bulk,
    'sign_in', R.SignIn, 'payments', R.Payments, 'support', R.Support]));
  Result.Add('updated_at', R.UpdatedAt);
end;

end.
