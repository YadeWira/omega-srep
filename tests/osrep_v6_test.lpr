{ Tests of src/pascal/osrep_v6.pas (the embeddable -m0 to -m5 API).

    osrep_v6_test enc <in> <out> <method> <dup 0/1> <digest 0/1> <minlen>
                      <block> <depth> <stride> <threads> <seed>
    osrep_v6_test dec <in.osr> <out>
    osrep_v6_test self            built-in checks (exit 1 on a failure)

  tests/osrep_v6.sh runs them against the command line. }
program osrep_v6_test;

{$mode objfpc}{$H+}

uses
  {$ifdef unix}cthreads,{$endif} SysUtils, Classes, osrep_v6, osrep_m6,
  osrep_format;

var
  Fails: Integer = 0;
  Checks: Int64 = 0;

procedure Check(Cond: Boolean; const What: string);
begin
  Inc(Checks);
  if not Cond then
  begin
    Inc(Fails);
    if Fails <= 30 then
      WriteLn(StdErr, 'FAIL: ', What);
  end;
end;

function LoadFile(const Name: string): TBytes;
var
  F: TFileStream;
begin
  Result := nil;
  F := TFileStream.Create(Name, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, F.Size);
    if Length(Result) > 0 then
      F.ReadBuffer(Result[0], Length(Result));
  finally
    F.Free;
  end;
end;

procedure SaveFile(const Name: string; const B: TBytes);
var
  F: TFileStream;
begin
  F := TFileStream.Create(Name, fmCreate);
  try
    if Length(B) > 0 then
      F.WriteBuffer(B[0], Length(B));
  finally
    F.Free;
  end;
end;

function Encode(const Src: TBytes; const P: TOsrepV6Params;
  out R: LongInt): TBytes;
var
  Cap, Len: QWord;
begin
  Result := nil;
  Cap := OsrepV6Bound(Length(Src), P);
  SetLength(Result, Cap);
  R := OsrepV6Encode(PByte(Src), Length(Src), @Result[0], Cap, Len, P);
  if R = OSREP_M6_OK then
    SetLength(Result, Len)
  else
    Result := nil;
end;

function StreamDecode(A, B: TStream; Len, MaxMem: QWord): LongInt;
begin
  Result := OsrepV6DecodeStream(A, B, Len, MaxMem);
end;

function StreamMem(A: TStream; out Mem: QWord; out Exact: Boolean): LongInt;
begin
  Result := OsrepV6DecodeStreamMem(A, Mem);
  Exact := True;
end;

function OtherSize(A: TStream; out Len: QWord): LongInt;
begin
  Result := OsrepM6OrigSizeStream(A, Len);
end;

function StreamSize(A: TStream; out Len: QWord): LongInt;
begin
  Result := OsrepV6OrigSizeStream(A, Len);
end;

{$i osrep_stream_check.inc}

function Decode(const S: TBytes; out R: LongInt): TBytes;
var
  Orig: QWord;
begin
  Result := nil;
  R := OsrepV6OrigSize(PByte(S), Length(S), Orig);
  if R <> OSREP_M6_OK then
    Exit;
  if Orig > 1 shl 28 then
  begin
    R := OSREP_M6_E_MEM;   { a damaged size: not worth the memory }
    Exit;
  end;
  SetLength(Result, Orig);
  R := OsrepV6Decode(PByte(S), Length(S), PByte(Result), Orig);
  StreamCheck(S, Result, Orig, R);
end;

function Same(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) = Length(B)) and
    ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A)));
end;

{$push}{$Q-}{$R-} { wraps on purpose }
function Next(var X: LongWord): LongWord;
begin
  X := X xor (X shl 13);
  X := X xor (X shr 17);
  X := X xor (X shl 5);
  Result := X;
end;
{$pop}

{ 0 random; 1 one byte repeated; 2 a random part three times, with changes;
  3 the worst for OsrepV6Bound: 4-byte words, all different, and then the same
  words in another order, so nearly every match is as short as it can be and
  comes from far away }
function MakeInput(Kind, Size: Integer; Seed: LongWord): TBytes;
var
  I, J, N, Base: Integer;
  X, T: LongWord;
  W: array of LongWord;
