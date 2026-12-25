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

  { v8 (spec/format-v8.md): v7 with patches in the matches and a place for
    extensions; written by -m7.  DRAFT, not frozen }
  OsrepMagicHeaderV8 = LongWord($3852534F); { "OSR8", little endian }
  OsrepVersionV8        = 8;
  { the first section of the extension area: the limits (u32 max_origsize, u32
    max_patch_bytes, u64 max_distance), and the largest max_origsize }
  OsrepExtLimits        = 1;
  OsrepExtLimitsSize    = 16;
  OsrepV8MaxBlock       = 256 shl 20;
  OsrepMaxExtSize       = 16 shl 20;
  OsrepNearBlockSize    = 32 shl 20;   { -m7's default }

  { the product version, not the format version }
  OsrepProductVersion   = '1.2.0';
  OsrepProductDate      = '2026-12-25';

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
    { v8: what the archive declares.  Not in the drafts of 1.1.x }
    HasLimits: Boolean;
    MaxOrigSize, MaxPatchBytes: LongWord;
    MaxDistance: QWord;
  end;

  { a read-only stream over the caller's memory, without a copy }
  TOsrepPtrStream = class(TCustomMemoryStream)
  public
    constructor Create(P: Pointer; Len: QWord);
    function Write(const Buffer; Count: LongInt): LongInt; override;
  end;

  { the decoder would need more memory than the limit it was given }
  EOsrepMemLimit = class(EOsrepError);

  { A caller's stream, from its position on.  Failed tells an error of the
    disk from a damaged archive. }
  TOsrepSource = class(TStream)
  private
    FBase: TStream;
    FStart, FLen, FPos: Int64;
    FFailed: Boolean;
  protected
    function GetSize: Int64; override;
  public
    constructor Create(ABase: TStream);
    { ABase back to where it was, or to its end; False if it fails }
    function Leave(AtEnd: Boolean): Boolean;
    function Read(var Buffer; Count: LongInt): LongInt; override;
    function Write(const Buffer; Count: LongInt): LongInt; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
    property Failed: Boolean read FFailed;
  end;

  { The output of a decoder that reads back what it wrote, instead of keeping
    it in memory.  Written in order from the position ABase has; ABase must
    be readable and seekable. }
  TOsrepReadBack = class(TStream)
  private
    const
      PageBits = 14;
      PageCount = 512;   { 8 MiB in all }
    var
      FBase: TStream;
      FStart, FPos, FAt: Int64;   { FAt: where FBase is, from FStart }
      FFailed: Boolean;
      FCache: PByte;
      FPage: array[0..PageCount - 1] of Int64;
      FHave: array[0..PageCount - 1] of LongInt;
    procedure Fetch(Off: Int64; P: PByte; Count: LongInt);
  protected
    function GetSize: Int64; override;
  public
    const
      MemoryUse = PageCount shl PageBits;
    constructor Create(ABase: TStream);
    destructor Destroy; override;
    function Read(var Buffer; Count: LongInt): LongInt; override;
    function Write(const Buffer; Count: LongInt): LongInt; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
    { Count bytes already written, at Off }
    procedure ReadBack(Off: QWord; P: PByte; Count: SizeInt);
    { leaves the caller's stream after the last byte }
    procedure Finish;
    property Failed: Boolean read FFailed;
  end;

  EOsrepFixedFull = class(Exception);

  { writes into the caller's fixed buffer }
  TOsrepFixedOut = class(TStream)
  private
    FMem: PByte;
    FCap, FPos, FSize: QWord;
  protected
    function GetSize: Int64; override;
  public
    constructor Create(P: PByte; Cap: QWord);
    function Read(var Buffer; Count: LongInt): LongInt; override;
    function Write(const Buffer; Count: LongInt): LongInt; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
  end;

{ raises (code 3) for a pipe or a device: it cannot be read as a file }
procedure OsrepCheckSized(S: TStream; const Name: string);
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

{ Progress and cancellation for a program that embeds OSREP.  The hooks belong
  to the thread that sets them, stay until OsrepClearHooks, and are called
  only on it, by the calls it makes (OsrepM6Encode, OsrepM6Decode, the same of
  osrep_v6, OsrepRunArgs), whatever the threads those use.  They do not change
  the output.  A hook must not raise an exception.

  Progress: Done of Total bytes of pass Pass of Passes (-m6 encodes in 3
  passes, or only in the last one for a tiny input, and everything else takes
  1); Done never goes back in a pass and ends at
  Total.  Cancel: any value but 0 ends the call with OsrepErrorCancelled
  (OSREP_M6_E_CANCELLED).  Both come after each few hundred KiB in a -m6
  search, at least after every block elsewhere.  While -dup looks for its
  chunks, before the first block, only Cancel is called. }
const
  OsrepErrorCancelled = 7;

type
  TOsrepProgressHook = procedure(User: Pointer; Pass, Passes: LongWord;
    Done, Total: QWord);
  TOsrepCancelHook = function(User: Pointer): LongInt;

{ either may be nil }
procedure OsrepSetHooks(Progress: TOsrepProgressHook; Cancel: TOsrepCancelHook;
  User: Pointer);
procedure OsrepClearHooks;
{ for the encoder and the decoder: calls the hooks of this thread }
procedure OsrepStep(Pass, Passes: LongWord; Done, Total: QWord);
{ only the cancel hook }
procedure OsrepCheckCancel;
{ A thread calls it first, while there is memory: raising an exception takes a
  little of it, and Free Pascal ends the process when there is none.  This
  leaves it in the heap of the thread. }
procedure OsrepThreadBegin;
{ For the program and the library, around the work of a call: a block of
  memory that is given back when an allocation fails, so that the exception
  finds room.  It needs OsrepReserveInstall, once, which takes ErrorProc. }
procedure OsrepReserveInstall;
procedure OsrepReserveBegin;
procedure OsrepReserveEnd;
{ Is there memory for one more thread?  A thread that finds none when it
  starts or ends takes the whole process with it. }
function OsrepRoomForThread: Boolean;
{ Starts F(P), if there is room, and waits for it to set Ready, which it does
  after OsrepThreadBegin: the memory that a thread takes to start is then
  taken.  0 if it did not start. }
function OsrepStartThread(F: TThreadFunc; P: Pointer;
  Ready: PRTLEvent): TThreadID;
const
  { enough for every thread of OSREP.  The default takes 4 to 8 MiB of the
    address space for each }
  OsrepThreadStack = 512 * 1024;

implementation

uses
  {$ifdef windows}Windows{$else}BaseUnix{$endif};

var
  ThreadsWarm: Boolean = False;

threadvar
  HookProgress: TOsrepProgressHook;
  HookCancel: TOsrepCancelHook;
  HookUser: Pointer;
  Reserve: Pointer;

procedure OsrepSetHooks(Progress: TOsrepProgressHook; Cancel: TOsrepCancelHook;
  User: Pointer);
begin
  HookProgress := Progress;
  HookCancel := Cancel;
  HookUser := User;
end;

procedure OsrepClearHooks;
begin
  OsrepSetHooks(nil, nil, nil);
end;

procedure OsrepStep(Pass, Passes: LongWord; Done, Total: QWord);
begin
  if Assigned(HookProgress) then
    HookProgress(HookUser, Pass, Passes, Done, Total);
  OsrepCheckCancel;
end;

procedure OsrepCheckCancel;
begin
  if Assigned(HookCancel) and (HookCancel(HookUser) <> 0) then
    raise EOsrepError.Create(OsrepErrorCancelled, 'cancelled');
end;

procedure OsrepThreadBegin;
begin
  try
    raise EOsrepError.Create(3, StringOfChar(' ', 200));
  except
  end;
end;

var
  OldErrorProc: TErrorProc = nil;

procedure ReserveErrorProc(ErrNo: LongInt; Address: CodePointer;
  Frame: Pointer);
begin
  if ErrNo = 203 then
    OsrepReserveEnd;
  if Assigned(OldErrorProc) then
    OldErrorProc(ErrNo, Address, Frame);
end;

procedure OsrepReserveInstall;
begin
  if ErrorProc = @ReserveErrorProc then
    Exit;
  OldErrorProc := ErrorProc;
  ErrorProc := @ReserveErrorProc;
end;

procedure OsrepReserveBegin;
begin
  OsrepThreadBegin;
  if (ErrorProc = @ReserveErrorProc) and (Reserve = nil) then
    try
      Reserve := GetMem(128 * 1024);
    except
      Reserve := nil;
    end;
end;

procedure OsrepReserveEnd;
var
  P: Pointer;
begin
  P := Reserve;
  Reserve := nil;
  if P <> nil then
    FreeMem(P);
end;

{ A pipe gives -1 without an exception; any exception of a caller's stream
  is an error of the stream }
function PositionOf(S: TStream): Int64;
begin
  try
    Result := S.Position;
  except
    on E: Exception do
      raise EStreamError.Create(E.Message);
  end;
  if Result < 0 then
    raise EStreamError.Create('the stream cannot seek');
end;

function WarmThread(P: Pointer): PtrInt;
begin
  Result := 0;
end;

function OsrepRoomForThread: Boolean;
const
  Room = 4 shl 20;   { its stack, its heap, the C library's }
var
  P: Pointer;
  Id, T: TThreadID;
begin
{$ifdef windows}
  P := VirtualAlloc(nil, Room, MEM_RESERVE, PAGE_NOACCESS);
  Result := P <> nil;
  if Result then
    VirtualFree(P, 0, MEM_RELEASE);
{$else}
  P := fpmmap(nil, Room, PROT_READ or PROT_WRITE,
    MAP_PRIVATE or MAP_ANONYMOUS, -1, 0);
  Result := P <> Pointer(-1);
  if Result then
    fpmunmap(P, Room);
{$endif}
  if ThreadsWarm or not Result then
    Exit;
  { the first thread that ends loads a library (libgcc_s with glibc): now,
    while there is memory for it }
  Id := TThreadID(0);
  T := BeginThread(@WarmThread, nil, Id, OsrepThreadStack);
  Result := T <> TThreadID(0);
  if Result then
  begin
    WaitForThreadTerminate(T, 0);
    CloseThread(T);
    ThreadsWarm := True;
  end;
end;

function OsrepStartThread(F: TThreadFunc; P: Pointer;
  Ready: PRTLEvent): TThreadID;
var
  Id: TThreadID;
begin
  Result := TThreadID(0);
  if not OsrepRoomForThread then
    Exit;
  Id := TThreadID(0);
  Result := BeginThread(F, P, Id, OsrepThreadStack);
  if Result <> TThreadID(0) then
    RTLEventWaitFor(Ready);
end;

{ A pipe or a device as an input: they have no size (or say 0), and the
  archive would have nothing of them. }
procedure OsrepCheckSized(S: TStream; const Name: string);
var
  B: Byte;
  N: Int64;
begin
  N := S.Size;
  if (N < 0) or ((N = 0) and (S.Read(B, 1) > 0)) then
    raise EOsrepError.Create(3, 'the input is a pipe or a device, without a ' +
      'size: ' + Name);
  if N = 0 then
    S.Position := 0;
end;

constructor TOsrepSource.Create(ABase: TStream);
begin
  inherited Create;
  FBase := ABase;
  FStart := PositionOf(ABase);
  try
    FLen := ABase.Size;
  except
    on E: Exception do
      raise EStreamError.Create(E.Message);
  end;
  if FLen < 0 then
    raise EStreamError.Create('the stream has no size');
  Dec(FLen, FStart);
  if FLen < 0 then
    FLen := 0;
end;

function TOsrepSource.Leave(AtEnd: Boolean): Boolean;
var
  P: Int64;
begin
  P := FStart;
  if AtEnd then
    Inc(P, FLen);
  try
    if FBase.Position <> P then
      FBase.Position := P;
    Result := FBase.Position = P;
  except
    Result := False;
  end;
end;

function TOsrepSource.GetSize: Int64;
begin
  Result := FLen;
end;

function TOsrepSource.Read(var Buffer; Count: LongInt): LongInt;
var
  N: LongInt;
begin
  Result := 0;
  if (Count <= 0) or (FPos >= FLen) then
    Exit;
  if Count > FLen - FPos then
    Count := LongInt(FLen - FPos);
  try
    if FBase.Position <> FStart + FPos then
      FBase.Position := FStart + FPos;
    while Result < Count do
    begin
      N := FBase.Read((PByte(@Buffer) + Result)^, Count - Result);
      if N <= 0 then
        raise EOsrepError.Create(3, 'cannot read the archive');
      Inc(Result, N);
    end;
  except
    FFailed := True;
    raise;
  end;
  Inc(FPos, Result);
end;

function TOsrepSource.Write(const Buffer; Count: LongInt): LongInt;
begin
  Result := 0;
end;

function TOsrepSource.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
begin
  case Origin of
    soBeginning: FPos := Offset;
    soCurrent: Inc(FPos, Offset);
    soEnd: FPos := FLen + Offset;
  end;
  Result := FPos;
end;

constructor TOsrepReadBack.Create(ABase: TStream);
var
  I: LongInt;
begin
  inherited Create;
  FBase := ABase;
  FStart := PositionOf(ABase);
  for I := 0 to PageCount - 1 do
    FPage[I] := -1;
end;

destructor TOsrepReadBack.Destroy;
begin
  if FCache <> nil then
    FreeMem(FCache);
  inherited Destroy;
end;

function TOsrepReadBack.GetSize: Int64;
begin
  Result := FPos;
end;

function TOsrepReadBack.Read(var Buffer; Count: LongInt): LongInt;
begin
  Result := 0;
end;

function TOsrepReadBack.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
begin
  Result := FPos;
end;

function TOsrepReadBack.Write(const Buffer; Count: LongInt): LongInt;
var
  N: LongInt;
begin
  Result := 0;
  try
    if FAt <> FPos then
      FBase.Position := FStart + FPos;
    FAt := -1;
    while Result < Count do
    begin
      N := FBase.Write((PByte(@Buffer) + Result)^, Count - Result);
      if N <= 0 then
        raise EOsrepError.Create(3, 'cannot write the output');
      Inc(Result, N);
    end;
  except
    FFailed := True;
    raise;
  end;
  Inc(FPos, Result);
  FAt := FPos;
end;

procedure TOsrepReadBack.Fetch(Off: Int64; P: PByte; Count: LongInt);
var
  N: LongInt;
begin
  try
    if FAt <> Off then
      FBase.Position := FStart + Off;
    FAt := -1;
    Inc(Off, Count);
    while Count > 0 do
    begin
      N := FBase.Read(P^, Count);
      if N <= 0 then
        raise EOsrepError.Create(3, 'cannot read the output back');
      Inc(P, N);
      Dec(Count, N);
    end;
  except
    FFailed := True;
    raise;
  end;
  FAt := Off;
end;

procedure TOsrepReadBack.ReadBack(Off: QWord; P: PByte; Count: SizeInt);
const
  PageSize = 1 shl PageBits;
var
  Pg: Int64;
  S, O, N: LongInt;
begin
  if (Count < 0) or (Off > QWord(FPos)) or (QWord(Count) > QWord(FPos) - Off)
  then
    raise EOsrepError.Create(5, 'match source is not written yet');
  while Count > 0 do
  begin
    if Count >= PageSize then
    begin
      N := 1 shl 26;
      if Count < N then
        N := LongInt(Count);
      Fetch(Int64(Off), P, N);
    end
    else
    begin
      Pg := Int64(Off shr PageBits);
      S := LongInt(Pg and (PageCount - 1));
      O := LongInt(Off and (PageSize - 1));
      N := PageSize - O;
      if Count < N then
        N := LongInt(Count);
      if FCache = nil then
        FCache := GetMem(MemoryUse);   { not cleared: most use a part }
      { a page read before it was whole is read again }
      if (FPage[S] <> Pg) or (FHave[S] < O + N) then
      begin
        FPage[S] := -1;
        FHave[S] := PageSize;
        if FPos - Pg shl PageBits < PageSize then
          FHave[S] := LongInt(FPos - Pg shl PageBits);
        Fetch(Pg shl PageBits, FCache + S shl PageBits, FHave[S]);
        FPage[S] := Pg;
      end;
      Move((FCache + S shl PageBits + O)^, P^, N);
    end;
    Inc(Off, QWord(N));
    Inc(P, N);
    Dec(Count, N);
  end;
end;

procedure TOsrepReadBack.Finish;
begin
  if FAt <> FPos then
    FBase.Position := FStart + FPos;
  FAt := FPos;
end;

constructor TOsrepPtrStream.Create(P: Pointer; Len: QWord);
begin
  inherited Create;
  SetPointer(P, PtrInt(Len));
end;

function TOsrepPtrStream.Write(const Buffer; Count: LongInt): LongInt;
begin
  raise EStreamError.Create('read-only stream');
  Result := 0;
end;

constructor TOsrepFixedOut.Create(P: PByte; Cap: QWord);
begin
  inherited Create;
  FMem := P;
  FCap := Cap;
  FPos := 0;
  FSize := 0;
end;

function TOsrepFixedOut.GetSize: Int64;
begin
  Result := Int64(FSize);
end;

function TOsrepFixedOut.Read(var Buffer; Count: LongInt): LongInt;
begin
  raise EStreamError.Create('write-only stream');
  Result := 0;
end;

function TOsrepFixedOut.Write(const Buffer; Count: LongInt): LongInt;
begin
  Result := 0;
  if Count <= 0 then
    Exit;
  if QWord(Count) > FCap - FPos then
    raise EOsrepFixedFull.Create('the output buffer is too small');
  Move(Buffer, FMem[FPos], Count);
  Inc(FPos, QWord(Count));
  if FPos > FSize then
    FSize := FPos;
  Result := Count;
end;

function TOsrepFixedOut.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
var
  NewPos: Int64;
begin
  case Origin of
    soBeginning: NewPos := Offset;
    soCurrent: NewPos := Int64(FPos) + Offset;
  else
    NewPos := Int64(FSize) + Offset;
  end;
  if (NewPos < 0) or (QWord(NewPos) > FCap) then
    raise EOsrepFixedFull.Create('seek outside the output buffer');
  FPos := QWord(NewPos);
  Result := NewPos;
end;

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
    raise EOsrepMemLimit.Create(3, Format('this needs %d bytes in memory at ' +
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
