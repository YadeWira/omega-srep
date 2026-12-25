unit osrep_dedup;
{ Content-defined chunking and the DUPR meta of -dup.

  The chunker is the order-1 CDC used by zpaq: a rolling hash with a
  one-byte predictor, MIN = 64 << 6, MAX = 8128 << 6 and a 1 << 16
  threshold (about 64 KiB average). Only exact duplicates are removed; the
  unique chunks are concatenated in first-appearance order and the meta
  records, in input order, a 0+length for a new chunk or a 1+index for a
  reference. The result is independent of the block size and the thread
  count.

  The body is what the normal v6 encoder compresses; this unit only builds
  the deduplicated body and the DUPR meta. Each call has its own builder,
  so two compressions can run at once. }

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  SysUtils, Classes, osrep_crc, osrep_format;

const
  OsrepDupFragment  = 6;
  OsrepDupMinChunk  = 64 shl OsrepDupFragment;
  OsrepDupMaxChunk  = 8128 shl OsrepDupFragment;
  OsrepDupThreshold = 1 shl (22 - OsrepDupFragment);
  OsrepDupFixedAverage = 8192;

type
  TDedupChunker = (dcOrder1, dcFixedWindow);

  { The input without its repeated chunks, as a read-only stream over the input
    itself: it keeps where each chunk is, not the bytes. }
  TDedupBody = class(TStream)
  private
    FSource: TStream;
    FAt, FFrom: array of QWord;   { position in the body, and in FSource }
    FCount: SizeInt;
    FSize, FPos: QWord;
    FHint: SizeInt;               { the chunk of the last read }
    procedure Add(From: QWord; Len: LongWord);
  protected
    function GetSize: Int64; override;
  public
    function Read(var Buffer; Count: LongInt): LongInt; override;
    function Write(const Buffer; Count: LongInt): LongInt; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
  end;

{ Finds the repeated chunks of Source (from its start), which has to be
  seekable.  Nothing of the input stays in memory: about 100 bytes for each
  chunk do.  Gives the body to compress, which reads from Source and is freed
  before it, and the chunk list.  Calls the cancel hook. }
function BuildDedup(Source: TStream; Chunker: TDedupChunker;
  out Meta: TBytes): TDedupBody;

implementation

{$ifndef OSREP_NO_NATIVE}
{$L osrep_cdc.o}
function OsrepCdcFind(Data: Pointer; Len: SizeUInt; Chunker: LongInt;
  OutChunks: Pointer; Cap: SizeUInt): SizeUInt; cdecl;
  external name 'osrep_cdc_find';
{$endif}

type
  TByteBuf = record
    Data: TBytes;
    Len: SizeInt;
    procedure Init;
    procedure Ensure(Cap: SizeInt);
    procedure AddByte(B: Byte);
    procedure AddBytes(const Src; Count: SizeInt);
  end;

  { an entry of the hash table: the number of a chunk plus one, 0 = free }
  TUnique = record
    Hash: QWord;
    Index, Len: LongWord;
  end;

  TDedupBuilder = class
  private
    FSource: TStream;
    FMem: PByte;            { Source when it is in memory, or nil }
    FSize: QWord;
    FBody: TDedupBody;
    FEntries: TByteBuf;
    FTable: array of TUnique;
    FTableMask: SizeInt;
    FChunkCount: QWord;
    { a part of the input read again, to compare a chunk with an earlier one }
    FOld: TBytes;
    FOldAt, FOldLen: QWord;
    procedure GrowTable;
    function SameAsOld(P: PByte; From: QWord; Len: LongWord): Boolean;
    procedure EmitChunk(P: PByte; From: QWord; Len: LongWord; Hash: QWord);
    procedure Build(Chunker: TDedupChunker);
  end;

  {$packrecords c}
  TChunk = record           { osrep_chunk in src/c/osrep_cdc.c }
    Offset: QWord;
    Len: LongWord;
    Hash: QWord;
  end;
  {$packrecords default}
  PChunk = ^TChunk;

const
  { the input is read by slices of this size, many times OsrepDupMaxChunk }
  SliceSize = 16 shl 20;
  { repeats tend to follow one another: read a little more than the chunk }
  OldSize = 1 shl 20;

procedure TByteBuf.Init;
begin
  Data := nil;
  Len := 0;
