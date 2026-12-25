unit osrep_near;
{ -m7: near matches.  The finder of -m6 gives exact repeats; here each one is
  extended along its own distance over the bytes that differ, and a region is
  kept when its patches (spec/format-v8.md) are estimated to cost less than
  writing the same bytes as literals.  Everything is integer arithmetic, so
  the archive is the same on every platform. }

{$mode objfpc}{$H+}

interface

uses
  {$ifdef unix}BaseUnix,{$endif} SysUtils, Classes, osrep_format;

type
  TLrMatch = record
    Src, Dst, Len: QWord;
  end;
  TLrMatchArray = array of TLrMatch;

  { random reads of a seekable input: held whole when it is no larger than
    the cache, otherwise through a cache of 64 KiB pages.  One of them
    belongs to one thread; those made with CreateShared read the same
    stream. }
  TInputCache = class
  private
    FLock: PRTLCriticalSection;  { nil: nobody else reads the stream }
    FStream: TStream;
    FSize: QWord;
    FWhole: PByte;
    FMem: TBytes;
    FSlotOf: array of LongInt;   { page -> slot + 1 }
    FPageOf: array of Int64;     { slot -> page, -1 = free }
    FUsed: array of Boolean;
    FHand, FLast: LongInt;
    function Load(Page: Int64): LongInt;
    procedure MakePages(ACache: QWord);
    procedure ReadPage(Page: Int64; Dst: PByte; N: SizeInt);
  public
    constructor Create(AStream: TStream; ASize, ACache: QWord);
    { another one over the input of Other, for another thread.  Until it is
      freed, Other has to take ALock for its reads too }
    constructor CreateShared(Other: TInputCache; ACache: QWord;
      ALock: PRTLCriticalSection);
    { the byte at Pos, and how many follow it in the same piece of memory;
      valid until two more pages are asked for }
    function Fwd(Pos: QWord; out Avail: SizeInt): PByte;
    { the byte at Pos - 1, and how many end there }
    function Back(Pos: QWord; out Avail: SizeInt): PByte;
    procedure Read(Pos: QWord; Dst: PByte; Count: SizeInt);
    property Size: QWord read FSize;
  end;

{ turns the matches of the finder (Seeds, in destination order) into those of
  -m7, also in destination order.  Every length is a multiple of Align.  The
  result is the same for any number of threads.  Progress goes to the hooks
  as pass Pass of Passes.  MaxPatch is the size of the largest patch area of
  a block of BSize bytes, without padding. }
procedure NearMatches(Input: TInputCache; var Seeds: TLrMatchArray;
  MinLen, Align: LongWord; Threads: LongInt; Pass, Passes: LongWord;
  BSize: QWord; out MaxPatch: QWord);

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
  { a side is extended this far.  Once all of them together have read
    ExtendBudget times the input, the limit goes down in steps, to nothing
    at twice that (SideLimit): many repeats at different distances over the
    same data would take minutes for a few megabytes }
  SideCap = 16 shl 20;
  ExtendBudget = 32;
  { an exact repeat this long keeps its bytes when a region at another
    distance, longer but with differences, covers them too }
  ExactSeed = 4096;
  ExactScore = Int64(1) shl 60;
  { equal bytes that a near region needs, and the exact runs that are kept
    from a region that is not worth its patches }
  MinEqual = 256;
  MinExactRun = 512;
  { patches must cost this percent of the literals, or less }
  GatePercent = 80;
  GateChunk = 1 shl 20;
  { a source further back than this is out of reach for the backend (the
    dictionary of xz -9): the literals are then priced without it, and every
    exact repeat that the finder accepts is worth keeping }
  FarWindow = 64 shl 20;
  { threads: page cache of each one besides the first }
  WorkerCache = 16 shl 20;
  { seeds and regions that a thread takes at a time, and the seeds that are
    extended before their results are looked at, per thread }
  SeedChunk = 256;
  SeedBatch = 8 * SeedChunk;
  RegionChunk = 8;

constructor TInputCache.Create(AStream: TStream; ASize, ACache: QWord);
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
    MakePages(ACache);
end;

constructor TInputCache.CreateShared(Other: TInputCache; ACache: QWord;
  ALock: PRTLCriticalSection);
