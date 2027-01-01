unit osrep_encoder;
{ Minimal v6 encoder (-m3): a new hash-chain match finder, no legacy code.

  The format does not require a particular match stream.  This encoder uses a
  greedy LZ parse inside each block, keeps source and destination inside the
  block, then emits the matches in source order (as required by §2.7) and the
  uncovered bytes in destination order. }

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  {$ifdef unix}BaseUnix,{$endif} SysUtils, Classes, osrep_crc, osrep_format,
  osrep_near, osrep_vhash;

type
  TEncoderOptions = record
    BlockSize: QWord;
    MinMatch: LongWord;
    ChainDepth: LongWord;
    Stride: LongWord;
    Method: LongInt;
    UseHash: Boolean;
    Threads: LongInt;
    { 0 = no limit; otherwise a soft cap in bytes. The encoder lowers the
      block size (and, if needed, the thread count) to stay under it. }
    MemLimit: QWord;
    Seed: TBytes;
    { -m6: the length of every match is a multiple of Align (--align=N) }
    Align: LongWord;
    { -m6, for the backend that comes after (SetLongRangeBackend; 0 = off).
      LrShort: repeats from this length up to MinMatch too, when the source
      is more than LrWindow bytes back in what the backend sees (the
      literals); LrRep: after a match, repeats of this length at the same
      distance; LrShortAlign: Align for both }
    LrShort: LongWord;
    LrShortAlign: LongWord;
    LrRep: LongWord;
    LrWindow: QWord;
    { -m6, -m7: no match has its source further back than this, in bytes
      (--max-distance; 0 = no limit), so a reader needs to keep no more }
    MaxDistance: QWord;
    { nil, or a counter the encoder raises as it works, written by the
      calling thread only (for a progress display; no effect on the
      archive).  It counts input bytes once per pass: -m0..-m5 make one
      pass, -m6 three (filter, matches, blocks). }
    Progress: PQWord;
  end;

function DefaultEncoderOptions: TEncoderOptions;
{ the -m6 settings measured for a backend: 'xz' (64 MiB of dictionary, -9),
  'zstd' (--long=27) or 'zpaq' (-m1).  False if there are none for it. }
function SetLongRangeBackend(var Opt: TEncoderOptions;
  const Backend: string): Boolean;
{ the same with the caller's own values, 0 = the backend's: MinMatch is the
  shortest match it takes (32 or more), Align that of all the matches,
  Window the dictionary of xz or zstd in bytes }
function ApplyLongRangeBackend(var Opt: TEncoderOptions;
  const Backend: string; MinMatch, Align: LongWord; Window: QWord): Boolean;
{ False when this program cannot start threads: everything then runs on the
  calling one }
function OsrepHasThreads: Boolean;
function SeedFromNumber(N: QWord): TBytes;
procedure EncodeToStream(InStream, OutStream: TStream;
  const Opt: TEncoderOptions; const Meta: TBytes = nil);
{ the threads the -m6 finder uses for Opt.Threads = Threads: 0 is one per
  CPU up to 8, at most 64, and 1 if the program has no thread support (on
  Unix, without cthreads).  A small input uses fewer. }
function OsrepLrThreadCount(Threads: LongInt): LongInt;

implementation

{$ifndef OSREP_NO_NATIVE}
{$L osrep_match.o}
function OsrepMatchFind(Data: Pointer; N: SizeUInt; MinMatch, ChainDepth,
  Stride: LongWord; Method: LongInt; Head: PLongInt; HashMask: LongWord;
  Prev: PLongInt; OutMatches: Pointer; Cap: SizeUInt): SizeUInt; cdecl;
  external name 'osrep_match_find';
{$endif}

