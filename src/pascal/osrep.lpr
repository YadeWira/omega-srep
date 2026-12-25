program osrep;
{ OSREP command line: the code is osrep_cli (the same as the library's
  osrep_run).  What only the program does:
  - a closed stdin, stdout or stderr is reopened on the null device first,
    so that no file the run opens takes its number (and gets the messages);
  - Ctrl+C, SIGTERM and SIGHUP (Windows: Ctrl+C, Ctrl+Break, closing the
    console) delete the output file being written before the process ends.

  Exit codes: 0 success, 2 command line, 3 I/O, 4 damaged data; ended by a
  signal: the signal's own status (Windows: 130). }

{$mode objfpc}{$H+}
{$if defined(windows) and defined(cpu32)}
{$setpeflags $20} { large address aware: up to 4 GB of memory, not 2 }
{$endif}

uses
  {$ifdef unix}cthreads, BaseUnix,{$endif}
  {$ifdef windows}Windows,{$endif}
  SysUtils, osrep_format, osrep_cli;

var
  { the output being written, for the handlers: a fixed buffer, nothing to
    allocate in a signal handler }
  OutPath: array[0..4095] of Char;
  {$ifdef windows}
  OutPathW: array[0..4095] of WideChar;
  OutHandle: THandle;
  {$endif}
  OutSet: LongInt = 0;

procedure TrackOutput(const Name: string; H: THandle);
{$ifdef windows}
var
  W: UnicodeString;
{$endif}
begin
  if Name = '' then
  begin
    OutSet := 0;
    Exit;
  end;
  if Length(Name) >= High(OutPath) then
    Exit;
  OutSet := 0;
  {$ifdef windows}
  W := UTF8Decode(Name);
  if Length(W) >= High(OutPathW) then
    Exit;
  FillChar(OutPathW, SizeOf(OutPathW), 0);
  Move(PWideChar(W)^, OutPathW[0], Length(W) * SizeOf(WideChar));
  OutHandle := H;
  {$endif}
  FillChar(OutPath, SizeOf(OutPath), 0);
  Move(PChar(Name)^, OutPath[0], Length(Name));
  OutSet := 1;
end;

{$ifdef unix}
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
  for Fd := 0 to 2 do
    if (fpFcntl(Fd, F_GETFD) = -1) and (fpGetErrno = ESysEBADF) then
      fpOpen('/dev/null', O_RDWR);
  FillChar(Act, SizeOf(Act), 0);
  Act.sa_handler := SigActionHandler(@OnSignal);
  fpSigAction(SIGINT, @Act, nil);
  fpSigAction(SIGTERM, @Act, nil);
  fpSigAction(SIGHUP, @Act, nil);
end;
{$endif}

{$ifdef windows}
function OnConsole(CtrlType: DWORD): BOOL; stdcall;
begin
  if OutSet <> 0 then
  begin
    OutSet := 0;
    CloseHandle(OutHandle);
    DeleteFileW(PWideChar(@OutPathW[0]));
  end;
  ExitProcess(130);
  Result := True;
end;

procedure SetupProcess;
begin
  SetConsoleCtrlHandler(@OnConsole, True);
end;
{$endif}

var
  Args: array of string;
  I: Integer;

begin
  {$ifdef windows}
  { the CLI takes UTF-8 paths on every platform, as the library contract }
  SetMultiByteConversionCodePage(CP_UTF8);
  DefaultSystemCodePage := CP_UTF8;
  DefaultFileSystemCodePage := CP_UTF8;
  {$endif}
  SetupProcess;
  OsrepReserveInstall;
  OsrepOutputHook := @TrackOutput;
  SetLength(Args, ParamCount);
  for I := 1 to ParamCount do
    Args[I - 1] := ParamStr(I);
  { -1: the process's own standard handles, left open }
  Halt(OsrepRunArgs(Args, -1, -1, -1, False));
end.