end;

procedure TByteBuf.Ensure(Cap: SizeInt);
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

procedure TByteBuf.AddByte(B: Byte);
begin
  Ensure(Len + 1);
  Data[Len] := B;
  Inc(Len);
end;

procedure TByteBuf.AddBytes(const Src; Count: SizeInt);
begin
  if Count <= 0 then
    Exit;
  Ensure(Len + Count);
  Move(Src, Data[Len], Count);
  Inc(Len, Count);
end;

procedure AddU32LE(var B: TByteBuf; V: LongWord);
begin
  B.AddByte(Byte(V));
  B.AddByte(Byte(V shr 8));
  B.AddByte(Byte(V shr 16));
  B.AddByte(Byte(V shr 24));
end;

procedure AddVarint(var B: TByteBuf; V: QWord);
begin
  while V >= $80 do
  begin
    B.AddByte(Byte(V) or $80);
    V := V shr 7;
  end;
  B.AddByte(Byte(V));
end;

{ -- the body }

procedure TDedupBody.Add(From: QWord; Len: LongWord);
begin
  if FCount >= Length(FAt) then
  begin
    SetLength(FAt, 2 * FCount + 1024);
    SetLength(FFrom, 2 * FCount + 1024);
  end;
  FAt[FCount] := FSize;
  FFrom[FCount] := From;
  Inc(FCount);
  Inc(FSize, Len);
end;

function TDedupBody.GetSize: Int64;
begin
  Result := Int64(FSize);
end;

function TDedupBody.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
begin
  case Origin of
    soBeginning: Result := Offset;
    soCurrent: Result := Int64(FPos) + Offset;
  else
    Result := Int64(FSize) + Offset;
  end;
  if (Result < 0) or (QWord(Result) > FSize) then
    raise EStreamError.Create('seek outside the stream');
  FPos := QWord(Result);
end;

function TDedupBody.Write(const Buffer; Count: LongInt): LongInt;
begin
  raise EStreamError.Create('read-only stream');
  Result := 0;
end;

function TDedupBody.Read(var Buffer; Count: LongInt): LongInt;
var
  Lo, Hi, Mid: SizeInt;
  Last, N, Skip: QWord;
  P: PByte;
begin
  Result := 0;
  if (Count <= 0) or (FPos >= FSize) then
    Exit;
  if QWord(Count) > FSize - FPos then
    Count := LongInt(FSize - FPos);
  { the chunk that holds FPos: that of the last read or later, or look for it }
  Lo := FHint;
  if FAt[Lo] > FPos then
  begin
    Lo := 0;
    Hi := FCount;
    while Hi - Lo > 1 do
    begin
      Mid := Lo + (Hi - Lo) div 2;
      if FAt[Mid] <= FPos then
        Lo := Mid
      else
        Hi := Mid;
    end;
  end;
  P := @Buffer;
  while Result < Count do
  begin
    while (Lo + 1 < FCount) and (FAt[Lo + 1] <= FPos) do
      Inc(Lo);
    { and the ones after it, while they are together in the input too }
    Hi := Lo;
    repeat
      if Hi + 1 < FCount then
        Last := FAt[Hi + 1]
      else
        Last := FSize;
      Inc(Hi);
    until (Hi >= FCount) or (Last - FPos >= QWord(Count - Result)) or
      (FFrom[Hi] - FFrom[Lo] <> FAt[Hi] - FAt[Lo]);
    N := Last - FPos;
    if N > QWord(Count - Result) then
      N := QWord(Count - Result);
    Skip := FPos - FAt[Lo];
    FSource.Position := Int64(FFrom[Lo] + Skip);
    StreamReadAll(FSource, P, N);
    Inc(P, SizeInt(N));
    Inc(FPos, N);
    Inc(Result, LongInt(N));
  end;
  FHint := Lo;
end;

{ -- the chunks }

{$ifdef OSREP_NO_NATIVE}
{$push}{$Q-}{$R-} { FNV-1a and the rolling hashes wrap }
function HashChunk(Data: PByte; Start: SizeInt; Len: SizeInt): QWord;
var
  I: SizeInt;
  H: QWord;
begin
  H := QWord($CBF29CE484222325);
  for I := Start to Start + Len - 1 do
  begin
    H := H xor Data[I];
    H := H * QWord($100000001B3);
  end;
  Result := H;