begin
  Result := nil;
  SetLength(Result, Size);
  X := Seed * 2 + 1;
  case Kind of
    0:
      for I := 0 to Size - 1 do
        Result[I] := Next(X) and 255;
    1:
      for I := 0 to Size - 1 do
        Result[I] := 97;
    2:
      begin
        Base := Size div 3 + 1;
        for I := 0 to Size - 1 do
          if (I < Base) or (Next(X) mod 5000 = 0) then
            Result[I] := Next(X) and 255
          else
            Result[I] := Result[I - Base];
      end;
  else
    begin
      N := Size div 8;
      SetLength(W, N);
      for I := 0 to N - 1 do
        W[I] := Next(X);
      for I := 0 to N - 1 do
        Move(W[I], Result[4 * I], 4);
      for I := N - 1 downto 1 do
      begin
        J := Next(X) mod LongWord(I + 1);
        T := W[I];
        W[I] := W[J];
        W[J] := T;
      end;
      for I := 0 to N - 1 do
        Move(W[I], Result[4 * (N + I)], 4);
    end;
  end;
end;

type
  TLog = record
    Calls, StopAt, Cancels, StopCancel: Int64;
    Done, Total: QWord;
    Thread: TThreadID;
    Bad: Boolean;
  end;
  PLog = ^TLog;

procedure OnProgress(User: Pointer; Pass, Passes: LongWord; Done, Total: QWord);
begin
  with PLog(User)^ do
  begin
    if (GetCurrentThreadId <> Thread) or (Pass <> 1) or (Passes <> 1) or
       (Done > Total) or ((Calls > 0) and (Done < PLog(User)^.Done)) then
      Bad := True;
    Inc(Calls);
  end;
  PLog(User)^.Done := Done;
  PLog(User)^.Total := Total;
end;

function OnCancel(User: Pointer): LongInt;
begin
  Inc(PLog(User)^.Cancels);
  Result := Ord(((PLog(User)^.StopAt > 0) and
    (PLog(User)^.Calls >= PLog(User)^.StopAt)) or
    ((PLog(User)^.StopCancel > 0) and
    (PLog(User)^.Cancels >= PLog(User)^.StopCancel)));
end;

procedure HookTest;
var
  P: TOsrepV6Params;
  L: TLog;
  Src, S, T: TBytes;
  M, I, R: LongInt;
  N: Int64;

  procedure Start(StopAt, StopCancel: Int64);
  begin
    FillChar(L, SizeOf(L), 0);
    L.StopAt := StopAt;
    L.StopCancel := StopCancel;
    L.Thread := GetCurrentThreadId;
    OsrepSetHooks(@OnProgress, @OnCancel, @L);
  end;

begin
  NoStreamCheck := True;
  Src := MakeInput(2, 5000000, 77);
  for M := 0 to 5 do
  begin
    OsrepV6ParamsDefault(P, M);
    P.BlockSize := 1 shl 20;
    P.Threads := 1 + M mod 3;
    P.Dup := M in [1, 2, 4];
    OsrepClearHooks;
    S := Encode(Src, P, R);
    Start(0, 0);
    T := Encode(Src, P, R);
    Check((R = OSREP_M6_OK) and Same(S, T), 'hooks change the stream');
    Check(not L.Bad and (L.Calls > 2) and (L.Done = L.Total), 'encode progress');
    N := L.Cancels;
    if P.Dup then
      Check(N > L.Calls, 'no cancel call while -dup looks for chunks');
    for I := 1 to 8 do
    begin
      Start(0, 1 + (N - 1) * (I - 1) div 7);
      T := Encode(Src, P, R);
      Check((R = OSREP_M6_E_CANCELLED) and (L.Cancels = L.StopCancel),
        Format('encode -m%d: cancel at %d of %d: %d', [M, L.StopCancel, N, R]));
    end;
    Check(OsrepV6LastError = 'cancelled', 'cancel: the message');
    Start(0, 0);
    T := Decode(S, R);
    Check((R = OSREP_M6_OK) and Same(T, Src), 'decode with hooks');
    Check(not L.Bad and (L.Calls > 2) and (L.Done = L.Total), 'decode progress');
    Start(2, 0);
    T := Decode(S, R);
    Check(R = OSREP_M6_E_CANCELLED, 'decode: cancel');
  end;
  OsrepClearHooks;
end;

type
  TWorker = class(TThread)
  public
    Input, Expect: TBytes;
    P: TOsrepV6Params;
    Ok: Boolean;
    procedure Execute; override;
  end;

