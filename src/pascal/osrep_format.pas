unit osrep_format;
{ v6 container structures and small byte/stream helpers.

  Traceability: spec/format-v6.md §2 and the v6 fixtures in
  tests/fixtures/v6/.  The footer is 36 bytes even though one line of the
  specification says "32 bytes"; the field list and "CRC of the previous 32
  bytes" fix the real size, and the fixtures confirm it. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes;

const
  OsrepMagicHeader = LongWord($3652534F); { "OSR6", little endian }
  OsrepMagicFooter = LongWord($4652534F); { "OSRF", little endian }
  OsrepMagicMeta   = LongWord($52505544); { "DUPR", little endian }

  OsrepVersion          = 6;
  { v7 (spec/format-v7.md): the match table first, blocks of literals only;
    written by -m6 }
  OsrepMagicHeaderV7 = LongWord($3752534F); { "OSR7", little endian }
  OsrepVersionV7        = 7;

  { the product version, not the format version }
  OsrepProductVersion   = '0.1.3';
  OsrepProductDate      = '2026-12-24';

  OsrepHeaderSize       = 28;
  OsrepFooterSize       = 36;
  OsrepBlockHeaderSize  = 16;
  OsrepMetaMinSize      = 8;  { magic + version u32 }

  { fixture-observed hash ids: 4 = 16-byte VHASH-128 digest with a 32-byte
    seed; 1 = checksum disabled (hash_size=0).  See spec/format-v6.md §2.6. }
  OsrepHashIdVhash     = 4;
  OsrepHashIdDisabled  = 1;
  OsrepHashSizeVhash   = 16;
  OsrepSeedSizeVhash   = 32;

type
  EOsrepError = class(Exception)
  private
    FCode: Integer;
  public
    constructor Create(ACode: Integer; const AMsg: string);
    property Code: Integer read FCode;
  end;

  { still exit code 4 in the CLI; the library gives them their own codes }
  EOsrepVersionError = class(EOsrepError);      { written by a newer OSREP }
  EOsrepUnsupportedError = class(EOsrepError);  { a digest not implemented }

  TArchiveHeader = record
    Version: Byte;
    Flags: Byte;
    HashId: Byte;
    HashSize: Byte;
    MaxMatch: LongWord;
    BlockCount: LongWord;
    OriginalSize: QWord;
    HeaderCrc: LongWord;
  end;

  TArchiveFooter = record
    BlockCount: LongWord;
    StatSize: QWord;
    MetaOffset: QWord;
    MetaSize: LongWord;
    BlocksCrc: LongWord;
    FooterCrc: LongWord;
  end;

  TBlockHeader = record
    LiteralBytes: LongWord;
    OrigSize: LongWord;
    StatSize: LongWord;
    BlockCrc: LongWord;
  end;

  TArchiveInfo = record
    BlockCount: LongWord;
    MaxMatch: LongWord;
    OriginalSize: QWord;
    OutputSize: QWord;
    StatSize: QWord;
    MetaSize: LongWord;
    HashId: Byte;
    HashSize: Byte;
    Flags: Byte;
  end;

function GetU32LE(const Buf: TBytes; Offset: SizeInt): LongWord;
function GetU64LE(const Buf: TBytes; Offset: SizeInt): QWord;
procedure PutU32LE(var Buf: array of Byte; Offset: SizeInt; Value: LongWord);
procedure PutU64LE(var Buf: array of Byte; Offset: SizeInt; Value: QWord);
{ Count as an array length.  SizeInt(Count) keeps only the low 32 bits in a
  32-bit build, without an error; this raises when the memory cannot be
  addressed.  Use it for any length that comes from a 64-bit size. }
function MemLen(Count: QWord): SizeInt;
{ TStream.ReadBuffer and WriteBuffer take a LongInt: a count of 2 GiB or more
  turns negative there and moves nothing, without an error.  These take the
  whole count, in pieces; use them for any count that is not a small
  constant. }
procedure StreamReadAll(Stream: TStream; P: Pointer; Count: QWord);
procedure StreamWriteAll(Stream: TStream; P: Pointer; Count: QWord);
procedure ReadExact(Stream: TStream; var Buf; Count: SizeInt; const What: string);
function SeedSizeFor(HashId, HashSize: Byte; out SeedSize: SizeInt): Boolean;
procedure DataError(const Msg: string);

implementation

constructor EOsrepError.Create(ACode: Integer; const AMsg: string);
begin
  inherited Create(AMsg);
  FCode := ACode;
end;

function GetU32LE(const Buf: TBytes; Offset: SizeInt): LongWord;
begin
  Result := LongWord(Buf[Offset]) or
            (LongWord(Buf[Offset + 1]) shl 8) or
            (LongWord(Buf[Offset + 2]) shl 16) or
            (LongWord(Buf[Offset + 3]) shl 24);
end;

function GetU64LE(const Buf: TBytes; Offset: SizeInt): QWord;
begin
  Result := QWord(GetU32LE(Buf, Offset)) or
            (QWord(GetU32LE(Buf, Offset + 4)) shl 32);
end;

procedure PutU32LE(var Buf: array of Byte; Offset: SizeInt; Value: LongWord);
begin
  Buf[Offset] := Byte(Value);
  Buf[Offset + 1] := Byte(Value shr 8);
  Buf[Offset + 2] := Byte(Value shr 16);
  Buf[Offset + 3] := Byte(Value shr 24);
end;

procedure PutU64LE(var Buf: array of Byte; Offset: SizeInt; Value: QWord);
begin
  PutU32LE(Buf, Offset, LongWord(Value and QWord($FFFFFFFF)));
  PutU32LE(Buf, Offset + 4, LongWord(Value shr 32));
end;

function MemLen(Count: QWord): SizeInt;
begin
  if Count > QWord(High(SizeInt)) then
    raise EOsrepError.Create(3, Format('this needs %d bytes in memory at ' +
      'once, more than a %d-bit program can have',
      [Count, SizeOf(Pointer) * 8]));
  Result := SizeInt(Count);
end;

const
  StreamPiece = QWord(1) shl 30;

procedure StreamReadAll(Stream: TStream; P: Pointer; Count: QWord);
var
  N: LongInt;
begin
  while Count > 0 do
  begin
    N := LongInt(StreamPiece);
    if Count < StreamPiece then
      N := LongInt(Count);
    Stream.ReadBuffer(P^, N);
    Inc(PByte(P), N);
    Dec(Count, QWord(N));
  end;
end;

procedure StreamWriteAll(Stream: TStream; P: Pointer; Count: QWord);
var
  N: LongInt;
begin
  while Count > 0 do
  begin
    N := LongInt(StreamPiece);
    if Count < StreamPiece then
      N := LongInt(Count);
    Stream.WriteBuffer(P^, N);
    Inc(PByte(P), N);
    Dec(Count, QWord(N));
  end;
end;

procedure ReadExact(Stream: TStream; var Buf; Count: SizeInt; const What: string);
begin
  if Count = 0 then
    Exit;
  try
    StreamReadAll(Stream, @Buf, QWord(Count));
  except
    on E: Exception do
      raise EOsrepError.Create(4, 'truncated archive: ' + What);
  end;
end;

function SeedSizeFor(HashId, HashSize: Byte; out SeedSize: SizeInt): Boolean;
begin
  SeedSize := 0;
  if HashSize = 0 then
  begin
    { No per-block digest: no digest bytes and no seed; hash_id is ignored. }
    Result := True;
    Exit;
  end;
  case HashId of
    0: Result := HashSize = 16; { MD5, seed 0 }
    2: Result := HashSize = 20; { SHA-1, seed 0 }
    3: Result := HashSize = 64; { SHA-512, seed 0 }
    4: begin
         Result := HashSize = OsrepHashSizeVhash;
         if Result then
           SeedSize := OsrepSeedSizeVhash;
       end;
    5: begin
         Result := HashSize = 8; { SipHash-2-4 }
         if Result then
           SeedSize := 16;
       end;
  else
    Result := False;
  end;
end;

procedure DataError(const Msg: string);
begin
  raise EOsrepError.Create(4, Msg);
end;

end.
