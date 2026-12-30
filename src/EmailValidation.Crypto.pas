{ SHA-256 and HMAC-SHA256 (FIPS 180-4, RFC 2104), strict standard base64 (RFC 4648 section 4: padding required, no
  whitespace) and a constant-time comparison, for webhook signatures. Free Pascal's standard library has no SHA-256. }
unit EmailValidation.Crypto;

{$mode delphi}{$H+}
{$Q-}{$R-}

interface

type
  TSha256Digest = array[0..31] of Byte;

function Sha256(const Data: RawByteString): TSha256Digest;
function HmacSha256(const Key, Data: RawByteString): RawByteString;
function Base64Encode(const Data: RawByteString): string;
{ Decodes strict standard base64; False for any character outside the alphabet, missing padding or whitespace. }
function Base64DecodeStrict(const Text: string; out Data: RawByteString): Boolean;
{ Equal length and bytes, in time that depends only on the lengths. }
function ConstantTimeEquals(const A, B: RawByteString): Boolean;

implementation

const
  K: array[0..63] of LongWord = (
    $428a2f98, $71374491, $b5c0fbcf, $e9b5dba5, $3956c25b, $59f111f1, $923f82a4, $ab1c5ed5,
    $d807aa98, $12835b01, $243185be, $550c7dc3, $72be5d74, $80deb1fe, $9bdc06a7, $c19bf174,
    $e49b69c1, $efbe4786, $0fc19dc6, $240ca1cc, $2de92c6f, $4a7484aa, $5cb0a9dc, $76f988da,
    $983e5152, $a831c66d, $b00327c8, $bf597fc7, $c6e00bf3, $d5a79147, $06ca6351, $14292967,
    $27b70a85, $2e1b2138, $4d2c6dfc, $53380d13, $650a7354, $766a0abb, $81c2c92e, $92722c85,
    $a2bfe8a1, $a81a664b, $c24b8b70, $c76c51a3, $d192e819, $d6990624, $f40e3585, $106aa070,
    $19a4c116, $1e376c08, $2748774c, $34b0bcb5, $391c0cb3, $4ed8aa4a, $5b9cca4f, $682e6ff3,
    $748f82ee, $78a5636f, $84c87814, $8cc70208, $90befffa, $a4506ceb, $bef9a3f7, $c67178f2);
  ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

function Ror(X: LongWord; N: Integer): LongWord; inline;
begin
  Result := (X shr N) or (X shl (32 - N));
end;

function Sha256(const Data: RawByteString): TSha256Digest;
var
  H: array[0..7] of LongWord;
  W: array[0..63] of LongWord;
  Msg: RawByteString;
  BitLen: QWord;
  I, J, Blocks: Integer;
  A, B, C, D, E, F, G, HH, S0, S1, T1, T2: LongWord;
begin
  H[0] := $6a09e667; H[1] := $bb67ae85; H[2] := $3c6ef372; H[3] := $a54ff53a;
  H[4] := $510e527f; H[5] := $9b05688c; H[6] := $1f83d9ab; H[7] := $5be0cd19;
  BitLen := QWord(Length(Data)) * 8;
  Msg := Data + #$80;
  while (Length(Msg) mod 64) <> 56 do
    Msg := Msg + #0;
  for I := 7 downto 0 do
    Msg := Msg + AnsiChar((BitLen shr (I * 8)) and $FF);
  Blocks := Length(Msg) div 64;
  for J := 0 to Blocks - 1 do
  begin
    for I := 0 to 15 do
      W[I] := (LongWord(Ord(Msg[J * 64 + I * 4 + 1])) shl 24) or (LongWord(Ord(Msg[J * 64 + I * 4 + 2])) shl 16) or
        (LongWord(Ord(Msg[J * 64 + I * 4 + 3])) shl 8) or LongWord(Ord(Msg[J * 64 + I * 4 + 4]));
    for I := 16 to 63 do
    begin
      S0 := Ror(W[I - 15], 7) xor Ror(W[I - 15], 18) xor (W[I - 15] shr 3);
      S1 := Ror(W[I - 2], 17) xor Ror(W[I - 2], 19) xor (W[I - 2] shr 10);
      W[I] := W[I - 16] + S0 + W[I - 7] + S1;
    end;
    A := H[0]; B := H[1]; C := H[2]; D := H[3]; E := H[4]; F := H[5]; G := H[6]; HH := H[7];
    for I := 0 to 63 do
    begin
      S1 := Ror(E, 6) xor Ror(E, 11) xor Ror(E, 25);
      T1 := HH + S1 + ((E and F) xor ((not E) and G)) + K[I] + W[I];
      S0 := Ror(A, 2) xor Ror(A, 13) xor Ror(A, 22);
      T2 := S0 + ((A and B) xor (A and C) xor (B and C));
      HH := G; G := F; F := E; E := D + T1; D := C; C := B; B := A; A := T1 + T2;
    end;
    H[0] := H[0] + A; H[1] := H[1] + B; H[2] := H[2] + C; H[3] := H[3] + D;
    H[4] := H[4] + E; H[5] := H[5] + F; H[6] := H[6] + G; H[7] := H[7] + HH;
  end;
  for I := 0 to 7 do
    for J := 0 to 3 do
      Result[I * 4 + J] := (H[I] shr (24 - J * 8)) and $FF;
end;

function DigestString(const D: TSha256Digest): RawByteString;
begin
  SetLength(Result, 32);
  Move(D[0], Result[1], 32);
end;

function HmacSha256(const Key, Data: RawByteString): RawByteString;
var
  K0, IPad, OPad: RawByteString;
  I: Integer;
begin
  if Length(Key) > 64 then
    K0 := DigestString(Sha256(Key))
  else
    K0 := Key;
  SetLength(IPad, 64);
  SetLength(OPad, 64);
  for I := 1 to 64 do
  begin
    if I <= Length(K0) then
    begin
      IPad[I] := AnsiChar(Ord(K0[I]) xor $36);
      OPad[I] := AnsiChar(Ord(K0[I]) xor $5c);
    end
    else
    begin
      IPad[I] := AnsiChar($36);
      OPad[I] := AnsiChar($5c);
    end;
  end;
  Result := DigestString(Sha256(OPad + DigestString(Sha256(IPad + Data))));
end;

function Base64Encode(const Data: RawByteString): string;
var
  I, N: Integer;
  V: LongWord;
begin
  Result := '';
  I := 1;
  N := Length(Data);
  while I <= N do
  begin
    V := LongWord(Ord(Data[I])) shl 16;
    if I + 1 <= N then
      V := V or (LongWord(Ord(Data[I + 1])) shl 8);
    if I + 2 <= N then
      V := V or LongWord(Ord(Data[I + 2]));
    Result := Result + ALPHABET[(V shr 18) and 63 + 1] + ALPHABET[(V shr 12) and 63 + 1];
    if I + 1 <= N then
      Result := Result + ALPHABET[(V shr 6) and 63 + 1]
    else
      Result := Result + '=';
    if I + 2 <= N then
      Result := Result + ALPHABET[V and 63 + 1]
    else
      Result := Result + '=';
    Inc(I, 3);
  end;
end;

function Base64DecodeStrict(const Text: string; out Data: RawByteString): Boolean;
var
  I, J, Pad, P: Integer;
  V: LongWord;
  Vals: array[0..3] of Integer;
begin
  Data := '';
  if (Length(Text) = 0) or (Length(Text) mod 4 <> 0) then
    Exit(False);
  Pad := 0;
  if Text[Length(Text)] = '=' then
    Inc(Pad);
  if (Length(Text) > 1) and (Text[Length(Text) - 1] = '=') then
    Inc(Pad);
  I := 1;
  while I <= Length(Text) do
  begin
    for J := 0 to 3 do
    begin
      P := I + J;
      if (Text[P] = '=') and (P > Length(Text) - Pad) then
        Vals[J] := 0
      else
      begin
        Vals[J] := Pos(Text[P], ALPHABET) - 1;
        if Vals[J] < 0 then
          Exit(False);
      end;
    end;
    V := (LongWord(Vals[0]) shl 18) or (LongWord(Vals[1]) shl 12) or (LongWord(Vals[2]) shl 6) or
      LongWord(Vals[3]);
    Data := Data + AnsiChar((V shr 16) and $FF);
    if (I + 4 <= Length(Text)) or (Pad < 2) then
      Data := Data + AnsiChar((V shr 8) and $FF);
    if (I + 4 <= Length(Text)) or (Pad < 1) then
      Data := Data + AnsiChar(V and $FF);
    Inc(I, 4);
  end;
  Result := True;
end;

function ConstantTimeEquals(const A, B: RawByteString): Boolean;
var
  I: Integer;
  Diff: Byte;
begin
  if Length(A) <> Length(B) then
    Exit(False);
  Diff := 0;
  for I := 1 to Length(A) do
    Diff := Diff or (Ord(A[I]) xor Ord(B[I]));
  Result := Diff = 0;
end;

end.
