{ osrep_m6: OSREP's long-range methods (-m6, stream format v7; and -m7, v8)
  for programs that embed them, memory to memory.  MIT.

  The stream is a standard .osr v7 (spec/format-v7.md): the CLI decodes what
  this unit writes and the other way round.  The encoder reads the input in
  place and writes into the caller's buffer (size it with OsrepM6Bound); the
  decoder writes in place into a buffer of exactly the original size and
  copies match sources from it, so it keeps no window of its own.

    OsrepM6ParamsDefault(P);              -l512, --align=16, no digest
    Cap := OsrepM6Bound(SrcLen, P);
    R := OsrepM6Encode(Src, SrcLen, Dst, Cap, DstLen, P);
    R := OsrepM6OrigSize(Stream, StreamLen, OrigLen);
    R := OsrepM6Decode(Stream, StreamLen, Out, OrigLen);

  Every call returns OSREP_M6_OK or an error code (OsrepM6ErrorText); none
  raises.  The calls keep no global state and may run on several threads at
  once.  OsrepM6DecodeStream decodes from file to file with little memory.
  Sizes are 64-bit; inputs over 4 GiB work on 64-bit targets. }

unit osrep_m6;

{$mode objfpc}{$H+}

interface

uses
  Classes;

const
  OSREP_M6_OK = 0;
  OSREP_M6_E_DATA = 1;      { damaged, truncated, or not an .osr v7 or v8
                              stream }
  OSREP_M6_E_MEM = 2;       { out of memory }
  OSREP_M6_E_ARG = 3;       { a bad parameter or a nil buffer }
  OSREP_M6_E_DST = 4;       { the output buffer is too small (or, to decode,
                              not the original size) }
  OSREP_M6_E_VERSION = 5;   { a stream this build does not read (v6, or a
                              later version) }
  OSREP_M6_E_INTERNAL = 6;
  OSREP_M6_E_CANCELLED = 7; { by the cancel hook: OsrepSetHooks, in
                              osrep_format }
  OSREP_M6_E_IO = 8;        { reading or writing a stream failed }

  { defaults and limits of TOsrepM6Params }
  OSREP_M6_MINLEN_DEFAULT = 512;
  OSREP_M6_MINLEN_MIN = 32;
  OSREP_M6_MINLEN_MAX = 65536;
  OSREP_M6_ALIGN_DEFAULT = 16;
  OSREP_M6_ALIGN_MAX = 4096;
  OSREP_M6_BLOCK_DEFAULT = 8 * 1024 * 1024;
  OSREP_M6_BLOCK_MIN = 64 * 1024;
  OSREP_M6_BLOCK_MAX = 256 * 1024 * 1024;

type
  TOsrepM6Params = record
    { shortest match: 512 in front of an LZ with a context model (lzma,
      zstd, plz), 64 in front of a plain LZ, 32 with no backend }
    MinLen: LongWord;
    { match lengths are multiples of Align: 16 keeps the position modulo 16
      that lzma models; 1 with no backend or a plain LZ }
    Align: LongWord;
    { literal block of the stream; it does not change the matches }
    BlockSize: LongWord;
    { threads for the search of OsrepM6Encode: 1 (the default) stays on the
      calling thread, 0 is one per CPU up to 8, at most 64.  The stream is
      the same for any value.  With N > 1 the call starts N threads, which
      end before it returns, and waits for them between its own steps.  On
      Unix the program needs cthreads (first in its uses clause); without it,
      and if a thread cannot be started, the search goes on with fewer.
      OsrepM6EncMem counts them.  Decoding uses one thread. }
    Threads: LongInt;
    { a VHASH-128 digest per block (as the CLI writes by default); off, the
      table and every block still carry a CRC-32C }
    Digest: Boolean;
    { Since 0.2.0; 0 = off, as OsrepM6ParamsDefault leaves them, and
      OsrepM6ParamsFor sets them.  A program that fills the record by hand has
      to set them too.
      ShortLen (32..MinLen): also takes repeats from this length up, when
      their source is more than Window bytes back in the literals, out of
      reach for the backend.  It takes over the index: MinLen no longer sets
      the memory, ShortLen does.
      RepLen (16 or more): after a match, repeats of this length at the same
      distance.
      ShortAlign: Align for these two. }
    ShortLen: LongWord;
    ShortAlign: LongWord;
    RepLen: LongWord;
    Window: QWord;
    { Since 1.3.1; 0 = no limit, as OsrepM6ParamsDefault and
      OsrepM6ParamsFor leave it.  No repeat is taken from further back than
      this, in bytes, so a reader that keeps the end of its output needs no
      more of it.  For OsrepM6Encode and OsrepM7Encode. }
    MaxDistance: QWord;
  end;

  { what compresses the stream afterwards (--for in the command line) }
  TOsrepM6Backend = (
    obDefault,   { OsrepM6ParamsDefault }
    obXz,        { xz -9: Window 64 MiB; set it to the real dictionary }
    obZstd,      { zstd --long=27: Window 128 MiB, likewise }
    obZpaq);     { zpaq -m1, a plain LZ77 }