begin
  inherited Create;
  FStream := Other.FStream;
  FSize := Other.FSize;
  FLast := -1;
  FLock := ALock;
  FWhole := Other.FWhole;
  if FWhole = nil then
  begin
    if ACache > QWord(Length(Other.FMem)) then
      ACache := QWord(Length(Other.FMem));
    MakePages(ACache);
  end;
end;

procedure TInputCache.MakePages(ACache: QWord);
var
  I: SizeInt;
  Slots: QWord;
begin
  Slots := ACache shr PageBits;
  if Slots < 4 then
    Slots := 4;
  SetLength(FMem, MemLen(Slots shl PageBits));
  SetLength(FPageOf, Slots);
  SetLength(FUsed, Slots);
  for I := 0 to High(FPageOf) do
    FPageOf[I] := -1;
  SetLength(FSlotOf, MemLen(FSize shr PageBits + 1));
end;

procedure TInputCache.ReadPage(Page: Int64; Dst: PByte; N: SizeInt);
{$if defined(unix) and defined(CPU64)}
var
  Got: TSsize;
  At: TOff;
{$endif}
begin
{$if defined(unix) and defined(CPU64)}
  { a file: pread has no shared position, so it needs no lock }
  if FStream is THandleStream then
  begin
    At := TOff(Page shl PageBits);
    while N > 0 do
    begin
      Got := fpPRead(THandleStream(FStream).Handle, PChar(Dst), TSize(N), At);
      if Got <= 0 then
        raise EReadError.Create('cannot read the input again');
      Inc(Dst, Got);
      Inc(At, Got);
      Dec(N, Got);
    end;
    Exit;
  end;
{$endif}
  if FLock <> nil then
    EnterCriticalSection(FLock^);
  try
    FStream.Position := Page shl PageBits;
    FStream.ReadBuffer(Dst^, LongInt(N));
  finally
    if FLock <> nil then
      LeaveCriticalSection(FLock^);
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
    ReadPage(Page, @FMem[SizeInt(Result) shl PageBits], SizeInt(N));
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
    { a slot for each position of a chunk: with fewer, the first ones are lost
      before the literals look for them }
    FHash: array[0..1 shl 20 - 1] of LongWord;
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
    QWord(2654435761)) shr 12;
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
    FAlign, FMinLen, FMinRun: QWord;
    FA, FB, FPend: TBytes;
    FSkip, FVal, FLit: TBuf;
    FOut: TLrMatchArray;
    FCount: SizeInt;
    procedure Emit(Start, Len, Dist: QWord);
    procedure Region(S, E, Dist: QWord);
  public
    constructor Create(AInput: TInputCache; MinLen, Align: LongWord);
    destructor Destroy; override;
  end;

constructor TChooser.Create(AInput: TInputCache; MinLen, Align: LongWord);
begin
  inherited Create;
  FInput := AInput;
  FEst := TEstimator.Create;
  FAlign := Align;
  if Align = 0 then
    FAlign := 1;
  FMinLen := MinLen;
  FMinRun := MinExactRun;
  if MinLen > MinExactRun then
    FMinRun := MinLen;
  SetLength(FA, GateChunk);
  SetLength(FB, GateChunk);
end;

