{ File helpers.  A temporary file that the operating system deletes when it is
  closed, also when the process dies: on Unix it is unlinked right after it is
  created (the open handle keeps it alive), on Windows it is opened with
  FILE_FLAG_DELETE_ON_CLOSE.  MIT. }
unit osrep_tempfile;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes;

type
  { a THandleStream that closes its handle (and so deletes the file) }
  TOsrepTempStream = class(THandleStream)
  public
    destructor Destroy; override;
  end;

{ Creates an empty temporary file in Dir ('' = the system's temporary
  directory) for reading and writing.  Raises EOsrepError (code 3) when it
  cannot. }
function OsrepCreateTempStream(const Dir: string): TOsrepTempStream;

{ True when A and B name the same existing file (also through a link or a
  hard link): writing the output would destroy the input. }
function SameExistingFile(const A, B: string): Boolean;

{ Replacing a file only when the new one is complete: the output is written
  next to it under a temporary name and takes its name at the end, so a run
  that fails leaves the old file as it was.

  OsrepBeginReplace: Name exists and can be replaced this way: creates the
  temporary file (S, Temp) with its permissions and returns True.  False:
  Name does not exist, or it has to be written in place (a device or a pipe,
  a link that OsrepResolveLink did not follow, a file with several names or of another user, a folder where no
  file can be created).  Raises when Name exists and is not writable.
  OsrepEndReplace: Temp (closed) takes Name's place; raises on failure. }
function OsrepBeginReplace(const Name: string; out S: TFileStream;
  out Temp: string): Boolean;
procedure OsrepEndReplace(const Temp, Name: string);
{ the file a symbolic link leads to (Unix), or Name itself }
function OsrepResolveLink(const Name: string): string;
{ True for an existing regular file (links are followed) }
function OsrepIsRegularFile(const Name: string): Boolean;
implementation

uses
  {$ifdef windows}Windows,{$else}BaseUnix,{$endif} osrep_format;

var
  Counter: LongInt = 0;

destructor TOsrepTempStream.Destroy;
begin
  if Handle <> THandle(-1) then
    FileClose(Handle);
  inherited Destroy;
end;

function OsrepCreateTempStream(const Dir: string): TOsrepTempStream;
var
  Base, Name: string;
  Attempt: Integer;
{$ifdef windows}
  H: THandle;
{$else}
  H: cint;
{$endif}
begin
  Base := Dir;
  if Base = '' then
    Base := GetTempDir(False);
  Base := IncludeTrailingPathDelimiter(Base);
  for Attempt := 1 to 100 do
  begin
    InterLockedIncrement(Counter);
    Name := Base + Format('osrep-%d-%x-%d.tmp',
      { not unit Windows' own, which Windows XP does not have }
      [GetProcessID, SysUtils.GetTickCount64 and $FFFFFFFF, Counter]);
{$ifdef windows}
    H := CreateFileW(PWideChar(UnicodeString(Name)),
      GENERIC_READ or GENERIC_WRITE, 0, nil, CREATE_NEW,
      FILE_ATTRIBUTE_TEMPORARY or FILE_FLAG_DELETE_ON_CLOSE, 0);
    if H <> INVALID_HANDLE_VALUE then
      Exit(TOsrepTempStream.Create(H));
    if GetLastError <> ERROR_FILE_EXISTS then
      Break;
{$else}
    H := FpOpen(Name, O_RDWR or O_CREAT or O_EXCL, &600);
    if H >= 0 then
    begin
      FpUnlink(Name);
      Exit(TOsrepTempStream.Create(H));
    end;
    if fpgeterrno <> ESysEEXIST then
      Break;
{$endif}
  end;
  raise EOsrepError.Create(3, 'cannot create a temporary file in ' + Base);
end;

function SameExistingFile(const A, B: string): Boolean;
{$ifdef windows}
  function Ident(const Name: string; out Info: BY_HANDLE_FILE_INFORMATION): Boolean;
  var
    H: THandle;
    W: UnicodeString;
  begin
    W := UTF8Decode(Name);
    H := CreateFileW(PWideChar(W), 0, FILE_SHARE_READ or FILE_SHARE_WRITE or
      FILE_SHARE_DELETE, nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0);
    if H = INVALID_HANDLE_VALUE then
      Exit(False);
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
{$else}
var
  SA, SB: Stat;
begin
  Result := (fpStat(A, SA) = 0) and (fpStat(B, SB) = 0) and
    (SA.st_dev = SB.st_dev) and (SA.st_ino = SB.st_ino);
end;
{$endif}

function OsrepIsRegularFile(const Name: string): Boolean;
{$ifdef windows}
var
  Attr: DWORD;
  H: THandle;
begin
  Attr := GetFileAttributesW(PWideChar(UTF8Decode(Name)));
  if (Attr = DWORD(-1)) or ((Attr and FILE_ATTRIBUTE_DIRECTORY) <> 0) then
    Exit(False);
  { NUL, CON and the like answer as files }
  H := CreateFileW(PWideChar(UTF8Decode(Name)), 0, FILE_SHARE_READ or
    FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil, OPEN_EXISTING, 0, 0);
  if H = INVALID_HANDLE_VALUE then
    Exit(False);
  Result := GetFileType(H) = FILE_TYPE_DISK;
  CloseHandle(H);
end;
{$else}
var
  St: Stat;
begin
  Result := (fpStat(Name, St) = 0) and fpS_ISREG(St.st_mode);
end;
{$endif}

function OsrepResolveLink(const Name: string): string;
{$ifndef windows}
var
  Hops: Integer;
  Target: string;
{$endif}
begin
  Result := Name;
{$ifndef windows}
  for Hops := 1 to 40 do
  begin
    Target := fpReadLink(Result);
    if Target = '' then
      Exit;
    if Target[1] = '/' then
      Result := Target
    else
      Result := ExtractFilePath(Result) + Target;
  end;
  Result := Name;   { a loop: opening it gives the error }
{$endif}
end;

function OsrepBeginReplace(const Name: string; out S: TFileStream;
  out Temp: string): Boolean;
var
  Attempt: Integer;
  Probe: TFileStream;
{$ifdef windows}
  H: THandle;
  Info: BY_HANDLE_FILE_INFORMATION;
  Ok: Boolean;
{$else}
  H: cint;
  St: Stat;
{$endif}
begin
  Result := False;
  S := nil;
  Temp := '';
  if not OsrepIsRegularFile(Name) then
    Exit;
  { as opening it to write would: a read-only file, or one another program
    has open, is refused, not replaced }
  Probe := TFileStream.Create(Name, fmOpenWrite or fmShareExclusive);
{$ifdef windows}
  Ok := GetFileInformationByHandle(Probe.Handle, Info) and
    (Info.nNumberOfLinks = 1) and
    ((GetFileAttributesW(PWideChar(UTF8Decode(Name))) and
      FILE_ATTRIBUTE_REPARSE_POINT) = 0);
  Probe.Free;
  if not Ok then
    Exit;
{$else}
  Probe.Free;
  if (fpLStat(Name, St) <> 0) or not fpS_ISREG(St.st_mode) or
     (St.st_nlink <> 1) or (St.st_uid <> fpGetEUid) then
    Exit;
{$endif}
  for Attempt := 1 to 100 do
  begin
    Temp := Format('%s.%d-%d.tmp', [Name, GetProcessID,
      InterLockedIncrement(Counter)]);
{$ifdef windows}
    H := CreateFileW(PWideChar(UTF8Decode(Temp)),
      GENERIC_READ or GENERIC_WRITE, 0, nil, CREATE_NEW,
      FILE_ATTRIBUTE_NORMAL, 0);
    if H <> INVALID_HANDLE_VALUE then
    begin
      CloseHandle(H);
      S := TFileStream.Create(Temp, fmOpenReadWrite or fmShareExclusive);
      Exit(True);
    end;
    if GetLastError <> ERROR_FILE_EXISTS then
      Break;
{$else}
    H := FpOpen(Temp, O_WRONLY or O_CREAT or O_EXCL, &600);
    if H >= 0 then
    begin
      FpClose(H);
      S := TFileStream.Create(Temp, fmOpenReadWrite or fmShareExclusive);
      fpChmod(Temp, St.st_mode and &7777);
      Exit(True);
    end;
    if fpgeterrno <> ESysEEXIST then
      Break;
{$endif}
  end;
  Temp := '';
end;

procedure OsrepEndReplace(const Temp, Name: string);
var
  Ok: Boolean;
begin
{$ifdef windows}
  Ok := MoveFileExW(PWideChar(UTF8Decode(Temp)), PWideChar(UTF8Decode(Name)),
    MOVEFILE_REPLACE_EXISTING);
{$else}
  Ok := fpRename(Temp, Name) = 0;
{$endif}
  if not Ok then
    raise EOsrepError.Create(3, 'cannot replace ' + Name);
end;

end.
