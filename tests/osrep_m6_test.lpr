{ Tests of src/pascal/osrep_m6.pas (the embeddable -m6 / v7 API).

    osrep_m6_test enc <in> <out> <minlen> <align> <block> <digest 0/1> [threads]
    osrep_m6_test enc7 ...        the same with OsrepM7Encode; prints
                                  OsrepM7EncMem
    osrep_m6_test dec <in.osr> <out>
    osrep_m6_test self            built-in checks (exit 1 on a failure)
    osrep_m6_test reject <file>   the file must decode with an error

  tests/osrep_m6.sh runs them against the CLI and both builds. }
program osrep_m6_test;

{$mode objfpc}{$H+}

uses
  { NO_CTHREADS: a Unix program without thread support }
  {$ifdef unix}{$ifndef NO_CTHREADS}cthreads,{$endif}{$endif} SysUtils, Classes, osrep_m6, osrep_v6,
  osrep_format, osrep_encoder, osrep_decoder;

var
  Fails: Integer = 0;
  Checks: Int64 = 0;
  Near: Boolean = False;   { Encode uses the calls of -m7 }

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
  F := TFileStream.Create(Name, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, F.Size);
    if Length(Result) > 0 then
      F.ReadBuffer(Result[0], Length(Result));
  finally
    F.Free;
  end;
end;

procedure SaveFile(const Name: string; P: PByte; Len: QWord);
var
  F: TFileStream;
begin
  F := TFileStream.Create(Name, fmCreate);
  try
    if Len > 0 then
      F.WriteBuffer(P^, Len);
  finally
    F.Free;
  end;
end;

function BytesPtr(const B: TBytes): PByte;
begin
  if Length(B) = 0 then
    Result := nil
  else
    Result := @B[0];
end;

function Bound(Len: QWord; const P: TOsrepM6Params): QWord;
begin
  if Near then
    Result := OsrepM7Bound(Len, P)
  else
    Result := OsrepM6Bound(Len, P);
end;

function Encode(const Src: TBytes; const P: TOsrepM6Params;
  out R: LongInt): TBytes;
var
  Cap, Len: QWord;
begin
  Cap := Bound(Length(Src), P);
  SetLength(Result, Cap);
  if Near then
    R := OsrepM7Encode(BytesPtr(Src), Length(Src), @Result[0], Cap, Len, P)
  else
    R := OsrepM6Encode(BytesPtr(Src), Length(Src), @Result[0], Cap, Len, P);
  if R = OSREP_M6_OK then
    SetLength(Result, Len)
  else
    Result := nil;
end;

function StreamDecode(A, B: TStream; Len, MaxMem: QWord): LongInt;
begin
  Result := OsrepM6DecodeStream(A, B, Len, MaxMem);
end;

function StreamMem(A: TStream; out Mem: QWord; out Exact: Boolean): LongInt;
var
  Info: TOsrepM6Info;
begin
  Result := OsrepM6InfoStream(A, Info);
  Mem := Info.DecodeStreamMem;
  Exact := Info.Version = 7;   { v8 may declare more than there is }
end;

function OtherSize(A: TStream; out Len: QWord): LongInt;
begin
  Result := OsrepV6OrigSizeStream(A, Len);
end;

function StreamSize(A: TStream; out Len: QWord): LongInt;
begin
  Result := OsrepM6OrigSizeStream(A, Len);
end;

{$i osrep_stream_check.inc}

function Decode(const S: TBytes; out R: LongInt): TBytes;
var
  Orig: QWord;
begin
  Result := nil;
  R := OsrepM6OrigSize(BytesPtr(S), Length(S), Orig);
  if R <> OSREP_M6_OK then
    Exit;
  if Orig > 1 shl 30 then
  begin
    R := OSREP_M6_E_MEM;
    Exit;
  end;
  SetLength(Result, Orig);
  { a non-nil pointer even for an empty output }
  if Orig = 0 then
    R := OsrepM6Decode(BytesPtr(S), Length(S), PByte(@R), 0)
  else
    R := OsrepM6Decode(BytesPtr(S), Length(S), @Result[0], Orig);
  StreamCheck(S, Result, Orig, R);
