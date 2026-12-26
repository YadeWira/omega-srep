{ osrep_v6: the methods -m0 to -m5 of OSREP, with or without -dup (stream
  format v6, frozen), for programs that embed them, memory to memory.  MIT.

  The stream is a standard .osr v6 (spec/format-v6.md), byte for byte what the
  command line writes with the same options.  For -m6 and -m7 there is
  osrep_m6; its codes (OSREP_M6_OK, ...) are the ones used here.

    OsrepV6ParamsDefault(P, 3);           what `osrep -m3` writes
    Cap := OsrepV6Bound(SrcLen, P);
    R := OsrepV6Encode(Src, SrcLen, Dst, Cap, DstLen, P);
    R := OsrepV6OrigSize(Stream, StreamLen, OrigLen);
    R := OsrepV6Decode(Stream, StreamLen, Out, OrigLen);

  Every call returns OSREP_M6_OK or an error code; none raises.  The calls
  keep no global state, use no files, and may run on several threads at once.
  Progress and cancellation: OsrepSetHooks, in osrep_format.  Since 1.2.0. }

unit osrep_v6;

{$mode objfpc}{$H+}

interface

uses
  Classes;

const
  { limits of TOsrepV6Params }
  OSREP_V6_MINLEN_DEFAULT = 4;
  OSREP_V6_MINLEN_MIN = 4;
  OSREP_V6_MINLEN_MAX = 65536;
  OSREP_V6_BLOCK_DEFAULT = 8 * 1024 * 1024;
  OSREP_V6_BLOCK_MIN = 4096;
  OSREP_V6_BLOCK_MAX = 256 * 1024 * 1024;