procedure TWorker.Execute;
var
  S, D: TBytes;
  I, R: LongInt;
begin
  Ok := True;
  for I := 1 to 3 do
  begin
    S := Encode(Input, P, R);
    Ok := Ok and (R = OSREP_M6_OK) and Same(S, Expect);
    D := Decode(S, R);
    Ok := Ok and (R = OSREP_M6_OK) and Same(D, Input);
  end;
end;

procedure StreamTest;
var
  P: TOsrepV6Params;
  S, D: TBytes;
  R: LongInt;
begin
  { the second half repeats the first: -dup reads it back }
  D := MakeInput(3, 900000, 5);
  SetLength(D, 1800000);
  Move(D[0], D[900000], 900000);
  OsrepV6ParamsDefault(P, 1);
  P.BlockSize := 1 shl 16;
  S := Encode(D, P, R);
  StreamErrors(S, D, '-m1');
end;

{ a damaged list of chunks is damage, not another size }
procedure DupListTest;
var
  P: TOsrepV6Params;
  Src, S, T, D: TBytes;
  A: TMemoryStream;
  R, I, N: LongInt;
  Size, Mem: QWord;
begin
  Src := MakeInput(3, 400000, 5);
  Move(Src[0], Src[200000], 200000);
  OsrepV6ParamsDefault(P, 3);
  P.Dup := True;
  S := Encode(Src, P, R);
  Check(R = OSREP_M6_OK, 'dup list: encode');
  { the footer has the size of the list, which is just before it }
  N := S[Length(S) - 12] + S[Length(S) - 11] shl 8;
  Check((N > 28) and (N < 5000), 'dup list: size');
  SetLength(D, Length(Src));
  for I := Length(S) - 36 - N to Length(S) - 37 do
  begin
    T := Copy(S);
    T[I] := T[I] xor 1;
    Check(OsrepV6Decode(@T[0], Length(T), @D[0], Length(D)) = OSREP_M6_E_DATA,
      Format('dup list: byte %d', [I]));
    Check(OsrepV6OrigSize(@T[0], Length(T), Size) = OSREP_M6_E_DATA,
      Format('dup list: size, byte %d', [I]));
  end;
  A := TMemoryStream.Create;
  A.WriteBuffer(T[0], Length(T));
  A.Position := 0;
  Check((OsrepV6DecodeStreamMem(A, Mem) = OSREP_M6_E_DATA) and (Mem = 0) and
    (A.Position = 0), 'dup list: memory');
  A.Free;
  Check(OsrepV6DecodeStreamMem(nil, Mem) = OSREP_M6_E_ARG, 'memory of nil');
end;

procedure SelfTest;
const
  Sizes: array[0..8] of Integer = (0, 1, 5, 127, 4096, 4097, 70000, 300001,
    1500000);
var
  P, Q: TOsrepV6Params;
  Src, S, D, Buf: TBytes;
  M, K, V, I, R, Step: LongInt;
  Len, Orig: QWord;
  Used: QWord;
  What: string;
  W: array[0..5] of TWorker;
  M6: TOsrepM6Params;
