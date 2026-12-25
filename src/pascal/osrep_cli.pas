unit osrep_cli;
{ The OSREP command line as a function: the `osrep` program and the
  library's osrep_run() are this code.

    OsrepRunArgs(Args, InH, OutH, ErrH, Close)

  runs one command line (Args without the program name) with "-" bound to
  the given handles (POSIX descriptors, Windows HANDLEs; -1 = the
  process's own standard one) and returns the exit code: 0 success,
  2 command line, 3 I/O or memory, 4 damaged data.  It never ends the
  process; every message goes to ErrH; with Close, the handles it was given
  (not -1) are closed before it returns.  Each call keeps its state on its
  own, so calls may run in parallel, and frees what it allocated.  When a
  call fails, the output file it created (not "-") is deleted. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, osrep_format;

function OsrepRunArgs(const Args: array of string; InH, OutH, ErrH: PtrInt;
  CloseHandles: Boolean): LongInt;

{ the C form (include/osrep.h): argv[0] is the program name, the strings
  are UTF-8 }
function osrep_run(argc: LongInt; argv: PPChar; in_handle, out_handle,
  err_handle: PtrInt): LongInt; cdecl;
function osrep_run_version: PChar; cdecl;

{ The `osrep` program (not the library) sets this to learn which output
  file a run is writing, so that its Ctrl+C / SIGTERM handler can delete a
  partial one: called with the name and the open handle when the file is
  created, and with '' when the run no longer needs it removed. }
type
  TOsrepOutputHook = procedure(const Name: string; H: THandle);
var
  OsrepOutputHook: TOsrepOutputHook = nil;

const
  OsrepVersionText = 'OSREP ' + OsrepProductVersion + ' (' +
    OsrepProductDate + ')';

implementation

uses
  {$ifdef windows}Windows,{$else}BaseUnix,{$endif}
  Classes, osrep_decoder, osrep_encoder, osrep_dedup,
  osrep_tempfile;

const
  { stdin up to this size stays in memory; beyond it, the whole input goes
    to a temporary file that the system deletes on close (osrep_tempfile) }
  StdinMemLimit = 32 * 1024 * 1024;
  NoHandle = PtrInt(-1);

type
  { CmdError and the early exits (--help, --version) }
  ECliExit = class(Exception)
  public
    ExitCode: LongInt;
    constructor CreateCode(ACode: LongInt);
  end;

  { counts the bytes written through it (the decoder's output, the
    archive), for -v; reads and seeks go to the stream it wraps }
  TCountStream = class(TStream)
  private
    FInner: TStream;
  public
    Count: QWord;
    constructor Create(AInner: TStream);
    function Read(var Buffer; ACount: LongInt): LongInt; override;
    function Write(const Buffer; ACount: LongInt): LongInt; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
  end;

  { -delete: takes the decoded archive and compares it with the input }
  TCompareStream = class(TStream)
  private
    FRef: TStream;
    FBuf: TBytes;
  public
    Same: Boolean;
    constructor Create(ARef: TStream);
    function Read(var Buffer; ACount: LongInt): LongInt; override;
    function Write(const Buffer; ACount: LongInt): LongInt; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
  end;

  TOsrepCli = class
  private
    InH, OutH, ErrH: THandle;
    Mode: string;
    PosArgs: array of string;
    EncOptions: TEncoderOptions;
    EncOptionsUsed: Boolean;
    Backend: string;              { --for }
    WindowArg: QWord;             { --window, 0 = not given }
    MinMatchArg, AlignArg: LongWord;  { -l and --align, 0 = not given }
    DupMode: Boolean;
    MethodGiven: Boolean;
    BlockGiven: Boolean;
    TempDir: string;
    { the output being written: a new file, the temporary name of one that
      replaces OutFinal, or neither ('': stdout, a device, a pipe) }
    OutFile: string;
    OutFinal: string;
    Recompress: Boolean;
    { -v: 0 quiet, 1 a summary line at the end, 2 also the progress }
    Verbose: LongInt;
    { -M (or srep's -mem with -d/--verify): the decoder's memory limit }
    DecMemLimit: QWord;
    MemArg: QWord;
    DecMemGiven: Boolean;
    { -delete: the input is deleted after a checked success }
    DeleteInput: Boolean;
    ProgCounter: PQWord;
    ProgTotal: QWord;
    ProgStop: PRTLEvent;
    ProgThread: TThreadID;
    ProgLive: Boolean;
    StartTick: QWord;
    EncDone: QWord;
    procedure StartProgress(Counter: PQWord; Total: QWord);
    function StopProgress: Boolean;
    procedure ProgressLine(Final: Boolean);
    procedure Summary(InBytes, OutBytes: QWord; Decode: Boolean);
    procedure DeleteAfterSuccess(const InName, OutName: string;
      Encoded: Boolean);
    procedure WriteTo(H: THandle; const S: string);
    procedure Say(const S: string);
    procedure CmdError(const Msg: string);
    procedure Usage;
    function NewStdinStream: TStream;
    function OpenArchiveReader(const Name: string;
      out StdinStream: TStream): TArchiveReader;
    function CreateOutputStream(const Name: string;
      Archive: TArchiveReader = nil): TStream;
    procedure DropOutput(var S: TStream);
    procedure KeepOutput(var S: TStream);
    procedure RefuseArchive;
    procedure RunDecode;
    procedure RunVerify;
    procedure RunInfo;
    procedure RunEncode;
    procedure ParseArgs(const Args: array of string);
  public
    function Run(const Args: array of string): LongInt;
  end;

constructor ECliExit.CreateCode(ACode: LongInt);
begin
  inherited Create('');
  ExitCode := ACode;
end;

constructor TCountStream.Create(AInner: TStream);
begin
  inherited Create;
  FInner := AInner;
  Count := 0;
end;

function TCountStream.Read(var Buffer; ACount: LongInt): LongInt;
begin
  Result := FInner.Read(Buffer, ACount);
end;

function TCountStream.Write(const Buffer; ACount: LongInt): LongInt;
begin
  Result := FInner.Write(Buffer, ACount);
  if Result > 0 then
    Inc(Count, QWord(Result));
end;

function TCountStream.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
begin
  Result := FInner.Seek(Offset, Origin);
end;

constructor TCompareStream.Create(ARef: TStream);
begin
  inherited Create;
  FRef := ARef;
  Same := True;
end;

function TCompareStream.Read(var Buffer; ACount: LongInt): LongInt;
begin
  Result := 0;
end;

function TCompareStream.Write(const Buffer; ACount: LongInt): LongInt;
var
  Got: LongInt;
begin
  Result := ACount;
  if (not Same) or (ACount <= 0) then
    Exit;
  if Length(FBuf) < ACount then
    SetLength(FBuf, ACount);
  Got := FRef.Read(FBuf[0], ACount);
  if (Got <> ACount) or (CompareByte(FBuf[0], Buffer, ACount) <> 0) then
    Same := False;
end;

function TCompareStream.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
begin
  if (Offset = 0) and (Origin = soCurrent) then
    Result := FRef.Position
  else
    raise EStreamError.Create('compare stream cannot seek');
end;

function ParseNumber(const S: string; out V: QWord): Boolean;
var
  T: string;
  Code: Integer;
begin
  T := Trim(S);
  if T = '' then
    Exit(False);
  if (Length(T) > 2) and (T[1] = '0') and ((T[2] = 'x') or (T[2] = 'X')) then
    T := '$' + Copy(T, 3, Length(T) - 2);
  Val(T, V, Code);
  Result := Code = 0;
end;

{ A[From] is a digit: -t8, -b8mb, -l64, ...  Anything else after the letter
  (-temp=, -lzma) is an unknown option, not a bad number. }
function NumberAfter(const A: string; From: Integer): Boolean;
begin
  Result := (Length(A) >= From) and (A[From] >= '0') and (A[From] <= '9');
end;

function ParseSize(const S: string; out V: QWord): Boolean;
var
  T: string;
  Mult, N: QWord;
begin
  T := LowerCase(Trim(S));
  Mult := 1;
  if (Length(T) >= 2) and (Copy(T, Length(T) - 1, 2) = 'kb') then
  begin
    Mult := 1024;
    Delete(T, Length(T) - 1, 2);
  end
  else if (Length(T) >= 2) and (Copy(T, Length(T) - 1, 2) = 'mb') then
  begin
    Mult := 1024 * 1024;
    Delete(T, Length(T) - 1, 2);
  end
  else if (Length(T) >= 2) and (Copy(T, Length(T) - 1, 2) = 'gb') then
  begin
    Mult := 1024 * 1024 * 1024;
    Delete(T, Length(T) - 1, 2);
  end
  else if (Length(T) >= 1) and (T[Length(T)] = 'k') then
  begin
    Mult := 1024;
    Delete(T, Length(T), 1);
  end
  else if (Length(T) >= 1) and (T[Length(T)] = 'm') then
  begin
    Mult := 1024 * 1024;
    Delete(T, Length(T), 1);
  end
  else if (Length(T) >= 1) and (T[Length(T)] = 'g') then
  begin
    Mult := 1024 * 1024 * 1024;
    Delete(T, Length(T), 1);
  end
  else if (Length(T) >= 1) and (T[Length(T)] = 'b') then
    { bytes, for the options whose bare number is megabytes }
    Delete(T, Length(T), 1);
  if not ParseNumber(T, N) then
    Exit(False);
  if (Mult <> 0) and (N > High(QWord) div Mult) then
    Exit(False);
  V := N * Mult;
  Result := True;
end;

function DefaultOutputName(const InputName: string): string;
begin
  if LowerCase(Copy(InputName, Length(InputName) - 3, 4)) = '.osr' then
    Result := Copy(InputName, 1, Length(InputName) - 4)
  else
    Result := InputName + '.out';
end;

function DefaultArchiveName(const InputName: string): string;
begin
  Result := InputName + '.osr';
end;

type
  { what a file looked like: a change between two snapshots means the file
    was written to while it was being read }
  TFileSnap = record
    Ok: Boolean;
    Size: Int64;
    MTime, MTimeNs: Int64;
  end;

function SnapFile(const Name: string): TFileSnap;
{$ifdef windows}
var
  D: WIN32_FILE_ATTRIBUTE_DATA;
  W: UnicodeString;
begin
  FillChar(Result, SizeOf(Result), 0);
  W := UTF8Decode(Name);
  if not GetFileAttributesExW(PWideChar(W), GetFileExInfoStandard, @D) then
    Exit;
  Result.Ok := True;
  Result.Size := Int64(D.nFileSizeHigh) shl 32 or D.nFileSizeLow;
  Result.MTime := Int64(D.ftLastWriteTime.dwHighDateTime) shl 32 or
    D.ftLastWriteTime.dwLowDateTime;
end;
{$else}
var
  St: Stat;
begin
  FillChar(Result, SizeOf(Result), 0);
  if fpStat(Name, St) <> 0 then
    Exit;
  Result.Ok := True;
  Result.Size := St.st_size;
  Result.MTime := St.st_mtime;
  {$ifdef linux}
  Result.MTimeNs := St.st_mtime_nsec;
  {$endif}
end;
{$endif}

function SnapChanged(const A, B: TFileSnap): Boolean;
begin
  Result := (A.Ok <> B.Ok) or (A.Size <> B.Size) or (A.MTime <> B.MTime) or
    (A.MTimeNs <> B.MTimeNs);
end;

{ the first bytes of an OSREP archive (v6, v7 or v8) }
function LooksLikeArchive(P: PByte; N: SizeInt): Boolean;
var
  M: LongWord;
begin
  Result := False;
  if N < 4 then
    Exit;
  M := LongWord(P[0]) or (LongWord(P[1]) shl 8) or (LongWord(P[2]) shl 16) or
    (LongWord(P[3]) shl 24);
  Result := (M = OsrepMagicHeader) or (M = OsrepMagicHeaderV7) or
    (M = OsrepMagicHeaderV8);
end;

function StdHandle(N: Integer): THandle;
begin
{$ifdef windows}
  case N of
    0: Result := GetStdHandle(STD_INPUT_HANDLE);
    1: Result := GetStdHandle(STD_OUTPUT_HANDLE);
  else
    Result := GetStdHandle(STD_ERROR_HANDLE);
  end;
{$else}
  Result := THandle(N);
{$endif}
end;

{ the whole text in one write per call, through the handle (no Text buffer
  shared with the host program); a failed write is not an error here }
procedure TOsrepCli.WriteTo(H: THandle; const S: string);
var
  P: PChar;
  Left, N: LongInt;
begin
  P := PChar(S);
  Left := Length(S);
  while Left > 0 do
  begin
    N := FileWrite(H, P^, Left);
    if N <= 0 then
      Exit;
    Inc(P, N);
    Dec(Left, N);
  end;
end;

procedure TOsrepCli.Say(const S: string);
begin
  WriteTo(OutH, S + LineEnding);
end;

function ProgressThreadFunc(P: Pointer): PtrInt;
var
  Cli: TOsrepCli;
begin
  Cli := TOsrepCli(P);
  { a line every half second until StopProgress }
  while True do
  begin
    RTLEventWaitFor(Cli.ProgStop, 500);
    if not Cli.ProgLive then
      Break;
    Cli.ProgressLine(False);
  end;
  Result := 0;
end;

{ SysUtils' GetTickCount64, here and above, not the one of unit Windows: that
  is an import that Windows XP does not have.  On XP it counts 32 bits. }
function SecondsSince(Start: QWord): Double;
var
  T: QWord;
begin
  T := SysUtils.GetTickCount64;
  if T < Start then
    Inc(T, QWord(1) shl 32);
  Result := (T - Start) / 1000;
end;

{ -v2: a progress line (rewritten in place) on the error handle }
procedure TOsrepCli.ProgressLine(Final: Boolean);
var
  Done: QWord;
  Pct: LongInt;
  Secs: Double;
begin
  Done := ProgCounter^;
  if Final or (ProgTotal = 0) then
    Pct := 100
  else
  begin
    Pct := LongInt(Done * 100 div ProgTotal);
    if Pct > 99 then
      Pct := 99;
  end;
  Secs := SecondsSince(StartTick);
  WriteTo(ErrH, Format(#13'OSREP: %3d %%  %.1f s', [Pct, Secs]));
end;

procedure TOsrepCli.StartProgress(Counter: PQWord; Total: QWord);
begin
  ProgCounter := Counter;
  ProgTotal := Total;
  if (Verbose < 2) or not OsrepHasThreads then
    Exit;
  ProgStop := RTLEventCreate;
  ProgLive := True;
  ProgThread := BeginThread(@ProgressThreadFunc, Pointer(Self));
  if ProgThread = TThreadID(0) then
  begin
    ProgLive := False;
    RTLEventDestroy(ProgStop);
    ProgStop := nil;
  end;
end;

{ ends the progress thread; True if it was running }
function TOsrepCli.StopProgress: Boolean;
begin
  Result := ProgStop <> nil;
  if not Result then
    Exit;
  ProgLive := False;
  RTLEventSetEvent(ProgStop);
  WaitForThreadTerminate(ProgThread, 0);
  CloseThread(ProgThread);
  RTLEventDestroy(ProgStop);
  ProgStop := nil;
end;

{ -v: one line at the end }
procedure TOsrepCli.Summary(InBytes, OutBytes: QWord; Decode: Boolean);
var
  Secs, Rate, Pct: Double;
  Base: QWord;
begin
  if StopProgress then
  begin
    ProgressLine(True);
    WriteTo(ErrH, LineEnding);
  end;
  if Verbose < 1 then
    Exit;
  Secs := SecondsSince(StartTick);
  { the speed of the plain side: the input of an encode, the output of a
    decode }
  if Decode then
    Base := OutBytes
  else
    Base := InBytes;
  if Secs > 0 then
    Rate := Base / 1048576 / Secs
  else
    Rate := 0;
  { the archive's size as a share of the plain data's, both ways }
  if Decode and (OutBytes > 0) then
    Pct := InBytes * 100.0 / OutBytes
  else if (not Decode) and (InBytes > 0) then
    Pct := OutBytes * 100.0 / InBytes
  else
    Pct := 0;
  WriteTo(ErrH, Format('OSREP: %d -> %d bytes (%.2f %%), %.2f s, %.1f MiB/s',
    [InBytes, OutBytes, Pct, Secs, Rate]) + LineEnding);
end;

{ -delete: after an encode, the archive is decoded and compared with the
  input first; after -d the archive was already checked (block CRCs and
  digests). }
procedure TOsrepCli.DeleteAfterSuccess(const InName, OutName: string;
  Encoded: Boolean);
var
  Reader: TArchiveReader;
  Ref: TFileStream;
  Cmp: TCompareStream;
  B: Byte;
begin
  if not DeleteInput then
    Exit;
  if Encoded then
  begin
    Ref := TFileStream.Create(InName, fmOpenRead or fmShareDenyWrite);
    Cmp := TCompareStream.Create(Ref);
    Reader := TArchiveReader.Create(OutName);
    Reader.TempDir := TempDir;
    try
      Reader.DecodeToStream(Cmp);
      if (not Cmp.Same) or (Ref.Read(B, 1) <> 0) then
        raise EOsrepError.Create(3, '-delete: the archive does not decode ' +
          'to the input; ' + InName + ' was kept');
    finally
      Reader.Free;
      Cmp.Free;
      Ref.Free;
    end;
  end;
  if not SysUtils.DeleteFile(InName) then
    raise EOsrepError.Create(3, '-delete: cannot delete ' + InName);
end;

procedure TOsrepCli.CmdError(const Msg: string);
begin
  WriteTo(ErrH, 'OSREP: ' + Msg + LineEnding + 'try "osrep --help"' +
    LineEnding);
  raise ECliExit.CreateCode(2);
end;

procedure TOsrepCli.Usage;
begin
  Say(OsrepVersionText);
  Say('usage:');
  Say('  osrep [-m6] [options] <input> [<output>]');
  Say('  osrep -d <archive> [<output>]');
  Say('  osrep --verify <archive>');
  Say('  osrep -i <archive>');
  Say('  osrep --version');
  Say('methods: -m6 long range, format v7 (default); -m0..-m5 block LZ, v6');
  Say('         -m7 as -m6, and repeats with changes inside (versions of a');
  Say('         program); format v8, EXPERIMENTAL: not frozen yet');
  Say('encode options:');
  Say('  -bN      block size, N MB, or with kb/mb/gb, or bytes with b');
  Say('           (default 8mb, 32mb with -m7; at least 4kb)');
  Say('  -lN      minimum match length (default 512 with -m6, 128 with -m7,');
  Say('           4 with -m0..-m5; -m6 -l32 --align=1 without a backend)');
  Say('  -cN      hash insertion stride (default 1)');
  Say('  -aN[/M]  hash chain depth (default 16)');
  Say('  -tN      encoder threads (default auto, up to 8)');
  Say('  -memN    encoder memory budget, N is MB (or use kb/mb/gb)');
  Say('  --align=N -m6: match lengths are multiples of N (default 16;');
  Say('           1 for plain LZ77 backends such as zpaq -m1)');
  Say('  --for=xz|zstd|zpaq  -m6 tuned for what comes after: xz -9, zstd');
  Say('           --long=27 or zpaq -m1. Smaller in the end, but more time and');
  Say('           memory; with xz and zstd, -lN is its shortest match (32;');
  Say('           -l64 and -l128 take less memory)');
  Say('  --window=N  the dictionary of that xz (default 64mb) or zstd (128mb)');
  Say('  --seed=N deterministic VHASH seed');
  Say('  -hash-   no per-block digest');
  Say('  -dup     deduplicate before encoding');
  Say('  --recompress  compress a file that already is an OSREP archive');
  Say('  -v, -v1  a summary line at the end (on stderr); -v2 also the');
  Say('           progress every half second');
  Say('  -delete  delete the input after success (an encode first decodes');
  Say('           the archive and compares it with the input)');
  Say('  input -  stdin, output -  stdout; with no file names and both');
  Say('           redirected, stdin to stdout (as srep)');
  Say('  --temp=DIR  stdin over 32 MiB goes to a temporary file in DIR');
  Say('              (default the system''s); it is deleted on exit');
  Say('decode options (-d, --verify):');
  Say('  -MN      refuse an archive that needs more than N MB of memory to');
  Say('           decode (or use kb/mb/gb; srep''s -memN with -d is the same)');
  Say('srep''s spellings: -m0f..-m5f, -m0o..-m5o, -mx (= -m5), -V,');
  Say('  --decompress, --info, -s- (quiet), -s/-s+ (= -v2); -align=, -seed=,');
  Say('  -temp= with one dash; -rem..., -ia-, -mmap, -slp, -pc are ignored');
end;

{ All of stdin in a seekable stream: in memory up to StdinMemLimit, else in
  a temporary file in TempDir (deleted when the stream is freed, or by the
  system if the process dies). }
function TOsrepCli.NewStdinStream: TStream;
var
  H: THandleStream;
  M: TMemoryStream;
  T: TStream;
  Buf: array of Byte;
  N: LongInt;
begin
  SetLength(Buf, 65536);
  M := TMemoryStream.Create;
  T := nil;
  H := THandleStream.Create(InH);
  try
    try
      repeat
        { not H.Read: it returns 0 for an error too, and half of the input
          would be taken for all of it }
        N := FileRead(InH, Buf[0], Length(Buf));
        if N < 0 then
        begin
{$IFDEF WINDOWS}
          { the writer closed the pipe: that is its end }
          if GetLastOSError = 109 then
            N := 0
          else
{$ENDIF}
          raise EReadError.Create('cannot read stdin: ' +
            SysErrorMessage(GetLastOSError));
        end;
        if N > 0 then
        begin
          if (T = nil) and (M.Size + N > StdinMemLimit) then
          begin
            T := OsrepCreateTempStream(TempDir);
            if M.Size > 0 then
              T.WriteBuffer(M.Memory^, M.Size);
            FreeAndNil(M);
          end;
          if T <> nil then
            T.WriteBuffer(Buf[0], N)
          else
            M.WriteBuffer(Buf[0], N);
        end;
      until N <= 0;
    except
      M.Free;
      T.Free;
      raise;
    end;
  finally
    H.Free;
  end;
  if T <> nil then
    Result := T
  else
    Result := M;
  Result.Position := 0;
end;

procedure RefuseDirectory(const Name: string);
begin
  if DirectoryExists(Name) then
    raise EOsrepError.Create(3, Name + ' is a directory; osrep takes one ' +
      'file (put the directory in a tar first)');
end;

function TOsrepCli.OpenArchiveReader(const Name: string;
  out StdinStream: TStream): TArchiveReader;
begin
  StdinStream := nil;
  if Name = '-' then
  begin
    StdinStream := NewStdinStream;
    try
      Result := TArchiveReader.CreateFromStream(StdinStream, False);
    except
      FreeAndNil(StdinStream);
      raise;
    end;
  end
  else
  begin
    RefuseDirectory(Name);
    Result := TArchiveReader.Create(Name);
  end;
  Result.MemLimit := DecMemLimit;
  Result.TempDir := TempDir;
end;

{ opens the output.  An existing file is replaced only once the new one is
  complete; where that cannot be done, Archive (the one to decode, or nil) is
  verified before the old file is emptied }
function TOsrepCli.CreateOutputStream(const Name: string;
  Archive: TArchiveReader): TStream;
var
  F: TFileStream;
  Real: string;
begin
  OutFile := '';
  OutFinal := '';
  if Name = '-' then
    Exit(THandleStream.Create(OutH));
  Real := OsrepResolveLink(Name);
  if OsrepBeginReplace(Real, F, OutFile) then
    OutFinal := Real
  else
  begin
    if (Archive <> nil) and OsrepIsRegularFile(Name) then
      Archive.Verify;
    { no lock on a device: two runs may write to /dev/null }
    if (Name <> '') and FileExists(Name) and not OsrepIsRegularFile(Name) then
      F := TFileStream.Create(Name, fmCreate or fmShareDenyNone)
    else
      F := TFileStream.Create(Name, fmCreate);
    { never delete a device or a pipe after an error }
    if OsrepIsRegularFile(Name) then
      OutFile := Name;
  end;
  if (OutFile <> '') and Assigned(OsrepOutputHook) then
    OsrepOutputHook(OutFile, F.Handle);
  Result := F;
end;

{ after a success: close the output, it stays }
procedure TOsrepCli.KeepOutput(var S: TStream);
begin
  FreeAndNil(S);
  if OutFinal <> '' then
    OsrepEndReplace(OutFile, OutFinal);
  OutFile := '';
  OutFinal := '';
  if Assigned(OsrepOutputHook) then
    OsrepOutputHook('', THandle(0));
end;

procedure TOsrepCli.RefuseArchive;
begin
  CmdError('the input already is an OSREP archive (--recompress compresses ' +
    'it anyway)');
end;

{ after a failure: close the output and delete what was written; a file it
  was to replace stays as it was }
procedure TOsrepCli.DropOutput(var S: TStream);
begin
  try
    FreeAndNil(S);
  except
    S := nil;
  end;
  if OutFile <> '' then
    SysUtils.DeleteFile(OutFile);
  OutFile := '';
  OutFinal := '';
  if Assigned(OsrepOutputHook) then
    OsrepOutputHook('', THandle(0));
end;

procedure TOsrepCli.RunDecode;
var
  Reader: TArchiveReader;
  Cnt: TCountStream;
  ArcSize: QWord;
  Info: TArchiveInfo;
  OutStream: TStream;
  OutName: string;
  StdinStream: TStream;
begin
  if Length(PosArgs) < 1 then
    CmdError('-d needs an archive');
  if Length(PosArgs) > 2 then
    CmdError('-d accepts one archive and an optional output');

  if Length(PosArgs) = 2 then
    OutName := PosArgs[1]
  else if PosArgs[0] = '-' then
    OutName := '-'
  else
    OutName := DefaultOutputName(PosArgs[0]);
  if (PosArgs[0] <> '-') and (OutName <> '-') and
     SameExistingFile(PosArgs[0], OutName) then
    CmdError('the output is the archive itself: ' + OutName);

  Reader := OpenArchiveReader(PosArgs[0], StdinStream);
  try
    { before the output is touched: is it an archive at all }
    Reader.ReadInfo(Info);
    OutStream := CreateOutputStream(OutName, Reader);
    try
      Cnt := TCountStream.Create(OutStream);
      try
        if Verbose >= 2 then
        begin
          if (Info.Flags and 1) <> 0 then
            StartProgress(@Cnt.Count, Info.OutputSize)
          else
            StartProgress(@Cnt.Count, Info.OriginalSize);
        end;
        Reader.DecodeToStream(Cnt);
        if StdinStream <> nil then
          ArcSize := QWord(StdinStream.Size)
        else
          ArcSize := QWord(SnapFile(PosArgs[0]).Size);
        Summary(ArcSize, Cnt.Count, True);
      finally
        Cnt.Free;
      end;
      KeepOutput(OutStream);
    except
      DropOutput(OutStream);
      raise;
    end;
  finally
    Reader.Free;
    StdinStream.Free;
  end;
  DeleteAfterSuccess(PosArgs[0], OutName, False);
end;

procedure TOsrepCli.RunVerify;
var
  Reader: TArchiveReader;
  StdinStream: TStream;
begin
  if Length(PosArgs) <> 1 then
    CmdError('--verify needs exactly one archive');
  Reader := OpenArchiveReader(PosArgs[0], StdinStream);
  try
    Reader.Verify;
  finally
    Reader.Free;
    StdinStream.Free;
  end;
end;

procedure TOsrepCli.RunInfo;
var
  Version: Byte;
  Reader: TArchiveReader;
  Info: TArchiveInfo;
  StdinStream: TStream;
begin
  if Length(PosArgs) <> 1 then
    CmdError('-i needs exactly one archive');
  Reader := OpenArchiveReader(PosArgs[0], StdinStream);
  try
    Reader.ReadInfo(Info);
    Version := Reader.Header.Version;
  finally
    Reader.Free;
    StdinStream.Free;
  end;
  Say('OSREP v' + IntToStr(Version));
  Say('blocks=' + IntToStr(Info.BlockCount));
  Say('max_match=' + IntToStr(Info.MaxMatch));
  Say('original_size=' + IntToStr(Info.OriginalSize));
  if (Info.Flags and 1) <> 0 then
    Say('restored_size=' + IntToStr(Info.OutputSize));
  Say('stat_size=' + IntToStr(Info.StatSize));
  Say('meta_size=' + IntToStr(Info.MetaSize));
  Say('hash_id=' + IntToStr(Info.HashId));
  Say('hash_size=' + IntToStr(Info.HashSize));
end;

function DedupChunkerFor(Method: LongInt): TDedupChunker;
begin
  if Method = 1 then
    Result := dcFixedWindow
  else
    Result := dcOrder1;
end;

procedure TOsrepCli.RunEncode;
var
  InStream, OutStream: TStream;
  BodyStream: TMemoryStream;
  OutName: string;
  Data: TBytes;
  Dedup: TDedupResult;
  Snap0: TFileSnap;
  Head: array[0..3] of Byte;
  HeadN: LongInt;
  InBytes: QWord;

  { the input file must be as it was when the run began: -m6 reads it twice,
    and a file written to meanwhile would give an archive of neither }
  procedure CheckInputUnchanged;
  begin
    if (PosArgs[0] <> '-') and SnapChanged(Snap0, SnapFile(PosArgs[0])) then
      raise EOsrepError.Create(3, 'the input changed while it was being ' +
        'compressed: ' + PosArgs[0]);
  end;

  { the encode with -v: the progress counter and the archive's size }
  procedure Encode(Src, Dst: TStream; const Meta: TBytes);
  var
    Cnt: TCountStream;
    Passes: QWord;
  begin
    Passes := 1;
    if EncOptions.Method in [6, 7] then
      Passes := 3;
    EncDone := 0;
    if Verbose > 0 then
      EncOptions.Progress := @EncDone;
    StartProgress(@EncDone, QWord(Src.Size) * Passes);
    Cnt := TCountStream.Create(Dst);
    try
      EncodeToStream(Src, Cnt, EncOptions, Meta);
      CheckInputUnchanged;
      Summary(InBytes, Cnt.Count, False);
    finally
      Cnt.Free;
    end;
  end;

  procedure ReadAllInput;
  var
    S: TStream;
  begin
    if PosArgs[0] = '-' then
      S := NewStdinStream
    else
      S := TFileStream.Create(PosArgs[0], fmOpenRead or fmShareDenyWrite);
    try
      if S.Size > Int64(High(SizeInt)) then
        raise EOsrepError.Create(3, Format('-m1, -m2 and -dup hold the whole ' +
          'input in memory: %d bytes are too many for a %d-bit program (use ' +
          '-m6 or the 64-bit one)', [S.Size, SizeOf(Pointer) * 8]));
      SetLength(Data, MemLen(S.Size));
      if Length(Data) > 0 then
        StreamReadAll(S, @Data[0], QWord(Length(Data)));
    finally
      S.Free;
    end;
  end;

begin
  if Length(PosArgs) < 1 then
    CmdError('missing input file');
  if Length(PosArgs) > 2 then
    CmdError('compress accepts one input and an optional output');
  if Length(PosArgs) = 2 then
    OutName := PosArgs[1]
  else if PosArgs[0] = '-' then
    OutName := '-'
  else
    OutName := DefaultArchiveName(PosArgs[0]);
  if (PosArgs[0] <> '-') and (OutName <> '-') and
     SameExistingFile(PosArgs[0], OutName) then
    CmdError('the output is the input file itself: ' + OutName);
  if PosArgs[0] <> '-' then
  begin
    RefuseDirectory(PosArgs[0]);
    Snap0 := SnapFile(PosArgs[0]);
  end;

  if DupMode then
  begin
    ReadAllInput;
    if not Recompress and LooksLikeArchive(PByte(Data), Length(Data)) then
      RefuseArchive;
    InBytes := QWord(Length(Data));
    BuildDedup(Data, DedupChunkerFor(EncOptions.Method), Dedup);
    Data := nil;
    BodyStream := TBytesStream.Create(Dedup.Body);  { no copy }
    try
      Dedup.Body := nil;
      OutStream := CreateOutputStream(OutName);
      try
        Encode(BodyStream, OutStream, Dedup.Meta);
        KeepOutput(OutStream);
      except
        DropOutput(OutStream);
        raise;
      end;
    finally
      BodyStream.Free;
    end;
    DeleteAfterSuccess(PosArgs[0], OutName, True);
    Exit;
  end;

  if PosArgs[0] = '-' then
    InStream := NewStdinStream
  else
    InStream := TFileStream.Create(PosArgs[0], fmOpenRead or fmShareDenyWrite);
  try
    if not Recompress then
    begin
      HeadN := InStream.Read(Head[0], SizeOf(Head));
      InStream.Position := 0;
      if LooksLikeArchive(@Head[0], HeadN) then
        RefuseArchive;
    end;
    InBytes := QWord(InStream.Size);
    OutStream := CreateOutputStream(OutName);
    try
      Encode(InStream, OutStream, nil);
      KeepOutput(OutStream);
    except
      DropOutput(OutStream);
      raise;
    end;
  finally
    InStream.Free;
  end;
  DeleteAfterSuccess(PosArgs[0], OutName, True);
end;

{ a pipe or a file (not a console, a terminal or a device such as
  /dev/null or NUL): srep's "no names, both redirected" form needs both }
function IsPipeOrFile(H: THandle): Boolean;
{$ifndef windows}
var
  St: Stat;
{$endif}
begin
  {$ifdef windows}
  Result := GetFileType(H) in [FILE_TYPE_DISK, FILE_TYPE_PIPE];
  {$else}
  Result := (fpFStat(H, St) = 0) and (fpS_ISFIFO(St.st_mode) or
    fpS_ISREG(St.st_mode) or fpS_ISSOCK(St.st_mode));
  {$endif}
end;

procedure TOsrepCli.ParseArgs(const Args: array of string);
var
  I: Integer;
  A, Rest, HashName: string;
  N: QWord;
  P: Integer;
begin
  for I := 0 to High(Args) do
  begin
    A := Args[I];
    { srep's spelling: the long options with one dash too }
    if (Copy(A, 1, 6) = '-temp=') or (Copy(A, 1, 7) = '-align=') or
       (Copy(A, 1, 6) = '-seed=') then
      A := '-' + A;
    if (A = '--version') or (A = '-V') then
    begin
      Say(OsrepVersionText);
      raise ECliExit.CreateCode(0);
    end
    else if (A = '-h') or (A = '--help') then
    begin
      Usage;
      raise ECliExit.CreateCode(0);
    end
    else if (A = '-d') or (A = '--decompress') then
    begin
      if Mode <> '' then
        CmdError('only one mode can be selected');
      Mode := 'd';
    end
    else if A = '--verify' then
    begin
      if Mode <> '' then
        CmdError('only one mode can be selected');
      Mode := 'verify';
    end
    else if (A = '-i') or (A = '--info') then
    begin
      if Mode <> '' then
        CmdError('only one mode can be selected');
      Mode := 'info';
    end
    else if (A = '--recompress') or (A = '-recompress') then
      Recompress := True
    { srep's progress switches: -s- none, -s/-s+/-s<X.Y> the progress; a
      plain -s<N> is srep's stdin size hint, which OSREP does not need }
    else if A = '-s-' then
      Verbose := 0
    else if (A = '-s') or (A = '-s+') or
            ((Copy(A, 1, 2) = '-s') and NumberAfter(A, 3)) then
    begin
      if (A = '-s') or (A = '-s+') or (Pos('.', A) > 0) then
        Verbose := 2;
    end
    { srep's switches that tune its own memory use or timing: accepted and
      ignored (OSREP has no such knobs), so a srep command line runs }
    else if (Copy(A, 1, 4) = '-rem') or (A = '-ia-') or (A = '-ia') or
            (A = '-mmap') or (A = '-slp') or (A = '-slp+') or (A = '-slp-') or
            ((Copy(A, 1, 3) = '-pc') and
             ((Length(A) = 3) or NumberAfter(A, 4))) then
    begin
    end
    else if (A = '-delete') or (A = '--delete') then
      DeleteInput := True
    else if (Copy(A, 1, 2) = '-M') and NumberAfter(A, 3) then
    begin
      if not ParseSize(Copy(A, 3, MaxInt), N) or (N = 0) then
        CmdError('invalid -M memory limit: ' + A);
      { a bare number is megabytes, as -mem }
      if (A[Length(A)] >= '0') and (A[Length(A)] <= '9') then
        N := N * 1024 * 1024;
      DecMemLimit := N;
      DecMemGiven := True;
    end
    else if (A = '-v') or (A = '-v0') or (A = '-v1') or (A = '-v2') then
    begin
      if A = '-v' then
        Verbose := 1
      else
        Verbose := Ord(A[3]) - Ord('0');
    end
    else if (A = '-m0') or (A = '-m1') or (A = '-m2') or (A = '-m3') or
            (A = '-m4') or (A = '-m5') or (A = '-m6') or (A = '-m7') or
            (A = '-mx') or
            ((Length(A) = 4) and (A[3] in ['0'..'5']) and (A[4] in ['f', 'o'])) then
    begin
      if MethodGiven then
        CmdError('only one method (-m0..-m6) can be given');
      if Mode <> '' then
        CmdError('only one mode can be selected');
      Mode := 'encode';
      { srep's spellings: -mx is -m5; the f/o suffix names a srep container,
        OSREP's v6 archives are one container (Future-LZ) }
      if A = '-mx' then
        EncOptions.Method := 5
      else
        EncOptions.Method := StrToInt(Copy(A, 3, 1));
      MethodGiven := True;
      if EncOptions.Method in [1, 2] then
        DupMode := True;
      EncOptionsUsed := True;
    end
    else if (Copy(A, 1, 2) = '-t') and NumberAfter(A, 3) then
    begin
      if not ParseNumber(Copy(A, 3, MaxInt), N) then
        CmdError('invalid -t thread count: ' + A);
      if N > 64 then
        N := 64;
      EncOptions.Threads := LongInt(N);
      EncOptionsUsed := True;
    end
    else if Copy(A, 1, 4) = '-mem' then
    begin
      Rest := Copy(A, 5, MaxInt);
      if (Rest <> '') and (Rest[1] = '=') then
        Delete(Rest, 1, 1);
      if (Rest = '') or not ParseSize(Rest, N) or (N = 0) then
        CmdError('invalid -mem budget: ' + A);
      { a bare number is megabytes: -mem128 = 128 MB, -mem2gb = 2 GB. }
      if (Rest[Length(Rest)] >= '0') and (Rest[Length(Rest)] <= '9') then
        N := N * 1024 * 1024;
      { the encoder's budget; with -d or --verify, as in srep, the
        decoder's limit (decided after the loop) }
      MemArg := N;
    end
    else if (Copy(A, 1, 2) = '-b') and NumberAfter(A, 3) then
    begin
      Rest := Copy(A, 3, MaxInt);
      if not ParseSize(Rest, N) or (N = 0) then
        CmdError('invalid -b block size: ' + A);
      { as srep: a bare number is megabytes (-b32 = 32 MB; before 0.0.23
        it was bytes, a 32-byte block); bytes are written with "b" }
      if (Rest[Length(Rest)] >= '0') and (Rest[Length(Rest)] <= '9') then
      begin
        if N > QWord(High(LongWord)) div (1024 * 1024) then
          CmdError('invalid -b block size: ' + A);
        N := N * 1024 * 1024;
      end;
      if N < 4096 then
        CmdError('-b block size below 4 KiB: ' + A);
      EncOptions.BlockSize := N;
      BlockGiven := True;
      EncOptionsUsed := True;
    end
    else if (Copy(A, 1, 2) = '-l') and NumberAfter(A, 3) then
    begin
      if not ParseSize(Copy(A, 3, MaxInt), N) or (N = 0) or
         (N > High(LongInt)) then
        CmdError('invalid -l minimum match: ' + A);
      if N < 4 then
        N := 4;
      EncOptions.MinMatch := LongWord(N);
      MinMatchArg := LongWord(N);
      EncOptionsUsed := True;
    end
    else if (Copy(A, 1, 2) = '-c') and NumberAfter(A, 3) then
    begin
      if not ParseNumber(Copy(A, 3, MaxInt), N) or (N = 0) or
         (N > High(LongInt)) then
        CmdError('invalid -c stride: ' + A);
      EncOptions.Stride := LongWord(N);
      EncOptionsUsed := True;
    end
    else if (Copy(A, 1, 2) = '-a') and NumberAfter(A, 3) then
    begin
      Rest := Copy(A, 3, MaxInt);
      P := Pos('/', Rest);
      if P > 0 then
        Rest := Copy(Rest, 1, P - 1);
      if not ParseNumber(Rest, N) or (N = 0) or (N > High(LongInt)) then
        CmdError('invalid -a chain depth: ' + A);
      EncOptions.ChainDepth := LongWord(N);
      EncOptionsUsed := True;
    end
    else if Copy(A, 1, 8) = '--align=' then
    begin
      if not ParseNumber(Copy(A, 9, MaxInt), N) or (N = 0) or (N > 4096) then
        CmdError('invalid --align (1..4096): ' + A);
      EncOptions.Align := LongWord(N);
      AlignArg := LongWord(N);
      EncOptionsUsed := True;
    end
    else if Copy(A, 1, 6) = '--for=' then
    begin
      Backend := LowerCase(Copy(A, 7, MaxInt));
      if not SetLongRangeBackend(EncOptions, Backend) then
        CmdError('--for takes xz, zstd or zpaq: ' + A);
      EncOptionsUsed := True;
    end
    else if Copy(A, 1, 9) = '--window=' then
    begin
      Rest := Copy(A, 10, MaxInt);
      if (Rest = '') or not ParseSize(Rest, N) or (N = 0) then
        CmdError('invalid --window size: ' + A);
      if (Rest[Length(Rest)] >= '0') and (Rest[Length(Rest)] <= '9') then
        if N > High(QWord) shr 20 then
          CmdError('invalid --window size: ' + A)
        else
          N := N * 1024 * 1024;
      if N > QWord(High(Int64)) then
        CmdError('invalid --window size: ' + A);
      WindowArg := N;
      EncOptionsUsed := True;
    end
    else if Copy(A, 1, 7) = '--temp=' then
    begin
      TempDir := Copy(A, 8, MaxInt);
      if (TempDir = '') or not DirectoryExists(TempDir) then
        CmdError('--temp: not a directory: ' + TempDir);
    end
    else if Copy(A, 1, 7) = '--seed=' then
    begin
      if not ParseNumber(Copy(A, 8, MaxInt), N) then
        CmdError('invalid --seed value');
      EncOptions.Seed := SeedFromNumber(N);
      EncOptionsUsed := True;
    end
    else if A = '-hash-' then
    begin
      EncOptions.UseHash := False;
      EncOptionsUsed := True;
    end
    else if Copy(A, 1, 6) = '-hash=' then
    begin
      HashName := LowerCase(Copy(A, 7, MaxInt));
      if (HashName = 'vmac') or (HashName = 'vhash') or (HashName = 'on') then
        EncOptions.UseHash := True
      else if (HashName = 'none') or (HashName = '-') then
        EncOptions.UseHash := False
      else
        CmdError('unsupported hash: ' + HashName);
      EncOptionsUsed := True;
    end
    else if A = '-dup' then
    begin
      DupMode := True;
      EncOptionsUsed := True;
    end
    else if (A <> '') and (A[1] = '-') and (A <> '-') then
      CmdError('unknown option: ' + A)
    else
    begin
      SetLength(PosArgs, Length(PosArgs) + 1);
      PosArgs[High(PosArgs)] := A;
    end;
  end;

  if MemArg > 0 then
    if (Mode = 'd') or (Mode = 'verify') then
    begin
      if not DecMemGiven then
        DecMemLimit := MemArg;
    end
    else
    begin
      EncOptions.MemLimit := MemArg;
      EncOptionsUsed := True;
    end;
  { as srep: no file names, stdin and stdout both redirected -> "- -" }
  if (Length(PosArgs) = 0) and ((Mode = '') or (Mode = 'encode') or
     (Mode = 'd')) and IsPipeOrFile(InH) and IsPipeOrFile(OutH) then
  begin
    SetLength(PosArgs, 2);
    PosArgs[0] := '-';
    PosArgs[1] := '-';
  end;
  if (Mode = '') and (Length(PosArgs) > 0) then
    Mode := 'encode';
  if Mode = '' then
    CmdError('no mode selected');
  if DecMemGiven and (Mode <> 'd') and (Mode <> 'verify') then
    CmdError('-M is a limit for -d and --verify');
  if DeleteInput and (Mode <> 'encode') and (Mode <> 'd') then
    CmdError('-delete goes with an encode or -d');
  if DeleteInput and ((Length(PosArgs) = 0) or (PosArgs[0] = '-') or
     ((Length(PosArgs) > 1) and (PosArgs[1] = '-'))) then
    CmdError('-delete needs a named input and a named output (not -)');
  if (Mode <> 'encode') and EncOptionsUsed then
    CmdError('encoder options require an encode mode (-m0..-m7)');
  { The default method is -m6 (long range, v7); -dup alone, which -m6 does
    not combine with, keeps the old default -m3. }
  if not MethodGiven then
    if DupMode then
      EncOptions.Method := 3
    else
      EncOptions.Method := 6;
  { the patches of -m7 are stored by block and compress better in few }
  if (EncOptions.Method = 7) and not BlockGiven then
    EncOptions.BlockSize := OsrepNearBlockSize;
  if (WindowArg > 0) and (Backend <> 'xz') and (Backend <> 'zstd') then
    CmdError('--window goes with --for=xz or --for=zstd');
  if Backend <> '' then
  begin
    if EncOptions.Method <> 6 then
      CmdError('--for goes with -m6');
    if (MinMatchArg > 0) and (MinMatchArg < 32) then
      CmdError('-l is 32 or more with --for');
    ApplyLongRangeBackend(EncOptions, Backend, MinMatchArg, AlignArg,
      WindowArg);
  end;
end;

function TOsrepCli.Run(const Args: array of string): LongInt;
begin
  Result := 0;
  PosArgs := nil;
  EncOptions := DefaultEncoderOptions;
  StartTick := SysUtils.GetTickCount64;
  try
    try
      ParseArgs(Args);
      if Mode = 'd' then
        RunDecode
      else if Mode = 'verify' then
        RunVerify
      else if Mode = 'info' then
        RunInfo
      else
        RunEncode;
    finally
      { after a failure the progress line ends where it was }
      if StopProgress then
        WriteTo(ErrH, LineEnding);
    end;
  except
    on E: ECliExit do
      Result := E.ExitCode;
    on E: EOsrepError do
    begin
      WriteTo(ErrH, 'OSREP: ' + E.Message + LineEnding);
      Result := E.Code;
    end;
    on E: Exception do
    begin
      WriteTo(ErrH, 'OSREP: ' + E.Message + LineEnding);
      Result := 3;
    end;
  end;
end;

procedure CloseGiven(H: PtrInt);
begin
  if H = NoHandle then
    Exit;
{$ifdef windows}
  CloseHandle(THandle(H));
{$else}
  fpClose(cint(H));
{$endif}
end;

function OsrepRunArgs(const Args: array of string; InH, OutH, ErrH: PtrInt;
  CloseHandles: Boolean): LongInt;
var
  Cli: TOsrepCli;
begin
  Result := 3;
  try
    Cli := TOsrepCli.Create;
    try
      if InH = NoHandle then Cli.InH := StdHandle(0) else Cli.InH := THandle(InH);
      if OutH = NoHandle then Cli.OutH := StdHandle(1) else Cli.OutH := THandle(OutH);
      if ErrH = NoHandle then Cli.ErrH := StdHandle(2) else Cli.ErrH := THandle(ErrH);
      Result := Cli.Run(Args);
    finally
      Cli.Free;
    end;
  except
    Result := 3;
  end;
  if CloseHandles then
  begin
    CloseGiven(InH);
    if OutH <> InH then
      CloseGiven(OutH);
    if (ErrH <> InH) and (ErrH <> OutH) then
      CloseGiven(ErrH);
  end;
end;

function osrep_run(argc: LongInt; argv: PPChar; in_handle, out_handle,
  err_handle: PtrInt): LongInt; cdecl;
var
  Args: array of string;
  U: UTF8String;
  I: LongInt;
begin
  Args := nil;
  try
    if (argv <> nil) and (argc > 1) then
    begin
      SetLength(Args, argc - 1);
      for I := 1 to argc - 1 do
        if argv[I] <> nil then
        begin
          U := UTF8String(argv[I]);
          SetCodePage(RawByteString(U), CP_UTF8, False);
          Args[I - 1] := string(U);
        end;
    end;
  except
    Args := nil;
    CloseGiven(in_handle);
    if out_handle <> in_handle then
      CloseGiven(out_handle);
    if (err_handle <> in_handle) and (err_handle <> out_handle) then
      CloseGiven(err_handle);
    Exit(3);
  end;
  Result := OsrepRunArgs(Args, in_handle, out_handle, err_handle, True);
end;

const
  RunVersionText: PChar = OsrepVersionText;

function osrep_run_version: PChar; cdecl;
begin
  Result := RunVersionText;
end;

end.