end;

function Same(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) = Length(B)) and
    ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A)));
end;

{ inputs: empty, tiny, runs, random, repeated text with edits, data with
  repeats far apart and across blocks }
{$push}{$Q-}{$R-} { the generator wraps on purpose }
function MakeInput(Kind: Integer; Size: Integer; Seed: LongWord): TBytes;
var
  I, J, K: Integer;
  X: LongWord;
  Base: TBytes;
begin
  X := Seed * 2654435761 + 1;
  SetLength(Result, Size);
  case Kind of
    0: ;
    4: begin   { copies of a random piece with changes }
         K := Size div 4 + 1;
         for I := 0 to Size - 1 do
         begin
           X := X * 1103515245 + 12345;
           if (I < K) or ((X shr 16) mod 2000 = 0) then
             Result[I] := Byte(X shr 16)
           else
             Result[I] := Result[I - K];
         end;
       end;
    1: for I := 0 to Size - 1 do
         Result[I] := Byte(I div 1000);
    2: for I := 0 to Size - 1 do
       begin
         X := X * 1103515245 + 12345;
         Result[I] := Byte(X shr 16);
       end;
  else
    begin
      { a random base of 40 KB repeated with edits, and random gaps }
      SetLength(Base, 40000);
      for I := 0 to High(Base) do
      begin
        X := X * 1103515245 + 12345;
        Base[I] := Byte(X shr 16);
      end;
      I := 0;
      K := 0;
      while I < Size do
      begin
        X := X * 1103515245 + 12345;
        if (X shr 20) and 3 = 0 then
        begin
          { a random gap }
          J := 100 + Integer((X shr 8) mod 3000);
          while (J > 0) and (I < Size) do
          begin
            X := X * 1103515245 + 12345;
            Result[I] := Byte(X shr 16);
            Inc(I);
            Dec(J);
          end;
        end
        else
        begin
          J := Integer((X shr 4) mod 20000);
          while (J < Length(Base)) and (I < Size) do
          begin
            Result[I] := Base[J];
            Inc(I);
            Inc(J);
          end;
          Base[(K * 7919) mod Length(Base)] := Byte(K);
          Inc(K);
        end;
      end;
    end;
  end;
end;
{$pop}

type
  TWorker = class(TThread)
  public
    Input: TBytes;
    P: TOsrepM6Params;
    Expect: TBytes;
    Ok: Boolean;
    procedure Execute; override;
  end;

procedure TWorker.Execute;
var
  S, D: TBytes;
  R, I: LongInt;
begin
  Ok := True;
  for I := 1 to 3 do
  begin
    S := Encode(Input, P, R);
    if (R <> OSREP_M6_OK) or not Same(S, Expect) then
      Ok := False;
    D := Decode(S, R);
    if (R <> OSREP_M6_OK) or not Same(D, Input) then
      Ok := False;
  end;
end;

type
  THookLog = record
    Calls, StopAt: Int64;        { StopAt: cancel at this call; 0 = never }
    Pass, Passes: LongWord;
    Done, Total: QWord;
    Thread: TThreadID;
    Bad: Boolean;
  end;
  PHookLog = ^THookLog;

procedure LogProgress(User: Pointer; Pass, Passes: LongWord; Done, Total: QWord);
var
  L: PHookLog;
begin
  L := PHookLog(User);
  if (GetCurrentThreadId <> L^.Thread) or (Done > Total) or (Pass > Passes) then
    L^.Bad := True;
  if L^.Calls > 0 then
    if (Pass < L^.Pass) or (Passes <> L^.Passes) or (Total <> L^.Total) or
       ((Pass = L^.Pass) and (Done < L^.Done)) or
       ((Pass > L^.Pass) and (L^.Done <> L^.Total)) then
      L^.Bad := True;
  L^.Pass := Pass;
  L^.Passes := Passes;
  L^.Done := Done;
  L^.Total := Total;
  Inc(L^.Calls);
end;

function LogCancel(User: Pointer): LongInt;
begin
  Result := Ord((PHookLog(User)^.StopAt > 0) and
    (PHookLog(User)^.Calls >= PHookLog(User)^.StopAt));
