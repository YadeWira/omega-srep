unit osrep_near;
{ -m7: near matches.  The finder of -m6 gives exact repeats; here each one is
  extended along its own distance over the bytes that differ, and a region is
  kept when its patches (spec/format-v8.md) are estimated to cost less than
  writing the same bytes as literals.  Everything is integer arithmetic, so
  the archive is the same on every platform. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, osrep_format;

type
  TLrMatch = record
    Src, Dst, Len: QWord;
  end;
  TLrMatchArray = array of TLrMatch;

  { random reads of a seekable input: held whole when it is no larger than
    the cache, otherwise through a cache of 64 KiB pages }
  TInputCache = class
  private
    FStream: TStream;
    FSize: QWord;
    FWhole: PByte;
    FMem: TBytes;
    FSlotOf: array of LongInt;   { page -> slot + 1 }
    FPageOf: array of Int64;     { slot -> page, -1 = free }
    FUsed: array of Boolean;
    FHand, FLast: LongInt;
    function Load(Page: Int64): LongInt;
  public
    constructor Create(AStream: TStream; ASize, ACache: QWord);
    { the byte at Pos, and how many follow it in the same piece of memory;
      valid until two more pages are asked for }
    function Fwd(Pos: QWord; out Avail: SizeInt): PByte;
    { the byte at Pos - 1, and how many end there }
    function Back(Pos: QWord; out Avail: SizeInt): PByte;
    procedure Read(Pos: QWord; Dst: PByte; Count: SizeInt);
    property Size: QWord read FSize;
  end;

{ turns the matches of the finder (Seeds, in destination order) into those of
  -m7, also in destination order.  Every length is a multiple of Align. }
procedure NearMatches(Input: TInputCache; var Seeds: TLrMatchArray;
  MinLen, Align: LongWord);

const
  NearDefaultMinMatch = 128;
  NearCacheSize = 64 shl 20;

implementation

const
  PageBits = 16;
  PageBytes = 1 shl PageBits;

  { extension: a different byte costs as much as Penalty equal ones win, and
    it stops Drop under the best score }
  Penalty = 3;
  Drop = 64;
  { a side is extended this far, and SideCapLow once all of them together
    have read ExtendBudget times the input (many repeats at different
    distances over the same data would take quadratic time) }
  SideCap = 16 shl 20;
  SideCapLow = 64 shl 10;
  ExtendBudget = 32;
  { equal bytes that a near region needs, and the exact runs that are kept
    from a region that is not worth its patches }
  MinEqual = 256;
  MinExactRun = 512;
  { patches must cost this percent of the literals, or less }
  GatePercent = 80;
  GateChunk = 1 shl 20;

constructor TInputCache.Create(AStream: TStream; ASize, ACache: QWord);
var
  I: SizeInt;
  Slots: QWord;
begin
  inherited Create;
  FStream := AStream;
  FSize := ASize;
  FLast := -1;
  { tests force a tiny cache to run its replacement on small inputs }
  if GetEnvironmentVariable('OSREP_NEAR_CACHE') <> '' then
    ACache := StrToQWordDef(GetEnvironmentVariable('OSREP_NEAR_CACHE'), ACache);
  if AStream is TCustomMemoryStream then
    FWhole := PByte(TCustomMemoryStream(AStream).Memory)
  else if ASize <= ACache then
  begin
    SetLength(FMem, MemLen(ASize) + 1);
    AStream.Position := 0;
    StreamReadAll(AStream, @FMem[0], ASize);
    FWhole := @FMem[0];
  end
  else
  begin
    Slots := ACache shr PageBits;
    if Slots < 4 then
      Slots := 4;
    SetLength(FMem, MemLen(Slots shl PageBits));
    SetLength(FPageOf, Slots);
    SetLength(FUsed, Slots);
    for I := 0 to High(FPageOf) do
      FPageOf[I] := -1;
    SetLength(FSlotOf, MemLen(ASize shr PageBits + 1));
  end;
end;

function TInputCache.Load(Page: Int64): LongInt;
var
  N: QWord;
begin
  Result := FSlotOf[Page] - 1;
  if Result < 0 then
  begin
    { second chance, and never the page given last }
    while FUsed[FHand] or (FHand = FLast) do
    begin
      FUsed[FHand] := False;
      Inc(FHand);
      if FHand = Length(FUsed) then
        FHand := 0;
    end;
    Result := FHand;
    if FPageOf[Result] >= 0 then
      FSlotOf[FPageOf[Result]] := 0;
    FPageOf[Result] := -1;
    N := FSize - QWord(Page) shl PageBits;
    if N > PageBytes then
      N := PageBytes;
    FStream.Position := Page shl PageBits;
    FStream.ReadBuffer(FMem[SizeInt(Result) shl PageBits], SizeInt(N));
    FPageOf[Result] := Page;
    FSlotOf[Page] := Result + 1;
  end;
  FUsed[Result] := True;
  FLast := Result;
end;

function TInputCache.Fwd(Pos: QWord; out Avail: SizeInt): PByte;
var
  Off: SizeInt;
begin
  if FWhole <> nil then
  begin
    Avail := SizeInt(FSize - Pos);
    Exit(FWhole + Pos);
  end;
  Off := SizeInt(Pos and (PageBytes - 1));
  Result := @FMem[SizeInt(Load(Int64(Pos shr PageBits))) shl PageBits + Off];
  Avail := PageBytes - Off;
  if QWord(Avail) > FSize - Pos then
    Avail := SizeInt(FSize - Pos);
end;

function TInputCache.Back(Pos: QWord; out Avail: SizeInt): PByte;
var
  Off: SizeInt;
begin
  Dec(Pos);
  if FWhole <> nil then
  begin
    Avail := SizeInt(Pos + 1);
    Exit(FWhole + Pos);
  end;
  Off := SizeInt(Pos and (PageBytes - 1));
  Result := @FMem[SizeInt(Load(Int64(Pos shr PageBits))) shl PageBits + Off];
  Avail := Off + 1;
end;

procedure TInputCache.Read(Pos: QWord; Dst: PByte; Count: SizeInt);
var
  P: PByte;
  N: SizeInt;
begin
  while Count > 0 do
  begin
    P := Fwd(Pos, N);
    if N > Count then
      N := Count;
    Move(P^, Dst^, N);
    Inc(Dst, N);
    Inc(Pos, N);
    Dec(Count, N);
  end;
end;

{ -- the cost estimate: a greedy LZ with one probe, plus order-0 literals,
     in 1/256 of a bit.  It only has to rank two ways of writing a region. }

type
  TEstimator = class
  private
    FHash: array[0..65535] of LongWord;
    FBase: LongWord;
    FBuf: TBytes;
  public
    { bytes to write X (N bytes) for a backend that has seen Src }
    function Cost(X: PByte; N: SizeInt; Src: PByte; SrcN: SizeInt): Int64;
  end;

function Log256(X: LongWord): LongWord; inline;
var
  E: LongWord;
begin
  E := BsrDWord(X);
  Result := E shl 8 + LongWord((QWord(X) shl 8) shr E) - 256;
end;

{$push}{$Q-}{$R-}
{ the product is cut to 32 bits before the shift: FPC computes it in 64 }
function Hash4(P: PByte): LongWord; inline;
begin
  Result := LongWord(QWord(LEtoN(unaligned(PLongWord(P)^))) *
    QWord(2654435761)) shr 16;
end;

function TEstimator.Cost(X: PByte; N: SizeInt; Src: PByte;
  SrcN: SizeInt): Int64;
var
  B: PByte;
  Cnt: array[0..255] of LongWord;
  I, E, L, O, Rep, K, H: SizeInt;
  Bits: Int64;
  Lits, T, W: LongWord;
begin
  if N = 0 then
    Exit(0);
  E := SrcN + N;
  if Length(FBuf) < E + 8 then
    SetLength(FBuf, E + E div 4 + 8);
  B := @FBuf[0];
  if SrcN > 0 then
    Move(Src^, B^, SrcN);
  Move(X^, B[SrcN], N);
  { entries of earlier calls are under FBase }
  if FBase > LongWord($70000000) then
  begin
    FillChar(FHash, SizeOf(FHash), 0);
    FBase := 0;
  end;
  I := 0;
  while (I < SrcN) and (I + 4 <= E) do
  begin
    FHash[Hash4(B + I)] := FBase + LongWord(I) + 1;
    Inc(I);
  end;
  FillChar(Cnt, SizeOf(Cnt), 0);
  Lits := 0;
  Bits := 0;
  Rep := 0;
  I := SrcN;
  while I < E do
  begin
    O := 0;
    if I + 4 <= E then
    begin
      W := unaligned(PLongWord(B + I)^);
      H := Hash4(B + I);
      if (Rep > 0) and (W = unaligned(PLongWord(B + I - Rep)^)) then
        O := Rep
      else if FHash[H] > FBase then
      begin
        K := SizeInt(FHash[H] - FBase) - 1;
        if W = unaligned(PLongWord(B + K)^) then
          O := I - K;
      end;
      FHash[H] := FBase + LongWord(I) + 1;
    end;
    if O > 0 then
    begin
      L := 4;
      while (I + L < E) and (B[I + L] = B[I + L - O]) do
        Inc(L);
      if O = Rep then
        Inc(Bits, 3 * 256)
      else
        Inc(Bits, Log256(O) + 3 * 256);
      if L > 16 then
        Inc(Bits, Log256(L) + 2 * 256)
      else
        Inc(Bits, 4 * 256);
      Rep := O;
      K := 1;
      while (K < L) and (I + K + 4 <= E) do
      begin
        FHash[Hash4(B + I + K)] := FBase + LongWord(I + K) + 1;
        Inc(K);
      end;
      Inc(I, L);
    end
    else
    begin
      Inc(Cnt[B[I]]);
      Inc(Lits);
      Inc(I);
    end;
  end;
  Inc(FBase, LongWord(E) + 1);
  if Lits > 0 then
  begin
    T := Log256(Lits);
    for K := 0 to 255 do
      if Cnt[K] > 0 then
        Inc(Bits, Int64(Cnt[K]) * Int64(T - Log256(Cnt[K])) + 3 * 256);
  end;
  Result := Bits div 2048 + 3;
  if Result > N then
    Result := N;
end;
{$pop}

{ -- regions }

type
  TRegion = record
    S, E, Dist: QWord;
    Score: Int64;
  end;
  TRegionArray = array of TRegion;

  { where the last region of each distance ends }
  TDistMap = class
  private
    FKey, FVal: array of QWord;
    FMask: SizeUInt;
  public
    constructor Create(Count: SizeInt);
    { the slot of Dist; its key is 0 when it is new }
    function Slot(Dist: QWord): SizeUInt;
  end;

constructor TDistMap.Create(Count: SizeInt);
var
  N: SizeUInt;
begin
  inherited Create;
  N := 16;
  while N < SizeUInt(Count) * 2 do
    N := N * 2;
  SetLength(FKey, N);
  SetLength(FVal, N);
  FMask := N - 1;
end;

{$push}{$Q-}{$R-}
function TDistMap.Slot(Dist: QWord): SizeUInt;
begin
  Result := SizeUInt((Dist * QWord($9E3779B97F4A7C15)) shr 24) and FMask;
  while (FKey[Result] <> 0) and (FKey[Result] <> Dist) do
    Result := (Result + 1) and FMask;
end;
{$pop}

{ from P up to Limit; returns the end of the best extension and its score }
function ExtendFwd(Input: TInputCache; P, Dist, Limit: QWord;
  out Best: Int64; var Work: QWord): QWord;
var
  A, B: PByte;
  NA, NB, I: SizeInt;
  Score: Int64;
begin
  Result := P;
  Score := 0;
  Best := 0;
  while P < Limit do
  begin
    A := Input.Fwd(P, NA);
    B := Input.Fwd(P - Dist, NB);
    if NB < NA then
      NA := NB;
    if QWord(NA) > Limit - P then
      NA := SizeInt(Limit - P);
    I := 0;
    while I < NA do
    begin
      if (I + 8 <= NA) and
         (unaligned(PQWord(A + I)^) = unaligned(PQWord(B + I)^)) then
      begin
        Inc(I, 8);
        Inc(Score, 8);
      end
      else if A[I] = B[I] then
      begin
        Inc(I);
        Inc(Score);
      end
      else
      begin
        Inc(I);
        Dec(Score, Penalty);
        if Score < Best - Drop then
        begin
          Inc(Work, I);
          Exit;
        end;
      end;
      if Score > Best then
      begin
        Best := Score;
        Result := P + QWord(I);
      end;
    end;
    Inc(P, NA);
    Inc(Work, NA);
  end;
end;

{ the same backwards: from P - 1 down to Limit }
function ExtendBack(Input: TInputCache; P, Dist, Limit: QWord;
  out Best: Int64; var Work: QWord): QWord;
var
  A, B: PByte;
  NA, NB, I: SizeInt;
  Score: Int64;
begin
  Result := P;
  Score := 0;
  Best := 0;
  while P > Limit do
  begin
    A := Input.Back(P, NA);
    B := Input.Back(P - Dist, NB);
    if NB < NA then
      NA := NB;
    if QWord(NA) > P - Limit then
      NA := SizeInt(P - Limit);
    I := 0;
    while I < NA do
    begin
      if (I + 8 <= NA) and
         (unaligned(PQWord(A - I - 7)^) = unaligned(PQWord(B - I - 7)^)) then
      begin
        Inc(I, 8);
        Inc(Score, 8);
      end
      else if A[-I] = B[-I] then
      begin
        Inc(I);
        Inc(Score);
      end
      else
      begin
        Inc(I);
        Dec(Score, Penalty);
        if Score < Best - Drop then
        begin
          Inc(Work, I);
          Exit;
        end;
      end;
      if Score > Best then
      begin
        Best := Score;
        Result := P - QWord(I);
      end;
    end;
    Dec(P, NA);
    Inc(Work, NA);
  end;
end;

{ by start, then by position in the array (a merge sort is stable, and fast
  on what is almost sorted) }
procedure SortRegions(var R: TRegionArray);
var
  T: TRegionArray;

  procedure Sort(Lo, Hi: SizeInt);   { [Lo, Hi) }
  var
    M, I, J, K: SizeInt;
  begin
    if Hi - Lo < 2 then
      Exit;
    M := Lo + (Hi - Lo) div 2;
    Sort(Lo, M);
    Sort(M, Hi);
    if R[M - 1].S <= R[M].S then
      Exit;
    for I := Lo to M - 1 do
      T[I - Lo] := R[I];
    I := 0;
    J := M;
    K := Lo;
    while I < M - Lo do
    begin
      if (J < Hi) and (R[J].S < T[I].S) then
      begin
        R[K] := R[J];
        Inc(J);
      end
      else
      begin
        R[K] := T[I];
        Inc(I);
      end;
      Inc(K);
    end;
  end;

begin
  T := nil;
  SetLength(T, Length(R) div 2 + 1);
  Sort(0, Length(R));
end;

type
  TBuf = record
    Data: TBytes;
    Len: SizeInt;
  end;

procedure Put(var B: TBuf; V: Byte); inline;
begin
  if B.Len = Length(B.Data) then
    SetLength(B.Data, B.Len * 2 + 4096);
  B.Data[B.Len] := V;
  Inc(B.Len);
end;

procedure PutVarint(var B: TBuf; V: QWord);
begin
  while V >= 128 do
  begin
    Put(B, Byte(V and 127) or 128);
    V := V shr 7;
  end;
  Put(B, Byte(V));
end;

function VarintSize(V: QWord): Int64;
begin
  Result := 1;
  while V >= 128 do
  begin
    V := V shr 7;
    Inc(Result);
  end;
end;

type
  { takes the regions left after the overlaps are solved, in order }
  TChooser = class
  private
    FInput: TInputCache;
    FEst: TEstimator;
    FAlign, FMinRun: QWord;
    FA, FB: TBytes;
    FSkip, FVal, FLit: TBuf;
    FOut: TLrMatchArray;
    FCount: SizeInt;
    procedure Emit(Start, Len, Dist: QWord);
    procedure Region(S, E, Dist: QWord);
  end;

procedure TChooser.Emit(Start, Len, Dist: QWord);
begin
  Len := Len - Len mod FAlign;
  if Len = 0 then
    Exit;
  if FCount = Length(FOut) then
    SetLength(FOut, 2 * FCount + 1024);
  FOut[FCount].Dst := Start;
  FOut[FCount].Src := Start - Dist;
  FOut[FCount].Len := Len;
  Inc(FCount);
end;

{$push}{$Q-}{$R-}
procedure TChooser.Region(S, E, Dist: QWord);
var
  P, RunStart, Equal, Skip, Tab, A, B: QWord;
  N, I, J, W, RunFrom, First: SizeInt;
  Near, Alt: Int64;
  Any, InRun: Boolean;
  PA, PB: PByte;

  { an exact run ends at P + At: without patches it would be a match if it
    has FMinRun bytes, and literals if not }
  procedure EndRun(At: SizeInt);
  var
    L: QWord;
    K: SizeInt;
  begin
    if not InRun then
      Exit;
    InRun := False;
    L := P + QWord(At) - RunStart;
    if L >= FMinRun then
    begin
      Inc(Tab, 1 + VarintSize(L) + VarintSize(Dist));
      Emit(RunStart, L, Dist);
    end
    else
      for K := RunFrom to At - 1 do
        Put(FLit, PA[K]);
    RunFrom := At;
  end;

begin
  PA := @FA[0];
  PB := @FB[0];
  { it starts and ends with an equal byte }
  while S < E do
  begin
    if FInput.Fwd(S, N)^ = FInput.Fwd(S - Dist, N)^ then
      Break;
    Inc(S);
  end;
  while S < E do
  begin
    if FInput.Back(E, N)^ = FInput.Back(E - Dist, N)^ then
      Break;
    Dec(E);
  end;
  if E - S < FAlign then
    Exit;

  { the exact runs go to the output now, and out again if the patches win }
  First := FCount;
  Near := 0;
  Alt := 0;
  Tab := 0;
  Equal := 0;
  Skip := 0;
  Any := False;
  InRun := False;
  RunStart := S;
  P := S;
  while P < E do
  begin
    N := GateChunk;
    if QWord(N) > E - P then
      N := SizeInt(E - P);
    FInput.Read(P, PA, N);
    FInput.Read(P - Dist, PB, N);
    FSkip.Len := 0;
    FVal.Len := 0;
    FLit.Len := 0;
    { a run that comes from the chunk before counts from here on }
    RunFrom := 0;
    I := 0;
    while I < N do
    begin
      if PA[I] = PB[I] then
      begin
        if not InRun then
        begin
          InRun := True;
          RunStart := P + QWord(I);
          RunFrom := I;
        end;
        J := I;
        while (I + 8 <= N) and
              (unaligned(PQWord(PA + I)^) = unaligned(PQWord(PB + I)^)) do
          Inc(I, 8);
        while (I < N) and (PA[I] = PB[I]) do
          Inc(I);
        Inc(Equal, I - J);
        Inc(Skip, I - J);
        Continue;
      end;
      EndRun(I);
      Any := True;
      W := 4;
      if N - I < W then
        W := N - I;
      if Dist < QWord(W) then
        W := SizeInt(Dist);
      A := 0;
      B := 0;
      for J := W - 1 downto 0 do
      begin
        A := A shl 8 + PA[I + J];
        B := B shl 8 + PB[I + J];
      end;
      A := A - B;
      PutVarint(FSkip, Skip);
      Skip := 0;
      for J := 0 to W - 1 do
        Put(FVal, Byte(A shr (8 * J)));
      { byte by byte for the literals: equal bytes in the patch may be the
        start of a run }
      for J := 0 to W - 1 do
        if PA[I + J] = PB[I + J] then
        begin
          Inc(Equal);
          if not InRun then
          begin
            InRun := True;
            RunStart := P + QWord(I + J);
            RunFrom := I + J;
          end;
        end
        else
        begin
          EndRun(I + J);
          Put(FLit, PA[I + J]);
        end;
      Inc(I, W);
    end;
    if P + QWord(N) = E then
      EndRun(N)
    else if InRun and (P + QWord(N) - RunStart < FMinRun) then
      { short so far: literals, and what follows starts a new run }
      EndRun(N);
    if FSkip.Len > 0 then
      Inc(Near, FEst.Cost(@FSkip.Data[0], FSkip.Len, nil, 0) +
        FEst.Cost(@FVal.Data[0], FVal.Len, nil, 0));
    if FLit.Len > 0 then
      Inc(Alt, FEst.Cost(@FLit.Data[0], FLit.Len, PB, N));
    Inc(P, N);
  end;
  if not Any then
  begin
    FCount := First;
    if Equal >= MinEqual then
      Emit(S, E - S, Dist);
    Exit;
  end;
  Inc(Alt, Int64(Tab) * 2 div 3);
  if (Equal >= MinEqual) and ((Near + 5) * 100 <= Alt * GatePercent) then
  begin
    FCount := First;
    Emit(S, E - S, Dist);
  end;
end;
{$pop}

procedure NearMatches(Input: TInputCache; var Seeds: TLrMatchArray;
  MinLen, Align: LongWord);
var
  R: TRegionArray;
  Heap: array of SizeInt;
  HeapN, Count, I, Top: SizeInt;
  Last: TDistMap;
  Slot: SizeUInt;
  Dist, Lo, Hi, E, Cur, Stop, Work, Cap, OpenS, OpenE: QWord;
  OpenR: SizeInt;
  SF, SB: Int64;
  Ch: TChooser;

  { the better region: more score, then the first }
  function Better(X, Y: SizeInt): Boolean; inline;
  begin
    Result := (R[X].Score > R[Y].Score) or
      ((R[X].Score = R[Y].Score) and (X < Y));
  end;

  procedure Push(X: SizeInt);
  var
    P: SizeInt;
  begin
    if HeapN = Length(Heap) then
      SetLength(Heap, 2 * HeapN + 256);
    P := HeapN;
    Inc(HeapN);
    while (P > 0) and Better(X, Heap[(P - 1) div 2]) do
    begin
      Heap[P] := Heap[(P - 1) div 2];
      P := (P - 1) div 2;
    end;
    Heap[P] := X;
  end;

  procedure Pop;
  var
    P, C, X: SizeInt;
  begin
    Dec(HeapN);
    if HeapN = 0 then
      Exit;
    X := Heap[HeapN];
    P := 0;
    while True do
    begin
      C := 2 * P + 1;
      if C >= HeapN then
        Break;
      if (C + 1 < HeapN) and Better(Heap[C + 1], Heap[C]) then
        Inc(C);
      if not Better(Heap[C], X) then
        Break;
      Heap[P] := Heap[C];
      P := C;
    end;
    Heap[P] := X;
  end;

  procedure CloseRegion;
  begin
    if OpenR >= 0 then
      Ch.Region(OpenS, OpenE, R[OpenR].Dist);
    OpenR := -1;
  end;

begin
  if Length(Seeds) = 0 then
    Exit;
  { 1. each seed, extended both ways; a seed inside the last region of its
    distance adds nothing }
  R := nil;
  Count := 0;
  Work := 0;
  Last := TDistMap.Create(Length(Seeds));
  try
    for I := 0 to High(Seeds) do
    begin
      Dist := Seeds[I].Dst - Seeds[I].Src;
      E := Seeds[I].Dst + Seeds[I].Len;
      Slot := Last.Slot(Dist);
      Lo := Dist;                     { the source is not before the data }
      if Last.FKey[Slot] <> 0 then
      begin
        if Last.FVal[Slot] >= E then
          Continue;
        if Last.FVal[Slot] > Lo then
          Lo := Last.FVal[Slot];
      end;
      Cap := SideCap;
      if Work div ExtendBudget > Input.Size then
        Cap := SideCapLow;
      Hi := Input.Size;
      if Hi - E > Cap then
        Hi := E + Cap;
      if Seeds[I].Dst > Lo + Cap then
        Lo := Seeds[I].Dst - Cap;
      if Count = Length(R) then
        SetLength(R, 2 * Count + 1024);
      R[Count].E := ExtendFwd(Input, E, Dist, Hi, SF, Work);
      R[Count].S := Seeds[I].Dst;
      SB := 0;
      if Lo < Seeds[I].Dst then
        R[Count].S := ExtendBack(Input, Seeds[I].Dst, Dist, Lo, SB, Work);
      R[Count].Dist := Dist;
      R[Count].Score := Int64(Seeds[I].Len) + SF + SB;
      Last.FKey[Slot] := Dist;
      Last.FVal[Slot] := R[Count].E;
      Inc(Count);
    end;
  finally
    Last.Free;
  end;
  Seeds := nil;
  SetLength(R, Count);
  SortRegions(R);

  { 2. where regions overlap, the one with the best score has the bytes }
  Heap := nil;
  HeapN := 0;
  Ch := TChooser.Create;
  try
    Ch.FInput := Input;
    Ch.FEst := TEstimator.Create;
    Ch.FAlign := Align;
    if Align = 0 then
      Ch.FAlign := 1;
    Ch.FMinRun := MinExactRun;
    if MinLen > MinExactRun then
      Ch.FMinRun := MinLen;
    SetLength(Ch.FA, GateChunk);
    SetLength(Ch.FB, GateChunk);
    OpenR := -1;
    OpenS := 0;
    OpenE := 0;
    Cur := 0;
    I := 0;
    while (I < Count) or (HeapN > 0) do
    begin
      if (HeapN = 0) and (R[I].S > Cur) then
        Cur := R[I].S;
      while (I < Count) and (R[I].S <= Cur) do
      begin
        Push(I);
        Inc(I);
      end;
      while (HeapN > 0) and (R[Heap[0]].E <= Cur) do
        Pop;
      if HeapN = 0 then
        Continue;
      Top := Heap[0];
      Stop := R[Top].E;
      if (I < Count) and (R[I].S < Stop) then
        Stop := R[I].S;
      if (Top <> OpenR) or (OpenE <> Cur) then
      begin
        CloseRegion;
        OpenR := Top;
        OpenS := Cur;
      end;
      OpenE := Stop;
      Cur := Stop;
    end;
    CloseRegion;
    SetLength(Ch.FOut, Ch.FCount);
    Seeds := Ch.FOut;
  finally
    Ch.FEst.Free;
    Ch.Free;
  end;
end;

end.