type
  { It may grow in a later version: fill it with OsrepV6ParamsDefault first }
  TOsrepV6Params = record
    { 0 to 5, as -m0 to -m5: 0 stores, 1 and 2 only remove duplicate chunks,
      3 to 5 are an LZ77 inside each block }
    Method: LongInt;
    { -dup: removes duplicate chunks of the whole input first.  Methods 1 and
      2 always do. }
    Dup: Boolean;
    { a VHASH-128 digest per block; off, every block still has a CRC-32C }
    Digest: Boolean;
    { shortest match, methods 3 to 5 (-l) }
    MinLen: LongWord;
    { block size, in bytes (-b) }
    BlockSize: LongWord;
    { depth of the match search, methods 3 to 5 (-a); 1 or more }
    ChainDepth: LongWord;
    { one position in Stride is indexed, methods 3 to 5 (-c); 1 or more }
    Stride: LongWord;
    { threads of OsrepV6Encode, a block each: 1 (the default) stays on the
      calling thread, 0 is one per CPU up to 8, at most 64.  The stream is the
      same for any value.  On Unix the program needs cthreads, first in its
      uses clause; without it everything runs on the calling thread.  Decoding
      uses one thread. }
    Threads: LongInt;
    { the number the digest's seed is made from (--seed) }
    Seed: QWord;
  end;

{ what `osrep -m<Method>` uses, but one thread }
procedure OsrepV6ParamsDefault(out P: TOsrepV6Params; Method: LongInt = 3);
{ OSREP_M6_OK if P is usable }
function OsrepV6Check(const P: TOsrepV6Params): LongInt;
{ the largest stream OsrepV6Encode writes for SrcLen bytes: a buffer of this
  size never gives OSREP_M6_E_DST }
function OsrepV6Bound(SrcLen: QWord; const P: TOsrepV6Params): QWord;
function OsrepV6Encode(Src: PByte; SrcLen: QWord; Dst: PByte; DstCap: QWord;
  out DstLen: QWord; const P: TOsrepV6Params): LongInt;

{ the original size a v6 stream decodes to, after -dup too (header, footer and
  chunk list checked).  A v7 or v8 stream gives OSREP_M6_E_VERSION, as a v6
  one does in OsrepM6OrigSize. }
function OsrepV6OrigSize(Src: PByte; SrcLen: QWord;
  out OrigLen: QWord): LongInt;
{ decodes a whole stream into Dst; DstLen must be the original size.  On an
  error Dst may hold part of the output. }
function OsrepV6Decode(Src: PByte; SrcLen: QWord; Dst: PByte;
  DstLen: QWord): LongInt;

{ The same from a stream to a stream, as OsrepM6DecodeStream: Src from its
  position to its end, Dst from its position on, readable and seekable (a file
  opened with fmCreate is).  -dup needs no temporary file: repeated chunks are
  read back from Dst.  The memory is about two blocks and 32 bytes for
  each match of a block; with -dup, 9 MiB and 5 times the chunk list more.
  MaxMem > 0 is a limit (OSREP_M6_E_MEM).  For the streams of OSREP it is
  checked before writing; one with matches from block to block may pass it
  after a part of the output.
  Src must have a size and allow seeking; it is left at its end, or where it
  was if the call fails.  Dst is never made shorter: with an older, longer
  file, set Dst.Size := Dst.Position after the call.  Src and Dst cannot be
  the same stream or file. }
function OsrepV6DecodeStream(Src, Dst: TStream; DstLen: QWord;
  MaxMem: QWord = 0): LongInt;
{ OsrepV6OrigSize of a stream; its position does not change, also if it
  fails }
function OsrepV6OrigSizeStream(Src: TStream; out OrigLen: QWord): LongInt;

{ The memory OsrepV6DecodeStream needs for a stream: a MaxMem of this is
  enough.  Mem = 0: not known before decoding, for matches from block to block,
  which OSREP does not write.  It reads the stream but not its literals; its
  position does not change, also if it fails.  Since 1.3.1. }
function OsrepV6DecodeStreamMem(Src: TStream; out Mem: QWord): LongInt;

function OsrepV6ErrorText(Code: LongInt): string;
{ the message of the last error of this unit on this thread ('' after a
  success) }
function OsrepV6LastError: string;

implementation

uses
  SysUtils, osrep_format, osrep_encoder, osrep_decoder, osrep_dedup,
  osrep_m6;

threadvar
  LastErr: string;

function Fail(Code: LongInt; const Msg: string): LongInt;
begin
  LastErr := Msg;
  Result := Code;
end;

function FromException(E: Exception): LongInt;
begin
  Result := OSREP_M6_E_INTERNAL;
  if E is EOsrepFixedFull then
    Result := OSREP_M6_E_DST
  else if E is EOutOfMemory then
    Result := OSREP_M6_E_MEM
  else if E is EOsrepMemLimit then
    Result := OSREP_M6_E_MEM
  else if E is EOsrepVersionError then
    Result := OSREP_M6_E_VERSION
  else if E is EOsrepError then
    case EOsrepError(E).Code of
      2: Result := OSREP_M6_E_ARG;
      6: Result := OSREP_M6_E_DST;
      OsrepErrorCancelled: Result := OSREP_M6_E_CANCELLED;
    else
      Result := OSREP_M6_E_DATA;
    end;
  LastErr := E.Message;
  if E is EOsrepVersionError then
    LastErr := StringReplace(LastErr, 'this version reads v6, v7 and v8',
      'this unit reads v6', []);
end;

procedure OsrepV6ParamsDefault(out P: TOsrepV6Params; Method: LongInt);
begin
  P.Method := Method;
  P.Dup := Method in [1, 2];
  P.Digest := True;
  P.MinLen := OSREP_V6_MINLEN_DEFAULT;
  P.BlockSize := OSREP_V6_BLOCK_DEFAULT;
  P.ChainDepth := 16;
  P.Stride := 1;
  P.Threads := 1;
  P.Seed := 0;
end;

function OsrepV6Check(const P: TOsrepV6Params): LongInt;
begin
  Result := OSREP_M6_E_ARG;
  if (P.Method < 0) or (P.Method > 5) then
    Exit;
  if (P.MinLen < OSREP_V6_MINLEN_MIN) or (P.MinLen > OSREP_V6_MINLEN_MAX) then
    Exit;
  if (P.BlockSize < OSREP_V6_BLOCK_MIN) or
     (P.BlockSize > OSREP_V6_BLOCK_MAX) then
    Exit;
  if (P.ChainDepth < 1) or (P.ChainDepth > LongWord(High(LongInt))) or
     (P.Stride < 1) or (P.Stride > LongWord(High(LongInt))) or
     (P.Threads < 0) then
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

{ how much larger than its data the records and literals of a block can be }
function BlockExcess(Len: QWord; const P: TOsrepV6Params): QWord;
var
  Cost: QWord;
begin
  Result := 0;
  if (P.Method < 3) or (Len < P.MinLen) then
    Exit;
  { A match removes its length from the literals and adds three varints: its
    length, its distance (under Len) and the advance of its source.  The
    advances of a block add up to less than Len, so together they take one
    byte each and at most Len / 128 more.  A longer match never costs more
    than one of MinLen, and there is no room for more than Len / MinLen. }
  Cost := VarLen(P.MinLen) + VarLen(Len) + 1;
  if Cost > P.MinLen then
    Result := (Len div P.MinLen) * (Cost - P.MinLen);
  Inc(Result, Len div 128);
end;

function OsrepV6Bound(SrcLen: QWord; const P: TOsrepV6Params): QWord;
var
  Blocks, Rest, PerBlock: QWord;
begin
  if P.BlockSize = 0 then
    Exit(0);     { OsrepV6Check refuses it }
  Blocks := SrcLen div P.BlockSize;
  Rest := SrcLen mod P.BlockSize;
  PerBlock := OsrepBlockHeaderSize;
  Result := OsrepHeaderSize + OsrepFooterSize + SrcLen;
  if P.Digest then
  begin
    Inc(PerBlock, OsrepHashSizeVhash);
    Inc(Result, OsrepSeedSizeVhash);
  end;
  Inc(Result, Blocks * (PerBlock + BlockExcess(P.BlockSize, P)));
  if Rest > 0 then
    Inc(Result, PerBlock + BlockExcess(Rest, P));
  { the chunk list: 28 bytes, and up to 6 for each chunk (a tag and its
    length, or a tag and a 32-bit number as a varint); every chunk but the
    last has OsrepDupMinChunk bytes or more.  The body is never larger than
    the input. }
  if P.Dup or (P.Method in [1, 2]) then
    Inc(Result, 28 + 6 * (SrcLen div OsrepDupMinChunk + 1));
end;

function OsrepV6Encode(Src: PByte; SrcLen: QWord; Dst: PByte; DstCap: QWord;
  out DstLen: QWord; const P: TOsrepV6Params): LongInt;
var
  Opt: TEncoderOptions;
  InS, Body: TStream;
  OutS: TOsrepFixedOut;
  Meta: TBytes;
  Chunker: TDedupChunker;
begin
  DstLen := 0;
  LastErr := '';
  Result := OsrepV6Check(P);
  if Result <> OSREP_M6_OK then
    Exit(Fail(Result, OsrepV6ErrorText(Result)));
  if ((Src = nil) and (SrcLen > 0)) or (Dst = nil) or
     (SrcLen > QWord(High(PtrInt))) then
    Exit(Fail(OSREP_M6_E_ARG, 'nil buffer or input too large'));
  InS := nil;
  Body := nil;
  OutS := nil;
  try
    try
      Opt := DefaultEncoderOptions;
      Opt.Method := P.Method;
      Opt.MinMatch := P.MinLen;
      Opt.BlockSize := P.BlockSize;
      Opt.ChainDepth := P.ChainDepth;
      Opt.Stride := P.Stride;
      Opt.Threads := P.Threads;
      Opt.UseHash := P.Digest;
      if P.Digest then
        Opt.Seed := SeedFromNumber(P.Seed)
      else
        Opt.Seed := nil;
      Meta := nil;
      InS := TOsrepPtrStream.Create(Src, SrcLen);
      if P.Dup or (P.Method in [1, 2]) then
      begin
        if P.Method = 1 then
          Chunker := dcFixedWindow
        else
          Chunker := dcOrder1;
        Body := BuildDedup(InS, Chunker, Meta);
      end;
      OutS := TOsrepFixedOut.Create(Dst, DstCap);
      if Body <> nil then
        EncodeToStream(Body, OutS, Opt, Meta)
      else
        EncodeToStream(InS, OutS, Opt);
      DstLen := QWord(OutS.Size);
      Result := OSREP_M6_OK;
    except
      on E: Exception do
        Result := FromException(E);
    end;
  finally
    Body.Free;
    InS.Free;
    OutS.Free;
  end;
end;

{ Decode = False: only the size }
function Read(Src: PByte; SrcLen: QWord; Dst: PByte; DstLen: QWord;
  Decode: Boolean; out OrigLen: QWord): LongInt;
var
  S: TOsrepPtrStream;
  OutS: TOsrepFixedOut;
  R: TArchiveReader;
  Info: TArchiveInfo;
  One: Byte;
begin
  OrigLen := 0;
  LastErr := '';
  if ((Src = nil) and (SrcLen > 0)) or (SrcLen > QWord(High(PtrInt))) then
    Exit(Fail(OSREP_M6_E_ARG, 'nil buffer or stream too large'));
  S := nil;
  OutS := nil;
  R := nil;
  try
    try
      S := TOsrepPtrStream.Create(Src, SrcLen);
      R := TArchiveReader.CreateFromStream(S, False);
      R.ReadInfo(Info);
      if R.Header.Version <> OsrepVersion then
        Exit(Fail(OSREP_M6_E_VERSION,
          'a v7 or v8 stream (-m6, -m7): osrep_m6 reads them'));
      OrigLen := Info.OutputSize;
      if Decode then
      begin
        if DstLen <> OrigLen then
          Exit(Fail(OSREP_M6_E_DST, 'the buffer is not the original size'));
        if DstLen = 0 then
          Dst := @One
        else if Dst = nil then
          Exit(Fail(OSREP_M6_E_ARG, 'nil buffer'));
        OutS := TOsrepFixedOut.Create(Dst, DstLen);
        R.NoTempFiles := True;
        R.DecodeToStream(OutS);
        if QWord(OutS.Size) <> DstLen then
          Exit(Fail(OSREP_M6_E_DATA, 'the stream is shorter than it says'));
      end;
      Result := OSREP_M6_OK;
    except
      on E: Exception do
        Result := FromException(E);
    end;
  finally
    R.Free;
    OutS.Free;
    S.Free;
  end;
end;

function OsrepV6OrigSize(Src: PByte; SrcLen: QWord;
  out OrigLen: QWord): LongInt;
begin
  Result := Read(Src, SrcLen, nil, 0, False, OrigLen);
end;

function OsrepV6Decode(Src: PByte; SrcLen: QWord; Dst: PByte;
  DstLen: QWord): LongInt;
var
  Orig: QWord;
begin
  Result := Read(Src, SrcLen, Dst, DstLen, True, Orig);
end;

function ReadStream(Src, Dst: TStream; DstLen, MaxMem: QWord;
  out OrigLen: QWord; Mem: PQWord = nil): LongInt;
var
  S: TOsrepSource;
  O: TOsrepReadBack;
  R: TArchiveReader;
  Info: TArchiveInfo;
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
      R.ReadInfo(Info);
      if R.Header.Version <> OsrepVersion then
        Exit(Fail(OSREP_M6_E_VERSION,
          'a v7 or v8 stream (-m6, -m7): osrep_m6 reads them'));
      OrigLen := Info.OutputSize;
      if Mem <> nil then
        Mem^ := R.ReadBackMemoryV6;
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

function OsrepV6DecodeStream(Src, Dst: TStream; DstLen: QWord;
  MaxMem: QWord): LongInt;
var
  Orig: QWord;
begin
  if Dst = nil then
    Exit(Fail(OSREP_M6_E_ARG, 'nil stream'));
  Result := ReadStream(Src, Dst, DstLen, MaxMem, Orig);
end;

function OsrepV6OrigSizeStream(Src: TStream; out OrigLen: QWord): LongInt;
begin
  Result := ReadStream(Src, nil, 0, 0, OrigLen);
end;

function OsrepV6DecodeStreamMem(Src: TStream; out Mem: QWord): LongInt;
var
  Orig: QWord;
begin
  Mem := 0;
  Result := ReadStream(Src, nil, 0, 0, Orig, @Mem);
  if Result <> OSREP_M6_OK then
    Mem := 0;
end;

function OsrepV6ErrorText(Code: LongInt): string;
begin
  if Code = OSREP_M6_E_VERSION then
    Result := 'not an .osr v6 stream'
  else
    Result := OsrepM6ErrorText(Code);
end;

function OsrepV6LastError: string;
begin
  Result := LastErr;
end;

end.