end;

procedure HookTest;
var
  P: TOsrepM6Params;
  Src, S, T, D: TBytes;
  L: THookLog;
  R, Th, I: LongInt;
  N: Int64;
  Opt: TEncoderOptions;
  InS, OutS: TMemoryStream;
  Rd: TArchiveReader;

  procedure Start(StopAt: Int64);
  begin
    FillChar(L, SizeOf(L), 0);
    L.StopAt := StopAt;
    L.Thread := GetCurrentThreadId;
    OsrepSetHooks(@LogProgress, @LogCancel, @L);
  end;

  procedure Complete(const What: string; Passes: LongWord);
  begin
    Check(not L.Bad and (L.Pass = Passes) and (L.Passes = Passes) and
      (L.Done = L.Total) and (L.Total = QWord(Length(Src))),
      'progress: ' + What);
  end;

  { the v6 methods; the code of the EOsrepError, 0 = none }
  function V6(Threads: LongInt; Decode: Boolean): LongInt;
  begin
    Result := 0;
    Rd := nil;
    try
      try
        if Decode then
        begin
          OutS.Position := 0;
          Rd := TArchiveReader.CreateFromStream(OutS, False);
          Rd.DecodeToBytes(D);
        end
        else
        begin
          Opt := DefaultEncoderOptions;
          Opt.Method := 3;
          Opt.BlockSize := 1 shl 20;
          Opt.Threads := Threads;
          InS.Position := 0;
          OutS.Clear;
          EncodeToStream(InS, OutS, Opt);
        end;
      except
        on E: EOsrepError do
          Result := E.Code;
      end;
    finally
      Rd.Free;
    end;
  end;

begin
  NoStreamCheck := True;
  Src := MakeInput(3, 6000000, 91);
  for Th := 1 to 4 do
  begin
    OsrepM6ParamsDefault(P);
    P.MinLen := 64;
    P.Align := 1;
    P.BlockSize := 1 shl 20;
    P.Threads := Th;
    OsrepClearHooks;
    S := Encode(Src, P, R);
    Start(0);
    T := Encode(Src, P, R);
    Check((R = OSREP_M6_OK) and Same(S, T), 'hooks change the stream');
    Complete('encode', 3);
    Check(L.Calls > 8, 'progress calls');
    N := L.Calls;
    for I := 1 to 12 do
    begin
      Start(1 + (N - 1) * (I - 1) div 11);
      T := Encode(Src, P, R);
      Check(R = OSREP_M6_E_CANCELLED, Format('cancel at %d: %d', [L.StopAt, R]));
      Check((L.Calls = L.StopAt) and not L.Bad, 'called after the cancel');
    end;
  end;
  Check(OsrepM6LastError = 'cancelled', 'cancel: the message');
  Start(0);
  D := Decode(S, R);
  Check((R = OSREP_M6_OK) and Same(D, Src), 'decode with hooks');
  Complete('decode', 1);
  N := L.Calls;
  for I := 1 to N do
  begin
    Start(I);
    D := Decode(S, R);
    Check(R = OSREP_M6_E_CANCELLED, 'decode: cancel');
  end;

  InS := TMemoryStream.Create;
  OutS := TMemoryStream.Create;
  try
    InS.WriteBuffer(Src[0], Length(Src));
    for Th := 1 to 3 do
    begin
      Start(0);
      Check(V6(Th, False) = 0, 'v6 encode with hooks');
      Complete('v6 encode', 1);
      Start(2);
      Check(V6(Th, False) = OsrepErrorCancelled, 'v6 encode: cancel');
    end;
    Start(0);
    Check(V6(1, False) = 0, 'v6 encode after a cancel');
    Start(0);
    Check((V6(1, True) = 0) and Same(D, Src), 'v6 decode with hooks');
    Complete('v6 decode', 1);
    Start(3);
    Check(V6(1, True) = OsrepErrorCancelled, 'v6 decode: cancel');
  finally
    InS.Free;
    OutS.Free;
  end;

  { an empty and a tiny input }
  for I := 0 to 1 do
  begin
    Src := MakeInput(2, I * 40, 5);
    Start(0);
    S := Encode(Src, P, R);
    Check(R = OSREP_M6_OK, 'tiny encode with hooks');
    Complete('tiny encode', 3);
  end;
  OsrepClearHooks;
  N := L.Calls;
  S := Encode(Src, P, R);
  Check((R = OSREP_M6_OK) and (L.Calls = N), 'OsrepClearHooks');