end;

{ the reference of src/c/osrep_cdc.c }
function OsrepCdcFind(Data: PByte; Size: SizeUInt; Kind: LongInt;
  OutChunks: Pointer; Cap: SizeUInt): SizeUInt;
var
  Chunker: TDedupChunker;
  I, Start, Len: SizeInt;
  C, Pred, C1: Byte;
  O1: array[0..255] of Byte;
  H: LongWord;
  H64, Pow: QWord;

  procedure Put(At, N: SizeInt);
  begin
    if Result >= Cap then
      raise Exception.Create('CDC chunk capacity is too small');
    with PChunk(OutChunks)[Result] do
    begin
      Offset := QWord(At);
      Len := LongWord(N);
      Hash := HashChunk(Data, At, N);
    end;
    Inc(Result);
  end;

begin
  Result := 0;
  Chunker := TDedupChunker(Kind);
  FillChar(O1, SizeOf(O1), 0);
  C1 := 0;
  H := 0;
  H64 := 0;
  Pow := 1;
  for I := 1 to 48 do
    Pow := Pow * QWord($100000001B3);
  Start := 0;
  Len := 0;
  for I := 0 to SizeInt(Size) - 1 do
  begin
    C := Data[I];
    if Chunker = dcOrder1 then
    begin
      Pred := O1[C1];
      if C = Pred then
        H := (H + LongWord(C) + 1) * LongWord(314159265)
      else
        H := (H + LongWord(C) + 1) * LongWord(271828182);
      O1[C1] := C;
      C1 := C;
      Inc(Len);
      if (Len >= OsrepDupMinChunk) and
         ((H < LongWord(OsrepDupThreshold)) or (Len >= OsrepDupMaxChunk)) then
      begin
        Put(Start, Len);
        Inc(Start, Len);
        Len := 0;
        H := 0;
        C1 := 0;
        FillChar(O1, SizeOf(O1), 0);
      end;
    end
    else
    begin
      H64 := H64 * QWord($100000001B3) + QWord(C);
      if I - Start >= 48 then
        H64 := H64 - QWord(Data[I - 48]) * Pow;
      Inc(Len);
      if (Len >= OsrepDupMinChunk) and
         ((H64 < QWord(High(QWord)) div QWord(OsrepDupFixedAverage)) or
          (Len >= OsrepDupMaxChunk)) then
      begin
        Put(Start, Len);
        Inc(Start, Len);
        Len := 0;
        H64 := 0;
      end;
    end;
  end;
  if Len > 0 then
    Put(Start, Len);
end;
{$pop}
{$endif}

procedure TDedupBuilder.GrowTable;
var
  Old: array of TUnique;
  I, Slot: SizeInt;
begin
  Old := FTable;
  FTable := nil;
  SetLength(FTable, 2 * Length(Old));
  FTableMask := High(FTable);
  for I := 0 to High(Old) do
    if Old[I].Index > 0 then
    begin
      Slot := SizeInt(Old[I].Hash and QWord(FTableMask));
      while FTable[Slot].Index > 0 do
        Slot := (Slot + 1) and FTableMask;
      FTable[Slot] := Old[I];
    end;
end;

function TDedupBuilder.SameAsOld(P: PByte; From: QWord; Len: LongWord): Boolean;
begin
  if FMem <> nil then
    Exit(CompareMem(P, FMem + SizeInt(From), Len));
  if (From < FOldAt) or (From + Len > FOldAt + FOldLen) then
  begin
    FOldAt := From;
    FOldLen := FSize - From;
    if FOldLen > OldSize then
      FOldLen := OldSize;
    if Length(FOld) = 0 then
      SetLength(FOld, OldSize);
    FSource.Position := Int64(From);
    StreamReadAll(FSource, @FOld[0], FOldLen);
  end;
  Result := CompareMem(P, @FOld[SizeInt(From - FOldAt)], Len);
end;

{ the next chunk: Len bytes at P, which are at From in the input }
procedure TDedupBuilder.EmitChunk(P: PByte; From: QWord; Len: LongWord;
  Hash: QWord);
var
  Slot: SizeInt;