procedure OsrepM6ParamsDefault(out P: TOsrepM6Params);
{ the defaults, with the matches tuned for a backend }
procedure OsrepM6ParamsFor(out P: TOsrepM6Params; Backend: TOsrepM6Backend);
{ OSREP_M6_OK if P is usable }
function OsrepM6Check(const P: TOsrepM6Params): LongInt;

{ the largest stream OsrepM6Encode writes for SrcLen bytes: a buffer of
  this size never gives OSREP_M6_E_DST }
function OsrepM6Bound(SrcLen: QWord; const P: TOsrepM6Params): QWord;
{ the most memory OsrepM6Encode allocates for SrcLen bytes, besides Src and
  Dst (a bound: the match list is counted at its largest) }
function OsrepM6EncMem(SrcLen: QWord; const P: TOsrepM6Params): QWord;
{ the most memory OsrepM6Decode allocates besides the stream and Dst, for a
  v7 stream (OsrepM6Encode) with blocks of BlockSize }
function OsrepM6DecMem(Digest: Boolean = False;
  BlockSize: LongWord = OSREP_M6_BLOCK_DEFAULT): QWord;

{ the same for a given stream: v8 declares it, and for v7 it goes
  through the block headers }
function OsrepM6DecMemOf(Src: PByte; SrcLen: QWord; out Mem: QWord): LongInt;

function OsrepM6Encode(Src: PByte; SrcLen: QWord; Dst: PByte; DstCap: QWord;
  out DstLen: QWord; const P: TOsrepM6Params): LongInt;

{ -m7: repeats with changes inside, for versions of the same program or
  file, in the stream format v8 (spec/format-v8.md).  The same record, with ShortLen and
  RepLen 0, and the rest as in OsrepM6Encode, but:
  - when the differences would make the stream larger than OsrepM7Bound,
    which no real file is known to do, it writes a v7 stream; progress then
    starts again;
  - OsrepM6DecMemOf gives the memory to decode it, not OsrepM6DecMem.
  Since 1.1.0. }
procedure OsrepM7ParamsDefault(out P: TOsrepM6Params);   { -l128, 32 MiB }
function OsrepM7Check(const P: TOsrepM6Params): LongInt;
function OsrepM7Bound(SrcLen: QWord; const P: TOsrepM6Params): QWord;
function OsrepM7EncMem(SrcLen: QWord; const P: TOsrepM6Params): QWord;
function OsrepM7Encode(Src: PByte; SrcLen: QWord; Dst: PByte; DstCap: QWord;
  out DstLen: QWord; const P: TOsrepM6Params): LongInt;

{ the original size a stream decodes to (header and footer checked) }
function OsrepM6OrigSize(Src: PByte; SrcLen: QWord;
  out OrigLen: QWord): LongInt;
{ decodes a whole stream into Dst; DstLen must be the original size.  On an
  error Dst may hold part of the output. }
function OsrepM6Decode(Src: PByte; SrcLen: QWord; Dst: PByte;
  DstLen: QWord): LongInt;

{ The same from a stream to a stream, for data that should not be in memory.
  Src is the archive from its position to its end.  The output is written
  from the position of Dst, which has to allow reading and seeking (a file
  opened with fmCreate does): the decoder reads back what it wrote instead of
  keeping it.  The memory is about one block and 10 MiB; MaxMem > 0 refuses,
  with OSREP_M6_E_MEM and before writing, a stream that needs more.  DstLen
  must be the original size.  OSREP_M6_E_IO is an error of the streams.  On
  an error Dst may hold part of the output.
  Src must have a size and allow seeking; it is left at its end, or where it
  was if the call fails.  Dst is never made shorter: with an older, longer
  file, set Dst.Size := Dst.Position after the call.  Src and Dst cannot be
  the same stream or file. }