end;

{ differences that cost more bytes than the literals: one byte in four is
  another, by the same amount, which the estimate finds cheap }
procedure Fallback;
var
  P: TOsrepM6Params;
  Src, S, D: TBytes;
  I, N: Integer;
  R: LongInt;
begin
  Near := True;
  OsrepM7ParamsDefault(P);
  P.Align := 1;
  Src := MakeInput(2, 6000000, 9);
  N := Length(Src) div 2;
  for I := 0 to N - 1 do
    if (I mod 4 = 0) and (I mod 1000000 > 3000) then
      Src[N + I] := Src[I] xor 1
    else
      Src[N + I] := Src[I];
  S := Encode(Src, P, R);
  Check(R = OSREP_M6_OK, 'm7 fallback: encode');
  if R <> OSREP_M6_OK then
    Exit;
  WriteLn('  fallback input: ', Length(S), ' of ', Length(Src), ' bytes, v',
    Chr(S[3]));
  Check(Length(S) <= Length(Src), 'm7 fallback: size');
  D := Decode(S, R);
  Check((R = OSREP_M6_OK) and Same(D, Src), 'm7 fallback: round trip');
end;

{ the memory a stream asks for comes from its block headers, which no CRC
  covers: false ones must not ask for more than the original }
procedure FalseHeaders;
var
  P: TOsrepM6Params;
  S, T: TBytes;
  I, K, R: LongInt;
  Mem: QWord;
begin
  OsrepM6ParamsDefault(P);
  P.BlockSize := 1 shl 16;
  S := Encode(MakeInput(3, 200000, 8), P, R);
  for I := 28 to 28 + 3000 do
    for K := 0 to 2 do
      if I + 3 <= High(S) then
      begin
        T := Copy(S);
        T[I + 3] := Byte($FF shr K);
        T[I + 2] := $FF;
        if OsrepM6DecMemOf(@T[0], Length(T), Mem) = OSREP_M6_OK then
          Check(Mem <= OsrepM6DecMem(False) + 200000,
            Format('false header at %d asks for %d', [I, Mem]));
      end;
  T := Copy(S);
  T[3] := Ord('9');
  Check((OsrepM6DecMemOf(@T[0], Length(T), Mem) = OSREP_M6_E_VERSION) and
    (Pos('v6', OsrepM6LastError) = 0), 'v9: ' + OsrepM6LastError);
end;

{ MaxDistance, and what OsrepM6Info says }
procedure InfoTest;
var
  P: TOsrepM6Params;
  Src, S, D: TBytes;
  Info: TOsrepM6Info;
  R, M, V: LongInt;
  Mem, Free: QWord;
  A: TMemoryStream;