begin
  { round trips, the bound, the size of the buffers }
  for M := 0 to 5 do
    for K := 0 to 3 do
      for I := 0 to High(Sizes) do
        for V := 0 to 3 do
        begin
          OsrepV6ParamsDefault(P, M);
          case V of
            1: begin P.BlockSize := 4096; P.Digest := False; end;
            2: begin P.BlockSize := 100000; P.Dup := True; P.Seed := 12345; end;
            3: begin P.MinLen := 32; P.Stride := 3; P.ChainDepth := 1;
                 P.Threads := 3; P.BlockSize := 65536; end;
          end;
          What := Format('-m%d input %d of %d, set %d', [M, K, Sizes[I], V]);
          Src := MakeInput(K, Sizes[I], 7 * I + K);
          S := Encode(Src, P, R);
          Check(R = OSREP_M6_OK, What + ': encode: ' + OsrepV6LastError);
          if R <> OSREP_M6_OK then
            Continue;
          D := Decode(S, R);
          Check((R = OSREP_M6_OK) and Same(D, Src), What + ': round trip');
          { exactly enough room, and one byte less }
          Buf := nil;
          SetLength(Buf, Length(S));
          R := OsrepV6Encode(PByte(Src), Length(Src), @Buf[0], Length(S), Len, P);
          Check((R = OSREP_M6_OK) and Same(Buf, S), What + ': exact buffer');
          R := OsrepV6Encode(PByte(Src), Length(Src), @Buf[0], Length(S) - 1,
            Len, P);
          Check((R = OSREP_M6_E_DST) and (Len = 0), What + ': short buffer');
          D := nil;
          SetLength(D, Length(Src) + 1);
          Check(OsrepV6Decode(PByte(S), Length(S), @D[0], Length(Src) + 1) =
            OSREP_M6_E_DST, What + ': decode, buffer too large');
          if Length(Src) > 0 then
            Check(OsrepV6Decode(PByte(S), Length(S), @D[0], Length(Src) - 1) =
              OSREP_M6_E_DST, What + ': decode, buffer too small');
        end;

  { the worst input for the bound, in blocks of several sizes }
  Used := 0;
  for M := 3 to 5 do
    for V := 0 to 3 do
    begin
      OsrepV6ParamsDefault(P, M);
      P.BlockSize := 1 shl (13 + 3 * V);
      P.ChainDepth := 1;
      Src := MakeInput(3, 5000000, 3 + V);
      S := Encode(Src, P, R);
      Check(R = OSREP_M6_OK, 'bound: ' + OsrepV6LastError);
      if R = OSREP_M6_OK then
      begin
        Len := QWord(Length(S)) * 100 div OsrepV6Bound(Length(Src), P);
        if Len > Used then
          Used := Len;
      end;
    end;
  WriteLn('  the largest stream takes ', Used, ' % of the bound');

  { damage: a cut anywhere and a changed byte anywhere are errors, except in
    the seed of a stream without data; never a crash }
  for V := 0 to 3 do
  begin
    OsrepV6ParamsDefault(P, 2 + V);
    P.BlockSize := 4096;
    P.Dup := V <> 1;
    P.Digest := V <> 2;
    Src := MakeInput(2, 30000, 50 + V);
    S := Encode(Src, P, R);
    Step := 1 + Length(S) div 6000;
    I := 0;
    while I < Length(S) do
    begin
      D := Copy(S, 0, I);
      D := Decode(D, R);
      Check(R <> OSREP_M6_OK, Format('cut at %d accepted', [I]));
      Buf := Copy(S);
      Buf[I] := Buf[I] xor (1 shl (I and 7));
      D := Decode(Buf, R);
      Check(R <> OSREP_M6_OK, Format('changed byte %d accepted', [I]));
      Check(OsrepV6LastError <> '', 'an error without a message');
      Inc(I, Step);
    end;
    SetLength(S, Length(S) + 1);
    D := Decode(S, R);
    Check(R = OSREP_M6_E_DATA, 'one byte more');
  end;

  { the other formats, both ways }
  Src := MakeInput(2, 50000, 4);
  OsrepM6ParamsDefault(M6);
  Buf := nil;
  SetLength(Buf, OsrepM7Bound(Length(Src), M6));
  R := OsrepM6Encode(@Src[0], Length(Src), @Buf[0], Length(Buf), Len, M6);
  Check(OsrepV6OrigSize(@Buf[0], Len, Orig) = OSREP_M6_E_VERSION, 'v7: size');
  Check(OsrepV6Decode(@Buf[0], Len, @Src[0], Length(Src)) = OSREP_M6_E_VERSION,
    'v7: decode');
  R := OsrepM7Encode(@Src[0], Length(Src), @Buf[0], Length(Buf), Len, M6);
  Check(OsrepV6OrigSize(@Buf[0], Len, Orig) = OSREP_M6_E_VERSION, 'v8: size');
  OsrepV6ParamsDefault(P);
  S := Encode(Src, P, R);
  Check(OsrepM6OrigSize(@S[0], Length(S), Orig) = OSREP_M6_E_VERSION,
    'osrep_m6 reads v6');
  Check((OsrepV6OrigSize(@S[0], Length(S), Orig) = OSREP_M6_OK) and
    (Orig = QWord(Length(Src))) and (OsrepV6LastError = ''), 'v6: size');

  { parameters }
  Check((P.Method = 3) and (P.Threads = 1) and P.Digest and not P.Dup, 'defaults');
  for I := 0 to 12 do
  begin
    Q := P;
    case I of
      0: Q.Method := -1;
      1: Q.Method := 6;
      2: Q.MinLen := 3;
      3: Q.MinLen := 65537;
      4: Q.BlockSize := 0;
      5: Q.BlockSize := 4095;
      6: Q.BlockSize := OSREP_V6_BLOCK_MAX + 1;
      7: Q.ChainDepth := 0;
      8: Q.Stride := 0;
      9: Q.Threads := -1;
      10: Q.Stride := High(LongWord);
      11: Q.ChainDepth := High(LongWord);
      12: Q.Method := 7;
    end;
    Check(OsrepV6Check(Q) = OSREP_M6_E_ARG, Format('bad parameter %d', [I]));
    OsrepV6Bound(1000, Q);
    Check(OsrepV6Encode(@Src[0], 10, @Buf[0], Length(Buf), Len, Q) =
      OSREP_M6_E_ARG, Format('encode with bad parameter %d', [I]));
  end;
  Check(OsrepV6Encode(nil, 10, @Buf[0], Length(Buf), Len, P) = OSREP_M6_E_ARG,
    'nil input');
  Check(OsrepV6Encode(@Src[0], 10, nil, 0, Len, P) = OSREP_M6_E_ARG, 'nil output');
  Check(OsrepV6Decode(@S[0], Length(S), nil, Length(Src)) = OSREP_M6_E_ARG,
    'nil output, decode');
  Check(OsrepV6OrigSize(nil, 0, Orig) = OSREP_M6_E_DATA, 'empty stream');

  { several calls at once }
  for I := 0 to High(W) do
  begin
    W[I] := TWorker.Create(True);
    W[I].Input := MakeInput(2, 900000, 20 + I);
    OsrepV6ParamsDefault(W[I].P, I);
    W[I].P.BlockSize := 200000;
    W[I].P.Threads := 1 + I mod 2;
    W[I].Expect := Encode(W[I].Input, W[I].P, R);
  end;
  for I := 0 to High(W) do
    W[I].Start;
  for I := 0 to High(W) do
  begin
    W[I].WaitFor;
    Check(W[I].Ok, Format('call %d of several at once', [I]));
    W[I].Free;
  end;

  DupListTest;
  StreamTest;
  HookTest;