function OsrepM6DecodeStream(Src, Dst: TStream; DstLen: QWord;
  MaxMem: QWord = 0): LongInt;
{ OsrepM6OrigSize of a stream; its position does not change, also if it
  fails: OSREP_M6_E_VERSION, then OsrepV6OrigSizeStream }
function OsrepM6OrigSizeStream(Src: TStream; out OrigLen: QWord): LongInt;

type
  { what a stream declares, and what it takes to decode it }
  TOsrepM6Info = record
    Version: LongInt;        { 7, or 8 for a stream of -m7.  OsrepM7Encode may
                               have written a v7 one: this tells }
    BlockCount: LongWord;
    OrigSize: QWord;
    { the largest block, the largest patch area (0 in v7) and the longest
      distance of a match.  v8 declares them (they may be a little more than
      the real ones); in v7 they are worked out from the whole stream }
    MaxBlock, MaxPatches, MaxDistance: QWord;
    DecodeMem: QWord;        { OsrepM6Decode, as OsrepM6DecMemOf }
    DecodeStreamMem: QWord;  { OsrepM6DecodeStream: a MaxMem of this is enough }
  end;

{ Reads the header, the match table and, in v7, the block headers: no data.
  The position of a stream does not change, also if it fails.  Since 1.3.1. }
function OsrepM6Info(Src: PByte; SrcLen: QWord;
  out Info: TOsrepM6Info): LongInt;
function OsrepM6InfoStream(Src: TStream; out Info: TOsrepM6Info): LongInt;

function OsrepM6ErrorText(Code: LongInt): string;
{ the message of the last error on this thread ('' after a success) }
function OsrepM6LastError: string;

implementation

uses
  SysUtils, osrep_format, osrep_encoder, osrep_near, osrep_decoder;

type
  POsrepM6Info = ^TOsrepM6Info;

threadvar
  LastErr: string;

procedure OsrepM6ParamsDefault(out P: TOsrepM6Params);
begin
  P.MinLen := OSREP_M6_MINLEN_DEFAULT;
  P.Align := OSREP_M6_ALIGN_DEFAULT;
  P.BlockSize := OSREP_M6_BLOCK_DEFAULT;
  P.Threads := 1;
  P.Digest := False;
  P.ShortLen := 0;
  P.ShortAlign := 1;
  P.RepLen := 0;
  P.Window := 0;
  P.MaxDistance := 0;
end;

procedure OsrepM6ParamsFor(out P: TOsrepM6Params; Backend: TOsrepM6Backend);
const
  Names: array[TOsrepM6Backend] of string = ('', 'xz', 'zstd', 'zpaq');
var
  Opt: TEncoderOptions;
begin
  OsrepM6ParamsDefault(P);
  Opt := DefaultEncoderOptions;
  if not SetLongRangeBackend(Opt, Names[Backend]) then
    Exit;
  P.MinLen := Opt.MinMatch;
  P.Align := Opt.Align;
  P.ShortLen := Opt.LrShort;
  P.ShortAlign := Opt.LrShortAlign;
  P.RepLen := Opt.LrRep;
  P.Window := Opt.LrWindow;
end;

function OsrepM6Check(const P: TOsrepM6Params): LongInt;
begin
  Result := OSREP_M6_E_ARG;
  if (P.MinLen < OSREP_M6_MINLEN_MIN) or (P.MinLen > OSREP_M6_MINLEN_MAX) then
    Exit;
  if (P.Align < 1) or (P.Align > OSREP_M6_ALIGN_MAX) then
    Exit;
  if (P.BlockSize < OSREP_M6_BLOCK_MIN) or
     (P.BlockSize > OSREP_M6_BLOCK_MAX) then
    Exit;
  if P.Threads < 0 then
    Exit;
  { 32 and 16: what OsrepM6Bound relies on }
  if (P.ShortLen > 0) and ((P.ShortLen < OSREP_M6_MINLEN_MIN) or
     (P.ShortLen > P.MinLen)) then
    Exit;
  if (P.RepLen > 0) and (P.RepLen < 16) then
    Exit;
  if ((P.ShortLen > 0) or (P.RepLen > 0)) and
     ((P.ShortAlign < 1) or (P.ShortAlign > OSREP_M6_ALIGN_MAX)) then
    Exit;
  if P.Window > QWord(High(Int64)) then
    Exit;
  Result := OSREP_M6_OK;