begin
  Src := MakeInput(3, 100000, 5);
  SetLength(Src, 1000000);       { a repeat 700,000 bytes back }
  Move(MakeInput(1, 600000, 9)[0], Src[100000], 600000);
  Move(Src[0], Src[700000], 100000);
  Move(MakeInput(1, 200000, 10)[0], Src[800000], 200000);
  for M := 6 to 7 do
  begin
    Free := 0;
    for V := 0 to 3 do
    begin
      if M = 7 then
        OsrepM7ParamsDefault(P)
      else
        OsrepM6ParamsDefault(P);
      P.BlockSize := 1 shl 16;
      P.Digest := True;
      case V of
        1: P.MaxDistance := 700000;
        2: P.MaxDistance := 699999;
        3: P.MaxDistance := 1;
      end;
      S := nil;
      SetLength(S, OsrepM7Bound(Length(Src), P));
      if M = 7 then
        R := OsrepM7Encode(@Src[0], Length(Src), @S[0], Length(S), Mem, P)
      else
        R := OsrepM6Encode(@Src[0], Length(Src), @S[0], Length(S), Mem, P);
      Check(R = OSREP_M6_OK, 'MaxDistance: encode');
      SetLength(S, Mem);
      D := Decode(S, R);
      Check((R = OSREP_M6_OK) and Same(D, Src), 'MaxDistance: round trip');
      Check(OsrepM6Info(@S[0], Length(S), Info) = OSREP_M6_OK, 'info');
      Check((Info.Version = M + 1) and (Info.OrigSize = 1000000) and
        (Info.BlockCount = 16) and (Info.MaxBlock = 65536) and
        ((M = 7) or (Info.MaxPatches = 0)), 'info: values');
      Check((OsrepM6DecMemOf(@S[0], Length(S), Mem) = OSREP_M6_OK) and
        (Mem = Info.DecodeMem), 'info: DecodeMem');
      case V of
        0: Free := Info.MaxDistance;
        1: Check(Info.MaxDistance = Free, 'MaxDistance that is just enough');
      else
        Check(Info.MaxDistance <= P.MaxDistance, Format('MaxDistance %d: %d',
          [P.MaxDistance, Info.MaxDistance]));
      end;
    end;
    Check(Free = 700000, Format('info: the longest distance is %d', [Free]));
  end;
  S[3] := Ord('6');
  Check((OsrepM6Info(@S[0], Length(S), Info) = OSREP_M6_E_VERSION) and
    (Info.DecodeMem = 0), 'info of a v6 stream');
  { damaged too (its header CRC): it is still of the other unit }
  A := TMemoryStream.Create;
  A.WriteBuffer(S[0], Length(S));
  A.Position := 0;
  Check((OsrepM6InfoStream(A, Info) = OSREP_M6_E_VERSION) and
    (OsrepM6OrigSizeStream(A, Mem) = OSREP_M6_E_VERSION) and
    (A.Position = 0), 'a damaged v6 stream');
  A.Free;
  S[3] := Ord('8');
  { an error leaves nothing in the record }
  for M := 0 to 3000 do
  begin
    S[M] := S[M] xor 1;
    if (OsrepM6Info(@S[0], Length(S), Info) <> OSREP_M6_OK) and
       ((Info.MaxBlock or Info.MaxPatches or Info.OrigSize or
         Info.DecodeMem) <> 0) then
      Check(False, Format('info of a damaged stream, byte %d', [M]));
    S[M] := S[M] xor 1;
  end;
  Check(OsrepM6Info(@S[0], 20, Info) <> OSREP_M6_OK, 'info of a cut stream');
  Check(OsrepM6InfoStream(nil, Info) = OSREP_M6_E_ARG, 'info of nil');
end;

procedure StreamTest;
var
  P: TOsrepM6Params;
  S, D: TBytes;
  R: LongInt;
begin
  D := MakeInput(3, 900000, 5);
  SetLength(D, 1800000);
  Move(D[0], D[900000], 900000);
  OsrepM6ParamsDefault(P);
  P.BlockSize := 1 shl 16;
  S := Encode(D, P, R);
  StreamErrors(S, D, '-m6');
  InfoTest;
end;

procedure SelfTest;
var
  P, Q: TOsrepM6Params;
  Src, S, D, T: TBytes;
  R: LongInt;
  Kind, Size, PI, I, J, Step, Kinds: Integer;
  Len, Orig: QWord;
  Ws: array[0..3] of TWorker;
  Budgets: array[0..5] of LongInt = (0, 2, 3, 8, 64, 1000);
  Sizes: array[0..5] of Integer = (0, 1, 31, 4096, 300000, 1100000);