type
  PLrMatch = ^TLrMatch;

  { what the finder gives back, and where it reads from }
  TLrCollect = record
    Stream: TStream;
    Matches: TLrMatchArray;
    Count: SizeInt;
    { only with a window: the bytes removed before each match, their total,
      and the least distance that is out of the backend's reach }
    Rem: array of QWord;
    Removed, Window: QWord;
    NoMemory: Boolean;
  end;
  PLrCollect = ^TLrCollect;

const
  { -m6: the default minimum match and the length alignment (osrep_lr.c) }
  OsrepLrDefaultMinMatch = 512;
  OsrepLrAlign = 16;

{ the finder's next match; 0, or 1 without memory }
function LrEmitCb(Ctx: Pointer; Src, Dst, Len: QWord): LongInt; cdecl;
var
  C: PLrCollect;
begin
  C := PLrCollect(Ctx);
  try
    if C^.Count >= Length(C^.Matches) then
      SetLength(C^.Matches, 2 * Length(C^.Matches) + 1024);
    C^.Matches[C^.Count].Src := Src;
    C^.Matches[C^.Count].Dst := Dst;
    C^.Matches[C^.Count].Len := Len;
    if C^.Window > 0 then
    begin
      if C^.Count >= Length(C^.Rem) then
        SetLength(C^.Rem, Length(C^.Matches));
      C^.Rem[C^.Count] := C^.Removed;
      Inc(C^.Removed, Len);
    end;
    Inc(C^.Count);
    Result := 0;
  except
    C^.NoMemory := True;
    Result := 1;
  end;
end;

{ 1 when the byte at Src is Window bytes or more before Dst in the
  literals, which is what the backend sees.  A source inside a match stands
  for the literal it was copied from. }
function LrFarCb(Ctx: Pointer; Src, Dst: QWord): LongInt; cdecl;
var
  C: PLrCollect;
  A, B, M, I: SizeInt;
  P: QWord;
begin
  C := PLrCollect(Ctx);
  P := Src;
  repeat
    A := 0;
    B := C^.Count - 1;
    I := -1;   { the last match that starts at P or before }
    while A <= B do
    begin
      M := A + (B - A) div 2;
      if C^.Matches[M].Dst <= P then
      begin
        I := M;
        A := M + 1;
      end
      else
        B := M - 1;
    end;
    if I < 0 then
      Break;
    if P >= C^.Matches[I].Dst + C^.Matches[I].Len then
    begin
      Dec(P, C^.Rem[I] + C^.Matches[I].Len);
      Break;
    end;
    P := C^.Matches[I].Src + (P - C^.Matches[I].Dst);
  until False;
  Result := Ord(Dst - C^.Removed - P >= C^.Window);
end;

{$ifndef OSREP_NO_NATIVE}
{$L osrep_lr.o}
type
  TLrReadFn = function(Ctx: Pointer; Pos: QWord; Buf: PByte;
    Len: SizeUInt): LongInt; cdecl;
  TLrEmitFn = function(Ctx: Pointer; Src, Dst, Len: QWord): LongInt; cdecl;
  TLrFarFn = function(Ctx: Pointer; Src, Dst: QWord): LongInt; cdecl;
  {$push}{$packrecords c}
  { osrep_lr_params (src/c/osrep_lr.c) }
  TLrParams = record
    N: QWord;
    BufCap: QWord;
    MaxDist: QWord;
    Mem: PByte;
    Read: TLrReadFn;
    Emit: TLrEmitFn;
    Ctx: Pointer;
    Table: PLongWord;
    Filter: PByte;
    Buf: PByte;
    Far: TLrFarFn;
    MinLen, Win, Step, Align, TBits, FBits: LongWord;
    ShortMin, ShortAlign, RepMin: LongWord;
  end;
  {$pop}
  PLrParams = ^TLrParams;

function OsrepLrIndex(D: PByte; Len: QWord; Win, Step: LongWord;
  OutM: PQWord): QWord; cdecl; external name 'osrep_lr_index';
procedure OsrepLrFilterAdd(Filter: PByte; FBits: LongWord; M: PQWord;
  Count: QWord); cdecl; external name 'osrep_lr_filter_add';
function OsrepLrScan(D: PByte; Lo, Hi, Ns: QWord; Win, Step: LongWord;
  Filter: PByte; FBits: LongWord; OutRec: PQWord; Cap: QWord;
  out Next: QWord): QWord; cdecl; external name 'osrep_lr_scan';
function OsrepLrStateSize: QWord; cdecl; external name 'osrep_lr_state_size';
function OsrepLrBegin(State: Pointer; Params: PLrParams): LongInt; cdecl;
  external name 'osrep_lr_begin';
function OsrepLrFeed(State: Pointer; Rec: PQWord; Count: QWord): LongInt;
  cdecl; external name 'osrep_lr_feed';
function OsrepLrEnd(State: Pointer): LongInt; cdecl;
  external name 'osrep_lr_end';
{$else}
{ Pascal reference of osrep_lr_find (src/c/osrep_lr.c): same table, same
  filter, same matches. }
{$push}{$Q-}{$R-}
const
  LrB = QWord($9E3779B97F4A7C15);
  LrWays = 4;

function LrHash(D: PByte; Win: LongWord): QWord;
var
  I: LongWord;
begin
  Result := 0;
  for I := 0 to Win - 1 do
    Result := Result * LrB + QWord(D[I]) + 1;
end;

function LrMix(H: QWord): QWord;
begin
  H := H xor (H shr 31);
  H := H * QWord($D6E8FEB86659FD93);
  H := H xor (H shr 32);
  Result := H;
end;

procedure LrInsert(Table: PLongWord; TBits: LongWord; Filter: PByte;
  FBits: LongWord; H: QWord; Idx1: LongWord);
var
  M, F: QWord;
  B: PLongWord;
  I: LongWord;
begin
  M := LrMix(H);
  B := Table + (M shr (64 - TBits)) * LrWays * 2;
  F := M and ((QWord(1) shl FBits) - 1);
  Filter[F shr 3] := Filter[F shr 3] or Byte(1 shl (F and 7));
  for I := LrWays - 1 downto 1 do
  begin
    B[2 * I] := B[2 * (I - 1)];
    B[2 * I + 1] := B[2 * (I - 1) + 1];
  end;
  B[0] := LongWord(M);
  B[1] := Idx1;
end;

type
  TLrExtra = record
    ShortMin, ShortAlign, RepMin: LongWord;
    MaxDist: QWord;
  end;

{ lr_cheap of osrep_lr.c }
function LrCheap(D: PByte; Dst, Len: QWord): Boolean;
var
  Seen: array[0..4095] of LongInt;
  Q: QWord;
  H, Cost, Have, X: LongWord;
begin
  FillChar(Seen, SizeOf(Seen), $FF);
  H := 0;
  Cost := 0;
  Have := 0;
  Q := 0;
  if Dst > 1024 then
    Q := Dst - 1024;
  while Q < Dst + Len do
  begin
    if Have >= 3 then
    begin
      X := LongWord(QWord(H) * $9E3779B1) shr 20;
      if Q >= Dst then
      begin
        if Seen[X] = D[Q] then
          Inc(Cost)
        else
          Inc(Cost, 13);
        if Cost >= 256 then
          Exit(False);
      end;
      Seen[X] := D[Q];
    end
    else
      Inc(Have);
    H := ((H shl 8) or D[Q]) and $FFFFFF;
    Inc(Q);
  end;
  Result := True;
end;

procedure OsrepLrFind(Data: Pointer; N: QWord; MinLen, Win, Step,
  Align: LongWord; const Ex: TLrExtra; Table: PLongWord; TBits: LongWord;
  Filter: PByte; FBits: LongWord; var Coll: TLrCollect);
var
  D: PByte;
  Bw1, H, Q, LastEnd, NextIns, M, F, P, Fl, Bl, BestLen, BestSrc, BestBack,
    Dst, E, RepQ, LastDist, NearSrc, NearDst, SkipTo: QWord;
  B: PLongWord;
  Tag, W, I: LongWord;
  Found, NearSet: Boolean;

  procedure Put(Src, ADst, Len: QWord);
  begin
    if LrEmitCb(@Coll, Src, ADst, Len) <> 0 then
      raise EOutOfMemory.Create('-m6: out of memory');
    LastEnd := ADst + Len;
    RepQ := LastEnd;
    LastDist := ADst - Src;
  end;

  { lr_reps of osrep_lr.c }
  procedure Reps(Upto: QWord);
  var
    L: QWord;
  begin
    while (LastDist > 0) and (RepQ <= Upto) and (RepQ < LastEnd + 4096) and
          (RepQ + 8 <= N) do
    begin
      L := 0;
      while (RepQ + L < N) and (D[RepQ + L] = D[RepQ + L - LastDist]) do
        Inc(L);
      if L < 8 then
        Inc(RepQ)
      else if L - L mod Ex.ShortAlign >= Ex.RepMin then
        Put(RepQ - LastDist, RepQ, L - L mod Ex.ShortAlign)
      else
        Inc(RepQ, L);
    end;
  end;

begin
  D := PByte(Data);
  if (Win = 0) or (Step = 0) or (Align = 0) or (N < QWord(Win)) or
     (MinLen < Win) then
    Exit;
  Bw1 := 1;
  for I := 1 to Win - 1 do
    Bw1 := Bw1 * LrB;
  H := LrHash(D, Win);
  Q := 0;
  LastEnd := 0;
  NextIns := 0;
  RepQ := 0;
  LastDist := 0;
  SkipTo := 0;
  while Q + Win <= N do
  begin
    Found := False;
    if Ex.RepMin > 0 then
    begin
      E := LastEnd;
      Reps(Q);
      Found := LastEnd > E;
    end;
    M := LrMix(H);
    F := M and ((QWord(1) shl FBits) - 1);
    if not Found and (Q >= SkipTo) and ((Filter[F shr 3] and (1 shl (F and 7))) <> 0) then
    begin
      B := Table + (M shr (64 - TBits)) * LrWays * 2;
      Tag := LongWord(M);
      BestLen := 0;
      BestSrc := 0;
      BestBack := 0;
      NearSrc := 0;
      NearDst := 0;
      NearSet := False;
      for W := 0 to LrWays - 1 do
      begin
        if B[2 * W + 1] = 0 then
          Break;
        if B[2 * W] <> Tag then
          Continue;
        P := QWord(B[2 * W + 1] - 1) * Step;
        if (Ex.MaxDist > 0) and (P < Q) and (Q - P > Ex.MaxDist) then
          Continue;
        if (P >= Q) or (CompareByte(D[P], D[Q], Win) <> 0) then
          Continue;
        Fl := Win;
        while (Q + Fl < N) and (D[P + Fl] = D[Q + Fl]) do
          Inc(Fl);
        Bl := 0;
        while (Bl < P) and (Q - Bl > LastEnd) and
              (D[P - Bl - 1] = D[Q - Bl - 1]) do
          Inc(Bl);
        if not NearSet and (Fl + Bl >= Ex.ShortMin) then
        begin
          NearSet := True;
          NearSrc := P - Bl;
          NearDst := Q - Bl;
        end;
        if Fl + Bl > BestLen then
        begin
          BestLen := Fl + Bl;
          BestSrc := P - Bl;
          BestBack := Bl;
        end;
      end;
      Dst := Q - BestBack;
      if BestLen - BestLen mod Align >= MinLen then
      begin
        Put(BestSrc, Dst, BestLen - BestLen mod Align);
        Found := True;
      end
      else if (Ex.ShortMin > 0) and (BestLen >= Ex.ShortMin) then
      begin
        SkipTo := Dst + BestLen - Win;
        BestLen := BestLen - BestLen mod Ex.ShortAlign;
        if (BestLen >= Ex.ShortMin) and
           (LrFarCb(@Coll, NearSrc, NearDst) <> 0) and
           (LrFarCb(@Coll, BestSrc, Dst) <> 0) and
           not LrCheap(D, Dst, BestLen) then
        begin
          Put(BestSrc, Dst, BestLen);
          Found := True;
        end;
      end;
    end;
    if Found then
    begin
      while NextIns * Step < LastEnd do
      begin
        if NextIns * Step + Win <= N then
          LrInsert(Table, TBits, Filter, FBits,
            LrHash(D + NextIns * Step, Win), LongWord(NextIns + 1));
        Inc(NextIns);
      end;
      Q := LastEnd;
      if Q + Win > N then
        Break;
      H := LrHash(D + Q, Win);
      Continue;
    end;
    if Q = NextIns * Step then
    begin
      LrInsert(Table, TBits, Filter, FBits, H, LongWord(NextIns + 1));
      Inc(NextIns);
    end;
    if Q + Win >= N then
      Break;
    H := (H - (QWord(D[Q]) + 1) * Bw1) * LrB + QWord(D[Q + Win]) + 1;
    Inc(Q);
  end;
  if Ex.RepMin > 0 then
    Reps(N);
end;
{$pop}
{$endif}

type
  TMatchRec = record
    Source: LongWord;
    Dest: LongWord;
    Len: LongWord;
  end;
  TMatchArray = array of TMatchRec;

  TByteBuffer = record
    Data: TBytes;
    Len: SizeInt;
    procedure Init;
    procedure Ensure(Cap: SizeInt);
    procedure AddByte(B: Byte);
    procedure AddBytes(const Src; Count: SizeInt);
    function Finish: TBytes;
  end;

procedure TByteBuffer.Init;
begin
  Data := nil;
  Len := 0;
end;

procedure TByteBuffer.Ensure(Cap: SizeInt);
var
  NewCap: SizeInt;
begin
  if Cap <= Length(Data) then
    Exit;
  NewCap := Length(Data);
  if NewCap < 4096 then
    NewCap := 4096;
  while NewCap < Cap do
  begin
    if NewCap > High(SizeInt) div 2 then
    begin
      NewCap := Cap;
      Break;
    end;
    NewCap := NewCap * 2;
  end;
  SetLength(Data, NewCap);
end;

procedure TByteBuffer.AddByte(B: Byte);
begin
  Ensure(Len + 1);
  Data[Len] := B;
  Inc(Len);
end;

procedure TByteBuffer.AddBytes(const Src; Count: SizeInt);
begin
  if Count <= 0 then
    Exit;
  Ensure(Len + Count);
  Move(Src, Data[Len], Count);
  Inc(Len, Count);
end;

function TByteBuffer.Finish: TBytes;
begin
  SetLength(Data, Len);
  Result := Data;
  Data := nil;
  Len := 0;
end;

{ wraps modulo 2^64 on purpose: no overflow check even under -Co }
{$push}{$Q-}{$R-}
function SplitMix64(var X: QWord): QWord;
var
  Z: QWord;
begin
  X := X + QWord($9E3779B97F4A7C15);
  Z := X;
  Z := (Z xor (Z shr 30)) * QWord($BF58476D1CE4E5B9);
  Z := (Z xor (Z shr 27)) * QWord($94D049BB133111EB);
  Result := Z xor (Z shr 31);
end;
{$pop}

function SeedFromNumber(N: QWord): TBytes;
var
  X, V: QWord;
  I, J: Integer;
begin
  Result := nil;
  SetLength(Result, 32);
  X := N xor QWord($D1B54A32D192ED03);
  for I := 0 to 3 do
  begin
    V := SplitMix64(X);
    for J := 0 to 7 do
      Result[I * 8 + J] := Byte(V shr (8 * J));
  end;
end;

function DefaultEncoderOptions: TEncoderOptions;
begin
  Result.BlockSize := 8 * 1024 * 1024;
  Result.MinMatch := 4;
  Result.ChainDepth := 16;
  Result.Stride := 1;
  Result.Method := 3;
  Result.UseHash := True;
  Result.Threads := 0; { auto: up to 8 }
  Result.MemLimit := 0;
  Result.Seed := SeedFromNumber(0);
  Result.Align := OsrepLrAlign;
  Result.LrShort := 0;
  Result.LrShortAlign := 1;
  Result.LrRep := 0;
  Result.LrWindow := 0;
  Result.MaxDistance := 0;
  Result.Progress := nil;
end;

function SetLongRangeBackend(var Opt: TEncoderOptions;
  const Backend: string): Boolean;
begin
  Result := True;
  if (Backend = 'xz') or (Backend = 'zstd') then
  begin
    Opt.MinMatch := OsrepLrDefaultMinMatch;
    Opt.Align := OsrepLrAlign;
    Opt.LrShort := 32;
    Opt.LrShortAlign := 4;
    Opt.LrRep := 0;
    if Backend = 'xz' then
      Opt.LrWindow := QWord(64) shl 20
    else
      Opt.LrWindow := QWord(128) shl 20;
  end
  else if Backend = 'zpaq' then
  begin
    Opt.MinMatch := 64;
    Opt.Align := 1;
    Opt.LrShort := 0;
    Opt.LrShortAlign := 1;
    Opt.LrRep := 16;
    Opt.LrWindow := 0;
  end
  else
    Result := False;
end;

function ApplyLongRangeBackend(var Opt: TEncoderOptions;
  const Backend: string; MinMatch, Align: LongWord; Window: QWord): Boolean;
begin
  Result := SetLongRangeBackend(Opt, Backend);
  if not Result then
    Exit;
  if MinMatch > 0 then
    if (Opt.LrShort > 0) and (MinMatch < Opt.MinMatch) then
      Opt.LrShort := MinMatch
    else
    begin
      Opt.MinMatch := MinMatch;
      Opt.LrShort := 0;
    end;
  if Align > 0 then
  begin
    Opt.Align := Align;
    Opt.LrShortAlign := Align;
  end;
  if Window > 0 then
    Opt.LrWindow := Window;
end;

const
  { The encoder's fixed footprint (binary, RTL, streams) and a safety margin
    over the measured peak RSS. }
  OsrepEncoderBaseBytes = QWord(8) * 1024 * 1024;
  OsrepMinBlockSize = QWord(64) * 1024;

function EncoderHeadBytes(BlockSize: QWord): QWord;
var
  Bits: Integer;
  Needed: QWord;
begin
  Bits := 12;
  Needed := BlockSize div 4 + 1;
  while (QWord(1) shl Bits) < Needed do
    Inc(Bits);
  if Bits > 22 then
    Bits := 22;
  Result := (QWord(1) shl Bits) * 4;
end;

function EncoderThreadBytes(BlockSize: QWord): QWord;
begin
  { data (1x) + Prev (4x) + matches (3x) + records/literals buffers (1x),
    plus the hash head table }
  Result := BlockSize * 9 + EncoderHeadBytes(BlockSize);
end;

function EstimateEncoderBytes(BlockSize: QWord; Threads: SizeInt): QWord;
begin
  Result := OsrepEncoderBaseBytes +
    QWord(Threads) * EncoderThreadBytes(BlockSize);
end;

function HighestPowerOfTwo(N: QWord): QWord;
begin
  Result := 1;
  while (Result <= N div 2) do
    Result := Result * 2;
end;

{ the hashes wrap modulo 2^32 on purpose, also under -Cr and -Co }
{$push}{$Q-}{$R-}
function Hash4(const Data: TBytes; P: SizeInt): LongWord; inline;
var
  H: LongWord;
begin
  H := LongWord(Data[P]) * LongWord($9E3779B1);
  H := H xor (LongWord(Data[P + 1]) * LongWord($85EBCA77));
  H := H xor (LongWord(Data[P + 2]) * LongWord($C2B2AE3D));
  H := H xor (LongWord(Data[P + 3]) * LongWord($27D4EB2F));
  H := H xor (H shr 15);
  Result := H;
end;
{$pop}

procedure AddVarint(var Buf: TByteBuffer; Value: QWord);
var
  B: Byte;
begin
  repeat
    B := Byte(Value and $7F);
    Value := Value shr 7;
    if Value <> 0 then
      B := B or $80;
    Buf.AddByte(B);
  until Value = 0;
end;

procedure SortMatches(var A: TMatchArray);
var
  Tmp: TMatchArray;
  Width, L, M, R, I, J, K: SizeInt;

  function Less(const X, Y: TMatchRec): Boolean; inline;
  begin
    if X.Source <> Y.Source then
      Exit(X.Source < Y.Source);
    if X.Dest <> Y.Dest then
      Exit(X.Dest < Y.Dest);
    Result := X.Len < Y.Len;
  end;

begin
  if Length(A) < 2 then
    Exit;
  SetLength(Tmp, Length(A));
  Width := 1;
  while Width < Length(A) do
  begin
    L := 0;
    while L < Length(A) do
    begin
      M := L + Width;
      if M > Length(A) then
        M := Length(A);
      R := L + 2 * Width;
      if R > Length(A) then
        R := Length(A);
      I := L;
      J := M;
      K := L;
      while (I < M) and (J < R) do
      begin
        if Less(A[I], A[J]) then
        begin
          Tmp[K] := A[I];
          Inc(I);
        end
        else
        begin
          Tmp[K] := A[J];
          Inc(J);
        end;
        Inc(K);
      end;
      while I < M do
      begin
        Tmp[K] := A[I];
        Inc(I);
        Inc(K);
      end;
      while J < R do
      begin
        Tmp[K] := A[J];
        Inc(J);
        Inc(K);
      end;
      Inc(L, 2 * Width);
    end;
    for I := 0 to High(A) do
      A[I] := Tmp[I];
    Width := Width * 2;
  end;
end;

procedure BuildLiterals(const Data: TBytes; const Matches: TMatchArray;
  out Literals: TBytes);
var
  Buf: TByteBuffer;
  I, Pos: SizeInt;
  M: TMatchRec;
begin
  Buf.Init;
  Pos := 0;
  for I := 0 to High(Matches) do
  begin
    M := Matches[I];
    if M.Dest < LongWord(Pos) then
      raise EOsrepError.Create(3, 'encoder: overlapping match destinations');
    if M.Dest > LongWord(Pos) then
      Buf.AddBytes(Data[Pos], SizeInt(M.Dest) - Pos);
    Pos := SizeInt(M.Dest) + SizeInt(M.Len);
  end;
  if Pos < Length(Data) then
    Buf.AddBytes(Data[Pos], Length(Data) - Pos);
  Literals := Buf.Finish;
end;

{ TThread.ProcessorCount is 1 on Linux and macOS with FPC 3.2.2 }
{$ifdef darwin}
function CSysconf(Name: LongInt): PtrInt; cdecl; external 'c' name 'sysconf';
{$endif}

function OsrepCpuCount: LongInt;
{$ifdef linux}
var
  F: TextFile;
  S: string;
begin
  Result := 0;
  try
    AssignFile(F, '/proc/cpuinfo');
    Reset(F);
    try
      while not Eof(F) do
      begin
        ReadLn(F, S);
        if Copy(S, 1, 9) = 'processor' then
          Inc(Result);
      end;
    finally
      CloseFile(F);
    end;
  except
    Result := 0;
  end;
  if Result < 1 then
    Result := 1;
end;
{$else}
begin
  {$ifdef darwin}
  Result := CSysconf(58);   { _SC_NPROCESSORS_ONLN }
  {$else}
  Result := TThread.ProcessorCount;
  {$endif}
  if Result < 1 then
    Result := 1;
end;
{$endif}

{ without cthreads a Unix program ends with run-time error 232 when it
  starts a thread: a program that embeds the encoder has to fall back.
  OSREP_NO_THREADS is for programs where the RTL's threads do not work: a
  static Linux executable, where cthreads loads the thread library with dlopen
  and the first thread ends in an access violation (FPC 3.2.2). }
function OsrepHasThreads: Boolean;
{$if defined(OSREP_NO_THREADS)}
begin
  Result := False;
end;
{$elseif defined(unix)}
var
  TM: TThreadManager;
begin
  { only a real thread manager has this hook }
  Result := GetThreadManager(TM) and Assigned(TM.InitManager);
end;
{$else}
begin
  Result := True;
end;
{$endif}

function OsrepLrThreadCount(Threads: LongInt): LongInt;
begin
  Result := Threads;
  if Result <= 0 then
  begin
    Result := OsrepCpuCount;
    if Result > 8 then
      Result := 8;
  end;
  if Result > 64 then
    Result := 64;
  if (Result > 1) and not OsrepHasThreads then
    Result := 1;
end;

function MatchLength(const Data: TBytes; A, B, MaxLen: SizeInt): SizeInt;
var
  I: SizeInt;
begin
  I := 0;
  while I + SizeOf(QWord) <= MaxLen do
  begin
    if PInt64(@Data[A + I])^ <> PInt64(@Data[B + I])^ then
      Break;
    Inc(I, SizeOf(QWord));
  end;
  while (I < MaxLen) and (Data[A + I] = Data[B + I]) do
    Inc(I);
  Result := I;
end;

{$push}{$Q-}{$R-}
function Hash8(const Data: TBytes; P: SizeInt): LongWord; inline;
var
  H: LongWord;
begin
  H := Hash4(Data, P) xor (Hash4(Data, P + 4) * LongWord($9E3779B1));
  H := H xor (H shr 15);
  Result := H;
end;

function Hash16(const Data: TBytes; P: SizeInt): LongWord; inline;
var
  H: LongWord;
begin
  H := Hash8(Data, P) xor (Hash8(Data, P + 8) * LongWord($9E3779B1));
  H := H xor (H shr 15);
  Result := H;
end;

function Hash32(const Data: TBytes; P: SizeInt): LongWord; inline;
var
  H: LongWord;
begin
  H := Hash16(Data, P) xor (Hash16(Data, P + 16) * LongWord($9E3779B1));
  H := H xor (H shr 15);
  Result := H;
end;
{$pop}

procedure EncodeBlock(const Data: TBytes; const Opt: TEncoderOptions;
  out Records, Literals, Digest: TBytes);
var
  N, Pos, BestLen, BestSrc, NextLen, NextSrc, HashBits, HeadSize: SizeInt;
  Head: array of LongInt;
  Prev: array of LongInt;
  HashMask: LongWord;
  Matches: TMatchArray;
  Sorted: TMatchArray;
  I, K: SizeInt;
  Count: SizeUInt;
  Needed: QWord;
  Buf: TByteBuffer;
  PrevSource: LongWord;
  M: TMatchRec;
  Tag: TBytes;

  procedure InsertPos(P: SizeInt); inline;
  var
    HH: LongWord;
    UseHash32, UseHash16, UseHash8: Boolean;
  begin
    UseHash32 := (Opt.Method >= 4) and (Opt.MinMatch >= 32);
    UseHash16 := (Opt.Method >= 4) and (Opt.MinMatch >= 16) and not UseHash32;
    UseHash8 := (Opt.Method >= 4) and (Opt.MinMatch >= 8) and
      not UseHash16 and not UseHash32;
    if UseHash32 then
    begin
      if P + 32 > N then
        Exit;
    end
    else if UseHash16 then
    begin
      if P + 16 > N then
        Exit;
    end
    else if UseHash8 then
    begin
      if P + 8 > N then
        Exit;
    end
    else if P + 4 > N then
      Exit;
    if (Opt.Stride > 1) and ((P mod SizeInt(Opt.Stride)) <> 0) then
      Exit;
    if UseHash32 then
      HH := Hash32(Data, P) and HashMask
    else if UseHash16 then
      HH := Hash16(Data, P) and HashMask
    else if UseHash8 then
      HH := Hash8(Data, P) and HashMask
    else
      HH := Hash4(Data, P) and HashMask;
    Prev[P] := Head[HH];
    Head[HH] := P;
  end;

  procedure FindBest(P: SizeInt; out BLen, BSrc: SizeInt);
  var
    MaxLenC, D, L: SizeInt;
    HH: LongWord;
    C: LongInt;
  begin
    BLen := 0;
    BSrc := -1;
    MaxLenC := N - P;
    if (Opt.Method >= 4) and (Opt.MinMatch >= 32) then
    begin
      if MaxLenC < 32 then
        Exit;
      HH := Hash32(Data, P) and HashMask;
    end
    else if (Opt.Method >= 4) and (Opt.MinMatch >= 16) then
    begin
      if MaxLenC < 16 then
        Exit;
      HH := Hash16(Data, P) and HashMask;
    end
    else if (Opt.Method >= 4) and (Opt.MinMatch >= 8) then
    begin
      if MaxLenC < 8 then
        Exit;
      HH := Hash8(Data, P) and HashMask;
    end
    else
    begin
      if MaxLenC < 4 then
        Exit;
      HH := Hash4(Data, P) and HashMask;
    end;
    C := Head[HH];
    D := SizeInt(Opt.ChainDepth);
    if Opt.Method >= 5 then
    begin
      D := D * 2;
      if D > 256 then
        D := 256;
    end;
    while (C >= 0) and (D > 0) do
    begin
      L := MatchLength(Data, SizeInt(C), P, MaxLenC);
      if L > BLen then
      begin
        BLen := L;
        BSrc := C;
        if L = MaxLenC then
          Break;
      end;
      C := Prev[C];
      Dec(D);
    end;
  end;

begin
  N := Length(Data);
  Matches := nil;
  if Opt.Method in [0, 1, 2] then
  begin
    { dedup-only modes: the body is stored, not LZ-parsed }
    Records := nil;
    Literals := Data;
    Digest := nil;
    if Opt.UseHash then
    begin
      if not Vhash128(Opt.Seed, Data, 0, Length(Data), Tag) then
        raise EOsrepError.Create(3, 'encoder: VHASH failed');
      Digest := Tag;
    end;
    Exit;
  end;
  if N > 0 then
  begin
    HashBits := 12;
    Needed := QWord(N div 4) + 1;
    while (QWord(1) shl HashBits) < Needed do
      Inc(HashBits);
    if HashBits > 22 then
      HashBits := 22;
    HeadSize := 1 shl HashBits;
    HashMask := LongWord(HeadSize - 1);
    SetLength(Head, HeadSize);
    FillChar(Head[0], HeadSize * SizeOf(LongInt), $FF);
    SetLength(Prev, N);
    FillChar(Prev[0], N * SizeOf(LongInt), $FF);

{$ifdef OSREP_NO_NATIVE}
    Pos := 0;
    while Pos < N do
    begin
      FindBest(Pos, BestLen, BestSrc);
      if (BestLen >= SizeInt(Opt.MinMatch)) and (BestSrc >= 0) then
      begin
        if (Opt.Method >= 4) and (Pos + 1 < N) and
           (BestLen < N - Pos) then
        begin
          { lazy matching: if starting one byte later is clearly better,
            emit this byte as a literal and let the next iteration take it }
          InsertPos(Pos);
          FindBest(Pos + 1, NextLen, NextSrc);
          if NextLen > BestLen + 1 then
          begin
            Inc(Pos);
            Continue;
          end;
          for K := Pos + 1 to Pos + BestLen - 1 do
            InsertPos(K);
        end
        else
          for K := Pos to Pos + BestLen - 1 do
            InsertPos(K);
        SetLength(Matches, Length(Matches) + 1);
        Matches[High(Matches)].Source := LongWord(BestSrc);
        Matches[High(Matches)].Dest := LongWord(Pos);
        Matches[High(Matches)].Len := LongWord(BestLen);
        Inc(Pos, BestLen);
      end
      else
      begin
        InsertPos(Pos);
        Inc(Pos);
      end;
    end;
{$else}
    if N > 0 then
    begin
      SetLength(Matches, N div 4 + 2);
      Count := OsrepMatchFind(@Data[0], SizeUInt(N), Opt.MinMatch,
        Opt.ChainDepth, Opt.Stride, Opt.Method, @Head[0], HashMask,
        @Prev[0], @Matches[0], SizeUInt(Length(Matches)));
      if Count = High(SizeUInt) then
        raise EOsrepError.Create(2, 'match finder capacity is too small');
      SetLength(Matches, MemLen(Count));
    end;
{$endif}
  end;

  BuildLiterals(Data, Matches, Literals);

  Sorted := Copy(Matches);
  SortMatches(Sorted);
  Buf.Init;
  PrevSource := 0;
  for I := 0 to High(Sorted) do
  begin
    M := Sorted[I];
    if M.Source < PrevSource then
      raise EOsrepError.Create(3, 'encoder: matches are not source-ordered');
    AddVarint(Buf, QWord(M.Source - PrevSource));
    AddVarint(Buf, QWord(M.Len));
    AddVarint(Buf, QWord(M.Dest - M.Source));
    PrevSource := M.Source;
  end;
  Records := Buf.Finish;

  Digest := nil;
  if Opt.UseHash then
  begin
    if not Vhash128(Opt.Seed, Data, 0, Length(Data), Tag) then
      raise EOsrepError.Create(3, 'encoder: VHASH failed');
    Digest := Tag;
  end;
end;

type
  TEncodeJob = class
    Data: TBytes;
    Opt: TEncoderOptions;
    Payload: TBytes;
    BlockCrc: LongWord;
    OrigSize: LongWord;
    RecordsSize: LongWord;
    LiteralSize: LongWord;
    ErrorMsg: string;
    NoMemory: Boolean;
    procedure EncodeOne;
  end;

  { a thread that encodes one block at a time, until it is told to quit }
  TEncodeWorker = class
    Thread: TThreadID;
    Go, Done: PRTLEvent;
    Job: TEncodeJob;
    Busy, Quit: Boolean;
  end;
  TEncodeWorkers = array of TEncodeWorker;

procedure TEncodeJob.EncodeOne;
var
  Records, Literals, Digest: TBytes;
begin
  try
    EncodeBlock(Data, Opt, Records, Literals, Digest);
    SetLength(Payload, Length(Digest) + Length(Records) + Length(Literals));
    if Length(Digest) > 0 then
      Move(Digest[0], Payload[0], Length(Digest));
    if Length(Records) > 0 then
      Move(Records[0], Payload[Length(Digest)], Length(Records));
    if Length(Literals) > 0 then
      Move(Literals[0], Payload[Length(Digest) + Length(Records)],
        Length(Literals));
    BlockCrc := Crc32C(Payload);
    OrigSize := LongWord(Length(Data));
    RecordsSize := LongWord(Length(Records));
    LiteralSize := LongWord(Length(Literals));
  except
    on E: Exception do
    begin
      NoMemory := E is EOutOfMemory;
      ErrorMsg := E.Message;
      Payload := nil;
    end;
  end;
end;

function EncodeWorkerFunc(P: Pointer): PtrInt;
var
  W: TEncodeWorker;
begin
  Result := 0;
  W := TEncodeWorker(P);
  OsrepThreadBegin;
  RTLEventSetEvent(W.Done);
  while True do
  begin
    RTLEventWaitFor(W.Go);
    if W.Quit then
      Break;
    W.Job.EncodeOne;
    RTLEventSetEvent(W.Done);
  end;
end;

{ Count threads, or as many as can be started }
procedure StartWorkers(out Pool: TEncodeWorkers; Count: SizeInt);
var
  J: SizeInt;
  W: TEncodeWorker;
begin
  Pool := nil;
  for J := 0 to Count - 1 do
  begin
    W := TEncodeWorker.Create;
    W.Go := RTLEventCreate;
    W.Done := RTLEventCreate;
    W.Thread := OsrepStartThread(@EncodeWorkerFunc, Pointer(W), W.Done);
    if W.Thread = TThreadID(0) then
    begin
      RTLEventDestroy(W.Go);
      RTLEventDestroy(W.Done);
      W.Free;
      Exit;
    end;
    SetLength(Pool, J + 1);
    Pool[J] := W;
  end;
end;

procedure WaitWorkers(const Pool: TEncodeWorkers);
var
  J: SizeInt;
begin
  for J := 0 to High(Pool) do
    if Pool[J].Busy then
    begin
      RTLEventWaitFor(Pool[J].Done);
      Pool[J].Busy := False;
    end;
end;

{ none of them is busy }
procedure StopWorkers(var Pool: TEncodeWorkers);
var
  J: SizeInt;
begin
  for J := 0 to High(Pool) do
  begin
    Pool[J].Quit := True;
    RTLEventSetEvent(Pool[J].Go);
    WaitForThreadTerminate(Pool[J].Thread, 0);
    CloseThread(Pool[J].Thread);
    RTLEventDestroy(Pool[J].Go);
    RTLEventDestroy(Pool[J].Done);
    Pool[J].Free;
  end;
  Pool := nil;
end;

{$ifndef OSREP_NO_NATIVE}
function LrReadCb(Ctx: Pointer; Pos: QWord; Buf: PByte;
  Len: SizeUInt): LongInt; cdecl;
{$if defined(unix) and defined(CPU64)}
var
  Got: TSsize;
{$endif}
begin
{$if defined(unix) and defined(CPU64)}
  { a file: pread, one call and no shared position }
  if PLrCollect(Ctx)^.Stream is THandleStream then
  begin
    while Len > 0 do
    begin
      { PChar: an untyped `var buf` overload exists and would take the
        address of the local pointer }
      Got := fpPRead(THandleStream(PLrCollect(Ctx)^.Stream).Handle,
        PChar(Buf), Len, TOff(Pos));
      if Got <= 0 then
        Exit(1);
      Inc(Buf, Got);
      Inc(Pos, QWord(Got));
      Dec(Len, SizeUInt(Got));
    end;
    Exit(0);
  end;
{$endif}
  try
    PLrCollect(Ctx)^.Stream.Position := Int64(Pos);
    if Len > 0 then
      StreamReadAll(PLrCollect(Ctx)^.Stream, Buf, Len);
    Result := 0;
  except
    Result := 1;
  end;
end;

{$endif}

{$ifndef OSREP_NO_NATIVE}
const
  { -m6 pieces: the hashes of a piece are worked out on one thread }
  LrPieceSize = 256 shl 10;

type
  { one piece of the input for steps 1 and 2 of osrep_lr.c }
  TLrJob = class
    Phase: Integer;     { 1: the indexed windows; 2: the positions }
    Data: PByte;        { the bytes from position Lo on: Own, or the input }
    Own: TBytes;
    Lo, Hi, Len: QWord; { positions [Lo, Hi), Len bytes at Data }
    Win, Step, FBits: LongWord;
    Filter: PByte;
    M: array of QWord;
    MCount: QWord;
    Recs: array of QWord;  { pairs (position, hash), osrep_lr_scan }
    RecCount: QWord;
    ErrorMsg: string;
    NoMemory: Boolean;
    procedure Run;
  end;


procedure TLrJob.Run;
var
  Q, Ns, Got, Next, Need: QWord;
begin
  try
    if Phase = 1 then
    begin
      Need := Len div Step + 1;
      if QWord(Length(M)) < Need then
        SetLength(M, MemLen(Need));
      MCount := OsrepLrIndex(Data, Len, Win, Step, @M[0]);
    end
    else
    begin
      RecCount := 0;
      Q := Lo;
      while Q < Hi do
      begin
        Ns := ((Q + Step - 1) div Step) * Step;
        if QWord(Length(Recs)) < 2 * RecCount + 2 then
          SetLength(Recs, 2 * Length(Recs) + 2048);
        Got := OsrepLrScan(Data + (Q - Lo), Q, Hi, Ns, Win, Step, Filter,
          FBits, @Recs[2 * RecCount], QWord(Length(Recs)) div 2 - RecCount,
          Next);
        Inc(RecCount, Got);
        Q := Next;
        if Q < Hi then
          SetLength(Recs, 2 * Length(Recs));
      end;
    end;
  except
    on E: Exception do
    begin
      NoMemory := E is EOutOfMemory;
      ErrorMsg := E.Message;
    end;
  end;
end;

type
  { a worker that runs one piece at a time, until it is told to quit.
    Plain RTL threads and events: TThread.WaitFor on the main thread waits
    in steps of CheckSynchronize, which cost more than a piece takes. }
  TLrWorker = class
    Thread: TThreadID;
    Go, Done: PRTLEvent;
    Job: TLrJob;
    Quit: Boolean;
  end;

function LrWorkerFunc(P: Pointer): PtrInt;
var
  W: TLrWorker;
begin
  W := TLrWorker(P);
  OsrepThreadBegin;
  RTLEventSetEvent(W.Done);
  repeat
    RTLEventWaitFor(W.Go);
    if W.Quit then
      Break;
    W.Job.Run;
    RTLEventSetEvent(W.Done);
  until False;
  Result := 0;
end;
{$endif}

{ for OsrepStep: filter, matches, near matches (-m7), blocks }
function LrPasses(const Opt: TEncoderOptions): LongWord;
begin
  Result := 3;
  if Opt.Method = 7 then
    Result := 4;
end;

{ Every long-range match of InStream (osrep_lr.c), in destination order.
  The native finder works out the hashes of every position by pieces, on
  Threads threads (the matches do not depend on how many), then goes
  through the positions that may hold a match in order; it reads the input
  by position through a 32-64 MiB buffer (or uses it in place when it is
  already in memory, or reads it whole when it is no larger than that
  buffer).  The Pascal reference reads it whole and goes through every
  position. }
function LrFindMatches(InStream: TStream; InSize: QWord; MinLen, Win,
  Step: LongWord; const Opt: TEncoderOptions;
  Threads: LongInt): TLrMatchArray;
var
  Entries, TableLen, FilterLen: QWord;
  TBits, FBits: LongWord;
  Progress: PQWord;
  Table: array of LongWord;
  Filter: TBytes;
  Coll: TLrCollect;
{$ifndef OSREP_NO_NATIVE}
  Params: TLrParams;
  Buf, State: TBytes;
  BufCap, Piece, NPos, NPieces: QWord;
  R: LongInt;
  Jobs: array[0..1] of array of TLrJob;
  Pool: array of TLrWorker;
  Busy: array[0..63] of Boolean;
  Started: array[0..1] of SizeInt;
  Phase: Integer;
{$endif}

  function IndexError(const Why: string): string;
  begin
    Result := Format('-m%d: the index of this input takes %d MB of memory, %s',
      [Opt.Method, (TableLen * SizeOf(LongWord) + FilterLen) div 1000000,
       Why]);
  end;

{$ifndef OSREP_NO_NATIVE}
  { the callbacks cannot raise through the C code: they return 1 }
  procedure CheckFinder(R: LongInt);
  begin
    if R >= 0 then
      Exit;
    if Coll.NoMemory then
      raise EOutOfMemory.Create('-m6: no memory for the list of matches');
    raise EOsrepError.Create(3, Format('-m6: cannot read the input again (%d)',
      [R]));
  end;

  { the pieces K.. into set S, then runs them (on threads if more than one) }
  procedure StartSet(S: Integer; K: QWord);
  var
    J: SizeInt;
    Job: TLrJob;
  begin
    Started[S] := 0;
    while (Started[S] < Length(Jobs[S])) and (K < NPieces) do
    begin
      Job := Jobs[S][Started[S]];
      Job.Phase := Phase;
      Job.Lo := K * Piece;
      Job.Hi := Job.Lo + Piece;
      if Job.Hi > NPos then
        Job.Hi := NPos;
      Job.Len := Job.Hi - Job.Lo + Win - 1;
      if Job.Len > InSize - Job.Lo then
        Job.Len := InSize - Job.Lo;
      if Params.Mem <> nil then
        Job.Data := Params.Mem + Job.Lo
      else
      begin
        if QWord(Length(Job.Own)) < Job.Len then
          SetLength(Job.Own, MemLen(Piece + Win));
        InStream.Position := Int64(Job.Lo);
        InStream.ReadBuffer(Job.Own[0], SizeInt(Job.Len));
        Job.Data := @Job.Own[0];
      end;
      Job.ErrorMsg := '';
      Job.NoMemory := False;
      Inc(Started[S]);
      Inc(K);
    end;
    if Length(Pool) = 0 then
    begin
      for J := 0 to Started[S] - 1 do
        Jobs[S][J].Run;
      Exit;
    end;
    for J := 0 to Started[S] - 1 do
    begin
      Pool[J].Job := Jobs[S][J];
      Busy[J] := True;
      RTLEventSetEvent(Pool[J].Go);
    end;
  end;

  { waits for the threads of set S }
  procedure WaitSet(S: Integer);
  var
    J: SizeInt;
    Err: string;
    NoMemory: Boolean;
  begin
    Err := '';
    NoMemory := False;
    if Length(Pool) > 0 then
      for J := 0 to Started[S] - 1 do
        begin
          RTLEventWaitFor(Pool[J].Done);
          Busy[J] := False;
        end;
    for J := 0 to Started[S] - 1 do
      if (Err = '') and (Jobs[S][J].ErrorMsg <> '') then
      begin
        Err := Jobs[S][J].ErrorMsg;
        NoMemory := Jobs[S][J].NoMemory;
      end;
    if NoMemory then
      raise EOutOfMemory.Create(Err);
    if Err <> '' then
      raise EOsrepError.Create(2, '-m6: ' + Err);
  end;

  { hands the pieces of set S on, in order }
  procedure TakeSet(S: Integer);
  var
    J: SizeInt;
  begin
    for J := 0 to Started[S] - 1 do
    begin
      if Progress <> nil then
        Inc(Progress^, Jobs[S][J].Hi - Jobs[S][J].Lo);
      if Phase = 1 then
        OsrepLrFilterAdd(@Filter[0], FBits, @Jobs[S][J].M[0],
          Jobs[S][J].MCount)
      else
      begin
        R := OsrepLrFeed(@State[0], @Jobs[S][J].Recs[0], Jobs[S][J].RecCount);
        CheckFinder(R);
      end;
      OsrepStep(LongWord(Phase), LrPasses(Opt), Jobs[S][J].Hi, InSize);
    end;
    Started[S] := 0;
  end;

  procedure RunPhase;
  var
    K: QWord;
    S: Integer;
  begin
    K := 0;
    S := 0;
    StartSet(0, 0);
    Inc(K, QWord(Started[0]));
    while Started[S] > 0 do
    begin
      WaitSet(S);
      { the next set runs while this one is handed on }
      if K < NPieces then
      begin
        StartSet(1 - S, K);
        Inc(K, QWord(Started[1 - S]));
      end;
      TakeSet(S);
      S := 1 - S;
    end;
  end;

var
  T, S: Integer;
  J: SizeInt;
{$else}
var
  All: TBytes;
  Ex: TLrExtra;
{$endif}
begin
  Result := nil;
  Progress := Opt.Progress;
  if InSize < 2 * QWord(Win) then
    Exit;
  Entries := InSize div Step + 1;
  if Entries > QWord(High(LongWord)) then
    raise EOsrepError.Create(2, '-m6: input too large for this step');
  TBits := 4;
  while (QWord(1) shl TBits) * 4 < Entries * 2 do
    Inc(TBits);
  { native: a blocked Bloom filter, 16 bits or more a window; the reference
    sets one bit, 8 or more a window }
  FBits := 6;
{$ifndef OSREP_NO_NATIVE}
  while (QWord(1) shl FBits) < Entries * 16 do
    Inc(FBits);
{$else}
  while (QWord(1) shl FBits) < Entries * 8 do
    Inc(FBits);
{$endif}
  { native buckets: 6 u32 (16-bit tags, osrep_lr.c); the reference keeps
    two u32 per entry }
{$ifndef OSREP_NO_NATIVE}
  TableLen := (QWord(1) shl TBits) * 6;
{$else}
  TableLen := (QWord(1) shl TBits) * 8;
{$endif}
  FilterLen := (QWord(1) shl FBits) div 8;
  { SetLength multiplies in SizeInt: in a 32-bit program a table of 4 GiB or
    more would get a part of its memory, without an error (up to 1.1.0, an
    access violation) }
{$ifdef CPU32}
  if TableLen * SizeOf(LongWord) + FilterLen > QWord(High(LongWord)) then
    raise EOutOfMemory.Create(IndexError('more than a 32-bit program can ' +
      'have; use a longer -l or the 64-bit program'));
{$endif}
{$ifndef OSREP_NO_NATIVE}
  { the pieces: a multiple of Step, so each indexed window is in one;
    tests force small pieces to run the piece and buffer paths }
  Piece := LrPieceSize;
  if GetEnvironmentVariable('OSREP_LR_PIECE') <> '' then
    Piece := StrToQWordDef(GetEnvironmentVariable('OSREP_LR_PIECE'), Piece);
  Piece := (Piece div Step) * Step;
  if Piece = 0 then
    Piece := Step;
  NPos := InSize - Win + 1;
  NPieces := (NPos + Piece - 1) div Piece;
  { the threads start before the index takes its memory: a thread that finds
    none when it starts ends the process }
  T := Threads;
  if QWord(T) > NPieces then
    T := LongInt(NPieces);
  if T < 1 then
    T := 1;
  Pool := nil;
  FillChar(Busy, SizeOf(Busy), 0);
  try
    if T > 1 then
    begin
      SetLength(Pool, T);
      for J := 0 to T - 1 do
        Pool[J] := nil;
      for J := 0 to T - 1 do
      begin
        Pool[J] := TLrWorker.Create;
        Pool[J].Go := RTLEventCreate;
        Pool[J].Done := RTLEventCreate;
        Pool[J].Thread := OsrepStartThread(@LrWorkerFunc, Pointer(Pool[J]),
          Pool[J].Done);
        if Pool[J].Thread = TThreadID(0) then
        begin
          { go on with the ones that did start (none: this thread) }
          RTLEventDestroy(Pool[J].Go);
          RTLEventDestroy(Pool[J].Done);
          Pool[J].Free;
          SetLength(Pool, J);
          Break;
        end;
      end;
      T := Length(Pool);
      if T < 1 then
        T := 1;
    end;
{$endif}
  try
    { SetLength clears them }
    SetLength(Table, MemLen(TableLen));
    SetLength(Filter, MemLen(FilterLen));
  except
    on EOutOfMemory do
      raise EOutOfMemory.Create(IndexError('which could not be allocated; ' +
        {$ifdef CPU32}'use a longer -l or the 64-bit program'
        {$else}'a longer -l needs less'{$endif}));
  end;
{$ifdef CPU32}
  { but from 2 GiB on its count is negative and it clears nothing }
  if TableLen * SizeOf(LongWord) > QWord(High(SizeInt)) then
  begin
    FillChar(Table[0], High(SizeInt), 0);
    FillChar(Table[High(SizeInt) div SizeOf(LongWord)],
      SizeInt(TableLen * SizeOf(LongWord) - High(SizeInt) div
      SizeOf(LongWord) * SizeOf(LongWord)), 0);
  end;
{$endif}
  Coll.Stream := InStream;
  Coll.Matches := nil;
  Coll.Count := 0;
  Coll.Rem := nil;
  Coll.Removed := 0;
  Coll.Window := 0;
  Coll.NoMemory := False;
  if Opt.LrShort > 0 then
    Coll.Window := Opt.LrWindow + 1;   { 0 = no window kept }
{$ifndef OSREP_NO_NATIVE}
  FillChar(Params, SizeOf(Params), 0);
  Params.N := InSize;
  Params.Read := @LrReadCb;
  Params.Emit := @LrEmitCb;
  Params.Ctx := @Coll;
  Params.Table := @Table[0];
  Params.MinLen := MinLen;
  Params.Win := Win;
  Params.Step := Step;
  Params.Align := Opt.Align;
  Params.Far := @LrFarCb;
  Params.ShortMin := Opt.LrShort;
  Params.ShortAlign := Opt.LrShortAlign;
  Params.RepMin := Opt.LrRep;
  Params.MaxDist := Opt.MaxDistance;
  Params.TBits := TBits;
  if InStream is TCustomMemoryStream then
    Params.Mem := PByte(TCustomMemoryStream(InStream).Memory)
  else
  begin
    { the shorter the matches, the more candidates, spread over the file,
      and the more a small buffer reads again.  Bytes read on silesia
      (211 MB) with 8 / 32 / 64 MiB: -l64 42 / 10 / 2.3 GB, -l128 11 / 3 /
      1.2 GB, -l512 1.1 / 0.93 / 0.87 GB.  So 8 MiB from -l512, where it
      saves 24 MiB of memory and the time is the same (also with a cold
      cache and 300 MiB of memory for a 1 GB input, measured 2026-12-22) }
    BufCap := 32 shl 20;
    if Win < 64 then
    begin
      BufCap := 64 shl 20;
      {$ifdef CPU64}
      { its sources are all far away: chrome (373 MB) with --for=xz reads
        38 GB with 64 MiB and takes 21.6 s, 12.0 s with 256 MiB }
      if Opt.LrShort > 0 then
        BufCap := 256 shl 20;
      { chrome, -m7 -l32: 25 s with 64 MiB, 17 s with 256 MiB; at -l64 and
        over it does not pay }
      if (Opt.Method = 7) and (Win < 32) then
        BufCap := 256 shl 20;
      {$endif}
    end
    else if Win >= 256 then
      BufCap := 8 shl 20;   { -l512 (the default) and longer }
    { tests force a tiny buffer to run every refill path on small inputs }
    if GetEnvironmentVariable('OSREP_LR_BUF') <> '' then
      BufCap := StrToQWordDef(GetEnvironmentVariable('OSREP_LR_BUF'), BufCap)
    else if InSize <= BufCap then
      BufCap := 0;
    if BufCap = 0 then
    begin
      { an input no larger than the buffer is cheaper to hold whole }
      SetLength(Buf, MemLen(InSize));
      InStream.Position := 0;
      StreamReadAll(InStream, @Buf[0], InSize);
      Params.Mem := @Buf[0];
    end
    else
    begin
      if BufCap < 8 * (QWord(Win) + 1) then
        BufCap := 8 * (QWord(Win) + 1);
      SetLength(Buf, MemLen(BufCap));
      Params.Buf := @Buf[0];
      Params.BufCap := BufCap;
    end;
  end;
  SetLength(State, MemLen(OsrepLrStateSize));
  R := OsrepLrBegin(@State[0], @Params);
  CheckFinder(R);

    for S := 0 to 1 do
    begin
      Started[S] := 0;
      SetLength(Jobs[S], T);
      for J := 0 to T - 1 do
      begin
        Jobs[S][J] := TLrJob.Create;
        Jobs[S][J].Win := Win;
        Jobs[S][J].Step := Step;
        Jobs[S][J].FBits := FBits;
        Jobs[S][J].Filter := @Filter[0];
      end;
    end;
    for S := 1 to 2 do
    begin
      Phase := S;
      OsrepStep(LongWord(S), LrPasses(Opt), 0, InSize);
      RunPhase;
      OsrepStep(LongWord(S), LrPasses(Opt), InSize, InSize);
    end;
    R := OsrepLrEnd(@State[0]);
    CheckFinder(R);
  finally
    { a worker may still run a piece after an error: Quit is only seen
      once that piece is done }
    for J := 0 to High(Pool) do
      if Busy[J] then
        RTLEventWaitFor(Pool[J].Done);
    { the end of a thread takes memory too }
    Table := nil;
    Filter := nil;
    Buf := nil;
    for J := 0 to High(Pool) do
      if Pool[J] <> nil then
      begin
        if Pool[J].Thread <> TThreadID(0) then
        begin
          Pool[J].Quit := True;
          RTLEventSetEvent(Pool[J].Go);
          WaitForThreadTerminate(Pool[J].Thread, 0);
          CloseThread(Pool[J].Thread);
        end;
        RTLEventDestroy(Pool[J].Go);
        RTLEventDestroy(Pool[J].Done);
        Pool[J].Free;
      end;
    for S := 0 to 1 do
      for J := 0 to High(Jobs[S]) do
        Jobs[S][J].Free;
  end;
{$else}
  SetLength(All, MemLen(InSize));
  InStream.Position := 0;
  StreamReadAll(InStream, @All[0], InSize);
  OsrepStep(1, LrPasses(Opt), InSize, InSize);
  Ex.ShortMin := Opt.LrShort;
  Ex.ShortAlign := Opt.LrShortAlign;
  Ex.RepMin := Opt.LrRep;
  Ex.MaxDist := Opt.MaxDistance;
  OsrepLrFind(@All[0], InSize, MinLen, Win, Step, Opt.Align, Ex, @Table[0],
    TBits, @Filter[0], FBits, Coll);
  if Progress <> nil then
    Inc(Progress^, 2 * InSize);
  OsrepStep(2, LrPasses(Opt), InSize, InSize);
{$endif}
  SetLength(Coll.Matches, Coll.Count);
  Result := Coll.Matches;
end;

{ Long-range method (-m6): one global pass over the whole input finds every
  repeat of at least MinMatch bytes (osrep_lr.c).  Writes format v7
  (spec/format-v7.md): the whole match table first, in destination order
  and in three varint columns, then blocks that hold only literals.  The
  input is read twice (the finder, then the blocks), so it has to be
  seekable; it is never all in memory.

  -m7 is the same with near matches (osrep_near.pas): it writes format v8
  (spec/format-v8.md), where the blocks also hold the patches. }
procedure EncodeLongRange(InStream, OutStream: TStream;
  const Opt: TEncoderOptions; BSize: QWord; HashId, HashSize: Byte);
var
  InSize, BlockCountQ, BS, BE, PrevEnd, TableSize: QWord;
  Block: TBytes;
  Matches: TLrMatchArray;
  MinLen, Win, Step: LongWord;
  Hdr, Ftr, BlockHdr, Digest, Tab: TBytes;
  BlocksCrc, Crc: LongWord;
  CrcBytes: array[0..3] of Byte;
  K: QWord;
  DI, I, Col: SizeInt;
  Pos, E: QWord;
  TabBuf: TByteBuffer;
  LrThreads: LongInt;
  LitBuf: TBytes;
  LitLen: SizeInt;
  HashCtx: TVhashContext;
  Near: Boolean;
  Cache: TInputCache;
  Skips, Values: TByteBuffer;
  PatchCount, SkipRun: QWord;
  PatchHdr: TByteBuffer;
  PatchLen, OutPos, FirstLit, Pad: QWord;
  Passes: LongWord;
  Ext: array[0..31] of Byte;
  MaxPatch, MaxDist: QWord;

  { the patches of the part of match M that lies in [Q, QEnd), a part of the
    current block }
  procedure AddPatches(const M: TLrMatch; Q, QEnd: QWord);
  var
    A, B: PByte;
    Dist, X, Y: QWord;
    N, J, Z, W, T: SizeInt;
    Old: array[0..3] of Byte;
  begin
    Dist := M.Dst - M.Src;
    while Q < QEnd do
    begin
      A := @Block[SizeInt(Q - BS)];
      B := Cache.Fwd(Q - Dist, N);
      if QWord(N) > QEnd - Q then
        N := SizeInt(QEnd - Q);
      J := 0;
      while J < N do
      begin
        Z := J;
        while (J + 8 <= N) and
              (unaligned(PQWord(A + J)^) = unaligned(PQWord(B + J)^)) do
          Inc(J, 8);
        while (J < N) and (A[J] = B[J]) do
          Inc(J);
        Inc(SkipRun, QWord(J - Z));
        if J >= N then
          Break;
        W := 4;
        if QWord(W) > QEnd - Q - QWord(J) then
          W := SizeInt(QEnd - Q - QWord(J));
        if QWord(W) > Dist then
          W := SizeInt(Dist);
        Cache.Read(Q + QWord(J) - Dist, @Old[0], W);
        X := 0;
        Y := 0;
        for T := W - 1 downto 0 do
        begin
          X := X shl 8 + A[J + T];
          Y := Y shl 8 + Old[T];
        end;
        X := (X + (QWord(1) shl 32)) - Y;
        for T := 0 to W - 1 do
          Values.AddByte(Byte(X shr (8 * T)));
        AddVarint(Skips, SkipRun);
        SkipRun := 0;
        Inc(PatchCount);
        Inc(J, W);
        { the patch may have gone past this piece of the source, and Read
          may have dropped it }
        Break;
      end;
      Inc(Q, QWord(J));
    end;
  end;

begin
  HashCtx.Ready := False;
  Near := Opt.Method = 7;
  Passes := LrPasses(Opt);
  Cache := nil;
  MaxPatch := 0;
  InSize := QWord(InStream.Size);

  MinLen := Opt.MinMatch;
  if MinLen < 32 then
    if Near then
      MinLen := NearDefaultMinMatch
    else
      MinLen := OsrepLrDefaultMinMatch;
  if Near and (BSize > OsrepV8MaxBlock) then
    raise EOsrepError.Create(2, '-m7: blocks (-b) of 256 MiB at most');
  if Near and ((Opt.LrShort > 0) or (Opt.LrRep > 0)) then
    raise EOsrepError.Create(2, '-m7 has no settings for a backend');
  if (Opt.LrShort > MinLen) or ((Opt.LrShort > 0) and (Opt.LrShort < 16)) or
     ((Opt.LrRep > 0) and (Opt.LrRep < 8)) or
     (((Opt.LrShort > 0) or (Opt.LrRep > 0)) and (Opt.LrShortAlign = 0)) then
    raise EOsrepError.Create(2, '-m6: invalid short match settings');
  Win := MinLen div 2;
  if Opt.LrShort > 0 then
    Win := Opt.LrShort div 2;
  Step := Win;
  if Opt.Stride > 1 then
    Step := Opt.Stride;

  { threads for the finder's hashes: -t, or as many as the CPUs, up to 8 }
  LrThreads := OsrepLrThreadCount(Opt.Threads);
  Matches := LrFindMatches(InStream, InSize, MinLen, Win, Step, Opt,
    LrThreads);
  try
    if Near then
    begin
      Cache := TInputCache.Create(InStream, InSize, NearCacheSize);
      NearMatches(Cache, Matches, MinLen, Opt.Align, LrThreads, 3, Passes,
        BSize, MaxPatch);
      if InSize > 0 then
        Inc(MaxPatch, 3);   { the padding }
    end;

    if InSize = 0 then
      BlockCountQ := 0
    else
      BlockCountQ := (InSize + BSize - 1) div BSize;
    if BlockCountQ > QWord(High(LongWord)) then
      raise EOsrepError.Create(2, 'too many blocks');

    SetLength(Hdr, OsrepHeaderSize);
    if Near then
    begin
      PutU32LE(Hdr, 0, OsrepMagicHeaderV8);
      Hdr[4] := OsrepVersionV8;
    end
    else
    begin
      PutU32LE(Hdr, 0, OsrepMagicHeaderV7);
      Hdr[4] := OsrepVersionV7;
    end;
    Hdr[5] := 0;
    Hdr[6] := HashId;
    Hdr[7] := HashSize;
    PutU32LE(Hdr, 8, LongWord(BSize));
    PutU32LE(Hdr, 12, LongWord(BlockCountQ));
    PutU64LE(Hdr, 16, InSize);
    PutU32LE(Hdr, 24, Crc32C(Hdr, 0, 24));
    OutStream.WriteBuffer(Hdr[0], Length(Hdr));
    if Opt.UseHash then
      OutStream.WriteBuffer(Opt.Seed[0], 32);
    if Near then
    begin
      { one section, critical: the limits of what follows }
      MaxDist := 0;
      for I := 0 to High(Matches) do
        if Matches[I].Dst - Matches[I].Src > MaxDist then
          MaxDist := Matches[I].Dst - Matches[I].Src;
      PutU32LE(Ext, 0, 8 + OsrepExtLimitsSize);
      PutU32LE(Ext, 4, OsrepExtLimits or (1 shl 16));
      PutU32LE(Ext, 8, OsrepExtLimitsSize);
      if BSize < InSize then
        PutU32LE(Ext, 12, LongWord(BSize))
      else
        PutU32LE(Ext, 12, LongWord(InSize));
      PutU32LE(Ext, 16, LongWord(MaxPatch));
      PutU64LE(Ext, 20, MaxDist);
      PutU32LE(Ext, 28, Crc32CUpdate(0, Ext[0], 28));
      OutStream.WriteBuffer(Ext[0], SizeOf(Ext));
    end;

    { the match table: count, then the gap, length and distance columns, each
      a run of LEB128 varints }
    TabBuf.Init;
    for I := 0 to 7 do
      TabBuf.AddByte(Byte(QWord(Length(Matches)) shr (8 * I)));
    for Col := 0 to 2 do
    begin
      PrevEnd := 0;
      for I := 0 to High(Matches) do
      begin
        case Col of
          0: AddVarint(TabBuf, Matches[I].Dst - PrevEnd);
          1: AddVarint(TabBuf, Matches[I].Len);
        else
          AddVarint(TabBuf, Matches[I].Dst - Matches[I].Src);
        end;
        PrevEnd := Matches[I].Dst + Matches[I].Len;
      end;
    end;
    for I := 0 to 3 do
      TabBuf.AddByte(0);
    Tab := TabBuf.Finish;
    TableSize := QWord(Length(Tab));
    PutU32LE(Tab, SizeInt(TableSize) - 4, Crc32C(Tab, 0, SizeInt(TableSize) - 4));
    StreamWriteAll(OutStream, @Tab[0], QWord(Length(Tab)));
    Tab := nil;

    InStream.Position := 0;
    if BlockCountQ > 0 then
    begin
      if BSize > InSize then
        SetLength(Block, MemLen(InSize))
      else
        SetLength(Block, MemLen(BSize));
      SetLength(LitBuf, Length(Block));
    end;
    Skips.Init;
    Values.Init;
    PatchHdr.Init;
    BlocksCrc := 0;
    { v8: where the next block goes in the archive }
    OutPos := OsrepHeaderSize + QWord(SizeOf(Ext)) + TableSize;
    if Opt.UseHash then
      Inc(OutPos, 32);
    OsrepStep(Passes, Passes, 0, InSize);
    DI := 0;
    K := 0;
    while K < BlockCountQ do
    begin
      BS := K * BSize;
      Inc(K);
      BE := BS + BSize;
      if BE > InSize then
        BE := InSize;
      { the cache of -m7 reads the same stream }
      InStream.Position := Int64(BS);
      InStream.ReadBuffer(Block[0], SizeInt(BE - BS));
      PatchCount := 0;
      PatchLen := 0;
      if Near then
      begin
        Skips.Len := 0;
        Values.Len := 0;
        SkipRun := 0;
        if (DI > 0) and (Matches[DI - 1].Dst + Matches[DI - 1].Len > BS) then
        begin
          E := Matches[DI - 1].Dst + Matches[DI - 1].Len;
          if E > BE then
            E := BE;
          AddPatches(Matches[DI - 1], BS, E);
        end;
      end;
      { literals: the bytes of this block no match destination covers, into
        one buffer for every block (a block's literals fit in a block) }
      LitLen := 0;
      FirstLit := 0;
      Pos := BS;
      if (DI > 0) and (Matches[DI - 1].Dst + Matches[DI - 1].Len > Pos) then
        Pos := Matches[DI - 1].Dst + Matches[DI - 1].Len;
      if Pos > BE then
        Pos := BE;
      while (DI < Length(Matches)) and (Matches[DI].Dst < BE) do
      begin
        if Matches[DI].Dst > Pos then
        begin
          if LitLen = 0 then
            FirstLit := Pos;
          Move(Block[SizeInt(Pos - BS)], LitBuf[LitLen],
            SizeInt(Matches[DI].Dst - Pos));
          Inc(LitLen, SizeInt(Matches[DI].Dst - Pos));
        end;
        E := Matches[DI].Dst + Matches[DI].Len;
        if E > Pos then
          Pos := E;
        if Near then
        begin
          if E > BE then
            E := BE;
          AddPatches(Matches[DI], Matches[DI].Dst, E);
        end;
        Inc(DI);
      end;
      if Pos > BE then
        Pos := BE;
      if Pos < BE then
      begin
        if LitLen = 0 then
          FirstLit := Pos;
        Move(Block[SizeInt(Pos - BS)], LitBuf[LitLen], SizeInt(BE - Pos));
        Inc(LitLen, SizeInt(BE - Pos));
      end;

      Digest := nil;
      if Opt.UseHash then
        if not Vhash128Keyed(HashCtx, Opt.Seed, Block, 0, SizeInt(BE - BS), Digest) then
          raise EOsrepError.Create(3, 'encoder: VHASH failed');
      PatchHdr.Len := 0;
      if PatchCount > 0 then
      begin
        AddVarint(PatchHdr, PatchCount);
        PatchLen := QWord(PatchHdr.Len) + QWord(Skips.Len) + QWord(Values.Len);
      end;
      if Near and (LitLen > 0) then
      begin
        { literals go where their position modulo 4 is the one they have in
          the input: xz and others use that of 16 and 32-bit data.  Matches
          in the block take multiples of Align, so the first literal
          decides for (nearly) all.  The count takes up to 3 bytes more. }
        Pad := (OutPos + OsrepBlockHeaderSize + QWord(Length(Digest)) +
          PatchLen) and 3;
        Pad := ((FirstLit and 3) + 4 - Pad) and 3;
        while Pad > 0 do
        begin
          if PatchHdr.Len > 0 then
            PatchHdr.Data[PatchHdr.Len - 1] :=
              PatchHdr.Data[PatchHdr.Len - 1] or $80;
          PatchHdr.AddByte(0);
          Inc(PatchLen);
          Dec(Pad);
        end;
      end;
      if PatchLen > MaxPatch then
        raise EOsrepError.Create(3, '-m7: the input changed while it was ' +
          'read, or an internal error (patches)');
      { the payload is the digest, the patches and the literals; its CRC goes in the
        block header before it }
      Crc := 0;
      if Length(Digest) > 0 then
        Crc := Crc32CUpdate(Crc, Digest[0], PtrUInt(Length(Digest)));
      if PatchHdr.Len > 0 then
        Crc := Crc32CUpdate(Crc, PatchHdr.Data[0], PtrUInt(PatchHdr.Len));
      if PatchCount > 0 then
      begin
        Crc := Crc32CUpdate(Crc, Skips.Data[0], PtrUInt(Skips.Len));
        Crc := Crc32CUpdate(Crc, Values.Data[0], PtrUInt(Values.Len));
      end;
      if LitLen > 0 then
        Crc := Crc32CUpdate(Crc, LitBuf[0], PtrUInt(LitLen));
      SetLength(BlockHdr, OsrepBlockHeaderSize);
      PutU32LE(BlockHdr, 0, LongWord(LitLen));
      PutU32LE(BlockHdr, 4, LongWord(BE - BS));
      PutU32LE(BlockHdr, 8, LongWord(PatchLen));
      PutU32LE(BlockHdr, 12, Crc);
      OutStream.WriteBuffer(BlockHdr[0], Length(BlockHdr));
      if Length(Digest) > 0 then
        OutStream.WriteBuffer(Digest[0], Length(Digest));
      if PatchHdr.Len > 0 then
        StreamWriteAll(OutStream, @PatchHdr.Data[0], QWord(PatchHdr.Len));
      if PatchCount > 0 then
      begin
        StreamWriteAll(OutStream, @Skips.Data[0], QWord(Skips.Len));
        StreamWriteAll(OutStream, @Values.Data[0], QWord(Values.Len));
      end;
      if LitLen > 0 then
        StreamWriteAll(OutStream, @LitBuf[0], QWord(LitLen));
      Inc(OutPos, OsrepBlockHeaderSize + QWord(Length(Digest)) + PatchLen +
        QWord(LitLen));
      PutU32LE(CrcBytes, 0, Crc);
      BlocksCrc := Crc32CUpdate(BlocksCrc, CrcBytes[0], 4);
      if Opt.Progress <> nil then
        Inc(Opt.Progress^, BE - BS);
      OsrepStep(Passes, Passes, BE, InSize);
    end;

    SetLength(Ftr, OsrepFooterSize);
    PutU32LE(Ftr, 0, OsrepMagicFooter);
    PutU32LE(Ftr, 4, LongWord(BlockCountQ));
    PutU64LE(Ftr, 8, TableSize);
    PutU64LE(Ftr, 16, 0);
    PutU32LE(Ftr, 24, 0);
    PutU32LE(Ftr, 28, BlocksCrc);
    PutU32LE(Ftr, 32, Crc32C(Ftr, 0, 32));
    OutStream.WriteBuffer(Ftr[0], Length(Ftr));
  finally
    Cache.Free;
  end;
end;

procedure EncodeToStream(InStream, OutStream: TStream;
  const Opt: TEncoderOptions; const Meta: TBytes);
var
  InSize, BlockStartQ, BlockLenQ: QWord;
  BlockCountQ: QWord;
  Hdr, Ftr: TBytes;
  BlocksCrc: LongWord;
  CrcBytes: array[0..3] of Byte;
  Data: TBytes;
  BlockHdr: TBytes;
  BlockIndex: QWord;
  HashId, HashSize: Byte;
  StatSize: QWord;
  ThreadCount, BudgetThreads, BatchCount, J, K: SizeInt;
  MetaOffset: QWord;
  { the bytes written so far: the meta offset, without OutStream.Position
    (0 on a pipe, and not the archive's start on a stream given at an
    offset) }
  Written: QWord;
  Jobs: array of TEncodeJob;
  Pool: TEncodeWorkers;
  Short: Boolean;
  BSize: QWord;
  JobOpt: TEncoderOptions;

  procedure NoBlockMemory;
  begin
    raise EOutOfMemory.Create(Format('no memory for a block of %d MB, which ' +
      'takes about %d MB with -m%d; use a smaller -b', [BSize div 1000000,
      EstimateEncoderBytes(BSize, 1) div 1000000, Opt.Method]));
  end;

  procedure Again(Job: TEncodeJob);
  begin
    Job.NoMemory := False;
    Job.ErrorMsg := '';
    Job.EncodeOne;
  end;

begin
  if Opt.BlockSize = 0 then
    raise EOsrepError.Create(2, 'block size must be positive');
  if Opt.BlockSize > QWord(High(LongWord)) then
    raise EOsrepError.Create(2, 'block size does not fit in v6');
  if Opt.BlockSize > QWord(High(LongInt)) then
    raise EOsrepError.Create(2, 'block size is too large for this encoder');
  if Opt.UseHash and (Length(Opt.Seed) <> 32) then
    raise EOsrepError.Create(2, 'VHASH seed must be 32 bytes');
  if Opt.UseHash then
  begin
    HashId := 4;
    HashSize := 16;
  end
  else
  begin
    HashId := 1;
    HashSize := 0;
  end;

  if (Opt.Method = 6) or (Opt.Method = 7) then
  begin
    if Length(Meta) > 0 then
      raise EOsrepError.Create(2, '-m6 and -m7 do not combine with -dup');
    EncodeLongRange(InStream, OutStream, Opt, Opt.BlockSize, HashId, HashSize);
    Exit;
  end;

  ThreadCount := Opt.Threads;
  if ThreadCount <= 0 then
  begin
    ThreadCount := OsrepCpuCount;
    if ThreadCount > 8 then
      ThreadCount := 8;
  end;
  if ThreadCount < 1 then
    ThreadCount := 1;
  if ThreadCount > 64 then
    ThreadCount := 64;
  if (ThreadCount > 1) and not OsrepHasThreads then
    ThreadCount := 1;

  { With an explicit -mem, pick the block size from the budget so the choice
    does not depend on the machine: when -t is auto, size for the maximum
    automatic count (8), then cap the actual threads. }
  BSize := Opt.BlockSize;
  { The budget models the LZ tables (Prev, matches, head); the stored/dedup
    methods allocate none of them, and dedup buffers the whole input anyway. }
  if (Opt.MemLimit > 0) and (Opt.Method >= 3) then
  begin
    { Size the block for the maximum automatic thread count (8) so the
      archive does not depend on -t or on the machine; -t then only caps the
      workers that actually run. }
    BSize := HighestPowerOfTwo(Opt.BlockSize);
    while (BSize > OsrepMinBlockSize) and
          (EstimateEncoderBytes(BSize, 8) > Opt.MemLimit) do
      BSize := BSize div 2;
    if EstimateEncoderBytes(BSize, 1) > Opt.MemLimit then
      raise EOsrepError.Create(2, 'memory budget is too small');
    BudgetThreads := SizeInt((Opt.MemLimit - OsrepEncoderBaseBytes) div
      EncoderThreadBytes(BSize));
    if BudgetThreads < 1 then
      BudgetThreads := 1;
    if ThreadCount > BudgetThreads then
      ThreadCount := BudgetThreads;
  end;

{$ifdef CPU32}
  { the address space of the process, not the memory of the machine, is what
    runs out: fewer threads, the same archive }
  while (ThreadCount > 1) and (Opt.Method >= 3) and
        (EstimateEncoderBytes(BSize, ThreadCount) > QWord(1) shl 30) do
    Dec(ThreadCount);
{$endif}

  InSize := QWord(InStream.Size);
  if InSize = 0 then
    BlockCountQ := 0
  else
    BlockCountQ := (InSize + BSize - 1) div BSize;
  if BlockCountQ > QWord(High(LongWord)) then
    raise EOsrepError.Create(2, 'too many blocks');

  SetLength(Hdr, OsrepHeaderSize);
  PutU32LE(Hdr, 0, OsrepMagicHeader);
  Hdr[4] := OsrepVersion;
  if Length(Meta) > 0 then
    Hdr[5] := 1
  else
    Hdr[5] := 0;
  Hdr[6] := HashId;
  Hdr[7] := HashSize;
  PutU32LE(Hdr, 8, LongWord(BSize));
  PutU32LE(Hdr, 12, LongWord(BlockCountQ));
  PutU64LE(Hdr, 16, InSize);
  PutU32LE(Hdr, 24, Crc32C(Hdr, 0, 24));
  OutStream.WriteBuffer(Hdr[0], Length(Hdr));
  Written := QWord(Length(Hdr));
  if Opt.UseHash then
  begin
    OutStream.WriteBuffer(Opt.Seed[0], 32);
    Inc(Written, 32);
  end;

  BlocksCrc := 0;
  StatSize := 0;
  BlockStartQ := 0;
  BlockIndex := 0;
  { a single block has nothing to overlap, and tiny inputs are not worth a
    thread creation }
  if (BlockCountQ <= 1) or (InSize < BSize) then
    ThreadCount := 1;
  JobOpt := Opt;
  JobOpt.BlockSize := BSize;
  OsrepStep(1, 1, 0, InSize);
  { before the blocks take their memory: a thread that finds none when it
    starts ends the process }
  Jobs := nil;
  Pool := nil;
  try
    if ThreadCount > 1 then
    begin
      StartWorkers(Pool, ThreadCount);
      ThreadCount := Length(Pool);
      if ThreadCount < 1 then
        ThreadCount := 1;
    end;
    while BlockIndex < BlockCountQ do
    begin
      BatchCount := ThreadCount;
      if QWord(BatchCount) > BlockCountQ - BlockIndex then
        BatchCount := SizeInt(BlockCountQ - BlockIndex);
      { Short: there is no memory for so many blocks at once.  Those that
        did not fit are done alone, and the next ones by fewer threads }
      Short := False;
      SetLength(Jobs, BatchCount);
      for J := 0 to BatchCount - 1 do
      begin
        BlockLenQ := BSize;
        if BlockStartQ + BlockLenQ > InSize then
          BlockLenQ := InSize - BlockStartQ;
        Data := nil;
        try
          SetLength(Data, MemLen(BlockLenQ));
        except
          on EOutOfMemory do
          begin
            if J = 0 then
              NoBlockMemory;
            Short := True;
          end;
        end;
        if Short then
        begin
          BatchCount := J;
          SetLength(Jobs, J);
          Break;
        end;
        if BlockLenQ > 0 then
          InStream.ReadBuffer(Data[0], SizeInt(BlockLenQ));
        Jobs[J] := TEncodeJob.Create;
        Jobs[J].Data := Data;
        Data := nil;
        Jobs[J].Opt := JobOpt;
        if ThreadCount > 1 then
        begin
          Pool[J].Job := Jobs[J];
          Pool[J].Busy := True;
          RTLEventSetEvent(Pool[J].Go);
        end
        else
          Jobs[J].EncodeOne;
        Inc(BlockStartQ, BlockLenQ);
        Inc(BlockIndex);
      end;
      WaitWorkers(Pool);
      for J := 0 to BatchCount - 1 do
      begin
        if Jobs[J].NoMemory and (ThreadCount > 1) then
        begin
          { alone: the ones before it are written and freed }
          Short := True;
          Again(Jobs[J]);
          if Jobs[J].NoMemory then
          begin
            { and without the results of the next ones, done again later }
            for K := J + 1 to BatchCount - 1 do
            begin
              Jobs[K].Payload := nil;
              Jobs[K].NoMemory := True;
            end;
            StopWorkers(Pool);
            Again(Jobs[J]);
          end;
        end;
        if Jobs[J].NoMemory then
          NoBlockMemory;
        if Jobs[J].ErrorMsg <> '' then
          raise EOsrepError.Create(2, Jobs[J].ErrorMsg);
        SetLength(BlockHdr, OsrepBlockHeaderSize);
        PutU32LE(BlockHdr, 0, Jobs[J].LiteralSize);
        PutU32LE(BlockHdr, 4, Jobs[J].OrigSize);
        PutU32LE(BlockHdr, 8, Jobs[J].RecordsSize);
        PutU32LE(BlockHdr, 12, Jobs[J].BlockCrc);
        OutStream.WriteBuffer(BlockHdr[0], Length(BlockHdr));
        if Length(Jobs[J].Payload) > 0 then
          StreamWriteAll(OutStream, @Jobs[J].Payload[0],
            QWord(Length(Jobs[J].Payload)));
        Inc(Written, QWord(Length(BlockHdr)) + QWord(Length(Jobs[J].Payload)));

        PutU32LE(CrcBytes, 0, Jobs[J].BlockCrc);
        BlocksCrc := Crc32CUpdate(BlocksCrc, CrcBytes[0], 4);
        Inc(StatSize, QWord(Jobs[J].RecordsSize));
        if Opt.Progress <> nil then
          Inc(Opt.Progress^, QWord(Jobs[J].OrigSize));
        FreeAndNil(Jobs[J]);
      end;
      if Length(Pool) = 0 then
        ThreadCount := 1
      else if Short then
        ThreadCount := (ThreadCount + 1) div 2;
      OsrepStep(1, 1, BlockStartQ, InSize);
    end;
  finally
    WaitWorkers(Pool);
    for J := 0 to High(Jobs) do
      Jobs[J].Free;
    StopWorkers(Pool);
  end;

  if Length(Meta) > 0 then
  begin
    if QWord(Length(Meta)) > High(LongWord) then
      raise EOsrepError.Create(2, 'dup meta is too large');
    MetaOffset := Written;
    StreamWriteAll(OutStream, @Meta[0], QWord(Length(Meta)));
  end
  else
    MetaOffset := 0;

  SetLength(Ftr, OsrepFooterSize);
  PutU32LE(Ftr, 0, OsrepMagicFooter);
  PutU32LE(Ftr, 4, LongWord(BlockCountQ));
  PutU64LE(Ftr, 8, StatSize);
  PutU64LE(Ftr, 16, MetaOffset);
  PutU32LE(Ftr, 24, LongWord(Length(Meta)));
  PutU32LE(Ftr, 28, BlocksCrc);
  PutU32LE(Ftr, 32, Crc32C(Ftr, 0, 32));
  OutStream.WriteBuffer(Ftr[0], Length(Ftr));
end;

end.