end;

function VarLen(V: QWord): QWord;
begin
  Result := 1;
  while V >= 128 do
  begin
    V := V shr 7;
    Inc(Result);
  end;
end;

function BlockCount(SrcLen: QWord; const P: TOsrepM6Params): QWord;
begin
  Result := (SrcLen + P.BlockSize - 1) div P.BlockSize;
end;

function OsrepM6Bound(SrcLen: QWord; const P: TOsrepM6Params): QWord;
var
  PerBlock, Seed: QWord;
begin
  { header, seed, an empty table (count + CRC), footer; every block adds its
    header and digest.  A match takes at most 3 varints of the input size
    and saves at least MinLen (or ShortLen) literal bytes: since both are
    >= 32 > 30, a stream with matches is never larger than one without.  One
    of RepLen, 16 bytes or more, starts less than 4097 bytes after another:
    2 bytes of gap, 1 of length (one more for every 7 bits) and up to 10 of
    distance. }
  PerBlock := OsrepBlockHeaderSize;
  Seed := 0;
  if P.Digest then
  begin
    Inc(PerBlock, 16);
    Seed := 32;
  end;
  Result := OsrepHeaderSize + Seed + 12 + OsrepFooterSize +
    BlockCount(SrcLen, P) * PerBlock + SrcLen;
end;

function OsrepM6EncMem(SrcLen: QWord; const P: TOsrepM6Params): QWord;
var
  Entries, Table, Filter, MaxMatch, Matches, TableBytes, Finder,
    Blocks, BS, Piece: QWord;
  TBits, FBits: LongWord;
  T, Win, Least, PerMatch: QWord;
begin
  Win := P.MinLen div 2;
  Least := P.MinLen;
  PerMatch := 24;
  if P.ShortLen > 0 then
  begin
    Win := P.ShortLen div 2;
    Least := P.ShortLen;
    Inc(PerMatch, 8);   { the bytes removed before each match }
  end;
  if (P.RepLen > 0) and (P.RepLen < Least) then
    Least := P.RepLen;
  { the finder: the hash table (6 u32 a bucket, 4 ways; the Pascal reference
    takes 8 u32 and a copy of the input), the bit filter (16 bits or more a
    window; the reference, 8), the match list, 24 bytes a match, grown by
    doubling (old and new arrays at once), and two pieces of 256 KiB at
    once for each thread: the hashes of their indexed windows, and their
    positions worth a lookup, 16 bytes each, all of them at worst, grown by
    doubling; and what a thread touches of its stack }
  Entries := SrcLen div Win + 1;
  TBits := 4;
  while (QWord(1) shl TBits) * 4 < Entries * 2 do
    Inc(TBits);
  FBits := 6;
{$ifndef OSREP_NO_NATIVE}
  while (QWord(1) shl FBits) < Entries * 16 do
    Inc(FBits);
  Table := (QWord(1) shl TBits) * 6 * 4;
  Piece := 256 * 1024;
  { no more threads than pieces; a piece is a multiple of MinLen / 2, so it
    may be a little under 256 KiB }
  T := QWord(OsrepLrThreadCount(P.Threads));
  if T > SrcLen div (Piece - Win) + 1 then
    T := SrcLen div (Piece - Win) + 1;
  if Piece > SrcLen then
    Piece := SrcLen;
  Piece := 2 * (3 * Piece * 16 + 64 * 1024 + (Piece div Win + 2) * 8);
  Piece := Piece * T;
  if T > 1 then
    Inc(Piece, T * 64 * 1024);
{$else}
  while (QWord(1) shl FBits) < Entries * 8 do
    Inc(FBits);
  Table := (QWord(1) shl TBits) * 8 * 4 + SrcLen;
  Piece := 0;
{$endif}
  Filter := (QWord(1) shl FBits) div 8;
  { matches do not overlap and are at least this long }
  MaxMatch := SrcLen div Least + 1;
  Matches := (3 * MaxMatch + 1024) * PerMatch;
  Finder := Table + Filter + Matches + Piece;
  { the blocks: the final match list, the encoded table (grown by doubling
    and copied once), and per block the input and literal buffers }
  TableBytes := 12 + MaxMatch * 3 * VarLen(SrcLen);
  BS := P.BlockSize;
  if BS > SrcLen then
    BS := SrcLen;
  Blocks := MaxMatch * 24 + 3 * TableBytes + 4 * BS + 64;
  if Finder > Blocks then
    Result := Finder
  else
    Result := Blocks;
  Inc(Result, 1024 * 1024);
