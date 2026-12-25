{ orep: command-line front end of the OREP streaming dedup (MIT).

    orep [options] <in> <out>       encode
    orep -d [options] <in> <out>    decode
    orep --verify [-M<size>] <in>   decode and check, writing nothing
    orep -i <in>                    the stream's header
    "-" is stdin / stdout.

  Exit codes: 0 success, 1 an error (I/O, memory, a damaged stream), 2 the
  command line; ended by a signal: the signal's own status (Windows: 130).
  The output file is deleted after an error and on Ctrl+C, SIGTERM, SIGHUP
  (Windows: Ctrl+C, Ctrl+Break, closing the console). }

program orep_cli;

{$mode objfpc}{$H+}
{$if defined(windows) and defined(cpu32)}
{$setpeflags $20} { large address aware: up to 4 GB of memory, not 2 }
{$endif}
{ No I/O checks on Text files: the messages go to stderr, and a caller may
  start orep without one (FreeArc's "<stdin> <stdout>" external compressors
  pass INVALID_HANDLE_VALUE as stderr on Windows).  With checks on, the first
  WriteLn(StdErr) ended the run with a runtime error after a good encode or
  decode (issue #2).  The data streams raise exceptions either way. }
{$I-}
{ fpOpen is marked inline and is not inlined here: no note about it }
{$WARN 6058 OFF}

uses
  {$IFDEF UNIX}cthreads, BaseUnix,{$ENDIF}
  {$IFDEF WINDOWS}Windows,{$ENDIF}
  SysUtils, Classes, orep;

const
  BufSize = 1 shl 20;
  DirectMin = 64 shl 10;   { an encode writes longer literal runs unbuffered }

{ CPUs online.  FPC 3.2.2 answers TThread.ProcessorCount = 1 on Linux (and
  may on other Unix), which left the -t default at one thread in 0.0.13. }
{$IFDEF DARWIN}
function sysconf(Name: LongInt): PtrInt; cdecl; external 'c';
const
  SC_NPROCESSORS_ONLN = 58;
{$ENDIF}

function CpuCount: LongInt;
{$IFDEF LINUX}
var
  F: TextFile;
  S: string;
{$ENDIF}
begin
{$IFDEF LINUX}
  Result := 0;
  AssignFile(F, '/proc/cpuinfo');
  Reset(F);
  if IOResult = 0 then
  begin
    while not Eof(F) do
    begin
      ReadLn(F, S);
      if IOResult <> 0 then Break;
      if Copy(S, 1, 9) = 'processor' then Inc(Result);
    end;
    CloseFile(F);
    if IOResult <> 0 then ;
  end;
{$ELSE}
  {$IFDEF DARWIN}
  Result := sysconf(SC_NPROCESSORS_ONLN);
  {$ELSE}
  Result := TThread.ProcessorCount;
  {$ENDIF}
{$ENDIF}
  if Result < 1 then Result := 1;
end;

{ The help text, to F. }
procedure WriteHelp(var F: Text);
begin
  WriteLn(F, 'OREP ', OREP_VERSION_STR,
    ' - streaming long-range dedup for a backend compressor (MIT)');
  WriteLn(F, 'usage: orep [options] <in> <out>     encode');
  WriteLn(F, '       orep -d [options] <in> <out>  decode   ("-" = stdin/stdout)');
  WriteLn(F, '       orep --verify [-M<size>] <in> decode and check, writing nothing');
  WriteLn(F, '       orep -i <in>                  show the stream''s settings');
  WriteLn(F, 'options:');
  WriteLn(F, '  -w<size>   window (max distance), default 512m; k/m/g suffixes');
  WriteLn(F, '  -l<n>      shortest match, >= 16, default 64 (32 for text)');
  WriteLn(F, '  -b<size>   block size, a power of two 64k..64m, default 4m');
  WriteLn(F, '  -a<n>      keep literals aligned to n (at most -l); default 0 = per block (1 text, 4 binary)');
  WriteLn(F, '  -s<n>      anchor density 1..64, default 4, and 8 from -l512 (higher: more short matches, slower)');
  WriteLn(F, '  -D<size>   leave matches nearer than this to the backend, default 0');
  WriteLn(F, '  -c<n>      candidates per anchor 1..4, default 4 (1: fastest)');
  WriteLn(F, '  -r<n>      leave matches over a run of one byte shorter than n to the backend, default 0');
  WriteLn(F, '  -t<n>      encoder threads, default 4 (fewer with fewer CPUs); the output is the same with any n');
  WriteLn(F, '  -y<us>     with -t: how long an idle thread spins before it sleeps, default 2000');
  WriteLn(F, '  -M<size>   decode: refuse streams that need more memory');
  WriteLn(F, '  --recompress  encode an input that already is an OREP stream');
  WriteLn(F, '  -v, -v1    a summary line at the end (the default); -v2 also the progress;');
  WriteLn(F, '  -q, -v0    quiet');
  WriteLn(F, '  -h, --help this help;  --version  the version');
end;

{ Asked for (-h, -?, --help): the help on stdout, exit code 0. }
procedure Help;
begin
  WriteHelp(Output);
  Halt(0);
end;

{ A bad command line: what is wrong, then the help, on stderr; exit 2. }
procedure Usage(const Why: string);
begin
  WriteLn(StdErr, 'orep: ', Why);
  WriteHelp(StdErr);
  Halt(2);
end;

{ A command line that parses but cannot run: the reason, exit code 2. }
procedure CmdError(const Msg: string);
begin
  WriteLn(StdErr, 'orep: ', Msg);
  Halt(2);
end;

function ParseSize(const S: string; out V: QWord): Boolean;
var
  N: string;
  M: QWord;
  C: Char;
begin
  Result := False;
  if S = '' then Exit;
  M := 1;
  N := S;
  C := LowerCase(S[Length(S)]);
  case C of
    'k': M := 1024;
    'm': M := 1024 * 1024;
    'g': M := 1024 * 1024 * 1024;
  end;
  if M > 1 then N := Copy(S, 1, Length(S) - 1);
  Result := TryStrToQWord(N, V);
  if Result then V := V * M;
end;

{ ---- the output file, for the signal handlers and the error path ---- }

var
  { fixed buffers: nothing to allocate in a signal handler }
  OutPath: array[0..4095] of Char;
  {$IFDEF WINDOWS}
  OutHandle: THandle;
  {$ENDIF}
  OutSet: LongInt = 0;

procedure TrackOutput(const Name: string; H: THandle);
begin
  OutSet := 0;
  if (Name = '') or (Length(Name) >= High(OutPath)) then Exit;
  FillChar(OutPath, SizeOf(OutPath), 0);
  Move(PChar(Name)^, OutPath[0], Length(Name));
  {$IFDEF WINDOWS}
  OutHandle := H;
  {$ENDIF}
  OutSet := 1;
end;

{$IFDEF UNIX}
procedure OnSignal(Sig: cint); cdecl;
begin
  if OutSet <> 0 then
  begin
    OutSet := 0;
    fpUnlink(PChar(@OutPath[0]));
  end;
  fpSignal(Sig, SignalHandler(SIG_DFL));
  fpKill(fpGetPid, Sig);
end;

procedure SetupProcess;
var
  Fd: cint;
  Act: SigActionRec;
begin
  { a closed stdin/stdout/stderr: on the null device, so that no file this
    run opens takes that number }
  for Fd := 0 to 2 do
    if (fpFcntl(Fd, F_GETFD) = -1) and (fpGetErrno = ESysEBADF) then
      fpOpen(PChar('/dev/null'), O_RDWR);
  FillChar(Act, SizeOf(Act), 0);
  Act.sa_handler := SigActionHandler(@OnSignal);
  fpSigAction(SIGINT, @Act, nil);
  fpSigAction(SIGTERM, @Act, nil);
  fpSigAction(SIGHUP, @Act, nil);
end;
{$ENDIF}

{$IFDEF WINDOWS}
function OnConsole(CtrlType: DWORD): BOOL; stdcall;
begin
  if OutSet <> 0 then
  begin
    OutSet := 0;
    CloseHandle(OutHandle);
    DeleteFileA(PChar(@OutPath[0]));
  end;
  ExitProcess(130);
  Result := True;
end;

procedure SetupProcess;
begin
  SetConsoleCtrlHandler(@OnConsole, True);
end;
{$ENDIF}

{ The same file under two names (links, "./", another case on Windows):
  False if either does not exist. }
function SameExistingFile(const A, B: string): Boolean;
{$IFDEF UNIX}
var
  SA, SB: Stat;
begin
  Result := (fpStat(A, SA) = 0) and (fpStat(B, SB) = 0) and
    (SA.st_dev = SB.st_dev) and (SA.st_ino = SB.st_ino);
end;
{$ELSE}
{$IFDEF WINDOWS}
  function Ident(const Name: string; out Info: BY_HANDLE_FILE_INFORMATION): Boolean;
  var
    H: THandle;
  begin
    H := CreateFileA(PChar(Name), 0, FILE_SHARE_READ or FILE_SHARE_WRITE or
      FILE_SHARE_DELETE, nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0);
    if H = INVALID_HANDLE_VALUE then Exit(False);
    Result := GetFileInformationByHandle(H, Info);
    CloseHandle(H);
  end;
var
  IA, IB: BY_HANDLE_FILE_INFORMATION;
begin
  Result := Ident(A, IA) and Ident(B, IB) and
    (IA.dwVolumeSerialNumber = IB.dwVolumeSerialNumber) and
    (IA.nFileIndexHigh = IB.nFileIndexHigh) and
    (IA.nFileIndexLow = IB.nFileIndexLow);
end;
{$ELSE}
begin
  Result := ExpandFileName(A) = ExpandFileName(B);
end;
{$ENDIF}
{$ENDIF}

function OpenIn(const Name: string): TStream;
begin
  if Name = '-' then Result := THandleStream.Create(StdInputHandle)
  else Result := TFileStream.Create(Name, fmOpenRead or fmShareDenyWrite);
end;

function OpenOut(const Name: string): TStream;
begin
  if Name = '-' then Result := THandleStream.Create(StdOutputHandle)
  else
  begin
    Result := TFileStream.Create(Name, fmCreate);
    TrackOutput(Name, TFileStream(Result).Handle);
  end;
end;

{ ---- -i: the stream header ---- }

procedure ShowInfo(const Name: string);
var
  Fin: TStream;
  H: array[0..63] of Byte;
  N, P, K, Sh: Integer;
  V: array[0..3] of QWord;
  Chunk: LongWord;
begin
  try
    Fin := OpenIn(Name);
  except
    on Ex: Exception do
    begin
      WriteLn(StdErr, 'orep: cannot open ', Name, ': ', Ex.Message);
      Halt(1);
    end;
  end;
  N := Fin.Read(H, SizeOf(H));
  if (N < 6) or (H[0] <> Ord('O')) or (H[1] <> Ord('R')) or
    (H[2] <> Ord('E')) or (H[3] <> Ord('P')) then
  begin
    WriteLn(StdErr, 'orep: ', Name, ': not an OREP stream');
    Halt(1);
  end;
  if H[4] <> OREP_FORMAT then
  begin
    WriteLn(StdErr, 'orep: ', Name, ': OREP format ', H[4],
      ', this orep reads format ', OREP_FORMAT);
    Halt(1);
  end;
  P := 6;
  for K := 0 to 3 do
  begin
    V[K] := 0;
    Sh := 0;
    repeat
      if (P >= N) or (Sh >= 35) then
      begin
        WriteLn(StdErr, 'orep: ', Name, ': damaged header');
        Halt(1);
      end;
      V[K] := V[K] or (QWord(H[P] and $7F) shl Sh);
      Inc(Sh, 7);
      Inc(P);
    until H[P - 1] < $80;
  end;
  if (P + 4 > N) or (H[5] < 16) or (H[5] > 26) or
    (OrepCrc32c(0, @H[0], P) <> (LongWord(H[P]) or (LongWord(H[P + 1]) shl 8) or
     (LongWord(H[P + 2]) shl 16) or (LongWord(H[P + 3]) shl 24))) then
  begin
    WriteLn(StdErr, 'orep: ', Name, ': damaged header');
    Halt(1);
  end;
  Chunk := LongWord(1) shl H[5];
  WriteLn('OREP stream, format ', H[4]);
  WriteLn('block size     ', Chunk);
  WriteLn('window         ', V[0]);
  if V[1] = 0 then
    WriteLn('literal align  per block')
  else
    WriteLn('literal align  ', V[1]);
  WriteLn('minimum match  ', V[2]);
  WriteLn('flags          ', V[3]);
  WriteLn('decode memory  ', OrepDecMemory(V[0], Chunk), ' bytes');
  if Fin is TFileStream then
    WriteLn('stream size    ', Fin.Size, ' bytes');
  Fin.Free;
  Halt(0);
end;

var
  P: TOrepParams;
  Decode, Verify, Recompress, ThreadsSet: Boolean;
  Verbose: Integer;
  MemLimit, V, InSize: QWord;
  InName, OutName, A, Mode: string;
  I, R: Integer;
  Fin, Fout: TStream;
  InBuf, OutBuf, NextIn, NextOut, Direct: PByte;
  AvailIn, AvailOut, DirectN: SizeUInt;
  E: TOrepEnc;
  D: TOrepDec;
  InTotal, OutTotal: QWord;
  Eof, First, ProgShown: Boolean;
  T0, LastProg: QWord;
  Secs: Double;

{ an error after the output was created: it is deleted, exit code 1 }
procedure Fail(const Msg: string);
begin
  if ProgShown then WriteLn(StdErr);
  WriteLn(StdErr, 'orep: ', Msg);
  OutSet := 0;
  if Fout <> nil then FreeAndNil(Fout);
  if (OutName <> '') and (OutName <> '-') then SysUtils.DeleteFile(OutName);
  Halt(1);
end;

{ read from Fin; an error is an exception, never an end of file (the RTL's
  THandleStream.Read returns 0 for both, and the stream would then be
  complete and valid, without the rest of the input) }
function ReadIn(var Buf; N: SizeUInt): SizeUInt;
var
  R: LongInt;
begin
  if not (Fin is THandleStream) then Exit(Fin.Read(Buf, N));
  R := FileRead(THandleStream(Fin).Handle, Buf, N);
  if R < 0 then
  begin
{$IFDEF WINDOWS}
    { the writer closed the pipe: that is its end }
    if GetLastOSError = 109 then Exit(0);
{$ENDIF}
    raise EReadError.Create('cannot read ' + InName + ': ' +
      SysErrorMessage(GetLastOSError));
  end;
  Result := R;
end;

procedure Progress;
var
  Pct: Integer;
begin
  if InSize > 0 then
  begin
    Pct := Integer(InTotal * 100 div InSize);
    if Pct > 99 then Pct := 99;
    Write(StdErr, Format(#13'orep: %3d %%  %.1f s',
      [Pct, (GetTickCount64 - T0) / 1000]));
  end
  else
    Write(StdErr, Format(#13'orep: %d MB  %.1f s',
      [InTotal shr 20, (GetTickCount64 - T0) / 1000]));
  ProgShown := True;
end;

begin
  SetupProcess;
  OrepParamsDefault(P);
  Decode := False; Verify := False; Recompress := False; ThreadsSet := False;
  Verbose := 1; MemLimit := 0; Mode := '';
  InName := ''; OutName := ''; Fout := nil; ProgShown := False;
  for I := 1 to ParamCount do
  begin
    A := ParamStr(I);
    if (A = '-h') or (A = '-?') or (A = '--help') then Help;
    if A = '--version' then
    begin
      WriteLn('OREP ', OREP_VERSION_STR);
      Halt(0);
    end;
    if A = '--recompress' then begin Recompress := True; Continue; end;
    if A = '--verify' then
    begin
      if (Mode <> '') and (Mode <> 'verify') then
        CmdError('only one of -d, --verify and -i can be given');
      Mode := 'verify'; Continue;
    end;
    if (A = '-v') or (A = '-v1') then begin Verbose := 1; Continue; end;
    if A = '-v2' then begin Verbose := 2; Continue; end;
    if (A = '-v0') or (A = '-q') then begin Verbose := 0; Continue; end;
    if (A = '-d') or (A = '-i') then
    begin
      if (Mode <> '') and (Mode <> A) then
        CmdError('only one of -d, --verify and -i can be given');
      Mode := A; Continue;
    end;
    if (Length(A) > 2) and (A[1] = '-') then
    begin
      case A[2] of
        'w': if ParseSize(Copy(A, 3, 99), V) then P.Window := V else Usage('bad value: ' + A);
        'l': if ParseSize(Copy(A, 3, 99), V) and (V <= 65536) then P.MinLen := V else Usage('bad value: ' + A);
        'b': if ParseSize(Copy(A, 3, 99), V) and (V <= OREP_MAX_CHUNK) then P.Chunk := V else Usage('bad value: ' + A);
        'a': if ParseSize(Copy(A, 3, 99), V) and (V <= 4096) then P.Align := V else Usage('bad value: ' + A);
        's': if ParseSize(Copy(A, 3, 99), V) and (V >= 1) and (V <= 64) then P.Density := V else Usage('bad value: ' + A);
        'D': if ParseSize(Copy(A, 3, 99), V) then P.MinDist := V else Usage('bad value: ' + A);
        'c': if ParseSize(Copy(A, 3, 99), V) and (V >= 1) and (V <= 4) then P.Cands := V else Usage('bad value: ' + A);
        'r': if ParseSize(Copy(A, 3, 99), V) and (V <= 65536) then P.RunKeep := V else Usage('bad value: ' + A);
        't': if ParseSize(Copy(A, 3, 99), V) and (V <= 256) then
             begin P.Threads := V; ThreadsSet := True; end else Usage('bad value: ' + A);
        'y': if ParseSize(Copy(A, 3, 99), V) and (V <= 1000000) then P.SpinUs := V else Usage('bad value: ' + A);
        'M': if ParseSize(Copy(A, 3, 99), V) then MemLimit := V else Usage('bad value: ' + A);
      else
        Usage('unknown option: ' + A);
      end;
    end
    else if (Length(A) = 2) and (A[1] = '-') and (Pos(A[2], 'wlbasDcrtyM') > 0) then
      Usage(A + ' needs its value attached, as ' + A + '64')
    else if (Length(A) > 1) and (A[1] = '-') then
      Usage('unknown option: ' + A)
    else if InName = '' then InName := A
    else if OutName = '' then OutName := A
    else Usage('too many file names: ' + A);
  end;
  Decode := Mode = '-d';
  Verify := Mode = 'verify';
  if Mode = '-i' then
  begin
    if (InName = '') or (OutName <> '') then Usage('-i takes one stream');
    ShowInfo(InName);
  end;
  if Verify then
  begin
    if (InName = '') or (OutName <> '') then Usage('--verify takes one stream');
  end
  else if InName = '' then Usage('missing the input and output names')
  else if OutName = '' then Usage('missing the output name');
  { 4 threads give most of the speed (silesia -l64: 1.8 s with 1, 0.9 with 2,
    0.7 with 4; 8 are no faster) }
  if not ThreadsSet then
  begin
    P.Threads := CpuCount;
    if P.Threads > 4 then P.Threads := 4;
    if P.Threads < 1 then P.Threads := 1;
  end;

  if (not Verify) and (InName <> '-') and (OutName <> '-') and
    SameExistingFile(InName, OutName) then
    CmdError('the output is the input file itself: ' + OutName);

  try
    Fin := OpenIn(InName);
  except
    on Ex: Exception do
    begin
      WriteLn(StdErr, 'orep: cannot open ', InName, ': ', Ex.Message);
      Halt(1);
    end;
  end;
  InSize := 0;
  if Fin is TFileStream then InSize := Fin.Size;
  if (not Decode) and (not Verify) and (Fin is TFileStream) then
    P.SizeHint := Fin.Size;
  InBuf := GetMem(BufSize);
  OutBuf := GetMem(BufSize);
  { the first bytes, before anything is created: an encode of an OREP
    stream is refused without --recompress }
  AvailIn := 0;
  try
    AvailIn := ReadIn(InBuf^, BufSize);
  except
    on Ex: Exception do
    begin
      WriteLn(StdErr, 'orep: ', Ex.Message);
      Halt(1);
    end;
  end;
  if (not Decode) and (not Verify) and (not Recompress) and (AvailIn >= 5) and
    (InBuf[0] = Ord('O')) and (InBuf[1] = Ord('R')) and
    (InBuf[2] = Ord('E')) and (InBuf[3] = Ord('P')) and (InBuf[4] <= 16) then
    CmdError('the input already is an OREP stream (--recompress encodes it ' +
      'anyway): ' + InName);
  if not Verify then
    try
      Fout := OpenOut(OutName);
    except
      on Ex: Exception do
      begin
        WriteLn(StdErr, 'orep: cannot create ', OutName, ': ', Ex.Message);
        Halt(1);
      end;
    end;
  T0 := GetTickCount64;
  LastProg := T0;
  P.DirectOut := DirectMin;
  if Decode or Verify then R := OrepDecInit(D, MemLimit)
  else R := OrepEncInit(E, P);
  if R <> OREP_OK then Fail(OrepErrorText(R));
  InTotal := AvailIn; OutTotal := 0;
  NextIn := InBuf;
  Eof := AvailIn = 0;
  First := True;
  try
    repeat
      if (AvailIn = 0) and not Eof and not First then
      begin
        DirectN := 0;
        if not (Decode or Verify) then OrepEncRoom(E, Direct, DirectN);
        if DirectN > 0 then
        begin
          { straight into the encoder's window }
          if DirectN > BufSize then DirectN := BufSize;
          DirectN := ReadIn(Direct^, DirectN);
          OrepEncFilled(E, DirectN);
          Inc(InTotal, DirectN);
          if DirectN = 0 then Eof := True;
        end
        else if Decode or Verify then
        begin
          AvailIn := ReadIn(InBuf^, BufSize);
          NextIn := InBuf;
          Inc(InTotal, AvailIn);
          if AvailIn = 0 then Eof := True;
        end;
      end;
      First := False;
      NextOut := OutBuf;
      AvailOut := BufSize;
      if Decode or Verify then
        R := OrepDecRun(D, NextIn, AvailIn, NextOut, AvailOut)
      else if Eof then
        R := OrepEncRun(E, NextIn, AvailIn, NextOut, AvailOut, OREP_FINISH)
      else
        R := OrepEncRun(E, NextIn, AvailIn, NextOut, AvailOut, OREP_RUN);
      if (Fout <> nil) and (BufSize - AvailOut > 0) then
        Fout.WriteBuffer(OutBuf^, BufSize - AvailOut);
      Inc(OutTotal, BufSize - AvailOut);
      if not (Decode or Verify) then
      begin
        { a long literal run goes straight from the window }
        OrepEncPeek(E, Direct, DirectN);
        if DirectN > 0 then
        begin
          Fout.WriteBuffer(Direct^, DirectN);
          OrepEncSkip(E, DirectN);
          Inc(OutTotal, DirectN);
        end;
      end;
      if (R = OREP_OK) and (Decode or Verify) and Eof and (AvailIn = 0) and
        (AvailOut = BufSize) then R := OREP_E_DATA; { truncated }
      if (Verbose >= 2) and (GetTickCount64 - LastProg >= 500) then
      begin
        LastProg := GetTickCount64;
        Progress;
      end;
    until R <> OREP_OK;
    if (R = OREP_END) and (Decode or Verify) and ((AvailIn > 0) or
      (ReadIn(InBuf^, 1) > 0)) then R := OREP_E_DATA; { trailing bytes }
  except
    on Ex: Exception do
      Fail(Ex.Message);
  end;
  if Decode or Verify then OrepDecEnd(D) else OrepEncEnd(E);
  if R <> OREP_END then Fail(OrepErrorText(R));
  try
    if Fout <> nil then FreeAndNil(Fout);
  except
    on Ex: Exception do
      Fail(Ex.Message);
  end;
  OutSet := 0;
  Fin.Free;
  Secs := (GetTickCount64 - T0) / 1000;
  if ProgShown then
    WriteLn(StdErr, Format(#13'orep: 100 %%  %.1f s', [Secs]));
  if Verify then
  begin
    if Verbose >= 1 then
      WriteLn(StdErr, InName, ': OK, ', OutTotal, ' bytes');
  end
  else if Verbose >= 1 then
  begin
    Write(StdErr, InTotal, ' -> ', OutTotal);
    if InTotal > 0 then
      Write(StdErr, Format(' (%.2f%%)', [OutTotal * 100.0 / InTotal]));
    if Secs > 0 then
      Write(StdErr, Format(', %.2f s, %.1f MB/s',
        [Secs, (InTotal / 1e6) / Secs]));
    WriteLn(StdErr);
  end;
end.