begin
  { parameter checks }
  OsrepM6ParamsDefault(P);
  Check(OsrepM6Check(P) = OSREP_M6_OK, 'default params');
  Q := P; Q.MinLen := 31;
  Check(OsrepM6Check(Q) = OSREP_M6_E_ARG, 'MinLen 31 rejected');
  Q := P; Q.Align := 0;
  Check(OsrepM6Check(Q) = OSREP_M6_E_ARG, 'Align 0 rejected');
  Q := P; Q.BlockSize := 1000;
  Check(OsrepM6Check(Q) = OSREP_M6_E_ARG, 'small block rejected');
  SetLength(S, 100);
  Check(OsrepM6Encode(nil, 10, @S[0], 100, Len, P) = OSREP_M6_E_ARG,
    'nil source rejected');

  OsrepM6ParamsFor(Q, obDefault);
  Check((Q.MinLen = P.MinLen) and (Q.ShortLen = 0) and (Q.RepLen = 0),
    'obDefault');
  OsrepM6ParamsFor(P, obXz);
  Check((OsrepM6Check(P) = OSREP_M6_OK) and (P.ShortLen = 32) and
    (P.Window = 64 shl 20), 'obXz');
  Q := P; Q.ShortLen := 31;
  Check(OsrepM6Check(Q) = OSREP_M6_E_ARG, 'ShortLen 31 rejected');
  Q := P; Q.ShortLen := P.MinLen + 1;
  Check(OsrepM6Check(Q) = OSREP_M6_E_ARG, 'ShortLen over MinLen rejected');
  Q := P; Q.ShortAlign := 0;
  Check(OsrepM6Check(Q) = OSREP_M6_E_ARG, 'ShortAlign 0 rejected');
  OsrepM6ParamsFor(P, obZpaq);
  Check((OsrepM6Check(P) = OSREP_M6_OK) and (P.RepLen = 16), 'obZpaq');
  Q := P; Q.RepLen := 15;
  Check(OsrepM6Check(Q) = OSREP_M6_E_ARG, 'RepLen 15 rejected');

  OsrepM7ParamsDefault(P);
  Check((OsrepM7Check(P) = OSREP_M6_OK) and (P.MinLen = 128) and
    (P.BlockSize = 32 shl 20), 'm7 defaults');
  Q := P; Q.RepLen := 16;
  Check(OsrepM7Check(Q) = OSREP_M6_E_ARG, 'm7: RepLen rejected');
  Q := P; Q.ShortLen := 32;
  Check(OsrepM7Encode(@S[0], 100, @S[0], 100, Len, Q) = OSREP_M6_E_ARG,
    'm7: ShortLen rejected');

  for PI := 0 to 9 do
  begin
    OsrepM6ParamsDefault(P);
    Near := PI >= 7;
    if Near then
      OsrepM7ParamsDefault(P);
    case PI of
      1: begin P.MinLen := 64; P.Align := 1; end;
      2: begin P.MinLen := 32; P.Align := 1; P.BlockSize := 65536; end;
      3: P.Digest := True;
      4: begin P.MinLen := 128; P.Align := 32; P.BlockSize := 65536;
           P.Threads := 8; end;
      5: begin OsrepM6ParamsFor(P, obXz); P.Window := 65536; end;
      6: OsrepM6ParamsFor(P, obZpaq);
      8: begin P.MinLen := 32; P.Align := 1; P.BlockSize := 65536;
           P.Digest := True; end;
      9: begin P.MinLen := 64; P.Threads := 4; P.BlockSize := 1 shl 20; end;
    end;
    Kinds := 3;
    if Near then
      Kinds := 4;
    for Kind := 0 to Kinds do
      for I := 0 to High(Sizes) do
      begin
        Size := Sizes[I];
        if (Kind = 0) and (Size > 0) then
          Continue;
        Src := MakeInput(Kind, Size, LongWord(PI * 100 + I));
        S := Encode(Src, P, R);
        Check(R = OSREP_M6_OK, Format('encode p%d k%d n%d: %d %s',
          [PI, Kind, Size, R, OsrepM6LastError]));
        if R <> OSREP_M6_OK then
          Continue;
        Check(QWord(Length(S)) <= Bound(Size, P), 'bound');
        Check((S[3] = Ord('8')) = Near, 'format');
        if Near then
        begin
          Check((OsrepM6DecMemOf(@S[0], Length(S), Len) = OSREP_M6_OK) and
            (Len >= OsrepM6DecMem(False)), 'DecMemOf');
          if (Kind = 4) and (Size > 200000) then
            Check(Length(S) < Size div 2, 'near matches are used');
        end;
        Check(OsrepM6OrigSize(@S[0], Length(S), Orig) = OSREP_M6_OK, 'origsize');
        Check(Orig = QWord(Size), 'origsize value');
        D := Decode(S, R);
        Check((R = OSREP_M6_OK) and Same(D, Src),
          Format('round trip p%d k%d n%d: %d %s',
          [PI, Kind, Size, R, OsrepM6LastError]));
        { the same bytes again (deterministic) }
        T := Encode(Src, P, R);
        Check(Same(S, T), 'deterministic');
        { a buffer one byte short of what is written }
        SetLength(T, Length(S) - 1);
        if Length(T) > 0 then
          if Near then
            Check(OsrepM7Encode(BytesPtr(Src), Size, @T[0], Length(T), Len, P) =
              OSREP_M6_E_DST, 'm7: short output buffer')
          else
            Check(OsrepM6Encode(BytesPtr(Src), Size, @T[0], Length(T), Len, P) =
              OSREP_M6_E_DST, 'short output buffer');
        { decode into a buffer of the wrong size }
        SetLength(T, Size + 1);
        Check(OsrepM6Decode(@S[0], Length(S), @T[0], Size + 1) = OSREP_M6_E_DST,
          'decode into a larger buffer');
        { truncations and byte flips must fail (never succeed with other
          bytes); every position for small streams, a sample for large }
        Step := 1;
        if Length(S) > 3000 then
          Step := Length(S) div 1500;
        J := 0;
        while J < Length(S) do
        begin
          T := Copy(S, 0, J);
          D := Decode(T, R);
          Check(R <> OSREP_M6_OK, Format('truncated at %d accepted', [J]));
          T := Copy(S, 0, Length(S));
          T[J] := T[J] xor Byte(1 shl (J mod 8));
          D := Decode(T, R);
          Check((R <> OSREP_M6_OK) or Same(D, Src),
            Format('flip at %d gave other bytes', [J]));
          Inc(J, Step);
        end;
        { trailing bytes after the footer }
        T := Copy(S, 0, Length(S));
        SetLength(T, Length(T) + 1);
        D := Decode(T, R);
        Check(R <> OSREP_M6_OK, 'trailing byte accepted');
      end;
  end;

  Fallback;
  Near := False;

  { a v6-like header is reported as a version error }
  SetLength(T, 64);
  FillChar(T[0], 64, 0);
  T[0] := Ord('O'); T[1] := Ord('S'); T[2] := Ord('R'); T[3] := Ord('6');
  Check(OsrepM6OrigSize(@T[0], 64, Orig) = OSREP_M6_E_VERSION, 'v6 header');
  { and so is the magic of a later format }
  T[3] := Ord('9');
  Check(OsrepM6OrigSize(@T[0], 64, Orig) = OSREP_M6_E_VERSION, 'v9 header');
  Check(OsrepM6Decode(@T[0], 64, @T[0], 64) = OSREP_M6_E_VERSION, 'v9 decode');
  Check(Pos('newer OSREP', OsrepM6LastError) > 0, 'v9 message');
  Check(OsrepM6ErrorText(OSREP_M6_E_DST) <> '', 'error text');

  { the same stream for any thread budget, and EncMem grows with it }
  OsrepM6ParamsDefault(P);
  P.MinLen := 64;
  P.Align := 1;
  Src := MakeInput(3, 5000000, 77);
  S := Encode(Src, P, R);
  Check(R = OSREP_M6_OK, 'threads: 1');
  Len := OsrepM6EncMem(Length(Src), P);
  for I := 0 to High(Budgets) do
  begin
    P.Threads := Budgets[I];
    T := Encode(Src, P, R);
    Check((R = OSREP_M6_OK) and Same(S, T), Format('threads: %d', [Budgets[I]]));
    Check(OsrepM6EncMem(Length(Src), P) >= Len, 'EncMem with threads');
  end;
  P.Threads := -1;
  Check(OsrepM6Check(P) = OSREP_M6_E_ARG, 'threads: -1 rejected');

  FalseHeaders;
  StreamTest;
  HookTest;