end;

function OsrepM6DecMem(Digest: Boolean; BlockSize: LongWord): QWord;
begin
  { four 64 KiB column cursors, a 64 KiB table buffer and the reader; with
    a digest, a copy of one block for the VHASH }
  Result := 1024 * 1024;
  if Digest then
    Inc(Result, QWord(BlockSize));
end;

function FromException(E: Exception): LongInt;
begin
  LastErr := E.Message;
  if E is EOsrepFixedFull then
    Result := OSREP_M6_E_DST
  else if E is EOutOfMemory then
    Result := OSREP_M6_E_MEM
  else if E is EOsrepError then
  begin
    case EOsrepError(E).Code of
      2: Result := OSREP_M6_E_ARG;
      3, 4, 5: Result := OSREP_M6_E_DATA;
      6: Result := OSREP_M6_E_DST;
      OsrepErrorCancelled: Result := OSREP_M6_E_CANCELLED;
    else
      Result := OSREP_M6_E_DATA;
    end;
    if E is EOsrepMemLimit then
      Result := OSREP_M6_E_MEM;
    if E is EOsrepVersionError then
      LastErr := StringReplace(LastErr, 'this version reads v6, v7 and v8',
        'this unit reads v7 and v8', []);
    if (E is EOsrepVersionError) or
       (Pos('unsupported version', E.Message) > 0) then
      Result := OSREP_M6_E_VERSION;
  end
  else
    Result := OSREP_M6_E_INTERNAL;
end;

procedure OsrepM7ParamsDefault(out P: TOsrepM6Params);
begin
  OsrepM6ParamsDefault(P);
  P.MinLen := NearDefaultMinMatch;
  P.BlockSize := OsrepNearBlockSize;
end;

function OsrepM7Check(const P: TOsrepM6Params): LongInt;
begin
  Result := OsrepM6Check(P);
  if (P.ShortLen > 0) or (P.RepLen > 0) then
    Result := OSREP_M6_E_ARG;
end;

function OsrepM7Bound(SrcLen: QWord; const P: TOsrepM6Params): QWord;
begin
  { and the extension area with the limits, and up to 3 bytes a block to align the
    literals }
  Result := OsrepM6Bound(SrcLen, P) + 32 + 3 * BlockCount(SrcLen, P);
end;

function OsrepM7EncMem(SrcLen: QWord; const P: TOsrepM6Params): QWord;
var
  MaxMatch, MaxRegion, BS, T: QWord;
begin
  { what -m6 takes, and after its search, added up as if all of it were
    there at once (an array that grows by doubling counts three times):
    a repeat: its match (24 bytes), the table of distances (up to 4 slots of
    16 bytes, and 4 more with threads); a region, one for a repeat and one
    more for those of 4096 bytes: itself (32), sorting (16), the heap (8), up
    to two pieces of it (24) and their results (3); the matches kept, twice }
  MaxMatch := SrcLen div P.MinLen + 1;
  MaxRegion := MaxMatch + SrcLen div 4096 + 1024;
  Result := OsrepM6EncMem(SrcLen, P) + MaxMatch * (24 + 64 + 16) +
    MaxRegion * (3 * 32 + 16 + 3 * 8 + 2 * 3 * 24 + 6) +
    (MaxMatch + 1024) * (3 * 24 + 24);
  { each thread: the estimator and its buffers for a chunk of 1 MiB; one a
    megabyte at most }
  T := QWord(OsrepLrThreadCount(P.Threads));
  if T > SrcLen shr 20 + 1 then
    T := SrcLen shr 20 + 1;
  Inc(Result, T * (24 shl 20));
  { the patches of a block: a position and a value, for up to all its bytes }
  BS := P.BlockSize;
  if BS > SrcLen then
    BS := SrcLen;
  Inc(Result, 6 * BS);