begin
  OsrepCheckCancel;
  Inc(FChunkCount);
  if (QWord(FBody.FCount) + 1) * 2 > QWord(Length(FTable)) then
    GrowTable;
  Slot := SizeInt(Hash and QWord(FTableMask));
  while FTable[Slot].Index > 0 do
  begin
    if (FTable[Slot].Hash = Hash) and (FTable[Slot].Len = Len) and
       SameAsOld(P, FBody.FFrom[FTable[Slot].Index - 1], Len) then
    begin
      FEntries.AddByte(1);
      AddVarint(FEntries, FTable[Slot].Index - 1);
      Exit;
    end;
    Slot := (Slot + 1) and FTableMask;
  end;
  if FBody.FCount >= High(LongInt) then
    raise EOsrepError.Create(3, 'too many chunks');
  FBody.Add(From, Len);
  FTable[Slot].Hash := Hash;
  FTable[Slot].Len := Len;
  FTable[Slot].Index := LongWord(FBody.FCount);
  FEntries.AddByte(0);
  AddU32LE(FEntries, Len);
end;

{ By slices.  The chunker starts afresh after each cut, so a slice that
  starts at one gives the same chunks as the whole input; the last chunk of a
  slice may be cut short by its end and is done again in the next. }
procedure TDedupBuilder.Build(Chunker: TDedupChunker);
var
  Chunks: array of TChunk;
  Buf: TBytes;
  P: PByte;
  Cap, N: SizeUInt;
  I: SizeInt;
  Start, Len, Kept: QWord;
begin
  FEntries.Init;
  SetLength(FTable, 1024);
  FTableMask := High(FTable);
  Len := FSize;
  if Len > SliceSize then
    Len := SliceSize;
  Cap := SizeUInt(Len div OsrepDupMinChunk) + 2;
  Chunks := nil;
  SetLength(Chunks, Cap);
  Buf := nil;
  if FMem = nil then
    SetLength(Buf, Len);
  Start := 0;
  Kept := 0;
  while Start < FSize do
  begin
    Len := FSize - Start;
    if Len > SliceSize then
      Len := SliceSize;
    if FMem <> nil then
      P := FMem + SizeInt(Start)
    else
    begin
      P := @Buf[0];
      FSource.Position := Int64(Start + Kept);
      StreamReadAll(FSource, P + SizeInt(Kept), Len - Kept);
    end;
    N := OsrepCdcFind(P, SizeUInt(Len), Ord(Chunker), @Chunks[0], Cap);
    if N = High(SizeUInt) then
      raise Exception.Create('CDC chunk capacity is too small');
    if Len < FSize - Start then
      Dec(N);
    for I := 0 to SizeInt(N) - 1 do
      EmitChunk(P + SizeInt(Chunks[I].Offset), Start + Chunks[I].Offset,
        Chunks[I].Len, Chunks[I].Hash);
    if Len = FSize - Start then
      Break;
    { the bytes of the last chunk go on to the next slice }
    Inc(Start, Chunks[N].Offset);
    Kept := Len - Chunks[N].Offset;
    if FMem = nil then
      Move(Buf[SizeInt(Chunks[N].Offset)], Buf[0], SizeInt(Kept));
  end;
end;

function BuildDedup(Source: TStream; Chunker: TDedupChunker;
  out Meta: TBytes): TDedupBody;
var
  B: TDedupBuilder;
begin
  Meta := nil;
  Result := TDedupBody.Create;
  try
    Result.FSource := Source;
    B := TDedupBuilder.Create;
    try
      B.FSource := Source;
      B.FSize := QWord(Source.Size);
      if Source is TCustomMemoryStream then
        B.FMem := PByte(TCustomMemoryStream(Source).Memory);
      B.FBody := Result;
      B.Build(Chunker);
      SetLength(Meta, 24 + B.FEntries.Len + 4);
      PutU32LE(Meta, 0, OsrepMagicMeta);
      PutU32LE(Meta, 4, 1);
      PutU64LE(Meta, 8, B.FChunkCount);
      PutU64LE(Meta, 16, QWord(Result.FCount));
      if B.FEntries.Len > 0 then
        Move(B.FEntries.Data[0], Meta[24], B.FEntries.Len);
      PutU32LE(Meta, 24 + B.FEntries.Len,
        Crc32C(Meta, 0, 24 + B.FEntries.Len));
    finally
      B.Free;
    end;
  except
    Result.Free;
    raise;
  end;
end;

end.