{$ifndef OSREP_NO_THREADS}   { the test's own threads crash there too }
  { four calls at once, each with its own input and two threads }
  OsrepM6ParamsDefault(P);
  P.MinLen := 64;
  P.Threads := 2;
  for I := 0 to 3 do
  begin
    Ws[I] := TWorker.Create(True);
    Ws[I].Input := MakeInput(3, 600000 + I * 1000, LongWord(I + 50));
    Ws[I].P := P;
    Ws[I].Expect := Encode(Ws[I].Input, P, R);
    Ws[I].Start;
  end;
  for I := 0 to 3 do
  begin
    Ws[I].WaitFor;
    Check(Ws[I].Ok, Format('thread %d', [I]));
    Ws[I].Free;
  end;
{$endif}
end;

var
  P: TOsrepM6Params;
  Src, S: TBytes;
  R: LongInt;
begin
  if (ParamCount >= 1) and (ParamStr(1) = 'self') then
  begin
    SelfTest;
    WriteLn('osrep_m6 self: ', Checks, ' checks, ', Fails, ' failures');
    if Fails > 0 then
      Halt(1);
  end
  else if (ParamCount = 6) and (ParamStr(1) = 'for') then
  begin
    { for <in> <out> <1 xz, 2 zstd, 3 zpaq> <window bytes, 0 = its own>
      <threads>; prints OsrepM6EncMem }
    OsrepM6ParamsFor(P, TOsrepM6Backend(StrToInt(ParamStr(4))));
    if ParamStr(5) <> '0' then
      P.Window := StrToQWord(ParamStr(5));
    P.Threads := StrToInt(ParamStr(6));
    Src := LoadFile(ParamStr(2));
    S := Encode(Src, P, R);
    if R <> OSREP_M6_OK then
    begin
      WriteLn(StdErr, 'encode: ', OsrepM6LastError);
      Halt(1);
    end;
    SaveFile(ParamStr(3), BytesPtr(S), Length(S));
    WriteLn(OsrepM6EncMem(Length(Src), P));
  end
  else if (ParamCount in [7, 8]) and ((ParamStr(1) = 'enc') or
    (ParamStr(1) = 'enc7')) then
  begin
    Near := ParamStr(1) = 'enc7';
    OsrepM6ParamsDefault(P);
    P.MinLen := StrToInt(ParamStr(4));
    P.Align := StrToInt(ParamStr(5));
    P.BlockSize := StrToInt(ParamStr(6));
    P.Digest := ParamStr(7) = '1';
    if ParamCount = 8 then
      P.Threads := StrToInt(ParamStr(8));
    Src := LoadFile(ParamStr(2));
    S := Encode(Src, P, R);
    if R <> OSREP_M6_OK then
    begin
      WriteLn(StdErr, 'encode: ', OsrepM6LastError);
      Halt(1);
    end;
    SaveFile(ParamStr(3), BytesPtr(S), Length(S));
    if Near then
      WriteLn(OsrepM7EncMem(Length(Src), P));
  end
  else if (ParamCount = 3) and (ParamStr(1) = 'decs') then
    DecodeFiles(ParamStr(2), ParamStr(3))
  else if (ParamCount = 4) and (ParamStr(1) = 'decs') then
    DecodeFiles(ParamStr(2), ParamStr(3), StrToQWord(ParamStr(4)))
  else if (ParamCount = 3) and (ParamStr(1) = 'dec') then
  begin
    S := LoadFile(ParamStr(2));
    Src := Decode(S, R);
    if R <> OSREP_M6_OK then
    begin
      WriteLn(StdErr, 'decode: ', OsrepM6LastError);
      Halt(1);
    end;
    SaveFile(ParamStr(3), BytesPtr(Src), Length(Src));
  end
  else if (ParamCount = 2) and (ParamStr(1) = 'reject') then
  begin
    S := LoadFile(ParamStr(2));
    Src := Decode(S, R);
    if R = OSREP_M6_OK then
    begin
      WriteLn(StdErr, 'accepted: ', ParamStr(2));
      Halt(1);
    end;
  end
  else
  begin
    WriteLn(StdErr, 'usage: osrep_m6_test self | enc <in> <out> <minlen> ',
      '<align> <block> <digest> [threads] | dec <in> <out> | reject <file>');
    Halt(2);
  end;
end.