end;

function EncodeWith(Method: LongInt; Src: PByte; SrcLen: QWord; Dst: PByte;
  DstCap: QWord; out DstLen: QWord; const P: TOsrepM6Params): LongInt;
var
  Opt: TEncoderOptions;
  InS: TOsrepPtrStream;
  OutS: TOsrepFixedOut;
begin
  DstLen := 0;
  LastErr := '';
  if Method = 7 then
    Result := OsrepM7Check(P)
  else
    Result := OsrepM6Check(P);
  if Result <> OSREP_M6_OK then
  begin
    LastErr := OsrepM6ErrorText(Result);
    Exit;
  end;
  if ((Src = nil) and (SrcLen > 0)) or (Dst = nil) or
     (SrcLen > QWord(High(PtrInt))) then
  begin
    LastErr := 'nil buffer or input too large';
    Exit(OSREP_M6_E_ARG);
  end;
  InS := nil;
  OutS := nil;
  try
    try
      Opt := DefaultEncoderOptions;
      Opt.Method := Method;
      Opt.MinMatch := P.MinLen;
      Opt.Align := P.Align;
      Opt.LrShort := P.ShortLen;
      Opt.LrShortAlign := P.ShortAlign;
      Opt.LrRep := P.RepLen;
      Opt.LrWindow := P.Window;
      Opt.MaxDistance := P.MaxDistance;
      Opt.BlockSize := P.BlockSize;
      Opt.Stride := 1;
      Opt.Threads := P.Threads;
      Opt.UseHash := P.Digest;
      if not P.Digest then
        Opt.Seed := nil;
      InS := TOsrepPtrStream.Create(Src, SrcLen);
      OutS := TOsrepFixedOut.Create(Dst, DstCap);
      EncodeToStream(InS, OutS, Opt);
      DstLen := QWord(OutS.Size);
      Result := OSREP_M6_OK;
    except
      on E: Exception do
        Result := FromException(E);
    end;
  finally
    InS.Free;
    OutS.Free;
  end;
end;

function OsrepM6Encode(Src: PByte; SrcLen: QWord; Dst: PByte; DstCap: QWord;
  out DstLen: QWord; const P: TOsrepM6Params): LongInt;
begin
  Result := EncodeWith(6, Src, SrcLen, Dst, DstCap, DstLen, P);
end;

function OsrepM7Encode(Src: PByte; SrcLen: QWord; Dst: PByte; DstCap: QWord;
  out DstLen: QWord; const P: TOsrepM6Params): LongInt;
begin
  Result := EncodeWith(7, Src, SrcLen, Dst, DstCap, DstLen, P);
  { patches are chosen for the size after the backend and may take more bytes
    than what they replace; v7 always fits }
  if (Result = OSREP_M6_E_DST) and (DstCap >= OsrepM7Bound(SrcLen, P)) then
    Result := EncodeWith(6, Src, SrcLen, Dst, DstCap, DstLen, P);
end;

function OpenReader(Src: PByte; SrcLen: QWord; out S: TOsrepPtrStream;
  out R: TArchiveReader): LongInt;
begin
  S := nil;
  R := nil;
  if ((Src = nil) and (SrcLen > 0)) or (SrcLen > QWord(High(PtrInt))) then
  begin
    LastErr := 'nil buffer or stream too large';
    Exit(OSREP_M6_E_ARG);
  end;
  S := TOsrepPtrStream.Create(Src, SrcLen);
  R := TArchiveReader.CreateFromStream(S, False);
  Result := OSREP_M6_OK;
end;

{ the version byte, so a v6 stream is reported as such and not as damage }
function IsV6(Src: PByte; SrcLen: QWord): Boolean;
begin
  Result := (SrcLen >= 5) and (Src[0] = Ord('O')) and (Src[1] = Ord('S')) and
    (Src[2] = Ord('R')) and (Src[3] = Ord('6'));
end;

function OsrepM6OrigSize(Src: PByte; SrcLen: QWord;
  out OrigLen: QWord): LongInt;
var
  S: TOsrepPtrStream;
  R: TArchiveReader;
  Info: TArchiveInfo;