destructor TChooser.Destroy;
begin
  FEst.Free;
  inherited Destroy;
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
  P, RunStart, Equal, Skip, Tab, A, B, MinRun, MinEq: QWord;
  N, I, J, W, RunFrom, First: SizeInt;
  Near, Alt: Int64;
  Any, InRun, Far: Boolean;
  PA, PB: PByte;

  { the exact bytes [At, Stop) of earlier chunks, as literals after all }
  procedure PriceEarlier(At, Stop: QWord);
  var
    K: SizeInt;
  begin
    if Length(FPend) = 0 then
      SetLength(FPend, GateChunk);
    while At < Stop do
    begin
      K := GateChunk;
      if QWord(K) > Stop - At then
        K := SizeInt(Stop - At);
      FInput.Read(At, @FPend[0], K);
      if Far then
        Inc(Alt, FEst.Cost(@FPend[0], K, nil, 0))
      else
        Inc(Alt, FEst.Cost(@FPend[0], K, @FPend[0], K));
      Inc(At, QWord(K));
    end;
  end;

  { an exact run ends at P + At: without patches it would be a match if it
    has MinRun bytes, and literals if not }
  procedure EndRun(At: SizeInt);
  var
    L: QWord;
  begin
    if not InRun then
      Exit;
    InRun := False;
    L := P + QWord(At) - RunStart;
    if L >= MinRun then
    begin
      Inc(Tab, 1 + VarintSize(L) + VarintSize(Dist));
      Emit(RunStart, L, Dist);
    end
    else
    begin
      if RunStart < P then
        PriceEarlier(RunStart, P);
      if At > RunFrom then
      begin
        if FLit.Len + At - RunFrom > Length(FLit.Data) then
          SetLength(FLit.Data, 2 * FLit.Len + At - RunFrom + 4096);
        Move(PA[RunFrom], FLit.Data[FLit.Len], At - RunFrom);
        Inc(FLit.Len, At - RunFrom);
      end;
    end;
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
  Far := Dist > FarWindow;
  MinRun := FMinRun;
  MinEq := MinEqual;
  if Far then
  begin
    MinRun := FMinLen;
    if MinEq > FMinLen then
      MinEq := FMinLen;
  end;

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
    { a run that reaches the end of the chunk goes on in the next one }
    if P + QWord(N) = E then
      EndRun(N);
    if FSkip.Len > 0 then
      Inc(Near, FEst.Cost(@FSkip.Data[0], FSkip.Len, nil, 0) +
        FEst.Cost(@FVal.Data[0], FVal.Len, nil, 0));
    if FLit.Len > 0 then
      if Far then
        Inc(Alt, FEst.Cost(@FLit.Data[0], FLit.Len, nil, 0))
      else
        Inc(Alt, FEst.Cost(@FLit.Data[0], FLit.Len, PB, N));
    Inc(P, N);
  end;
  if not Any then
  begin
    FCount := First;
    if Equal >= MinEq then
      Emit(S, E - S, Dist);
    Exit;
  end;
  Inc(Alt, Int64(Tab) * 2 div 3);
  if (Equal >= MinEq) and ((Near + 5) * 100 <= Alt * GatePercent) then
  begin
    FCount := First;
    Emit(S, E - S, Dist);
  end;
end;
{$pop}

{ -- threads: the calling one and Count - 1 more go through the same jobs }