end;

var
  P: TOsrepV6Params;
  S: TBytes;
  R: LongInt;
begin
  R := OSREP_M6_OK;
  if (ParamCount = 1) and (ParamStr(1) = 'self') then
  begin
    SelfTest;
    WriteLn('  ', Checks, ' checks, ', Fails, ' failed');
    if Fails > 0 then
      Halt(1);
  end
  else if (ParamCount = 12) and (ParamStr(1) = 'enc') then
  begin
    OsrepV6ParamsDefault(P, StrToInt(ParamStr(4)));
    P.Dup := ParamStr(5) = '1';
    P.Digest := ParamStr(6) = '1';
    P.MinLen := StrToInt(ParamStr(7));
    P.BlockSize := StrToInt(ParamStr(8));
    P.ChainDepth := StrToInt(ParamStr(9));
    P.Stride := StrToInt(ParamStr(10));
    P.Threads := StrToInt(ParamStr(11));
    P.Seed := StrToQWord(ParamStr(12));
    S := Encode(LoadFile(ParamStr(2)), P, R);
    if R = OSREP_M6_OK then
      SaveFile(ParamStr(3), S);
  end
  else if (ParamCount = 3) and (ParamStr(1) = 'decs') then
    DecodeFiles(ParamStr(2), ParamStr(3))
  else if (ParamCount = 4) and (ParamStr(1) = 'decs') then
    DecodeFiles(ParamStr(2), ParamStr(3), StrToQWord(ParamStr(4)))
  else if (ParamCount = 3) and (ParamStr(1) = 'dec') then
  begin
    ForeignStreams := True;
    S := Decode(LoadFile(ParamStr(2)), R);
    if R = OSREP_M6_OK then
      SaveFile(ParamStr(3), S);
  end
  else
  begin
    WriteLn(StdErr, 'usage: see the source');
    Halt(2);
  end;
  if R <> OSREP_M6_OK then
    WriteLn(StdErr, OsrepV6ErrorText(R), ': ', OsrepV6LastError);
  if (R <> OSREP_M6_OK) or (Fails > 0) then
    Halt(1);
end.