begin
  OrigLen := 0;
  LastErr := '';
  S := nil;
  R := nil;
  try
    try
      Result := OpenReader(Src, SrcLen, S, R);
      if Result <> OSREP_M6_OK then
        Exit;
      if IsV6(Src, SrcLen) then
      begin
        LastErr := 'a v6 stream: this unit reads v7 and v8 (-m6, -m7) only';
        Exit(OSREP_M6_E_VERSION);
      end;
      R.ReadInfo(Info);
      if not (R.Header.Version in [OsrepVersionV7, OsrepVersionV8]) then
      begin
        LastErr := 'not a v7 or v8 stream';
        Exit(OSREP_M6_E_VERSION);
      end;
      OrigLen := R.Header.OriginalSize;
      Result := OSREP_M6_OK;
    except
      on E: Exception do
        Result := FromException(E);
    end;
  finally
    R.Free;
    S.Free;
  end;
end;

procedure FillInfo(R: TArchiveReader; out Info: TOsrepM6Info);
begin
  R.LargestBlock(Info.MaxBlock, Info.MaxPatches);
  Info.Version := R.Header.Version;
  Info.BlockCount := R.Header.BlockCount;
  Info.OrigSize := R.Header.OriginalSize;
  Info.MaxDistance := R.LongestDistance;
  Info.DecodeMem := OsrepM6DecMem(False) + Info.MaxPatches;
  if R.Header.HashSize > 0 then
    Inc(Info.DecodeMem, Info.MaxBlock);
  Info.DecodeStreamMem := R.ReadBackMemory(Info.MaxBlock, Info.MaxPatches);
end;

function OsrepM6DecMemOf(Src: PByte; SrcLen: QWord; out Mem: QWord): LongInt;
var
  Info: TOsrepM6Info;
begin
  Result := OsrepM6Info(Src, SrcLen, Info);
  Mem := Info.DecodeMem;
end;

function OsrepM6Info(Src: PByte; SrcLen: QWord;
  out Info: TOsrepM6Info): LongInt;
var
  S: TOsrepPtrStream;
  R: TArchiveReader;
begin
  Info := Default(TOsrepM6Info);
  LastErr := '';
  S := nil;
  R := nil;
  try
    try
      Result := OpenReader(Src, SrcLen, S, R);
      if Result <> OSREP_M6_OK then
        Exit;
      if IsV6(Src, SrcLen) then
      begin
        LastErr := 'a v6 stream: this unit reads v7 and v8 (-m6, -m7) only';
        Exit(OSREP_M6_E_VERSION);
      end;
      FillInfo(R, Info);
      Result := OSREP_M6_OK;
    except
      on E: Exception do
        Result := FromException(E);
    end;
  finally
    R.Free;
    S.Free;
  end;
  if Result <> OSREP_M6_OK then
    Info := Default(TOsrepM6Info);
end;

function OsrepM6Decode(Src: PByte; SrcLen: QWord; Dst: PByte;
  DstLen: QWord): LongInt;
var
  S: TOsrepPtrStream;
  R: TArchiveReader;
begin
  LastErr := '';
  S := nil;
  R := nil;
  try
    try
      Result := OpenReader(Src, SrcLen, S, R);
      if Result <> OSREP_M6_OK then
        Exit;
      if IsV6(Src, SrcLen) then
      begin
        LastErr := 'a v6 stream: this unit reads v7 and v8 (-m6, -m7) only';
        Exit(OSREP_M6_E_VERSION);
      end;
      R.DecodeToMemory(Dst, DstLen);
      Result := OSREP_M6_OK;
    except
      on E: EOsrepError do
      begin
        Result := FromException(E);
        if Pos('not the original size', E.Message) > 0 then
          Result := OSREP_M6_E_DST
        else if Pos('not a v7 or v8 stream', E.Message) > 0 then
          Result := OSREP_M6_E_VERSION;
      end;
      on E: Exception do
        Result := FromException(E);
    end;
  finally
    R.Free;
    S.Free;
  end;
end;

{ IsV6 of a stream at its start, where it is left }
function IsV6Stream(S: TStream): Boolean;
var
  Head: array[0..4] of Byte;
  N, K: LongInt;
begin
  N := 0;
  repeat
    K := S.Read(Head[N], SizeOf(Head) - N);
    if K > 0 then
      Inc(N, K);
  until (K <= 0) or (N = SizeOf(Head));
  S.Position := 0;
  Result := IsV6(@Head[0], N);