type
  { one seed extended before it is known where the last region of its
    distance ends: Lo is what was assumed for that }
  TExtended = record
    Lo, S, E, WorkF, WorkB: QWord;
    SF, SB: Int64;
    Skipped: Boolean;
  end;

  TItem = record
    S, E, Dist: QWord;
  end;

  { the matches of a chunk of regions: Count of them from First on in the
    list of the thread that made them }
  TItemResult = record
    Owner: LongInt;
    First, Count: SizeInt;
  end;

  TNearJobs = class;
  TJobKind = (jkSeeds, jkRegions, jkBlocks);

  TNearWorker = class
    Jobs: TNearJobs;
    Index: LongInt;
    Input: TInputCache;
    Chooser: TChooser;
    ErrorMsg: string;
    NoMemory: Boolean;
    MaxPatch: QWord;
    Go, Done: PRTLEvent;
    Thread: TThreadID;
    procedure Work;
    destructor Destroy; override;
  end;

  TNearJobs = class
    Lock: TRTLCriticalSection;
    HasLock, Quit: Boolean;
    Workers: array of TNearWorker;
    { the present run: chunks 0 .. Chunks - 1, of seeds or of regions, or
      blocks }
    Next, Chunks, Failed: LongInt;
    Kind: TJobKind;
    BSize: QWord;
    { seeds From .. From + Batch - 1 }
    Seeds: TLrMatchArray;
    From, Batch: SizeInt;
    Ext: array of TExtended;
    { the MiB that the threads have compared ahead in this batch, and how many
      they may: what they do ahead can be thrown away.  Over it the rest of
      the batch is Skipped, that is, left for later }
    Ahead, AheadMax: LongInt;
    { by seed of the batch: where the last region of its distance ends
      (0: there is none), and the seed of its chunk before it at the same
      distance, or -1 }
    LastEnd: array of QWord;
    Prev: array of LongInt;
    Items: array of TItem;
    ItemCount: SizeInt;
    Results: array of TItemResult;
    { progress: the regions' bytes come from the thread that started it }
    Pass, Passes: LongWord;
    constructor Create(AInput: TInputCache; MinLen, Align: LongWord;
      Threads: LongInt);
    destructor Destroy; override;
    procedure Run(AChunks: SizeInt; AKind: TJobKind);
    { the bytes of the patch area of a block; Seeds has the final matches }
    function PatchBytes(Input: TInputCache; Block: QWord): QWord;
    procedure ExtendChunk(Input: TInputCache; C: LongInt);
    procedure RegionChunkOf(W: TNearWorker; C: LongInt);
  end;

destructor TNearWorker.Destroy;
begin
  Chooser.Free;
  if Index > 0 then
    Input.Free;
  inherited Destroy;
end;

procedure TNearWorker.Work;
var
  C: LongInt;
  B: QWord;
begin
  try
    while Jobs.Failed = 0 do
    begin
      C := InterlockedIncrement(Jobs.Next) - 1;
      if C >= Jobs.Chunks then
        Break;
      if Jobs.Kind = jkBlocks then
      begin
        B := Jobs.PatchBytes(Input, QWord(C));
        if B > MaxPatch then
          MaxPatch := B;
      end
      else if Jobs.Kind = jkRegions then
      begin
        Jobs.RegionChunkOf(Self, C);
        { the calling thread: progress (the third quarter of the pass), and
          a chance to cancel }
        if Index = 0 then
          OsrepStep(Jobs.Pass, Jobs.Passes, Input.Size div 2 +
            Jobs.Items[SizeInt(C) * RegionChunk].E div 4, Input.Size);
      end
      else
      begin
        Jobs.ExtendChunk(Input, C);
        if Index = 0 then
          OsrepStep(Jobs.Pass, Jobs.Passes, Jobs.Seeds[Jobs.From].Dst div 2,
            Input.Size);
      end;
    end;
  except
    on E: Exception do
    begin
      InterlockedExchange(Jobs.Failed, 1);
      if Index = 0 then
        raise;
      NoMemory := E is EOutOfMemory;
      ErrorMsg := E.Message;
      if ErrorMsg = '' then
        ErrorMsg := E.ClassName;
    end;
  end;
end;

function NearWorkerFunc(P: Pointer): PtrInt;
var
  W: TNearWorker;
begin
  Result := 0;
  W := TNearWorker(P);
  OsrepThreadBegin;
  while True do
  begin
    RTLEventWaitFor(W.Go);
    if W.Jobs.Quit then
      Break;
    W.Work;
    RTLEventSetEvent(W.Done);
  end;
end;

constructor TNearJobs.Create(AInput: TInputCache; MinLen, Align: LongWord;
  Threads: LongInt);
var
  I: SizeInt;
  W: TNearWorker;
  Id: TThreadID;
begin
  inherited Create;
  if Threads < 1 then
    Threads := 1;
  if Threads > 1 then
  begin
    InitCriticalSection(Lock);
    HasLock := True;
    AInput.FLock := @Lock;
  end;
  for I := 0 to Threads - 1 do
  begin
    W := TNearWorker.Create;
    SetLength(Workers, I + 1);
    Workers[I] := W;
    W.Jobs := Self;
    W.Index := LongInt(I);
    if I = 0 then
      W.Input := AInput
    else
      W.Input := TInputCache.CreateShared(AInput, WorkerCache, @Lock);
    W.Chooser := TChooser.Create(W.Input, MinLen, Align);
    if I > 0 then
    begin
      W.Go := RTLEventCreate;
      W.Done := RTLEventCreate;
      W.Thread := BeginThread(@NearWorkerFunc, Pointer(W), Id,
        OsrepThreadStack);
      if W.Thread = TThreadID(0) then
      begin
        { go on with the ones that did start }
        RTLEventDestroy(W.Go);
        RTLEventDestroy(W.Done);
        SetLength(Workers, I);
        W.Free;
        Break;
      end;
    end;
  end;
end;

destructor TNearJobs.Destroy;
var
  I: SizeInt;
begin
  Quit := True;
  for I := 0 to High(Workers) do
  begin
    if Workers[I].Thread <> TThreadID(0) then
    begin
      RTLEventSetEvent(Workers[I].Go);
      WaitForThreadTerminate(Workers[I].Thread, 0);
      CloseThread(Workers[I].Thread);
      RTLEventDestroy(Workers[I].Go);
      RTLEventDestroy(Workers[I].Done);
    end;
    if I = 0 then
      Workers[I].Input.FLock := nil;
    Workers[I].Free;
  end;
  if HasLock then
    DoneCriticalSection(Lock);
  inherited Destroy;
end;

{ every chunk, on all the threads; the first error is raised here once none
  of them is running }
procedure TNearJobs.Run(AChunks: SizeInt; AKind: TJobKind);
var
  I, N: SizeInt;
begin
  if AChunks = 0 then
    Exit;
  if AChunks > High(LongInt) - 1024 then
    raise EOsrepError.Create(3, '-m7: too many repeats');
  Next := 0;
  Chunks := LongInt(AChunks);
  Kind := AKind;
  Failed := 0;
  N := Length(Workers);
  if AChunks < N then
    N := AChunks;
  for I := 1 to N - 1 do
    RTLEventSetEvent(Workers[I].Go);
  try
    Workers[0].Work;
  finally
    for I := 1 to N - 1 do
      RTLEventWaitFor(Workers[I].Done);
  end;
  for I := 1 to N - 1 do
    if Workers[I].NoMemory then
      raise EOutOfMemory.Create('-m7: ' + Workers[I].ErrorMsg)
    else if Workers[I].ErrorMsg <> '' then
      raise EOsrepError.Create(3, '-m7: ' + Workers[I].ErrorMsg);
end;

function TNearJobs.PatchBytes(Input: TInputCache; Block: QWord): QWord;
var
  A, B: PByte;
  Lo, Hi, M: SizeInt;
  BS, BE, Q, QEnd, Dist, Skip, Count, Step: QWord;
  NA, NB, J, Z, W: SizeInt;
begin
  Result := 0;
  BS := Block * BSize;
  BE := BS + BSize;
  if BE > Input.Size then
    BE := Input.Size;
  { the first match that ends after BS }
  Lo := 0;
  Hi := Length(Seeds);
  while Lo < Hi do
  begin
    M := Lo + (Hi - Lo) div 2;
    if Seeds[M].Dst + Seeds[M].Len > BS then
      Hi := M
    else
      Lo := M + 1;
  end;
  Skip := 0;
  Count := 0;
  Step := 0;
  while (Lo < Length(Seeds)) and (Seeds[Lo].Dst < BE) do
  begin
    Dist := Seeds[Lo].Dst - Seeds[Lo].Src;
    Q := Seeds[Lo].Dst;
    QEnd := Q + Seeds[Lo].Len;
    if Q < BS then
      Q := BS;
    if QEnd > BE then
      QEnd := BE;
    { as AddPatches of the encoder }
    while Q < QEnd do
    begin
      if (Q shr 20 >= Step) and (Workers[0].Input = Input) then
      begin
        OsrepStep(Pass, Passes, Input.Size div 4 * 3 + Q div 4, Input.Size);
        Step := Q shr 20 + 1;
      end;
      A := Input.Fwd(Q, NA);
      B := Input.Fwd(Q - Dist, NB);
      if NB < NA then
        NA := NB;
      if NA > 1 shl 20 then
        NA := 1 shl 20;
      if QWord(NA) > QEnd - Q then
        NA := SizeInt(QEnd - Q);
      J := 0;
      while J < NA do
      begin
        Z := J;
        while (J + 8 <= NA) and
              (unaligned(PQWord(A + J)^) = unaligned(PQWord(B + J)^)) do
          Inc(J, 8);
        while (J < NA) and (A[J] = B[J]) do
          Inc(J);
        Inc(Skip, QWord(J - Z));
        if J >= NA then
          Break;
        W := 4;
        if QWord(W) > QEnd - Q - QWord(J) then
          W := SizeInt(QEnd - Q - QWord(J));
        if QWord(W) > Dist then
          W := SizeInt(Dist);
        Inc(Result, QWord(VarintSize(Skip)) + QWord(W));
        Skip := 0;
        Inc(Count);
        Inc(J, W);
      end;
      Inc(Q, QWord(J));
    end;
    Inc(Lo);
  end;
  if Count > 0 then
    Inc(Result, QWord(VarintSize(Count)));
end;

procedure TNearJobs.ExtendChunk(Input: TInputCache; C: LongInt);
var
  K, Stop: SizeInt;
  Dst, SE, Dist, Lo, Hi, Work: QWord;
begin
  Work := 0;
  K := SizeInt(C) * SeedChunk;
  Stop := K + SeedChunk;
  if Stop > Batch then
    Stop := Batch;
  while K < Stop do
  begin
    Dst := Seeds[From + K].Dst;
    Dist := Dst - Seeds[From + K].Src;
    SE := Dst + Seeds[From + K].Len;
    Lo := LastEnd[K];
    if (Prev[K] >= 0) and (Ext[Prev[K]].E > Lo) then
      Lo := Ext[Prev[K]].E;
    Ext[K].Skipped := (Lo >= SE) or (Ahead > AheadMax);
    if Ext[K].Skipped then
      Ext[K].E := Lo          { for the next one of this distance }
    else
    begin
      if Lo < Dist then
        Lo := Dist;           { the source is not before the data }
      Ext[K].Lo := Lo;
      Hi := Input.Size;
      if Hi - SE > SideCap then
        Hi := SE + SideCap;
      if Dst > Lo + SideCap then
        Lo := Dst - SideCap;
      Ext[K].WorkF := 0;
      Ext[K].WorkB := 0;
      Ext[K].SB := 0;
      Ext[K].S := Dst;
      Ext[K].E := ExtendFwd(Input, SE, Dist, Hi, Ext[K].SF, Ext[K].WorkF);
      if Lo < Dst then
        Ext[K].S := ExtendBack(Input, Dst, Dist, Lo, Ext[K].SB, Ext[K].WorkB);
      Inc(Work, Ext[K].WorkF + Ext[K].WorkB);
      if Work shr 20 > 0 then
      begin
        InterlockedExchangeAdd(Ahead, LongInt(Work shr 20));
        Work := Work and (1 shl 20 - 1);
      end;
    end;
    Inc(K);
  end;
end;

procedure TNearJobs.RegionChunkOf(W: TNearWorker; C: LongInt);
var
  K, Stop: SizeInt;
begin
  K := SizeInt(C) * RegionChunk;
  Stop := K + RegionChunk;
  if Stop > ItemCount then
    Stop := ItemCount;
  Results[C].Owner := W.Index;
  Results[C].First := W.Chooser.FCount;
  while K < Stop do
  begin
    W.Chooser.Region(Items[K].S, Items[K].E, Items[K].Dist);
    Inc(K);
  end;
  Results[C].Count := W.Chooser.FCount - Results[C].First;
end;

{ how far a side may go after Work bytes of comparisons }
function SideLimit(Work, Size: QWord): QWord;
var
  Q: QWord;
begin
  Q := Work div Size;
  if Q < ExtendBudget then
    Result := SideCap
  else if Q < ExtendBudget + ExtendBudget div 4 then
    Result := 64 shl 10
  else if Q < ExtendBudget + ExtendBudget div 2 then
    Result := 4 shl 10
  else if Q < 2 * ExtendBudget then
    Result := 256
  else
    Result := 0;
end;

procedure NearMatches(Input: TInputCache; var Seeds: TLrMatchArray;
  MinLen, Align: LongWord; Threads: LongInt; Pass, Passes: LongWord;
  BSize: QWord; out MaxPatch: QWord);
var
  R: TRegionArray;
  Heap: array of SizeInt;
  HeapN, Count, I, J, K, N, Top, Total: SizeInt;
  Last: TDistMap;
  Jobs: TNearJobs;
  Slots: array of SizeUInt;
  InBatch: array of LongInt;
  Slot: SizeUInt;
  Dist, Dst, Lo, Hi, E, Cur, Stop, Work, Cap, OpenS, OpenE, OpenDist: QWord;
  Open, Ready: Boolean;
  SF, SB: Int64;
  X: TExtended;
  Joined: TLrMatchArray;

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

  procedure AddRegion(S, E, Dist: QWord; Score: Int64);
  begin
    if Count = Length(R) then
      SetLength(R, 2 * Count + 1024);
    R[Count].S := S;
    R[Count].E := E;
    R[Count].Dist := Dist;
    R[Count].Score := Score;
    Inc(Count);
  end;

  procedure CloseRegion;
  begin
    if Open then
    begin
      if Jobs.ItemCount = Length(Jobs.Items) then
        SetLength(Jobs.Items, 2 * Jobs.ItemCount + 1024);
      Jobs.Items[Jobs.ItemCount].S := OpenS;
      Jobs.Items[Jobs.ItemCount].E := OpenE;
      Jobs.Items[Jobs.ItemCount].Dist := OpenDist;
      Inc(Jobs.ItemCount);
    end;
    Open := False;
  end;

begin
  MaxPatch := 0;
  if Length(Seeds) = 0 then
    Exit;
  OsrepStep(Pass, Passes, 0, Input.Size);
  { 1. each seed, extended both ways; a seed inside the last region of its
    distance adds nothing.  They are extended in batches, on the threads,
    from what is known when a batch starts; then they are taken in order,
    and one that started from something else is done again. }
  R := nil;
  Count := 0;
  Work := 0;
  Last := nil;
  { a thread for each megabyte, at most }
  if QWord(Threads) > Input.Size shr 20 + 1 then
    Threads := LongInt(Input.Size shr 20 + 1);
  if GetEnvironmentVariable('OSREP_NEAR_THREADS') <> '' then   { tests }
    Threads := StrToIntDef(GetEnvironmentVariable('OSREP_NEAR_THREADS'), 1);
  Jobs := TNearJobs.Create(Input, MinLen, Align, Threads);
  try
    Jobs.Pass := Pass;
    Jobs.Passes := Passes;
    Last := TDistMap.Create(Length(Seeds));
    Jobs.Seeds := Seeds;
    Jobs.AheadMax := High(LongInt) div 4;
    if Input.Size shr 20 < 1 shl 28 then
      Jobs.AheadMax := LongInt(Input.Size shr 20) * 2 + 64;
    N := SeedBatch * Length(Jobs.Workers);
    { one thread: nothing is extended ahead }
    if Length(Jobs.Workers) = 1 then
      N := SeedChunk;
    SetLength(Slots, N);
    if Length(Jobs.Workers) > 1 then
    begin
      SetLength(Jobs.Ext, N);
      SetLength(Jobs.LastEnd, N);
      SetLength(Jobs.Prev, N);
      SetLength(InBatch, Length(Last.FKey));
      for I := 0 to High(InBatch) do
        InBatch[I] := -1;
    end;
    I := 0;
    while I < Length(Seeds) do
    begin
      if N > Length(Seeds) - I then
        N := Length(Seeds) - I;
      { not again after a batch that was too much work }
      Ready := (Length(Jobs.Workers) > 1) and (Jobs.Ahead <= Jobs.AheadMax)
        and (SideLimit(Work, Input.Size) = SideCap);
      for J := 0 to N - 1 do
      begin
        Dist := Seeds[I + J].Dst - Seeds[I + J].Src;
        Slot := Last.Slot(Dist);
        Last.FKey[Slot] := Dist;
        Slots[J] := Slot;
        if Ready then
        begin
          Jobs.LastEnd[J] := Last.FVal[Slot];
          Jobs.Prev[J] := -1;
          if InBatch[Slot] >= (J div SeedChunk) * SeedChunk then
            Jobs.Prev[J] := InBatch[Slot];
          InBatch[Slot] := LongInt(J);
        end;
      end;
      if Ready then
      begin
        for J := 0 to N - 1 do
          InBatch[Slots[J]] := -1;
        Jobs.Ahead := 0;
        Jobs.From := I;
        Jobs.Batch := N;
        Jobs.Run((N + SeedChunk - 1) div SeedChunk, jkSeeds);
      end;
      for J := 0 to N - 1 do
      begin
        K := I + J;
        Dst := Seeds[K].Dst;
        Dist := Dst - Seeds[K].Src;
        E := Dst + Seeds[K].Len;
        if Seeds[K].Len >= ExactSeed then
          AddRegion(Dst, E, Dist, ExactScore + Int64(Seeds[K].Len));
        Slot := Slots[J];
        if Last.FVal[Slot] >= E then
          Continue;
        Lo := Dist;                   { the source is not before the data }
        if Last.FVal[Slot] > Lo then
          Lo := Last.FVal[Slot];
        Cap := SideLimit(Work, Input.Size);
        Hi := Input.Size;
        if Hi - E > Cap then
          Hi := E + Cap;
        if Ready and (Cap = SideCap) and not Jobs.Ext[J].Skipped then
        begin
          X := Jobs.Ext[J];
          Inc(Work, X.WorkF);
          SF := X.SF;
        end
        else
        begin
          X.Lo := High(QWord);
          X.E := ExtendFwd(Input, E, Dist, Hi, SF, Work);
        end;
        if X.Lo = Lo then
        begin
          Inc(Work, X.WorkB);
          SB := X.SB;
        end
        else
        begin
          if Dst > Lo + Cap then
            Lo := Dst - Cap;
          X.S := Dst;
          SB := 0;
          if Lo < Dst then
            X.S := ExtendBack(Input, Dst, Dist, Lo, SB, Work);
        end;
        Last.FVal[Slot] := X.E;
        AddRegion(X.S, X.E, Dist, Int64(Seeds[K].Len) + SF + SB);
      end;
      Inc(I, N);
      { the seeds are in destination order; half of the pass }
      OsrepStep(Pass, Passes, Seeds[I - 1].Dst div 2, Input.Size);
    end;
    FreeAndNil(Last);
    Jobs.Seeds := nil;
    Jobs.Ext := nil;
    Seeds := nil;
    InBatch := nil;
    SetLength(R, Count);
    SortRegions(R);

    { 2. where regions overlap, the one with the best score has the bytes }
    Heap := nil;
    HeapN := 0;
    Open := False;
    OpenS := 0;
    OpenE := 0;
    OpenDist := 0;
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
      { a region and an exact seed inside it are one }
      if not Open or (OpenE <> Cur) or (OpenDist <> R[Top].Dist) then
      begin
        CloseRegion;
        Open := True;
        OpenDist := R[Top].Dist;
        OpenS := Cur;
      end;
      OpenE := Stop;
      Cur := Stop;
    end;
    CloseRegion;
    R := nil;
    Heap := nil;

    { 3. which of them are worth their patches }
    N := (Jobs.ItemCount + RegionChunk - 1) div RegionChunk;
    SetLength(Jobs.Results, N);
    Jobs.Run(N, jkRegions);
    if Length(Jobs.Workers) = 1 then
    begin
      Joined := Jobs.Workers[0].Chooser.FOut;
      SetLength(Joined, Jobs.Workers[0].Chooser.FCount);
    end
    else
    begin
      Total := 0;
      for I := 0 to N - 1 do
        Inc(Total, Jobs.Results[I].Count);
      SetLength(Joined, Total);
      Total := 0;
      for I := 0 to N - 1 do
        with Jobs.Results[I] do
          if Count > 0 then
          begin
            Move(Jobs.Workers[Owner].Chooser.FOut[First], Joined[Total],
              Count * SizeOf(TLrMatch));
            Inc(Total, Count);
          end;
    end;
    Seeds := Joined;
    Joined := nil;

    { 4. the patches of each block }
    Jobs.Seeds := Seeds;
    Jobs.BSize := BSize;
    Jobs.Run(SizeInt((Input.Size + BSize - 1) div BSize), jkBlocks);
    for I := 0 to High(Jobs.Workers) do
      if Jobs.Workers[I].MaxPatch > MaxPatch then
        MaxPatch := Jobs.Workers[I].MaxPatch;
    OsrepStep(Pass, Passes, Input.Size, Input.Size);
  finally
    Last.Free;
    Jobs.Free;
  end;
end;

end.
