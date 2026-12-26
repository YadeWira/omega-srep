unit osrep_decoder;
{ v6 archive reader: container validation and block reconstruction.

  The record stream uses the Future-LZ semantics of spec/format-v6.md §2.7:

    record = (skip, length, distance)
    running_skip starts at 0 for each block
    running_skip += skip
    source = block_start + running_skip
    destination = source + distance

  Records are stored in source order.  The decoder sorts all matches of the
  archive by destination, fills the holes with each block's literal stream,
  and only then copies the matches.  A match may point into an earlier block
  and may extend into a later block, so the match queue and the output are
  global (not per block). }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, osrep_crc, osrep_format, osrep_vhash;

type
  TBlockMatch = record
    Src: LongWord;
    Dst: LongWord;
    Len: LongWord;
    Seq: LongWord;
  end;
  TBlockMatchArray = array of TBlockMatch;

  PMatch = ^TMatch;
  TMatch = record
    Src: QWord;
    Dst: QWord;
    Len: QWord;
    Seq: QWord;   { order in the archive: the later of two at one Dst wins }
  end;
  TMatchHeap = record
    Items: array of TMatch;
    Count: SizeInt;
  end;

  TArchiveReader = class
  private
    FStream: TStream;
    FOwnsStream: Boolean;
    FSize: Int64;
    FMaxOutput: QWord;
    FMemLimit: QWord;
    FMemBase: QWord;      { what a caller of the block decoders holds }
    FRecords: SizeInt;    { of the last block parsed }
    FLocalPeak: QWord;    { ScanBlockLocality: the most DecodeBlocks holds }
    FTempDir: string;
    FNoTempFiles: Boolean;
    FHeader: TArchiveHeader;
    FFooter: TArchiveFooter;
    FSeed: TBytes;
    FVhash: TVhashContext;   { FSeed's key schedule, set at the first block }
    FDataEnd: Int64;
    FBlocksCrc: LongWord;
    FSumOrig: QWord;
    FSumStat: QWord;
    { v7: the match table (destination order) and where the blocks start }
    FIsV7: Boolean;    { v7 or v8 }
    FIsV8: Boolean;
    { v8: the limits it declares }
    FHasLimits: Boolean;
    FMaxOrig, FMaxPatch: LongWord;
    FMaxDist: QWord;
    FBlocksStart: Int64;
    FMatchCount: QWord;
    FMatchBytes: QWord;               { sum of the match lengths }
    FColStart: array[0..3] of Int64;  { gap, length, distance, table CRC }
    procedure CheckMem(Need: QWord);
    procedure LoadHeaderFooter;
    procedure CheckDigestType;
    procedure LoadMatchTable(TableStart: Int64);
    procedure LoadExtensions(var Pos: Int64; Limit: Int64);
    procedure CheckPatchBytes(I: Int64; const BH: TBlockHeader);
    procedure DecodeV7(OutStream: TStream; out Data: TBytes;
      Target: PByte = nil);
    procedure ValidateMeta;
    procedure ReadMeta(out Meta: TBytes);
    function DupOutputSize: QWord;
    procedure RestoreDup(const Body: TBytes; out Output: TBytes);
    procedure RestoreDupToStream(const Body: TBytes; OutStream: TStream);
    procedure RestoreDupFileToStream(BodyFile: TStream; BodySize: QWord;
      OutStream: TStream);
    procedure RestoreDupCore(const Body: TBytes; BodyFile: TStream;
      BodySize: QWord; OutStream: TStream; out Output: TBytes);
    function ParseBlockRecordsInto(const BH: TBlockHeader;
      const Payload: TBytes; BlockStart: QWord; Collect: Boolean;
      out Matches: TBlockMatchArray): Boolean;
    function ScanBlockLocality: Boolean;
    procedure DecodeBlocks(OutStream: TStream; out Data: TBytes);
    procedure DecodeStreaming(OutStream: TStream; out Data: TBytes);
    procedure ParseStreamRecords(const BH: TBlockHeader; const Payload: TBytes;
      BlockStart: QWord; var Pending: TMatchHeap);
    procedure VerifyBlocks;
    procedure StartMemory(Back: Boolean);
  public
    constructor Create(const AFileName: string);
    constructor CreateFromStream(AStream: TStream; AOwnsStream: Boolean = False);
    destructor Destroy; override;
    procedure ReadInfo(out Info: TArchiveInfo);
    { v7 and v8: the largest origsize and patch_bytes, from the limits of the
      archive or, without them, from the block headers }
    procedure LargestBlock(out Orig, Patches: QWord);
    { v7 and v8, after LargestBlock: the longest distance of a match, declared
      or from the table }
    function LongestDistance: QWord;
    { what DecodeToStream takes, and checks against MemLimit, when it reads
      repeats back from the output: v7 and v8, for those largest sizes }
    function ReadBackMemory(Orig, Patches: QWord): QWord;
    { the same for v6: it reads the records of every block.  0 = not known
      before decoding: matches from block to block, which OSREP does not
      write }
    function ReadBackMemoryV6: QWord;
    procedure Verify;
    procedure DecodeToStream(OutStream: TStream);
    procedure DecodeToBytes(out Data: TBytes);
    { v7 only: decodes in place into Dst, which must hold exactly the
      original size (Header.OriginalSize); match sources are read from Dst
      itself, so no pages or block buffer are kept }
    procedure DecodeToMemory(Dst: PByte; DstLen: QWord);
    property Header: TArchiveHeader read FHeader;
    property Footer: TArchiveFooter read FFooter;
    { 0 = no extra cap; otherwise the final output may not exceed it. }
    property MaxOutput: QWord read FMaxOutput write FMaxOutput;
    { 0 = no limit; otherwise the decode buffers (v7: the pages kept for
      later matches and the block; v6: the block or the streaming window)
      may not need more: a v7 archive is refused before anything is
      written, a v6 one when its window or block would pass it }
    property MemLimit: QWord read FMemLimit write FMemLimit;
    { where DecodeToStream puts the body of a large -dup archive while it
      restores it ('' = the system's temporary directory) }
    property TempDir: string read FTempDir write FTempDir;
    { DecodeToStream keeps that body in memory, whatever its size }
    property NoTempFiles: Boolean read FNoTempFiles write FNoTempFiles;
  end;

implementation

uses
  osrep_tempfile;

const
  { Above this body size the CLI restores -dup from a temporary file instead
    of keeping the whole body in RAM. }
  OsrepDupBodyMemoryLimit = QWord(32) * 1024 * 1024;

  { v6: the match lengths may add up to this many times original_size.  An
    encoder must not write matches that overlap, but a reader takes them
    (spec/format-v6.md 2.7 and 3), so they get some room; without a limit, a few
    bytes per match buy the work of a whole block each. }
  OsrepMaxMatchFactor = 4;

function VerifyBlockDigest(var Ctx: TVhashContext; HashId: Byte;
  const Seed, Data: TBytes;
  Start: QWord; Len: LongWord; const Expected: TBytes): Boolean;
var
  Tag: TBytes;
  I: Integer;
begin
  Result := False;
  if Length(Expected) = 0 then
    Exit(True);
  if HashId = OsrepHashIdDisabled then
    Exit(True);
  if (HashId <> OsrepHashIdVhash) or (Length(Seed) <> OsrepSeedSizeVhash) or
     (Length(Expected) <> OsrepHashSizeVhash) then
    Exit(False);
  if not Vhash128Keyed(Ctx, Seed, Data, SizeUInt(Start), SizeUInt(Len), Tag) then
    Exit(False);
  if Length(Tag) <> Length(Expected) then
    Exit(False);
  for I := 0 to High(Tag) do
    if Tag[I] <> Expected[I] then
      Exit(False);
  Result := True;
end;

{ The streaming decoder's pending matches are a binary heap by destination:
  sorting the whole list again for every block made many small blocks with
  many pending matches cost the product of both. }
function MatchBefore(const A, B: TMatch): Boolean; inline;
begin
  Result := (A.Dst < B.Dst) or ((A.Dst = B.Dst) and (A.Seq < B.Seq));
end;

procedure HeapPush(var H: TMatchHeap; const M: TMatch);
var
  I, Up: SizeInt;
begin
  if H.Count = Length(H.Items) then
    SetLength(H.Items, H.Count + H.Count div 2 + 64);
  I := H.Count;
  Inc(H.Count);
  while I > 0 do
  begin
    Up := (I - 1) shr 1;
    if not MatchBefore(M, H.Items[Up]) then
      Break;
    H.Items[I] := H.Items[Up];
    I := Up;
  end;
  H.Items[I] := M;
end;

procedure HeapPop(var H: TMatchHeap; out M: TMatch);
var
  I, Child, N: SizeInt;
begin
  M := H.Items[0];
  N := H.Count - 1;
  H.Count := N;
  I := 0;
  while True do
  begin
    Child := 2 * I + 1;
    if Child >= N then
      Break;
    if (Child + 1 < N) and
       MatchBefore(H.Items[Child + 1], H.Items[Child]) then
      Inc(Child);
    if not MatchBefore(H.Items[Child], H.Items[N]) then
      Break;
    H.Items[I] := H.Items[Child];
    I := Child;
  end;
  H.Items[I] := H.Items[N];
end;

function ReadVarint(const Buf: TBytes; var Pos: SizeInt; Limit: SizeInt;
  out Value: QWord): Boolean;
var
  B: Byte;
  Shift: Integer;
  Part: QWord;
begin
  Value := 0;
  Shift := 0;
  while Pos < Limit do
  begin
    B := Buf[Pos];
    Inc(Pos);
    if Shift >= 64 then
      Exit(False);
    Part := QWord(B and $7F);
    if (Shift = 63) and (Part > 1) then
      Exit(False);
    Value := Value or (Part shl Shift);
    if (B and $80) = 0 then
      Exit(True);
    Inc(Shift, 7);
  end;
  Result := False;
end;

{ v7: a range of the archive read through a small buffer: one varint
  column of the match table (the table is not kept in memory) or the
  digest and literals of a block. }
type
  TV7Column = class
  private
    FStream: TStream;
    FPos, FEnd: Int64;
    FBuf: array[0..65535] of Byte;
    FBufPos, FBufLen: SizeInt;
  public
    constructor Create(AStream: TStream; AStart, AEnd: Int64);
    procedure Reset(AStart, AEnd: Int64);
    function ReadVarint(out Value: QWord): Boolean;
    { Count bytes into Dest, added to Crc; False if the range ends first }
    function ReadBytes(var Dest; Count: SizeInt; var Crc: LongWord): Boolean;
    function Offset: Int64;
  end;

  { the matches of a v7 table in destination order, checked as they are read }
  TV7Matches = class
  private
    FCol: array[0..2] of TV7Column;
    FCount, FIndex, FPrevEnd, FOrigSize: QWord;
  public
    Valid: Boolean;
    Src, Dst, Len: QWord;
    constructor Create(AStream: TStream; const ColStart: array of Int64;
      ACount, AOrigSize: QWord);
    destructor Destroy; override;
    procedure Next;
    function ColumnOffset(C: Integer): Int64;
  end;

constructor TV7Column.Create(AStream: TStream; AStart, AEnd: Int64);
begin
  inherited Create;
  FStream := AStream;
  FPos := AStart;
  FEnd := AEnd;
  FBufPos := 0;
  FBufLen := 0;
end;

procedure TV7Column.Reset(AStart, AEnd: Int64);
begin
  FPos := AStart;
  FEnd := AEnd;
  FBufPos := 0;
  FBufLen := 0;
end;

function TV7Column.ReadBytes(var Dest; Count: SizeInt;
  var Crc: LongWord): Boolean;
var
  D: PByte;
  N: SizeInt;
  Want: Int64;
begin
  D := @Dest;
  while Count > 0 do
  begin
    if FBufPos >= FBufLen then
    begin
      Want := FEnd - FPos;
      if Want <= 0 then
        Exit(False);
      if Want > SizeOf(FBuf) then
        Want := SizeOf(FBuf);
      FStream.Position := FPos;
      ReadExact(FStream, FBuf[0], SizeInt(Want), 'block payload');
      Inc(FPos, Want);
      FBufPos := 0;
      FBufLen := SizeInt(Want);
    end;
    N := FBufLen - FBufPos;
    if N > Count then
      N := Count;
    Move(FBuf[FBufPos], D^, N);
    Crc := Crc32CUpdate(Crc, FBuf[FBufPos], PtrUInt(N));
    Inc(FBufPos, N);
    Inc(D, N);
    Dec(Count, N);
  end;
  Result := True;
end;

function TV7Column.Offset: Int64;
begin
  Result := FPos - (FBufLen - FBufPos);
end;

function TV7Column.ReadVarint(out Value: QWord): Boolean;
var
  B: Byte;
  Shift: Integer;
  Part: QWord;
  Want: Int64;
begin
  Value := 0;
  Shift := 0;
  while True do
  begin
    if FBufPos >= FBufLen then
    begin
      Want := FEnd - FPos;
      if Want <= 0 then
        Exit(False);
      if Want > SizeOf(FBuf) then
        Want := SizeOf(FBuf);
      FStream.Position := FPos;
      ReadExact(FStream, FBuf[0], SizeInt(Want), 'match table');
      Inc(FPos, Want);
      FBufPos := 0;
      FBufLen := SizeInt(Want);
    end;
    B := FBuf[FBufPos];
    Inc(FBufPos);
    if Shift >= 64 then
      Exit(False);
    Part := QWord(B and $7F);
    if (Shift = 63) and (Part > 1) then
      Exit(False);
    Value := Value or (Part shl Shift);
    if (B and $80) = 0 then
      Exit(True);
    Inc(Shift, 7);
  end;
end;

constructor TV7Matches.Create(AStream: TStream; const ColStart: array of Int64;
  ACount, AOrigSize: QWord);
var
  C: Integer;
begin
  inherited Create;
  for C := 0 to 2 do
    FCol[C] := TV7Column.Create(AStream, ColStart[C], ColStart[C + 1]);
  FCount := ACount;
  FOrigSize := AOrigSize;
  FIndex := 0;
  FPrevEnd := 0;
  Valid := True;
  Next;
end;

destructor TV7Matches.Destroy;
var
  C: Integer;
begin
  for C := 0 to 2 do
    FCol[C].Free;
  inherited Destroy;
end;

function TV7Matches.ColumnOffset(C: Integer): Int64;
begin
  Result := FCol[C].Offset;
end;

procedure TV7Matches.Next;
var
  Gap, Dist: QWord;
begin
  if FIndex >= FCount then
  begin
    Valid := False;
    Exit;
  end;
  if not FCol[0].ReadVarint(Gap) or not FCol[1].ReadVarint(Len) or
     not FCol[2].ReadVarint(Dist) then
    DataError('bad varint in the match table');
  if (Len = 0) or (Dist = 0) then
    DataError('zero match length or distance');
  if Gap > FOrigSize - FPrevEnd then
    DataError('match destination is outside the original data');
  Dst := FPrevEnd + Gap;
  if Len > FOrigSize - Dst then
    DataError('match destination is outside the original data');
  if Dist > Dst then
    DataError('match source is before the start of the data');
  Src := Dst - Dist;
  FPrevEnd := Dst + Len;
  Inc(FIndex);
end;

procedure MarkCovered(var Bits: TBytes; Index: QWord); inline;
begin
  Bits[SizeInt(Index shr 3)] :=
    Bits[SizeInt(Index shr 3)] or Byte(1 shl (Index and 7));
end;

function IsCovered(const Bits: TBytes; Index: QWord): Boolean; inline;
begin
  Result := (Bits[SizeInt(Index shr 3)] and Byte(1 shl (Index and 7))) <> 0;
end;

constructor TArchiveReader.Create(const AFileName: string);
var
  S: TFileStream;
begin
  inherited Create;
  try
    S := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  except
    on E: Exception do
      raise EOsrepError.Create(3, 'cannot open input: ' + AFileName + ': ' + E.Message);
  end;
  FStream := S;
  FOwnsStream := True;
  FSize := FStream.Size;
end;

constructor TArchiveReader.CreateFromStream(AStream: TStream;
  AOwnsStream: Boolean);
begin
  inherited Create;
  if AStream = nil then
    raise EOsrepError.Create(4, 'nil archive stream');
  FStream := AStream;
  FOwnsStream := AOwnsStream;
  FSize := FStream.Size;
end;

destructor TArchiveReader.Destroy;
begin
  if FOwnsStream then
    FreeAndNil(FStream)
  else
    FStream := nil;
  inherited Destroy;
end;

{ the spec has more digest types than this reader: say so, instead of a
  digest mismatch (or, in Verify, which does not decode, nothing) }
procedure TArchiveReader.CheckDigestType;
const
  Names: array[0..5] of string = ('MD5', 'none', 'SHA-1', 'SHA-512',
    'VHASH-128', 'SipHash-2-4');
begin
  if (FHeader.HashSize > 0) and (FHeader.HashId <> OsrepHashIdVhash) then
    raise EOsrepUnsupportedError.Create(4, Format('digest type not ' +
      'supported: %s (hash id %d)', [Names[FHeader.HashId], FHeader.HashId]));
end;

procedure TArchiveReader.LoadHeaderFooter;
var
  Buf: TBytes;
  SeedSize: SizeInt;
  FooterPos: Int64;
  DataStart: Int64;
begin
  { a later format has another magic (and maybe another minimum size) }
  if FSize >= 4 then
  begin
    SetLength(Buf, 4);
    FStream.Position := 0;
    ReadExact(FStream, Buf[0], 4, 'header');
    if (Buf[0] = Ord('O')) and (Buf[1] = Ord('S')) and (Buf[2] = Ord('R')) and
       (Buf[3] > Ord('8')) and (Buf[3] <= Ord('9')) then
      raise EOsrepVersionError.Create(4, Format('the archive was written by ' +
        'a newer OSREP (format v%s); this version reads v6, v7 and v8',
        [Chr(Buf[3])]));
  end;

  if FSize < OsrepHeaderSize + OsrepFooterSize then
    DataError('file is too short to be a v6 archive');

  SetLength(Buf, OsrepHeaderSize);
  FStream.Position := 0;
  ReadExact(FStream, Buf[0], OsrepHeaderSize, 'header');

  FIsV8 := GetU32LE(Buf, 0) = OsrepMagicHeaderV8;
  FIsV7 := FIsV8 or (GetU32LE(Buf, 0) = OsrepMagicHeaderV7);
  if (GetU32LE(Buf, 0) <> OsrepMagicHeader) and not FIsV7 then
    DataError('bad magic: not an OSR6, OSR7 or OSR8 archive');
  FHeader.Version := Buf[4];
  if FHeader.Version > OsrepVersion + Ord(FIsV7) + Ord(FIsV8) then
    raise EOsrepVersionError.Create(4, Format('unsupported version %d ' +
      '(expected %d)',
      [FHeader.Version, OsrepVersion + Ord(FIsV7) + Ord(FIsV8)]));
  if FIsV7 then
  begin
    if FHeader.Version <> OsrepVersionV7 + Ord(FIsV8) then
      DataError(Format('unsupported version %d (expected %d)',
        [FHeader.Version, OsrepVersionV7 + Ord(FIsV8)]));
  end
  else if FHeader.Version <> OsrepVersion then
    DataError(Format('unsupported version %d (expected %d)',
      [FHeader.Version, OsrepVersion]));
  FHeader.Flags := Buf[5];
  if (FHeader.Flags and not 1) <> 0 then
    DataError(Format('unsupported flags byte $%02x', [FHeader.Flags]));
  if FIsV7 and (FHeader.Flags <> 0) then
    DataError(Format('v%d archive with the dup flag', [FHeader.Version]));
  FHeader.HashId := Buf[6];
  FHeader.HashSize := Buf[7];
  FHeader.MaxMatch := GetU32LE(Buf, 8);
  FHeader.BlockCount := GetU32LE(Buf, 12);
  FHeader.OriginalSize := GetU64LE(Buf, 16);
  FHeader.HeaderCrc := GetU32LE(Buf, 24);
  if Crc32C(Buf, 0, 24) <> FHeader.HeaderCrc then
    DataError('header CRC mismatch');

  if not SeedSizeFor(FHeader.HashId, FHeader.HashSize, SeedSize) then
    DataError(Format('unsupported hash id/size %d/%d',
      [FHeader.HashId, FHeader.HashSize]));
  DataStart := OsrepHeaderSize + SeedSize;
  if FSize < DataStart + OsrepFooterSize then
    DataError('file is too short for header seed and footer');
  SetLength(FSeed, SeedSize);
  if SeedSize > 0 then
  begin
    FStream.Position := OsrepHeaderSize;
    ReadExact(FStream, FSeed[0], SeedSize, 'hash seed');
  end;

  FooterPos := FSize - OsrepFooterSize;
  SetLength(Buf, OsrepFooterSize);
  FStream.Position := FooterPos;
  ReadExact(FStream, Buf[0], OsrepFooterSize, 'footer');
  if GetU32LE(Buf, 0) <> OsrepMagicFooter then
    DataError('bad footer magic');
  FFooter.BlockCount := GetU32LE(Buf, 4);
  FFooter.StatSize := GetU64LE(Buf, 8);
  FFooter.MetaOffset := GetU64LE(Buf, 16);
  FFooter.MetaSize := GetU32LE(Buf, 24);
  FFooter.BlocksCrc := GetU32LE(Buf, 28);
  FFooter.FooterCrc := GetU32LE(Buf, 32);
  if Crc32C(Buf, 0, 32) <> FFooter.FooterCrc then
    DataError('footer CRC mismatch');

  if FHeader.BlockCount <> FFooter.BlockCount then
    DataError(Format('block count mismatch: header %d, footer %d',
      [Int64(FHeader.BlockCount), Int64(FFooter.BlockCount)]));

  if (FHeader.Flags and 1) <> 0 then
  begin
    if (FFooter.MetaOffset = 0) or (FFooter.MetaSize = 0) then
      DataError('dup flag set but footer has no meta');
    if FFooter.MetaOffset < QWord(DataStart) then
      DataError('meta offset points inside the header');
    if FFooter.MetaOffset + QWord(FFooter.MetaSize) <> QWord(FooterPos) then
      DataError('meta does not end at the footer');
    FDataEnd := Int64(FFooter.MetaOffset);
  end
  else
  begin
    if (FFooter.MetaOffset <> 0) or (FFooter.MetaSize <> 0) then
      DataError('footer meta fields set without the dup flag');
    FDataEnd := FooterPos;
  end;

  if FDataEnd < DataStart then
    DataError('block area ends before it starts');
  FBlocksStart := DataStart;
  FHasLimits := False;
  if FIsV8 then
    LoadExtensions(DataStart, FDataEnd);
  if FIsV7 then
  begin
    { the footer's stat_size is the size of the match table }
    if FFooter.StatSize > QWord(FDataEnd - DataStart) then
      DataError('match table does not fit before the footer');
    LoadMatchTable(DataStart);
    FBlocksStart := DataStart + Int64(FFooter.StatSize);
  end;
  if QWord(FHeader.BlockCount) * QWord(OsrepBlockHeaderSize) >
     QWord(FDataEnd - FBlocksStart) then
    DataError('block count does not fit in the block area');
end;

{ v8: the extension area, from Pos; Pos ends after it.  Its CRC first, then
  the sections.  The first one has the limits.  Another critical section, or a
  flag without a meaning today, is from a newer OSREP. }
procedure TArchiveReader.LoadExtensions(var Pos: Int64; Limit: Int64);
var
  Buf: TBytes;
  Size, N, Crc: LongWord;
  P, Stop: Int64;
begin
  if Limit - Pos < 8 then
    DataError('the extension area does not fit before the footer');
  SetLength(Buf, 8);
  FStream.Position := Pos;
  ReadExact(FStream, Buf[0], 4, 'extension area');
  Size := GetU32LE(Buf, 0);
  if (Size > OsrepMaxExtSize) or (Int64(Size) > Limit - Pos - 8) then
    DataError('bad size of the extension area');
  Crc := Crc32CUpdate(0, Buf[0], 4);
  SetLength(Buf, Size + 32);
  if Size > 0 then
  begin
    ReadExact(FStream, Buf[0], SizeInt(Size), 'extension area');
    Crc := Crc32CUpdate(Crc, Buf[0], PtrUInt(Size));
  end;
  ReadExact(FStream, Buf[0], 4, 'extension area');
  if GetU32LE(Buf, 0) <> Crc then
    DataError('extension area CRC mismatch');
  if Size = 0 then
    DataError('the archive does not declare its limits (OSREP 1.1 wrote ' +
      'drafts of v8 like this: OSREP 1.2.0 reads them)');
  P := Pos + 4;
  Stop := P + Int64(Size);
  while P < Stop do
  begin
    if Stop - P < 8 then
      DataError('an extension section does not fit in its area');
    FStream.Position := P;
    ReadExact(FStream, Buf[0], 8, 'extension area');
    N := GetU32LE(Buf, 4);
    if Int64(N) > Stop - P - 8 then
      DataError('an extension section does not fit in its area');
    { a newer OSREP may put anything here, also before the limits }
    if (GetU32LE(Buf, 0) shr 17 <> 0) or ((Buf[2] <> 0) and
       (GetU32LE(Buf, 0) and $FFFF <> OsrepExtLimits)) then
      raise EOsrepVersionError.Create(4, Format('the archive needs a newer ' +
        'OSREP (extension %d)', [LongWord(Buf[0]) + LongWord(Buf[1]) shl 8]));
    if FHasLimits <> (GetU32LE(Buf, 0) and $FFFF <> OsrepExtLimits) then
      DataError('the limits of the archive are not its first section');
    if not FHasLimits then
    begin
      if (GetU32LE(Buf, 0) <> OsrepExtLimits or (1 shl 16)) or
         (N <> OsrepExtLimitsSize) then
        DataError('bad section with the limits of the archive');
      ReadExact(FStream, Buf[0], OsrepExtLimitsSize, 'extension area');
      FHasLimits := True;
      FMaxOrig := GetU32LE(Buf, 0);
      FMaxPatch := GetU32LE(Buf, 4);
      FMaxDist := GetU64LE(Buf, 8);
      if FMaxOrig > OsrepV8MaxBlock then
        DataError('the archive declares blocks over 256 MiB');
      Inc(P, 8 + Int64(N));
      Continue;
    end;
    Inc(P, 8 + Int64(N));
  end;
  Inc(Pos, Int64(Size) + 8);
end;

{ statsize: v7 has no records; in v8 it is the size of the patches, which has
  a limit so that a small block cannot ask for much memory }
procedure TArchiveReader.CheckPatchBytes(I: Int64; const BH: TBlockHeader);
begin
  if BH.LiteralBytes > BH.OrigSize then
    DataError(Format('block %d: more literals than bytes', [I]));
  if not FIsV8 then
  begin
    if BH.StatSize <> 0 then
      DataError(Format('block %d: v7 block with records', [I]));
  end
  else if QWord(BH.StatSize) >
     2 * QWord(BH.OrigSize - BH.LiteralBytes) + 10 then
    DataError(Format('block %d: too many patch bytes', [I]));
  if FHasLimits and ((BH.OrigSize > FMaxOrig) or (BH.StatSize > FMaxPatch))
  then
    DataError(Format('block %d: over the limits of the archive', [I]));
end;

{ v7 match table: match_count u64, then match_count gaps, lengths and
  distances (LEB128 varints, column after column), then a CRC-32C of
  everything before it.  Matches are in destination order: dst = end of the
  previous match + gap, src = dst - distance. }
procedure TArchiveReader.LoadMatchTable(TableStart: Int64);
var
  Buf: array[0..65535] of Byte;
  CountBytes: array[0..7] of Byte;
  Crc, Stored: LongWord;
  Left, Pos, Limit: Int64;
  Chunk: SizeInt;
  Count, J: QWord;
  Col: Integer;
  Cur: TV7Column;
  It: TV7Matches;
  V: QWord;
begin
  FMatchCount := 0;
  FMatchBytes := 0;
  if (FFooter.StatSize < 12) or (FFooter.StatSize > QWord(High(Int64))) then
    DataError('bad match table size');
  Limit := TableStart + Int64(FFooter.StatSize) - 4;
  { the table is read in passes from the archive, never held whole }
  Crc := 0;
  Pos := TableStart;
  FStream.Position := Pos;
  Left := Limit - TableStart;
  while Left > 0 do
  begin
    Chunk := SizeOf(Buf);
    if Left < Chunk then
      Chunk := SizeInt(Left);
    ReadExact(FStream, Buf[0], Chunk, 'match table');
    Crc := Crc32CUpdate(Crc, Buf[0], Chunk);
    Dec(Left, Chunk);
  end;
  ReadExact(FStream, Buf[0], 4, 'match table CRC');
  Stored := LongWord(Buf[0]) or (LongWord(Buf[1]) shl 8) or
    (LongWord(Buf[2]) shl 16) or (LongWord(Buf[3]) shl 24);
  if Crc <> Stored then
    DataError('match table CRC mismatch');
  FStream.Position := TableStart;
  ReadExact(FStream, CountBytes[0], 8, 'match count');
  Count := 0;
  for Col := 7 downto 0 do
    Count := (Count shl 8) or CountBytes[Col];
  { every varint takes at least one byte }
  if Count > (FFooter.StatSize - 12) div 3 then
    DataError('match count does not fit in the table');

  { where each column starts: one pass over the varints }
  FColStart[0] := TableStart + 8;
  Cur := TV7Column.Create(FStream, FColStart[0], Limit);
  try
    for Col := 0 to 2 do
    begin
      J := 0;
      while J < Count do
      begin
        if not Cur.ReadVarint(V) then
          DataError('bad varint in the match table');
        Inc(J);
      end;
      FColStart[Col + 1] := Cur.Offset;
    end;
  finally
    Cur.Free;
  end;
  if FColStart[3] <> Limit then
    DataError('match table has bytes after the last column');

  { the match rules (destination order, inside the data) }
  It := TV7Matches.Create(FStream, FColStart, Count, FHeader.OriginalSize);
  try
    while It.Valid do
    begin
      if FHasLimits and (It.Dst - It.Src > FMaxDist) then
        DataError('a match is farther than the limit of the archive');
      Inc(FMatchBytes, It.Len);
      It.Next;
    end;
  finally
    It.Free;
  end;
  FMatchCount := Count;
end;

{ v7 decoder.  The matches are known up front, so the decoder keeps, of the
  bytes already written, only the pages a later match still copies from:
  page k (PageSize bytes) is needed until the largest end of the matches
  whose source touches it, and it is stored only while that end lies past
  the current block.  The current block is decoded in its own buffer.
  Measured on the scoreboard corpora (default -m6): 7 MB of pages for the
  584 MB game tar, where the window from the oldest pending source took
  427 MB. }
procedure TArchiveReader.DecodeV7(OutStream: TStream; out Data: TBytes;
  Target: PByte);
var
  I: LongWord;
  Pos: Int64;
  Buf, Digest, Blk, Tmp: TBytes;
  BlkP: PByte;
  BH: TBlockHeader;
  PayloadLen: QWord;
  CrcBytes: array[0..3] of Byte;
  BlockStart, BlockEnd, P, RunEnd, SrcAbs, E, Gran, PageSize, NPagesQ: QWord;
  BlocksCrc: LongWord;
  PageShift: Integer;
  PageRel: array of QWord;          { 0: never needed }
  PagePtr: array of PByte;
  BucketHead, PageNext: array of SizeInt;
  NPages, NBuckets, FreeBucket, Pg, PgA, PgB, J: SizeInt;
  It: TV7Matches;
  MaxOrig, SumLit: QWord;
  Lit: TV7Column;
  Crc: LongWord;
  MatchesLeft: Boolean;
  K, Run, LitPos, SrcOff, DstOff, L, Chunk, Off: SizeInt;
  { v8: the patches of the block.  Patches is how many are left, SkipLeft
    the matched bytes before the next one }
  Pat: TBytes;
  MaxPat: QWord;
  Patches, SkipLeft: QWord;
  SkipPos, ValPos, PatW: SizeInt;
  NextStep: Int64;
  BlockEnds: array of QWord;
  Back: TOsrepReadBack;

  { the decode below, without the data: the most bytes it holds at once
    (pages kept for later matches, the block, the page and bucket arrays) }
  function V7PeakMemory: QWord;
  var
    Held: array of Boolean;
    Live, Peak, BS, BE: QWord;
    B: SizeInt;
    X, Fb: SizeInt;
  begin
    SetLength(Held, NPages);
    for X := 0 to NPages - 1 do
      Held[X] := False;
    Live := 0;
    Peak := 0;
    Fb := 0;
    BS := 0;
    for B := 0 to Length(BlockEnds) - 1 do
    begin
      BE := BlockEnds[B];
      if BE > BS then
        for X := SizeInt(BS shr PageShift) to SizeInt((BE - 1) shr PageShift) do
          if (PageRel[X] > BE) and not Held[X] then
          begin
            Held[X] := True;
            Inc(Live);
          end;
      if Live > Peak then
        Peak := Live;
      BS := BE;
      while (Fb < NBuckets) and (QWord(Fb + 1) * Gran <= BS) do
      begin
        X := BucketHead[Fb];
        while X >= 0 do
        begin
          if Held[X] then
          begin
            Held[X] := False;
            Dec(Live);
          end;
          X := PageNext[X];
        end;
        Inc(Fb);
      end;
    end;
    Result := Peak * PageSize + MaxOrig + MaxPat + QWord(NPages) * 32 +
      QWord(NBuckets) * 8;
  end;

  function PatVarint(var At: SizeInt): QWord;
  var
    B: Byte;
    Sh: Integer;
  begin
    Result := 0;
    Sh := 0;
    repeat
      if At >= Length(Pat) then
        DataError(Format('block %d: the patches end too soon', [I]));
      B := Pat[At];
      Inc(At);
      if (Sh = 63) and (B > 1) then
        DataError(Format('block %d: bad varint in the patches', [I]));
      Result := Result or (QWord(B and $7F) shl Sh);
      Inc(Sh, 7);
    until B < $80;
  end;

  { reads the patch area and leaves the first skip in SkipLeft }
  procedure StartPatches(Size: SizeInt);   { from MemLen }
  var
    X: QWord;
  begin
    Patches := 0;
    SkipLeft := 0;
    Pat := nil;
    if Size = 0 then
      Exit;
    SetLength(Pat, Size);
    if not Lit.ReadBytes(Pat[0], Size, Crc) then
      DataError(Format('block %d: payload past end of block area', [I]));
    SkipPos := 0;
    Patches := PatVarint(SkipPos);
    { a skip and a value take a byte each, or more; a count of 0 is there
      for the alignment of the literals }
    if Patches > QWord(Size - SkipPos) div 2 then
      DataError(Format('block %d: bad patch count', [I]));
    ValPos := SkipPos;
    X := Patches;
    while X > 0 do
    begin
      PatVarint(ValPos);
      Dec(X);
    end;
    if Patches > 0 then
      SkipLeft := PatVarint(SkipPos);
  end;

  { the W bytes at BlkP + At are the source's: adds the next value }
  procedure ApplyPatch(At, W: SizeInt);
  var
    T: SizeInt;
    C: LongWord;
  begin
    if ValPos + W > Length(Pat) then
      DataError(Format('block %d: the patches end too soon', [I]));
    C := 0;
    for T := 0 to W - 1 do
    begin
      C := C + BlkP[At + T] + Pat[ValPos + T];
      BlkP[At + T] := Byte(C and $FF);
      C := C shr 8;
    end;
    Inc(ValPos, W);
    Dec(Patches);
    if Patches > 0 then
      SkipLeft := PatVarint(SkipPos);
  end;

  procedure FreeAllPages;
  var
    X: SizeInt;
  begin
    for X := 0 to High(PagePtr) do
      if PagePtr[X] <> nil then
      begin
        FreeMem(PagePtr[X]);
        PagePtr[X] := nil;
      end;
  end;

begin
  Data := nil;
  Back := nil;
  if (Target = nil) and (OutStream is TOsrepReadBack) then
    Back := TOsrepReadBack(OutStream);
  { Before any allocation sized by the header's original_size: the block
    headers must add up to it and fit in the block area, and the literals
    and matches must cover it exactly, so a forged size cannot make the
    output, the block buffer or the pages (or their arrays) huge. }
  Pos := FBlocksStart;
  SetLength(Buf, OsrepBlockHeaderSize);
  P := 0;
  MaxOrig := 0;
  MaxPat := 0;
  SumLit := 0;
  for I := 1 to FHeader.BlockCount do
  begin
    if Pos + OsrepBlockHeaderSize > FDataEnd then
      DataError(Format('block %d: header past end of block area', [Int64(I)]));
    FStream.Position := Pos;
    ReadExact(FStream, Buf[0], OsrepBlockHeaderSize,
      Format('block %d header', [Int64(I)]));
    BH.LiteralBytes := GetU32LE(Buf, 0);
    BH.OrigSize := GetU32LE(Buf, 4);
    BH.StatSize := GetU32LE(Buf, 8);
    CheckPatchBytes(Int64(I), BH);
    if QWord(BH.StatSize) > MaxPat then
      MaxPat := QWord(BH.StatSize);
    PayloadLen := QWord(FHeader.HashSize) + QWord(BH.LiteralBytes) +
      QWord(BH.StatSize);
    if PayloadLen > QWord(FDataEnd - Pos - OsrepBlockHeaderSize) then
      DataError(Format('block %d: payload past end of block area', [Int64(I)]));
    Inc(Pos, OsrepBlockHeaderSize + Int64(PayloadLen));
    Inc(SumLit, QWord(GetU32LE(Buf, 0)));
    Inc(P, QWord(GetU32LE(Buf, 4)));
    if QWord(GetU32LE(Buf, 4)) > MaxOrig then
      MaxOrig := QWord(GetU32LE(Buf, 4));
    if (FMemLimit > 0) and (Back = nil) and (Target = nil) then
    begin
      if I = 1 then
        SetLength(BlockEnds, FHeader.BlockCount);
      BlockEnds[I - 1] := P;
    end;
  end;
  if P <> FHeader.OriginalSize then
    DataError(Format('original size mismatch: header %d, blocks %d',
      [FHeader.OriginalSize, P]));
  { table order: the matches do not overlap and end inside the data }
  if SumLit <> FHeader.OriginalSize - FMatchBytes then
    DataError(Format('the literals (%d) and matches (%d) do not add up to ' +
      'the original size (%d)', [SumLit, FMatchBytes, FHeader.OriginalSize]));
  if (OutStream = nil) and (Target = nil) then
  begin
    if FHeader.OriginalSize > QWord(High(SizeInt)) then
      DataError('original size does not fit in memory');
    SetLength(Data, MemLen(FHeader.OriginalSize));
  end;

  { pages: 4 KiB, larger for huge inputs so the arrays stay small }
  PageShift := 12;
  while (FHeader.OriginalSize shr PageShift) > (QWord(1) shl 22) do
    Inc(PageShift);
  PageSize := QWord(1) shl PageShift;
  NPagesQ := FHeader.OriginalSize shr PageShift;
  if (FHeader.OriginalSize and (PageSize - 1)) <> 0 then
    Inc(NPagesQ);
  if NPagesQ > QWord(High(SizeInt) div 16) then
    DataError('original size does not fit in memory');
  NPages := SizeInt(NPagesQ);
  { in place (Target): every source is already in Target, no pages; Back
    reads them from the output }
  if (Target <> nil) or (Back <> nil) then
    NPages := 0;
  SetLength(PageRel, NPages);
  SetLength(PagePtr, NPages);
  for Pg := 0 to NPages - 1 do
  begin
    PageRel[Pg] := 0;
    PagePtr[Pg] := nil;
  end;
  It := nil;
  if (Target = nil) and (Back = nil) then
    It := TV7Matches.Create(FStream, FColStart, FMatchCount,
      FHeader.OriginalSize);
  try
    while (It <> nil) and It.Valid do
    begin
      E := It.Dst + It.Len;
      PgA := SizeInt(It.Src shr PageShift);
      PgB := SizeInt((It.Src + It.Len - 1) shr PageShift);
      { the match reads page Pg for the last time when the output reaches
        the byte copied from the page's end; only its last page is needed to
        the end of the match (a long run would keep everything it wrote) }
      for Pg := PgA to PgB do
      begin
        P := E;
        if Pg < PgB then
          P := It.Dst + (QWord(Pg) + 1) shl PageShift - It.Src;
        if PageRel[Pg] < P then
          PageRel[Pg] := P;
      end;
      It.Next;
    end;
  finally
    It.Free;
  end;
  { release buckets: page k is freed once the decoded size reaches the end
    of the bucket its PageRel falls in (at most one bucket late) }
  Gran := QWord(FHeader.MaxMatch);
  if Gran < PageSize then
    Gran := PageSize;
  NBuckets := SizeInt(FHeader.OriginalSize div Gran) + 1;
  if (Target <> nil) or (Back <> nil) then
    NBuckets := 0;
  SetLength(BucketHead, NBuckets);
  SetLength(PageNext, NPages);
  for J := 0 to NBuckets - 1 do
    BucketHead[J] := -1;
  for Pg := NPages - 1 downto 0 do
    if PageRel[Pg] > 0 then
    begin
      J := SizeInt((PageRel[Pg] - 1) div Gran);
      PageNext[Pg] := BucketHead[J];
      BucketHead[J] := Pg;
    end;
  FreeBucket := 0;
  if Back <> nil then
    CheckMem(ReadBackMemory(MaxOrig, MaxPat))
  else if (FMemLimit > 0) and (Target = nil) then
    CheckMem(V7PeakMemory);

  Lit := TV7Column.Create(FStream, 0, 0);
  It := nil;
  try
    It := TV7Matches.Create(FStream, FColStart, FMatchCount,
      FHeader.OriginalSize);
    BlocksCrc := 0;
    FSumOrig := 0;
    BlockStart := 0;
    Pos := FBlocksStart;
    SetLength(Buf, OsrepBlockHeaderSize);
    { the block buffer once, at the largest block (resizing it per block
      leaves the heap holding more); the digest and literals are read
      straight into place through Lit, without a payload buffer }
    if Target = nil then
    begin
      MemLen(MaxPat);   { a clean error before anything is written }
      SetLength(Blk, MemLen(MaxOrig));
    end;
    SetLength(Digest, FHeader.HashSize);
    for I := 1 to FHeader.BlockCount do
    begin
      if Pos + OsrepBlockHeaderSize > FDataEnd then
        DataError(Format('block %d: header past end of block area', [I]));
      FStream.Position := Pos;
      ReadExact(FStream, Buf[0], OsrepBlockHeaderSize,
        Format('block %d header', [I]));
      Inc(Pos, OsrepBlockHeaderSize);
      BH.LiteralBytes := GetU32LE(Buf, 0);
      BH.OrigSize := GetU32LE(Buf, 4);
      BH.StatSize := GetU32LE(Buf, 8);
      BH.BlockCrc := GetU32LE(Buf, 12);
      CheckPatchBytes(Int64(I), BH);
      MemLen(BH.OrigSize);   { it raises: 2 GiB or more in a 32-bit program }
      if QWord(BH.OrigSize) > FHeader.OriginalSize - BlockStart then
        DataError(Format('block %d: block extends past the original data', [I]));
      if (FMaxOutput > 0) and
         (BlockStart + QWord(BH.OrigSize) > FMaxOutput) then
        raise EOsrepError.Create(6, 'original size exceeds max_output');
      PayloadLen := QWord(FHeader.HashSize) + QWord(BH.LiteralBytes) +
        QWord(BH.StatSize);
      if PayloadLen > QWord(FDataEnd - Pos) then
        DataError(Format('block %d: payload past end of block area', [I]));
      Lit.Reset(Pos, Pos + Int64(PayloadLen));
      Inc(Pos, Int64(PayloadLen));
      Crc := 0;
      if FHeader.HashSize > 0 then
        if not Lit.ReadBytes(Digest[0], FHeader.HashSize, Crc) then
          DataError(Format('block %d: payload past end of block area', [I]));
      StartPatches(MemLen(BH.StatSize));

      BlockEnd := BlockStart + QWord(BH.OrigSize);
      if Target <> nil then
        BlkP := Target + BlockStart
      else if Length(Blk) > 0 then
        BlkP := @Blk[0]
      else
        BlkP := nil;
      LitPos := 0;
      K := 0;
      NextStep := 0;
      while K < SizeInt(BH.OrigSize) do
      begin
        P := BlockStart + QWord(K);
        if K >= NextStep then
        begin
          OsrepStep(1, 1, P, FHeader.OriginalSize);
          NextStep := K + (1 shl 20);
        end;
        while It.Valid and (It.Dst + It.Len <= P) do
          It.Next;
        if It.Valid and (It.Dst <= P) then
        begin
          RunEnd := It.Dst + It.Len;
          if RunEnd > BlockEnd then
            RunEnd := BlockEnd;
          Run := SizeInt(RunEnd - P);
          SrcAbs := It.Src + (P - It.Dst);
          { v8: up to the next patch, or the patch alone: copied from the
            source like the rest, and then the value is added }
          PatW := 0;
          if Patches > 0 then
            if SkipLeft = 0 then
            begin
              PatW := 4;
              if PatW > Run then
                PatW := Run;
              if QWord(PatW) > It.Dst - It.Src then
                PatW := SizeInt(It.Dst - It.Src);
              Run := PatW;
            end
            else
            begin
              if QWord(Run) > SkipLeft then
                Run := SizeInt(SkipLeft);
              Dec(SkipLeft, QWord(Run));
            end;
          DstOff := K;
          L := Run;
          { in place: the part before this block is already in Target }
          if (Target <> nil) and (L > 0) and (SrcAbs < BlockStart) then
          begin
            Chunk := L;
            if QWord(Chunk) > BlockStart - SrcAbs then
              Chunk := SizeInt(BlockStart - SrcAbs);
            Move(Target[SrcAbs], BlkP[DstOff], Chunk);
            Inc(SrcAbs, QWord(Chunk));
            Inc(DstOff, Chunk);
            Dec(L, Chunk);
          end;
          { or in the output }
          if (Back <> nil) and (L > 0) and (SrcAbs < BlockStart) then
          begin
            Chunk := L;
            if QWord(Chunk) > BlockStart - SrcAbs then
              Chunk := SizeInt(BlockStart - SrcAbs);
            Back.ReadBack(SrcAbs, @BlkP[DstOff], Chunk);
            Inc(SrcAbs, QWord(Chunk));
            Inc(DstOff, Chunk);
            Dec(L, Chunk);
          end;
          { the part of the source before this block comes from the pages }
          while (L > 0) and (SrcAbs < BlockStart) do
          begin
            Pg := SizeInt(SrcAbs shr PageShift);
            Off := SizeInt(SrcAbs and (PageSize - 1));
            Chunk := SizeInt(PageSize) - Off;
            if Chunk > L then
              Chunk := L;
            if QWord(Chunk) > BlockStart - SrcAbs then
              Chunk := SizeInt(BlockStart - SrcAbs);
            if PagePtr[Pg] = nil then
              DataError('match source is outside the decode window');
            Move(PagePtr[Pg][Off], BlkP[DstOff], Chunk);
            Inc(SrcAbs, QWord(Chunk));
            Inc(DstOff, Chunk);
            Dec(L, Chunk);
          end;
          { the rest from this block, maybe overlapping the destination }
          if L > 0 then
          begin
            SrcOff := SizeInt(SrcAbs - BlockStart);
            if DstOff - SrcOff >= L then
              Move(BlkP[SrcOff], BlkP[DstOff], L)
            else
              for J := 0 to L - 1 do
                BlkP[DstOff + J] := BlkP[SrcOff + J];
          end;
          if PatW > 0 then
            ApplyPatch(K, PatW);
        end
        else
        begin
          RunEnd := BlockEnd;
          if It.Valid and (It.Dst < RunEnd) then
            RunEnd := It.Dst;
          Run := SizeInt(RunEnd - P);
          if LitPos + Run > SizeInt(BH.LiteralBytes) then
            DataError(Format('block %d: not enough literal bytes', [I]));
          if (Run > 0) and not Lit.ReadBytes(BlkP[K], Run, Crc) then
            DataError(Format('block %d: not enough literal bytes', [I]));
          Inc(LitPos, Run);
        end;
        Inc(K, Run);
      end;
      if LitPos <> SizeInt(BH.LiteralBytes) then
        DataError(Format('block %d: literal bytes left over', [I]));
      if (Patches > 0) or ((Length(Pat) > 0) and (ValPos <> Length(Pat))) then
        DataError(Format('block %d: patches left over', [I]));

      if Crc <> BH.BlockCrc then
        DataError(Format('block %d: CRC mismatch', [I]));
      PutU32LE(CrcBytes, 0, BH.BlockCrc);
      BlocksCrc := Crc32CUpdate(BlocksCrc, CrcBytes[0], 4);
      if (Target <> nil) and (FHeader.HashSize > 0) then
      begin
        { the digest functions take a TBytes }
        SetLength(Tmp, MemLen(BH.OrigSize));
        if BH.OrigSize > 0 then
          Move(BlkP[0], Tmp[0], BH.OrigSize);
        if not VerifyBlockDigest(FVhash, FHeader.HashId, FSeed, Tmp, 0,
          BH.OrigSize, Digest) then
          DataError(Format('block %d: digest mismatch', [I]));
        Tmp := nil;
      end
      else if (Target = nil) and not VerifyBlockDigest(FVhash, FHeader.HashId, FSeed,
        Blk, 0, BH.OrigSize, Digest) then
        DataError(Format('block %d: digest mismatch', [I]));
      if (BH.OrigSize > 0) and (Target = nil) then
      begin
        if OutStream <> nil then
          StreamWriteAll(OutStream, @Blk[0], BH.OrigSize)
        else
          Move(Blk[0], Data[SizeInt(BlockStart)], BH.OrigSize);
      end;

      { store the pages of this block that a later block still needs }
      if (BH.OrigSize > 0) and (NPages > 0) then
      begin
        PgA := SizeInt(BlockStart shr PageShift);
        PgB := SizeInt((BlockEnd - 1) shr PageShift);
        for Pg := PgA to PgB do
          if PageRel[Pg] > BlockEnd then
          begin
            if PagePtr[Pg] = nil then
              PagePtr[Pg] := GetMem(SizeInt(PageSize));
            P := QWord(Pg) shl PageShift;
            if P < BlockStart then
              P := BlockStart;
            E := (QWord(Pg) + 1) shl PageShift;
            if E > BlockEnd then
              E := BlockEnd;
            Move(Blk[SizeInt(P - BlockStart)],
              PagePtr[Pg][SizeInt(P and (PageSize - 1))], SizeInt(E - P));
          end;
      end;
      BlockStart := BlockEnd;
      Inc(FSumOrig, QWord(BH.OrigSize));

      { free the pages no later match copies from }
      while (FreeBucket < NBuckets) and
            (QWord(FreeBucket + 1) * Gran <= BlockStart) do
      begin
        Pg := BucketHead[FreeBucket];
        while Pg >= 0 do
        begin
          if PagePtr[Pg] <> nil then
          begin
            FreeMem(PagePtr[Pg]);
            PagePtr[Pg] := nil;
          end;
          Pg := PageNext[Pg];
        end;
        Inc(FreeBucket);
      end;
    end;
    while It.Valid and (It.Dst + It.Len <= BlockStart) do
      It.Next;
    MatchesLeft := It.Valid;
  finally
    It.Free;
    Lit.Free;
    FreeAllPages;
  end;

  if Pos <> FDataEnd then
    DataError('there is data between the last block and the footer');
  if FSumOrig <> FHeader.OriginalSize then
    DataError(Format('original size mismatch: header %d, blocks %d',
      [FHeader.OriginalSize, FSumOrig]));
  if MatchesLeft then
    DataError('match table has matches past the last block');
  if BlocksCrc <> FFooter.BlocksCrc then
    DataError('blocks CRC mismatch');
  FBlocksCrc := BlocksCrc;
  OsrepStep(1, 1, FHeader.OriginalSize, FHeader.OriginalSize);
end;

procedure TArchiveReader.ReadMeta(out Meta: TBytes);
begin
  Meta := nil;
  if (FHeader.Flags and 1) = 0 then
    Exit;
  if FFooter.MetaSize < OsrepMetaMinSize then
    DataError('dup meta is too short');
  if QWord(FFooter.MetaSize) > QWord(High(SizeInt)) then
    DataError('dup meta is too large');
  SetLength(Meta, MemLen(FFooter.MetaSize));
  FStream.Position := Int64(FFooter.MetaOffset);
  ReadExact(FStream, Meta[0], Length(Meta), 'dup meta');
end;

procedure CheckMeta(const Meta: TBytes);
var
  Stored, Calculated: LongWord;
begin
  if GetU32LE(Meta, 0) <> OsrepMagicMeta then
    DataError('dup meta magic is not DUPR');
  if GetU32LE(Meta, 4) <> 1 then
    DataError('unsupported dup meta version');
  Stored := GetU32LE(Meta, Length(Meta) - 4);
  Calculated := Crc32C(Meta, 0, Length(Meta) - 4);
  if Stored <> Calculated then
    DataError('dup meta CRC mismatch');
end;

procedure TArchiveReader.ValidateMeta;
var
  Meta: TBytes;
begin
  if (FHeader.Flags and 1) = 0 then
    Exit;
  ReadMeta(Meta);
  CheckMeta(Meta);
end;

procedure AppendChunk(var Dest: TBytes; const Src: TBytes;
  SrcOffset, Len: SizeInt);
begin
  if Len <= 0 then
    Exit;
  SetLength(Dest, Length(Dest) + Len);
  Move(Src[SrcOffset], Dest[Length(Dest) - Len], Len);
end;

function TArchiveReader.DupOutputSize: QWord;
var
  Meta: TBytes;
  Pos, MetaEnd: SizeInt;
  ChunkCount, UniqueCount, I: QWord;
  Tag: Byte;
  Len: LongWord;
  Idx: QWord;
  UniqueLens: array of LongWord;
  Total, Body: QWord;
begin
  CheckMem(QWord(FFooter.MetaSize) * 3);
  ReadMeta(Meta);
  if Length(Meta) < 24 + 4 then
    DataError('dup meta is too short');
  CheckMeta(Meta);   { its CRC too: damage must not change the size }
  ChunkCount := GetU64LE(Meta, 8);
  UniqueCount := GetU64LE(Meta, 16);
  Pos := 24;
  MetaEnd := Length(Meta) - 4;
  SetLength(UniqueLens, 0);
  Total := 0;
  Body := 0;
  I := 0;
  while I < ChunkCount do
  begin
    if Pos >= MetaEnd then
      DataError('dup meta is truncated');
    Tag := Meta[Pos];
    Inc(Pos);
    if Tag = 0 then
    begin
      if Pos + 4 > MetaEnd then
        DataError('dup meta has a truncated unique chunk');
      Len := GetU32LE(Meta, Pos);
      Inc(Pos, 4);
      if QWord(Length(UniqueLens)) >= UniqueCount then
        DataError('dup meta has too many unique chunks');
      SetLength(UniqueLens, Length(UniqueLens) + 1);
      UniqueLens[High(UniqueLens)] := Len;
      if Total > High(QWord) - QWord(Len) then
        DataError('dup output size overflows 64 bits');
      Inc(Total, Len);
      Inc(Body, Len);
    end
    else if Tag = 1 then
    begin
      if not ReadVarint(Meta, Pos, MetaEnd, Idx) then
        DataError('dup meta has a bad chunk reference');
      if Idx >= QWord(Length(UniqueLens)) then
        DataError('dup chunk reference points to an undefined chunk');
      if Total > High(QWord) - QWord(UniqueLens[SizeInt(Idx)]) then
        DataError('dup output size overflows 64 bits');
      Inc(Total, UniqueLens[SizeInt(Idx)]);
    end
    else
      DataError(Format('unknown dup chunk tag %d', [Tag]));
    Inc(I);
  end;
  if Pos <> MetaEnd then
    DataError('dup meta has trailing bytes');
  if QWord(Length(UniqueLens)) <> UniqueCount then
    DataError('dup unique chunk count mismatch');
  { before the caller allocates Total bytes }
  if Body <> FHeader.OriginalSize then
    DataError('dup unique chunks do not add up to the body size');
  Result := Total;
end;

procedure TArchiveReader.RestoreDupCore(const Body: TBytes; BodyFile: TStream;
  BodySize: QWord; OutStream: TStream; out Output: TBytes);
var
  Meta: TBytes;
  Pos, MetaEnd, UCount: SizeInt;
  ChunkCount, UniqueCount, I, BodyPos, OutPos: QWord;
  Tag: Byte;
  Len: LongWord;
  Idx: QWord;
  UniqueOff: array of QWord;
  UniqueLen: array of LongWord;
  Total: QWord;
  ChunkBuf: TBytes;

  procedure EmitSlice(Off: QWord; Len: LongWord);
  begin
    if Len = 0 then
      Exit;
    if BodyFile <> nil then
    begin
      if QWord(Length(ChunkBuf)) < QWord(Len) then
        SetLength(ChunkBuf, MemLen(Len));
      BodyFile.Position := Int64(Off);
      StreamReadAll(BodyFile, @ChunkBuf[0], Len);
      if OutStream <> nil then
        StreamWriteAll(OutStream, @ChunkBuf[0], Len)
      else
        Move(ChunkBuf[0], Output[SizeInt(OutPos)], Len);
    end
    else if OutStream <> nil then
      StreamWriteAll(OutStream, @Body[SizeInt(Off)], Len)
    else
      Move(Body[SizeInt(Off)], Output[SizeInt(OutPos)], Len);
    Inc(OutPos, QWord(Len));
  end;

begin
  Output := nil;
  ReadMeta(Meta);
  if Length(Meta) < 24 + 4 then
    DataError('dup meta is too short');
  if GetU32LE(Meta, 0) <> OsrepMagicMeta then
    DataError('dup meta magic is not DUPR');
  if GetU32LE(Meta, 4) <> 1 then
    DataError('unsupported dup meta version');
  ChunkCount := GetU64LE(Meta, 8);
  UniqueCount := GetU64LE(Meta, 16);
  if UniqueCount > QWord(High(SizeInt)) then
    DataError('dup meta has too many unique chunks');
  Total := DupOutputSize;
  if (FMaxOutput > 0) and (Total > FMaxOutput) then
    raise EOsrepError.Create(6, 'dup output exceeds max_output');
  if OutStream = nil then
  begin
    if Total > QWord(High(SizeInt)) then
      DataError('dup output does not fit in memory');
    SetLength(Output, MemLen(Total));
  end;

  SetLength(UniqueOff, MemLen(UniqueCount));
  SetLength(UniqueLen, MemLen(UniqueCount));
  Pos := 24;
  MetaEnd := Length(Meta) - 4;
  BodyPos := 0;
  OutPos := 0;
  UCount := 0;

  I := 0;
  while I < ChunkCount do
  begin
    if Pos >= MetaEnd then
      DataError('dup meta is truncated');
    Tag := Meta[Pos];
    Inc(Pos);
    if Tag = 0 then
    begin
      if Pos + 4 > MetaEnd then
        DataError('dup meta has a truncated unique chunk');
      Len := GetU32LE(Meta, Pos);
      Inc(Pos, 4);
      if BodyPos + QWord(Len) > BodySize then
        DataError('dup body is shorter than its unique chunks');
      if OutPos + QWord(Len) > Total then
        DataError('dup output is longer than its meta');
      if UCount >= SizeInt(UniqueCount) then
        DataError('dup meta has too many unique chunks');
      { unique chunks are a slice of the body; keep the offset, not a copy }
      UniqueOff[UCount] := BodyPos;
      UniqueLen[UCount] := Len;
      EmitSlice(BodyPos, Len);
      Inc(BodyPos, QWord(Len));
      Inc(UCount);
    end
    else if Tag = 1 then
    begin
      if not ReadVarint(Meta, Pos, MetaEnd, Idx) then
        DataError('dup meta has a bad chunk reference');
      if Idx >= QWord(UCount) then
        DataError('dup chunk reference points to an undefined chunk');
      Len := UniqueLen[SizeInt(Idx)];
      if OutPos + QWord(Len) > Total then
        DataError('dup output is longer than its meta');
      EmitSlice(UniqueOff[SizeInt(Idx)], Len);
    end
    else
      DataError(Format('unknown dup chunk tag %d', [Tag]));
    Inc(I);
  end;

  if Pos <> MetaEnd then
    DataError('dup meta has trailing bytes');
  if BodyPos <> BodySize then
    DataError('dup body has trailing bytes');
  if QWord(UCount) <> UniqueCount then
    DataError('dup unique chunk count mismatch');
  if OutPos <> Total then
    DataError('dup output is shorter than its meta');
end;

type
  { Takes the body of a -dup archive in order and writes the original: a
    unique chunk as it comes, a repeated one from what is already written.
    AMeta has passed DupOutputSize. }
  TDupOutput = class(TStream)
  private
    FOut: TOsrepReadBack;
    FMeta, FBuf: TBytes;
    FPos: SizeInt;
    FChunks, FOutPos: QWord;
    FLeft: LongWord;               { of the unique chunk being written }
    FOff: array of QWord;
    FLen: array of LongWord;
    FCount: SizeInt;
    procedure Next;
  public
    constructor Create(AOut: TOsrepReadBack; const AMeta: TBytes);
    function Read(var Buffer; Count: LongInt): LongInt; override;
    function Write(const Buffer; Count: LongInt): LongInt; override;
    procedure Finish;
  end;

constructor TDupOutput.Create(AOut: TOsrepReadBack; const AMeta: TBytes);
var
  N: SizeInt;
begin
  inherited Create;
  FOut := AOut;
  FMeta := AMeta;
  FChunks := GetU64LE(FMeta, 8);
  N := MemLen(GetU64LE(FMeta, 16));
  FPos := 24;
  SetLength(FOff, N);
  SetLength(FLen, N);
  SetLength(FBuf, 1 shl 16);
end;

function TDupOutput.Read(var Buffer; Count: LongInt): LongInt;
begin
  Result := 0;
end;

{ up to the next unique chunk that is not empty, or the end of the list }
procedure TDupOutput.Next;
var
  Idx, Off: QWord;
  Len: LongWord;
  N: LongInt;
begin
  while (FLeft = 0) and (FChunks > 0) do
  begin
    Dec(FChunks);
    Inc(FPos);
    if FMeta[FPos - 1] = 0 then
    begin
      FLeft := GetU32LE(FMeta, FPos);
      Inc(FPos, 4);
      FOff[FCount] := FOutPos;
      FLen[FCount] := FLeft;
      Inc(FCount);
      Continue;
    end;
    if not ReadVarint(FMeta, FPos, Length(FMeta) - 4, Idx) or
       (Idx >= QWord(FCount)) then
      DataError('dup meta has a bad chunk reference');
    Off := FOff[SizeInt(Idx)];
    Len := FLen[SizeInt(Idx)];
    while Len > 0 do
    begin
      OsrepCheckCancel;
      N := Length(FBuf);
      if Len < LongWord(N) then
        N := LongInt(Len);
      FOut.ReadBack(Off, @FBuf[0], N);
      FOut.WriteBuffer(FBuf[0], N);
      Inc(Off, QWord(N));
      Inc(FOutPos, QWord(N));
      Dec(Len, LongWord(N));
    end;
  end;
end;

function TDupOutput.Write(const Buffer; Count: LongInt): LongInt;
var
  N: LongInt;
begin
  Result := 0;
  while Result < Count do
  begin
    Next;
    if FLeft = 0 then
      DataError('dup body has trailing bytes');
    N := Count - Result;
    if LongWord(N) > FLeft then
      N := LongInt(FLeft);
    FOut.WriteBuffer((PByte(@Buffer) + Result)^, N);
    Inc(Result, N);
    Inc(FOutPos, QWord(N));
    Dec(FLeft, LongWord(N));
  end;
end;

procedure TDupOutput.Finish;
begin
  Next;
  if FLeft > 0 then
    DataError('dup body is shorter than its unique chunks');
end;

procedure TArchiveReader.RestoreDup(const Body: TBytes; out Output: TBytes);
begin
  RestoreDupCore(Body, nil, QWord(Length(Body)), nil, Output);
end;

procedure TArchiveReader.RestoreDupToStream(const Body: TBytes;
  OutStream: TStream);
var
  Dummy: TBytes;
begin
  RestoreDupCore(Body, nil, QWord(Length(Body)), OutStream, Dummy);
end;

procedure TArchiveReader.RestoreDupFileToStream(BodyFile: TStream;
  BodySize: QWord; OutStream: TStream);
var
  Dummy: TBytes;
begin
  RestoreDupCore(nil, BodyFile, BodySize, OutStream, Dummy);
end;

procedure SortBlockMatches(var A: TBlockMatchArray);
var
  Tmp: TBlockMatchArray;

  procedure Merge(Lo, Mid, Hi: SizeInt);
  var
    I, J, K: SizeInt;
  begin
    I := Lo;
    J := Mid + 1;
    K := Lo;
    while (I <= Mid) and (J <= Hi) do
    begin
      { stable by destination: equal destinations keep the record order. }
      if (A[I].Dst < A[J].Dst) or
         ((A[I].Dst = A[J].Dst) and (A[I].Seq <= A[J].Seq)) then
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
    while I <= Mid do
    begin
      Tmp[K] := A[I];
      Inc(I);
      Inc(K);
    end;
    while J <= Hi do
    begin
      Tmp[K] := A[J];
      Inc(J);
      Inc(K);
    end;
    for K := Lo to Hi do
      A[K] := Tmp[K];
  end;

  procedure MergeSort(Lo, Hi: SizeInt);
  var
    Mid: SizeInt;
  begin
    if Lo >= Hi then
      Exit;
    Mid := Lo + (Hi - Lo) div 2;
    MergeSort(Lo, Mid);
    MergeSort(Mid + 1, Hi);
    Merge(Lo, Mid, Hi);
  end;

begin
  if Length(A) < 2 then
    Exit;
  SetLength(Tmp, Length(A));
  MergeSort(0, High(A));
end;

{ The varints of a block's records end in a byte below 128, three a record:
  an array for the records without growing it, which takes up to 3 times
  its size }
function CountRecords(const Payload: TBytes; From, Stop: SizeInt): SizeInt;
var
  I: SizeInt;
begin
  Result := 0;
  for I := From to Stop - 1 do
    Inc(Result, Ord(Payload[I] < $80));
  Result := Result div 3;
end;

{ Parses one block's record stream.  Returns False when any match leaves its
  own block (the cross-block Future-LZ case); the caller then uses the global
  decoder.  With Collect=True the relative matches are stored for the
  block-wise decoder. }
function TArchiveReader.ParseBlockRecordsInto(const BH: TBlockHeader;
  const Payload: TBytes; BlockStart: QWord; Collect: Boolean;
  out Matches: TBlockMatchArray): Boolean;
var
  HashSize, RecStart, RecEnd, LitStart, LitEnd: SizeInt;
  P: SizeInt;
  RunningSkip, Src, Dst, Skip, Len, Dist, BlockEnd, MaxBytes: QWord;
  Count, RecIndex: SizeInt;
begin
  Matches := nil;
  HashSize := FHeader.HashSize;
  if QWord(HashSize) + QWord(BH.StatSize) + QWord(BH.LiteralBytes) <>
     QWord(Length(Payload)) then
    DataError('block payload size mismatch');
  RecStart := HashSize;
  RecEnd := RecStart + SizeInt(BH.StatSize);
  LitStart := RecEnd;
  LitEnd := LitStart + SizeInt(BH.LiteralBytes);
  if LitEnd <> Length(Payload) then
    DataError('block literal range does not match the payload');

  BlockEnd := BlockStart + QWord(BH.OrigSize);
  if BlockEnd > FHeader.OriginalSize then
    DataError('block extends past the original data');
  MaxBytes := High(QWord);
  if FHeader.OriginalSize < MaxBytes div OsrepMaxMatchFactor then
    MaxBytes := FHeader.OriginalSize * OsrepMaxMatchFactor;

  Result := True;
  Count := 0;
  RecIndex := 0;
  if Collect then
  begin
    Count := CountRecords(Payload, RecStart, RecEnd);
    MemLen(QWord(Count) * SizeOf(TBlockMatch));
    SetLength(Matches, Count);
    Count := 0;
  end;
  RunningSkip := 0;
  P := RecStart;
  while P < RecEnd do
  begin
    if not ReadVarint(Payload, P, RecEnd, Skip) then
      DataError('bad skip varint in block records');
    if not ReadVarint(Payload, P, RecEnd, Len) then
      DataError('bad match length varint in block records');
    if not ReadVarint(Payload, P, RecEnd, Dist) then
      DataError('bad distance varint in block records');

    if (Len = 0) or (Dist = 0) then
      DataError('zero match length or distance');
    if Skip > High(QWord) - RunningSkip then
      DataError('match source overflows 64 bits');
    Inc(RunningSkip, Skip);
    if RunningSkip > High(QWord) - BlockStart then
      DataError('match source overflows the output position');
    Src := BlockStart + RunningSkip;
    if Src >= FHeader.OriginalSize then
      DataError('match source is outside the original data');
    if Dist > High(QWord) - Src then
      DataError('match destination overflows 64 bits');
    Dst := Src + Dist;
    if (Len > High(QWord) - Dst) or
       (Dst + Len > FHeader.OriginalSize) then
      DataError('match destination is outside the original data');
    { counted once, in the scan before the decode }
    if not Collect then
    begin
      if Len > MaxBytes - FMatchBytes then
        DataError('the matches overlap too much: their lengths add up to ' +
          'more than ' + IntToStr(OsrepMaxMatchFactor) +
          ' times the original size');
      Inc(FMatchBytes, Len);
    end;
    if Result then
    begin
      if (Src < BlockStart) or (Dst < BlockStart) or
         (Src >= BlockEnd) or (Dst >= BlockEnd) or
         (Len > BlockEnd - Src) or (Len > BlockEnd - Dst) then
        Result := False;
    end;
    if Result and Collect then
    begin
      Matches[Count].Src := LongWord(Src - BlockStart);
      Matches[Count].Dst := LongWord(Dst - BlockStart);
      Matches[Count].Len := LongWord(Len);
      Matches[Count].Seq := LongWord(RecIndex);
      Inc(Count);
    end;
    Inc(RecIndex);
  end;
  if P <> RecEnd then
    DataError('records do not end at statsize');
  if Collect then
    SetLength(Matches, Count);
  FRecords := RecIndex;
end;

{ First pass over the block headers and records, before anything is allocated
  by a size the archive declares.
  Result: can this archive be decoded one block at a time?  True when every
  match's source and destination stay inside its own block and no two
  destinations overlap, which is what this encoder writes.  Cross-block archives (legacy Omega SREP) take the
  streaming path instead.
  Checks: the blocks add up to original_size, their literals and matches are
  enough to cover it, and the matches do not add up to much more than it
  (OsrepMaxMatchFactor), so a forged size or a pile of overlapping matches
  is refused here. }
function TArchiveReader.ScanBlockLocality: Boolean;
var
  I: LongWord;
  Pos: Int64;
  Buf, Records: TBytes;
  BH: TBlockHeader;
  PayloadLen, BlockStart, SumLit, Before: QWord;
  Matches: TBlockMatchArray;
  Need: QWord;
begin
  Result := True;
  FLocalPeak := 0;
  Pos := FBlocksStart;
  BlockStart := 0;
  SumLit := 0;
  FMatchBytes := 0;
  SetLength(Buf, OsrepBlockHeaderSize);
  for I := 1 to FHeader.BlockCount do
  begin
    if Pos + OsrepBlockHeaderSize > FDataEnd then
      DataError(Format('block %d: header past end of block area', [I]));
    FStream.Position := Pos;
    ReadExact(FStream, Buf[0], OsrepBlockHeaderSize,
      Format('block %d header', [I]));
    Inc(Pos, OsrepBlockHeaderSize);

    BH.LiteralBytes := GetU32LE(Buf, 0);
    BH.OrigSize := GetU32LE(Buf, 4);
    BH.StatSize := GetU32LE(Buf, 8);
    BH.BlockCrc := GetU32LE(Buf, 12);

    PayloadLen := QWord(FHeader.HashSize) + QWord(BH.StatSize) +
      QWord(BH.LiteralBytes);
    if PayloadLen > QWord(FDataEnd - Pos) then
      DataError(Format('block %d: payload past end of block area', [I]));
    if BH.LiteralBytes > BH.OrigSize then
      DataError(Format('block %d: more literals than bytes', [I]));
    if QWord(BH.OrigSize) > FHeader.OriginalSize - BlockStart then
      DataError(Format('block %d: block extends past the original data', [I]));

    { Future-LZ: a block whose literals do not cover it can have no records
      of its own (matches from earlier blocks cover it), and a block that is
      all literals can hold sources for later blocks; only the streaming
      path takes those. }
    if (BH.StatSize = 0) <> (BH.LiteralBytes = BH.OrigSize) then
      Result := False;

    { DecodeOneBlock: the output, its bitmap, the payload, and the matches
      twice, to sort them }
    Need := QWord(BH.OrigSize) + (QWord(BH.OrigSize) + 7) div 8 + PayloadLen;
    if BH.StatSize > 0 then
    begin
      { the digest and the records; the literals are not read here }
      BH.LiteralBytes := 0;
      if FMemLimit > 0 then
        Records := nil;
      CheckMem(FMemBase + PayloadLen - GetU32LE(Buf, 0));
      SetLength(Records, MemLen(PayloadLen - GetU32LE(Buf, 0)));
      ReadExact(FStream, Records[0], Length(Records),
        Format('block %d payload', [I]));
      Before := FMatchBytes;
      if not ParseBlockRecordsInto(BH, Records, BlockStart, False,
        Matches) then
        Result := False;
      { overlapping destinations: DecodeBlocks copies whole matches, so one
        that reads its own output could miss what another wrote over it;
        the streaming path resolves them byte by byte (format-v6.md 2.7) }
      if FMatchBytes - Before <>
         QWord(BH.OrigSize) - QWord(GetU32LE(Buf, 0)) then
        Result := False;
      Inc(Need, QWord(FRecords) * (2 * SizeOf(TBlockMatch)));
    end;
    if Need > FLocalPeak then
      FLocalPeak := Need;
    Inc(Pos, Int64(PayloadLen));
    Inc(SumLit, QWord(GetU32LE(Buf, 0)));
    Inc(BlockStart, QWord(BH.OrigSize));
  end;
  if BlockStart <> FHeader.OriginalSize then
    DataError(Format('original size mismatch: header %d, blocks %d',
      [FHeader.OriginalSize, BlockStart]));
  if FMatchBytes < FHeader.OriginalSize - SumLit then
    DataError('not enough literal and match bytes for the original size');
end;

procedure TArchiveReader.DecodeBlocks(OutStream: TStream; out Data: TBytes);
var
  I: LongWord;
  Pos: Int64;
  Buf, Payload, OutBytes, Digest: TBytes;
  BH: TBlockHeader;
  PayloadLen: QWord;
  Crc: LongWord;
  CrcBytes: array[0..3] of Byte;
  BlockStart, SumOrig, SumStat: QWord;
  BlocksCrc: LongWord;
  Matches: TBlockMatchArray;

  procedure DecodeOneBlock;
  var
    N, K, J, LitPos: SizeInt;
    LitStart: SizeInt;
    Covered: TBytes;
    M: TBlockMatch;
  begin
    N := MemLen(BH.OrigSize);
    SetLength(OutBytes, N);
    SetLength(Covered, (N + 7) div 8);
    if N > 0 then
      FillChar(Covered[0], Length(Covered), 0);

    for J := 0 to High(Matches) do
    begin
      M := Matches[J];
      if M.Len > 0 then
        for K := 0 to SizeInt(M.Len) - 1 do
          MarkCovered(Covered, QWord(M.Dst) + QWord(K));
    end;

    LitStart := SizeInt(FHeader.HashSize) + SizeInt(BH.StatSize);
    LitPos := 0;
    for K := 0 to N - 1 do
      if not IsCovered(Covered, QWord(K)) then
      begin
        if LitPos >= SizeInt(BH.LiteralBytes) then
          DataError(Format('block %d: not enough literal bytes for a block hole', [I]));
        OutBytes[K] := Payload[LitStart + LitPos];
        Inc(LitPos);
      end;
    if LitPos <> SizeInt(BH.LiteralBytes) then
      DataError(Format('block %d: literal bytes left over at the end of a block', [I]));

    { in destination order, so that every source is final; the matches do
      not overlap here (ScanBlockLocality) }
    SortBlockMatches(Matches);
    for J := 0 to High(Matches) do
    begin
      M := Matches[J];
      if (QWord(M.Src) + QWord(M.Len) > QWord(N)) or
         (QWord(M.Dst) + QWord(M.Len) > QWord(N)) then
        DataError(Format('block %d: match leaves its block', [I]));
      if M.Src >= M.Dst then
        DataError(Format('block %d: match distance is not positive', [I]));
      if QWord(M.Dst) - QWord(M.Src) >= QWord(M.Len) then
        Move(OutBytes[SizeInt(M.Src)], OutBytes[SizeInt(M.Dst)], SizeInt(M.Len))
      else
        for K := 0 to SizeInt(M.Len) - 1 do
          OutBytes[SizeInt(M.Dst) + K] := OutBytes[SizeInt(M.Src) + K];
    end;

    SetLength(Digest, FHeader.HashSize);
    if FHeader.HashSize > 0 then
      Move(Payload[0], Digest[0], FHeader.HashSize);
    if not VerifyBlockDigest(FVhash, FHeader.HashId, FSeed, OutBytes, 0, BH.OrigSize,
      Digest) then
      DataError(Format('block %d: digest mismatch', [I]));

    if N > 0 then
    begin
      if OutStream <> nil then
        StreamWriteAll(OutStream, @OutBytes[0], N)
      else
        Move(OutBytes[0], Data[SizeInt(BlockStart)], N);
    end;
  end;

begin
  Data := nil;
  CheckMem(FMemBase + FLocalPeak);
  if OutStream = nil then
  begin
    if FHeader.OriginalSize > QWord(High(SizeInt)) then
      DataError('original size does not fit in memory');
    SetLength(Data, MemLen(FHeader.OriginalSize));
  end;
  FBlocksCrc := 0;
  FSumOrig := 0;
  FSumStat := 0;
  BlocksCrc := 0;
  Pos := FBlocksStart;
  BlockStart := 0;
  for I := 1 to FHeader.BlockCount do
  begin
    if Pos + OsrepBlockHeaderSize > FDataEnd then
      DataError(Format('block %d: header past end of block area', [I]));
    FStream.Position := Pos;
    SetLength(Buf, OsrepBlockHeaderSize);
    ReadExact(FStream, Buf[0], OsrepBlockHeaderSize,
      Format('block %d header', [I]));
    Inc(Pos, OsrepBlockHeaderSize);

    BH.LiteralBytes := GetU32LE(Buf, 0);
    BH.OrigSize := GetU32LE(Buf, 4);
    BH.StatSize := GetU32LE(Buf, 8);
    BH.BlockCrc := GetU32LE(Buf, 12);

    if (BH.LiteralBytes = BH.OrigSize) and (BH.StatSize <> 0) then
      DataError(Format('block %d: stored block has records', [I]));
    if (BH.StatSize = 0) and (BH.LiteralBytes <> BH.OrigSize) then
      DataError(Format('block %d: no records but literals do not cover it', [I]));

    PayloadLen := QWord(FHeader.HashSize) + QWord(BH.StatSize) +
      QWord(BH.LiteralBytes);
    if PayloadLen > QWord(FDataEnd - Pos) then
      DataError(Format('block %d: payload past end of block area', [I]));
    if FMemLimit > 0 then
    begin
      { resizing an array holds the old one and the new one }
      Payload := nil;
      Matches := nil;
      OutBytes := nil;
    end;
    SetLength(Payload, MemLen(PayloadLen));
    if PayloadLen > 0 then
      ReadExact(FStream, Payload[0], SizeInt(PayloadLen),
        Format('block %d payload', [I]));
    Inc(Pos, Int64(PayloadLen));

    Crc := Crc32C(Payload);
    if Crc <> BH.BlockCrc then
      DataError(Format('block %d: CRC mismatch', [I]));

    PutU32LE(CrcBytes, 0, BH.BlockCrc);
    BlocksCrc := Crc32CUpdate(BlocksCrc, CrcBytes[0], 4);

    if (FMaxOutput > 0) and
       (BlockStart + QWord(BH.OrigSize) > FMaxOutput) then
      raise EOsrepError.Create(6, 'original size exceeds max_output');

    if not ParseBlockRecordsInto(BH, Payload, BlockStart, True, Matches) then
      DataError(Format('block %d: cross-block match after the locality scan',
        [I]));
    OsrepStep(1, 1, BlockStart, FHeader.OriginalSize);
    DecodeOneBlock;

    Inc(BlockStart, QWord(BH.OrigSize));
    Inc(FSumOrig, QWord(BH.OrigSize));
    Inc(FSumStat, QWord(BH.StatSize));
  end;

  if Pos <> FDataEnd then
    DataError('there is data between the last block and the footer/meta');
  ValidateMeta;
  if FSumOrig <> FHeader.OriginalSize then
    DataError(Format('original size mismatch: header %d, blocks %d',
      [FHeader.OriginalSize, FSumOrig]));
  if FSumStat <> FFooter.StatSize then
    DataError(Format('stat size mismatch: footer %d, blocks %d',
      [FFooter.StatSize, FSumStat]));
  if BlocksCrc <> FFooter.BlocksCrc then
    DataError('blocks CRC mismatch');
  FBlocksCrc := BlocksCrc;
  OsrepStep(1, 1, FHeader.OriginalSize, FHeader.OriginalSize);
end;

{ General Future-LZ decoder: produce the output in position order keeping a
  sliding window of bytes that pending matches still need.  Used when matches
  cross block boundaries; block-local archives take the cheaper path. }
procedure TArchiveReader.DecodeStreaming(OutStream: TStream; out Data: TBytes);
var
  I: LongWord;
  Pos: Int64;
  Buf, Payload, Digest: TBytes;
  BH: TBlockHeader;
  PayloadLen: QWord;
  Crc: LongWord;
  CrcBytes: array[0..3] of Byte;
  BlockStart, SumOrig, SumStat: QWord;
  BlocksCrc: LongWord;
  Pending: TMatchHeap;
  Active: array of TMatch;
  Win: TBytes;
  WinBase, WinLen, P, RunEnd, SrcAbs, SinceCompact: QWord;
  K, A, L, Run, LitPos, LitStart, SrcOff, DstOff, Need: SizeInt;
  M: PMatch;

  { More is about to be allocated.  An array that is resized counts twice:
    the old one is still there. }
  procedure Grow(More: QWord);
  begin
    if FMemLimit > 0 then
      CheckMem(FMemBase + QWord(Length(Win)) + QWord(Length(Payload)) +
        QWord(Length(Pending.Items) + Length(Active)) * SizeOf(TMatch) + More);
  end;

  { Shrinks into a new array: SetLength would do it in place, and the free
    part next to it stays taken when the window grows again }
  procedure ShrinkWin(NewLen: SizeInt);
  var
    T: TBytes;
  begin
    T := nil;
    SetLength(T, NewLen);
    if WinLen > 0 then
      Move(Win[0], T[0], SizeInt(WinLen));
    Win := T;
  end;

  procedure CompactWindow;
  var
    MinSrc, Cand: QWord;
    Shift: QWord;
    Q: SizeInt;
  begin
    MinSrc := BlockStart;
    for Q := 0 to High(Active) do
      if Active[Q].Dst + Active[Q].Len > BlockStart then
      begin
        Cand := Active[Q].Src + (BlockStart - Active[Q].Dst);
        if Cand < MinSrc then
          MinSrc := Cand;
      end;
    for Q := 0 to Pending.Count - 1 do
      if Pending.Items[Q].Src < MinSrc then
        MinSrc := Pending.Items[Q].Src;
    if MinSrc < WinBase then
      MinSrc := WinBase;
    if MinSrc > WinBase then
    begin
      Shift := MinSrc - WinBase;
      if Shift >= WinLen then
      begin
        WinBase := MinSrc;
        WinLen := 0;
      end
      else
      begin
        Move(Win[SizeInt(Shift)], Win[0], SizeInt(WinLen - Shift));
        Dec(WinLen, Shift);
        Inc(WinBase, Shift);
      end;
    end;
  end;

begin
  Data := nil;
  if OutStream = nil then
  begin
    if FHeader.OriginalSize > QWord(High(SizeInt)) then
      DataError('original size does not fit in memory');
    SetLength(Data, MemLen(FHeader.OriginalSize));
  end;

  FBlocksCrc := 0;
  FSumOrig := 0;
  FSumStat := 0;
  BlocksCrc := 0;
  Pending.Items := nil;
  Pending.Count := 0;
  Active := nil;
  FMatchCount := 0;
  SinceCompact := 0;
  Win := nil;
  WinBase := 0;
  WinLen := 0;
  Pos := FBlocksStart;
  BlockStart := 0;
  try
    for I := 1 to FHeader.BlockCount do
    begin
      if Pos + OsrepBlockHeaderSize > FDataEnd then
        DataError(Format('block %d: header past end of block area', [I]));
      FStream.Position := Pos;
      SetLength(Buf, OsrepBlockHeaderSize);
      ReadExact(FStream, Buf[0], OsrepBlockHeaderSize,
        Format('block %d header', [I]));
      Inc(Pos, OsrepBlockHeaderSize);

      BH.LiteralBytes := GetU32LE(Buf, 0);
      BH.OrigSize := GetU32LE(Buf, 4);
      BH.StatSize := GetU32LE(Buf, 8);
      BH.BlockCrc := GetU32LE(Buf, 12);


      PayloadLen := QWord(FHeader.HashSize) + QWord(BH.StatSize) +
        QWord(BH.LiteralBytes);
      if PayloadLen > QWord(FDataEnd - Pos) then
        DataError(Format('block %d: payload past end of block area', [I]));
      if FMemLimit > 0 then
        Payload := nil;
      Grow(PayloadLen);
      SetLength(Payload, MemLen(PayloadLen));
      if PayloadLen > 0 then
        ReadExact(FStream, Payload[0], SizeInt(PayloadLen),
          Format('block %d payload', [I]));
      Inc(Pos, Int64(PayloadLen));

      Crc := Crc32C(Payload);
      if Crc <> BH.BlockCrc then
        DataError(Format('block %d: CRC mismatch', [I]));
      PutU32LE(CrcBytes, 0, BH.BlockCrc);
      BlocksCrc := Crc32CUpdate(BlocksCrc, CrcBytes[0], 4);

      if (FMaxOutput > 0) and
         (BlockStart + QWord(BH.OrigSize) > FMaxOutput) then
        raise EOsrepError.Create(6, 'original size exceeds max_output');

      OsrepStep(1, 1, BlockStart, FHeader.OriginalSize);
      Need := Pending.Count;
      if QWord(FHeader.HashSize) + QWord(BH.StatSize) <= PayloadLen then
        Inc(Need, CountRecords(Payload, FHeader.HashSize,
          SizeInt(FHeader.HashSize) + SizeInt(BH.StatSize)));
      if Need > Length(Pending.Items) then
      begin
        if Need < Length(Pending.Items) + Length(Pending.Items) div 2 then
          Need := Length(Pending.Items) + Length(Pending.Items) div 2;
        Grow(QWord(Need) * SizeOf(TMatch));
        MemLen(QWord(Need) * SizeOf(TMatch));
        SetLength(Pending.Items, Need);
      end;
      ParseStreamRecords(BH, Payload, BlockStart, Pending);

      { Grow the window by exactly this block and produce its bytes. }
      Grow(WinLen + QWord(BH.OrigSize));
      SetLength(Win, MemLen(WinLen + QWord(BH.OrigSize)));

      { Active: the matches that start at or before the position and did not
        end yet, by destination; it goes on from block to block }
      LitPos := 0;
      LitStart := SizeInt(FHeader.HashSize) + SizeInt(BH.StatSize);
      K := 0;
      while K < SizeInt(BH.OrigSize) do
      begin
        P := BlockStart + QWord(K);
        while (Pending.Count > 0) and (Pending.Items[0].Dst <= P) do
        begin
          Grow((Length(Active) + 1) * SizeOf(TMatch));
          SetLength(Active, Length(Active) + 1);
          HeapPop(Pending, Active[High(Active)]);
        end;
        { drop the active matches that end at or before this position (the
          order of the rest is kept), then pick the last one that covers it }
        L := 0;
        for A := 0 to High(Active) do
          if Active[A].Dst + Active[A].Len > P then
          begin
            Active[L] := Active[A];
            Inc(L);
          end;
        if L <> Length(Active) then
          SetLength(Active, L);
        M := nil;
        if L > 0 then
          M := @Active[L - 1];

        if M = nil then
        begin
          { a literal run lasts until the next match destination }
          RunEnd := BlockStart + QWord(BH.OrigSize);
          if (Pending.Count > 0) and
             (Pending.Items[0].Dst < RunEnd) then
            RunEnd := Pending.Items[0].Dst;
          Run := SizeInt(RunEnd - P);
          if LitPos + Run > SizeInt(BH.LiteralBytes) then
            DataError(Format('block %d: not enough literal bytes for a block hole',
              [I]));
          Move(Payload[LitStart + LitPos], Win[SizeInt(WinLen) + K], Run);
          Inc(LitPos, Run);
          Inc(K, Run);
        end
        else
        begin
          { copy up to the match end, the block end, or the next match start }
          RunEnd := M^.Dst + M^.Len;
          if RunEnd > BlockStart + QWord(BH.OrigSize) then
            RunEnd := BlockStart + QWord(BH.OrigSize);
          if (Pending.Count > 0) and
             (Pending.Items[0].Dst < RunEnd) then
            RunEnd := Pending.Items[0].Dst;
          Run := SizeInt(RunEnd - P);
          if Run < 1 then
            Run := 1;
          SrcAbs := M^.Src + (P - M^.Dst);
          if SrcAbs < WinBase then
            DataError('match source is outside the decode window');
          SrcOff := SizeInt(SrcAbs - WinBase);
          DstOff := SizeInt(WinLen) + K;
          if DstOff - SrcOff >= Run then
            Move(Win[SrcOff], Win[DstOff], Run)
          else
            for L := 0 to Run - 1 do
              Win[DstOff + L] := Win[SrcOff + L];
          Inc(K, Run);
        end;
      end;
      if LitPos <> SizeInt(BH.LiteralBytes) then
        DataError(Format('block %d: literal bytes left over at the end of a block',
          [I]));

      SetLength(Digest, FHeader.HashSize);
      if FHeader.HashSize > 0 then
        Move(Payload[0], Digest[0], FHeader.HashSize);
      if not VerifyBlockDigest(FVhash, FHeader.HashId, FSeed, Win,
        WinLen, BH.OrigSize, Digest) then
        DataError(Format('block %d: digest mismatch', [I]));

      if BH.OrigSize > 0 then
      begin
        if OutStream <> nil then
          StreamWriteAll(OutStream, @Win[SizeInt(WinLen)], BH.OrigSize)
        else
          Move(Win[SizeInt(WinLen)], Data[SizeInt(BlockStart)], BH.OrigSize);
      end;
      Inc(WinLen, QWord(BH.OrigSize));

      { Keep only the sources that pending matches still need.  This walks
        the pending matches and moves the window, so tiny blocks wait until
        the output since the last time pays for it. }
      Inc(BlockStart, QWord(BH.OrigSize));
      Inc(SinceCompact, QWord(BH.OrigSize));
      if SinceCompact >= WinLen div 64 + QWord(Pending.Count) then
      begin
        CompactWindow;
        SinceCompact := 0;
        if QWord(Length(Win)) > WinLen then
        begin
          Grow(WinLen);
          ShrinkWin(MemLen(WinLen));
        end;
      end;

      Inc(FSumOrig, QWord(BH.OrigSize));
      Inc(FSumStat, QWord(BH.StatSize));
    end;

    if Pos <> FDataEnd then
      DataError('there is data between the last block and the footer/meta');
    ValidateMeta;
    if FSumOrig <> FHeader.OriginalSize then
      DataError(Format('original size mismatch: header %d, blocks %d',
        [FHeader.OriginalSize, FSumOrig]));
    if FSumStat <> FFooter.StatSize then
      DataError(Format('stat size mismatch: footer %d, blocks %d',
        [FFooter.StatSize, FSumStat]));
    if BlocksCrc <> FFooter.BlocksCrc then
      DataError('blocks CRC mismatch');
    FBlocksCrc := BlocksCrc;
  OsrepStep(1, 1, FHeader.OriginalSize, FHeader.OriginalSize);
  finally
    SetLength(Win, 0);
  end;
end;

{ Records for the streaming decoder: absolute matches only, with the same validation as the
  block-wise parser. }
procedure TArchiveReader.ParseStreamRecords(const BH: TBlockHeader;
  const Payload: TBytes; BlockStart: QWord; var Pending: TMatchHeap);
var
  HashSize, RecStart, RecEnd, LitStart, LitEnd: SizeInt;
  P: SizeInt;
  RunningSkip, Src, Dst, Skip, Len, Dist: QWord;
  M: TMatch;
begin
  HashSize := FHeader.HashSize;
  if QWord(HashSize) + QWord(BH.StatSize) + QWord(BH.LiteralBytes) <>
     QWord(Length(Payload)) then
    DataError('block payload size mismatch');
  RecStart := HashSize;
  RecEnd := RecStart + SizeInt(BH.StatSize);
  LitStart := RecEnd;
  LitEnd := LitStart + SizeInt(BH.LiteralBytes);
  if LitEnd <> Length(Payload) then
    DataError('block literal range does not match the payload');

  RunningSkip := 0;
  P := RecStart;
  while P < RecEnd do
  begin
    if not ReadVarint(Payload, P, RecEnd, Skip) then
      DataError('bad skip varint in block records');
    if not ReadVarint(Payload, P, RecEnd, Len) then
      DataError('bad match length varint in block records');
    if not ReadVarint(Payload, P, RecEnd, Dist) then
      DataError('bad distance varint in block records');
    if (Len = 0) or (Dist = 0) then
      DataError('zero match length or distance');
    if Skip > High(QWord) - RunningSkip then
      DataError('match source overflows 64 bits');
    Inc(RunningSkip, Skip);
    if RunningSkip > High(QWord) - BlockStart then
      DataError('match source overflows the output position');
    Src := BlockStart + RunningSkip;
    if Src >= FHeader.OriginalSize then
      DataError('match source is outside the original data');
    if Dist > High(QWord) - Src then
      DataError('match destination overflows 64 bits');
    Dst := Src + Dist;
    if (Len > High(QWord) - Dst) or
       (Dst + Len > FHeader.OriginalSize) then
      DataError('match destination is outside the original data');
    M.Src := Src;
    M.Dst := Dst;
    M.Len := Len;
    M.Seq := FMatchCount;
    Inc(FMatchCount);
    HeapPush(Pending, M);
  end;
  if P <> RecEnd then
    DataError('records do not end at statsize');
end;

procedure TArchiveReader.VerifyBlocks;
var
  I: LongWord;
  Buf, Payload: TBytes;
  BH: TBlockHeader;
  PayloadLen: QWord;
  Crc: LongWord;
  CrcBytes: array[0..3] of Byte;
  Pos: Int64;
  BlocksCrc, SumOrig, SumStat: QWord;
begin
  BlocksCrc := 0;
  SumOrig := 0;
  SumStat := 0;
  Pos := FBlocksStart;
  for I := 1 to FHeader.BlockCount do
  begin
    if Pos + OsrepBlockHeaderSize > FDataEnd then
      DataError(Format('block %d: header past end of block area', [I]));
    FStream.Position := Pos;
    SetLength(Buf, OsrepBlockHeaderSize);
    ReadExact(FStream, Buf[0], OsrepBlockHeaderSize,
      Format('block %d header', [I]));
    Inc(Pos, OsrepBlockHeaderSize);

    BH.LiteralBytes := GetU32LE(Buf, 0);
    BH.OrigSize := GetU32LE(Buf, 4);
    BH.StatSize := GetU32LE(Buf, 8);
    BH.BlockCrc := GetU32LE(Buf, 12);


    PayloadLen := QWord(FHeader.HashSize) + QWord(BH.StatSize) +
      QWord(BH.LiteralBytes);
    if PayloadLen > QWord(FDataEnd - Pos) then
      DataError(Format('block %d: payload past end of block area', [I]));
    if PayloadLen > QWord(High(SizeInt)) then
      DataError(Format('block %d: payload is too large', [I]));
    SetLength(Payload, MemLen(PayloadLen));
    if PayloadLen > 0 then
      ReadExact(FStream, Payload[0], SizeInt(PayloadLen),
        Format('block %d payload', [I]));
    Inc(Pos, Int64(PayloadLen));

    Crc := Crc32C(Payload);
    if Crc <> BH.BlockCrc then
      DataError(Format('block %d: CRC mismatch', [I]));
    PutU32LE(CrcBytes, 0, BH.BlockCrc);
    BlocksCrc := Crc32CUpdate(BlocksCrc, CrcBytes[0], 4);

    if FIsV7 then
      CheckPatchBytes(Int64(I), BH);
    Inc(SumOrig, QWord(BH.OrigSize));
    Inc(SumStat, QWord(BH.StatSize));
  end;

  if Pos <> FDataEnd then
    DataError('there is data between the last block and the footer/meta');
  ValidateMeta;
  if SumOrig <> FHeader.OriginalSize then
    DataError(Format('original size mismatch: header %d, blocks %d',
      [FHeader.OriginalSize, SumOrig]));
  { v7 and v8: stat_size is the match table's size }
  if (not FIsV7) and (SumStat <> FFooter.StatSize) then
    DataError(Format('stat size mismatch: footer %d, blocks %d',
      [FFooter.StatSize, SumStat]));
  if BlocksCrc <> FFooter.BlocksCrc then
    DataError('blocks CRC mismatch');
  FBlocksCrc := BlocksCrc;
  FSumOrig := SumOrig;
  FSumStat := SumStat;
end;

procedure TArchiveReader.LargestBlock(out Orig, Patches: QWord);
var
  Buf: TBytes;
  BH: TBlockHeader;
  Pos: Int64;
  Sum: QWord;
  I: LongWord;
begin
  Orig := 0;
  Sum := 0;
  Patches := 0;
  LoadHeaderFooter;
  if not FIsV7 then
    raise EOsrepError.Create(2, 'not a v7 or v8 stream');
  if FHasLimits then
  begin
    Orig := FMaxOrig;
    if Orig > FHeader.OriginalSize then
      Orig := FHeader.OriginalSize;
    Patches := 2 * Orig + 10;
    if Patches > FMaxPatch then
      Patches := FMaxPatch;
    Exit;
  end;
  SetLength(Buf, OsrepBlockHeaderSize);
  Pos := FBlocksStart;
  for I := 1 to FHeader.BlockCount do
  begin
    if Pos + OsrepBlockHeaderSize > FDataEnd then
      DataError(Format('block %d: header past end of block area', [Int64(I)]));
    FStream.Position := Pos;
    ReadExact(FStream, Buf[0], OsrepBlockHeaderSize, 'block header');
    BH.LiteralBytes := GetU32LE(Buf, 0);
    BH.OrigSize := GetU32LE(Buf, 4);
    BH.StatSize := GetU32LE(Buf, 8);
    CheckPatchBytes(Int64(I), BH);
    if QWord(BH.OrigSize) > FHeader.OriginalSize - Sum then
      DataError(Format('block %d: more data than the original size',
        [Int64(I)]));
    Inc(Sum, QWord(BH.OrigSize));
    if QWord(BH.OrigSize) > Orig then
      Orig := QWord(BH.OrigSize);
    if QWord(BH.StatSize) > Patches then
      Patches := QWord(BH.StatSize);
    Inc(Pos, OsrepBlockHeaderSize + Int64(FHeader.HashSize) +
      Int64(BH.LiteralBytes) + Int64(BH.StatSize));
    if Pos > FDataEnd then
      DataError(Format('block %d: payload past end of block area',
        [Int64(I)]));
  end;
end;

function TArchiveReader.LongestDistance: QWord;
var
  It: TV7Matches;
begin
  if FHasLimits then
  begin
    Result := FMaxDist;
    if Result > FHeader.OriginalSize then
      Result := FHeader.OriginalSize;
    Exit;
  end;
  Result := 0;
  It := TV7Matches.Create(FStream, FColStart, FMatchCount,
    FHeader.OriginalSize);
  try
    while It.Valid do
    begin
      if It.Dst - It.Src > Result then
        Result := It.Dst - It.Src;
      It.Next;
    end;
  finally
    It.Free;
  end;
end;

function TArchiveReader.ReadBackMemory(Orig, Patches: QWord): QWord;
begin
  Result := Orig + Patches + TOsrepReadBack.MemoryUse + (1 shl 20);
end;

function TArchiveReader.ReadBackMemoryV6: QWord;
var
  Limit: QWord;
begin
  LoadHeaderFooter;
  CheckDigestType;
  Limit := FMemLimit;
  FMemLimit := 0;
  try
    StartMemory(True);
    if ScanBlockLocality then
      Result := FMemBase + FLocalPeak
    else
      Result := 0;
  finally
    FMemLimit := Limit;
  end;
end;

procedure TArchiveReader.ReadInfo(out Info: TArchiveInfo);
begin
  LoadHeaderFooter;
  Info.BlockCount := FHeader.BlockCount;
  Info.MaxMatch := FHeader.MaxMatch;
  Info.OriginalSize := FHeader.OriginalSize;
  if (FHeader.Flags and 1) <> 0 then
    Info.OutputSize := DupOutputSize
  else
    Info.OutputSize := FHeader.OriginalSize;
  Info.StatSize := FFooter.StatSize;
  Info.MetaSize := FFooter.MetaSize;
  Info.HashId := FHeader.HashId;
  Info.HashSize := FHeader.HashSize;
  Info.Flags := FHeader.Flags;
  Info.HasLimits := FHasLimits;
  Info.MaxOrigSize := FMaxOrig;
  Info.MaxPatchBytes := FMaxPatch;
  Info.MaxDistance := FMaxDist;
end;

procedure TArchiveReader.Verify;
begin
  LoadHeaderFooter;
  CheckDigestType;
  VerifyBlocks;
end;

procedure TArchiveReader.CheckMem(Need: QWord);
begin
  if (FMemLimit > 0) and (Need > FMemLimit) then
    raise EOsrepMemLimit.Create(3, Format('decoding needs %d bytes of memory, ' +
      'more than the limit (-M) of %d', [Need, FMemLimit]));
end;

{ v6: what is held besides the blocks }
procedure TArchiveReader.StartMemory(Back: Boolean);
const
  MemSmall = 1 shl 18;   { buffers and objects }
begin
  FMemBase := MemSmall;
  { the list three times while it is checked, its lengths and positions }
  if Back and ((FHeader.Flags and 1) <> 0) then
    Inc(FMemBase, QWord(FFooter.MetaSize) * 5 + TOsrepReadBack.MemoryUse);
end;

procedure TArchiveReader.DecodeToStream(OutStream: TStream);
var
  Body, Dummy, Meta: TBytes;
  BodyFile: TStream;
  AllLocal: Boolean;
  Total: QWord;
  Dup: TDupOutput;
begin
  LoadHeaderFooter;
  CheckDigestType;
  if FIsV7 then
  begin
    DecodeV7(OutStream, Dummy);
    Exit;
  end;
  StartMemory(False);
  AllLocal := ScanBlockLocality;
  if (FHeader.Flags and 1) = 0 then
  begin
    if AllLocal then
      DecodeBlocks(OutStream, Dummy)
    else
      DecodeStreaming(OutStream, Dummy);
    Exit;
  end;

  if OutStream is TOsrepReadBack then
  begin
    StartMemory(True);
    CheckMem(FMemBase);
    ReadMeta(Meta);
    Total := DupOutputSize;   { it checks the whole list }
    if (FMaxOutput > 0) and (Total > FMaxOutput) then
      raise EOsrepError.Create(6, 'dup output exceeds max_output');
    Dup := TDupOutput.Create(TOsrepReadBack(OutStream), Meta);
    try
      if AllLocal then
        DecodeBlocks(Dup, Dummy)
      else
        DecodeStreaming(Dup, Dummy);
      Dup.Finish;
    finally
      Dup.Free;
    end;
    Exit;
  end;

  { Large dup bodies are restored from a temporary file, so the body does not
    stay in RAM; a body that cannot be created falls back to memory. }
  BodyFile := nil;
  if (FHeader.OriginalSize > OsrepDupBodyMemoryLimit) and not FNoTempFiles then
  begin
    try
      { private to this run: a shared name let two runs mix their bodies }
      BodyFile := OsrepCreateTempStream(FTempDir);
    except
      BodyFile := nil;
    end;
  end;

  try
    if BodyFile <> nil then
    begin
      if AllLocal then
        DecodeBlocks(BodyFile, Dummy)
      else
        DecodeStreaming(BodyFile, Dummy);
      RestoreDupFileToStream(BodyFile, FHeader.OriginalSize, OutStream);
    end
    else
    begin
      if AllLocal then
        DecodeBlocks(nil, Body)
      else
        DecodeStreaming(nil, Body);
      RestoreDupToStream(Body, OutStream);
    end;
  finally
    BodyFile.Free;
  end;
end;

procedure TArchiveReader.DecodeToMemory(Dst: PByte; DstLen: QWord);
var
  Dummy: TBytes;
  One: Byte;
begin
  LoadHeaderFooter;
  CheckDigestType;
  if not FIsV7 then
    raise EOsrepError.Create(2, 'DecodeToMemory: not a v7 stream');
  if DstLen <> FHeader.OriginalSize then
    raise EOsrepError.Create(2,
      'DecodeToMemory: the buffer is not the original size');
  if (FMaxOutput > 0) and (FHeader.OriginalSize > FMaxOutput) then
    raise EOsrepError.Create(6, 'original size exceeds max_output');
  if DstLen = 0 then
    Dst := @One { not nil: it selects the in-place path }
  else if Dst = nil then
    raise EOsrepError.Create(2, 'DecodeToMemory: no buffer');
  DecodeV7(nil, Dummy, Dst);
end;

procedure TArchiveReader.DecodeToBytes(out Data: TBytes);
var
  Body: TBytes;
  AllLocal: Boolean;
begin
  LoadHeaderFooter;
  CheckDigestType;
  if FIsV7 then
  begin
    DecodeV7(nil, Data);
    Exit;
  end;
  AllLocal := ScanBlockLocality;
  if (FHeader.Flags and 1) = 0 then
  begin
    if AllLocal then
      DecodeBlocks(nil, Data)
    else
      DecodeStreaming(nil, Data);
    Exit;
  end;

  if AllLocal then
    DecodeBlocks(nil, Body)
  else
    DecodeStreaming(nil, Body);
  RestoreDup(Body, Data);
end;

end.