end;

function ReadStream(Src, Dst: TStream; DstLen, MaxMem: QWord;
  out OrigLen: QWord; Info: POsrepM6Info = nil): LongInt;
var
  S: TOsrepSource;
  O: TOsrepReadBack;
  R: TArchiveReader;
  Head: TArchiveInfo;
begin
  OrigLen := 0;
  LastErr := '';
  S := nil;
  O := nil;
  R := nil;
  Result := OSREP_M6_E_INTERNAL;
  try
    try
      if Src = nil then
      begin
        LastErr := 'nil stream';
        Exit(OSREP_M6_E_ARG);
      end;
      if Src = Dst then
      begin
        LastErr := 'the input and the output are the same stream';
        Exit(OSREP_M6_E_ARG);
      end;
      S := TOsrepSource.Create(Src);
      R := TArchiveReader.CreateFromStream(S, False);
      R.MemLimit := MaxMem;
      if IsV6Stream(S) then
      begin
        LastErr := 'a v6 stream: this unit reads v7 and v8 (-m6, -m7) only';
        Exit(OSREP_M6_E_VERSION);
      end;
      R.ReadInfo(Head);
      if not (R.Header.Version in [OsrepVersionV7, OsrepVersionV8]) then
      begin
        LastErr := 'not a v7 or v8 stream';
        Exit(OSREP_M6_E_VERSION);
      end;
      OrigLen := R.Header.OriginalSize;
      if Info <> nil then
        FillInfo(R, Info^);
      if Dst <> nil then
      begin
        if DstLen <> OrigLen then
        begin
          LastErr := 'DstLen is not the original size';
          Exit(OSREP_M6_E_DST);
        end;
        O := TOsrepReadBack.Create(Dst);
        R.DecodeToStream(O);
        O.Finish;
      end;
      Result := OSREP_M6_OK;
    except
      on E: Exception do
      begin
        Result := FromException(E);
        if (E is EStreamError) or ((S <> nil) and S.Failed) or
           ((O <> nil) and O.Failed) then
          Result := OSREP_M6_E_IO;
      end;
    end;
  finally
    R.Free;
    O.Free;
    if (S <> nil) and not S.Leave((Result = OSREP_M6_OK) and (Dst <> nil)) and
       (Result = OSREP_M6_OK) then
    begin
      LastErr := 'cannot move in the input';
      Result := OSREP_M6_E_IO;
    end;
    S.Free;
  end;
end;

function OsrepM6DecodeStream(Src, Dst: TStream; DstLen: QWord;
  MaxMem: QWord): LongInt;
var
  Orig: QWord;
begin
  if Dst = nil then
  begin
    LastErr := 'nil stream';
    Exit(OSREP_M6_E_ARG);
  end;
  Result := ReadStream(Src, Dst, DstLen, MaxMem, Orig);
end;

function OsrepM6OrigSizeStream(Src: TStream; out OrigLen: QWord): LongInt;
begin
  Result := ReadStream(Src, nil, 0, 0, OrigLen);
end;

function OsrepM6InfoStream(Src: TStream; out Info: TOsrepM6Info): LongInt;
var
  Orig: QWord;
begin
  Info := Default(TOsrepM6Info);
  Result := ReadStream(Src, nil, 0, 0, Orig, @Info);
  if Result <> OSREP_M6_OK then
    Info := Default(TOsrepM6Info);
end;

function OsrepM6ErrorText(Code: LongInt): string;
begin
  case Code of
    OSREP_M6_OK: Result := 'ok';
    OSREP_M6_E_DATA: Result := 'damaged or truncated stream';
    OSREP_M6_E_MEM: Result := 'out of memory';
    OSREP_M6_E_ARG: Result := 'bad parameter';
    OSREP_M6_E_DST: Result := 'output buffer too small or not the original size';
    OSREP_M6_E_VERSION: Result := 'not an .osr v7 or v8 stream';
    OSREP_M6_E_INTERNAL: Result := 'internal error';
    OSREP_M6_E_CANCELLED: Result := 'cancelled';
    OSREP_M6_E_IO: Result := 'cannot read or write a stream';
  else
    Result := 'unknown error';
  end;
end;

function OsrepM6LastError: string;
begin
  Result := LastErr;
end;

end.
