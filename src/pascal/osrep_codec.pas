unit osrep_codec;
{ Clean Pascal API over the v6 core, used by libosrep and available to any
  Pascal program that does not want the CLI.

  The functions work on memory and raise EOsrepApiError on failure.  The C
  wrapper (src/lib/osrep_lib.pas) translates those errors to osrep.h codes
  and never lets an exception cross the ABI. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, osrep_format, osrep_encoder, osrep_decoder, osrep_dedup;

const
  OsrepApiVersion = 5;

  { osrep.h error codes }
  OsrepOk = 0;
  OsrepEData = 1;
  OsrepEMemory = 2;
  OsrepEIo = 3;
  OsrepEArg = 4;
  OsrepEVersion = 5;
  OsrepENotTaken = 6;
  OsrepEUnsupported = 7;

  OsrepDefaultBlockSize = QWord(8) * 1024 * 1024;

type
  EOsrepApiError = class(Exception)
  private
    FCode: Integer;
  public
    constructor Create(ACode: Integer; const AMsg: string);
    property Code: Integer read FCode;
  end;

  TOsrepOptions = record
    Method: LongInt;        { 0 = 3; 1..7 }
    Format: LongInt;        { 0 = the method's; 6, 7 with method 6, 8 with 7 }
    Dedup: LongInt;         { 0 = off, 1 = -dup }
    Threads: LongInt;       { 0 = one per CPU, up to 8 }
    Seed: QWord;            { 0 = the CLI's default deterministic seed }
    BlockSize: QWord;       { 0 = 8 MiB; method 7: 32 MiB }
    MaxOutput: QWord;       { 0 = no extra cap when decompressing }
    MinMatch: LongWord;     { 0 = 4; under 32: method 6 = 512, 7 = 128 }
    ChainDepth: LongWord;   { 0 = 16 }
    Stride: LongWord;       { 0 = 1 }
    Digest: LongInt;        { -1 = default, 0 = none, 1 = VHASH-128 }
    Align: LongWord;        { methods 6 and 7: 0 = 16 }
    { method 6 for a backend (--for): 0 = none, 1 = xz, 2 = zstd, 3 = zpaq.
      MinMatch under 32 and Align 0 are then the backend's own }
    Backend: LongInt;
    WindowMB: LongWord;     { --window: 0 = 64 for xz, 128 for zstd }
    MaxDistanceMB: LongWord;  { methods 6 and 7: 0 = no limit }
  end;

function DefaultOsrepOptions: TOsrepOptions;
procedure OsrepCheckOptions(const Opt: TOsrepOptions; Encoding: Boolean);
function OsrepCompressBytes(const Data: TBytes;
  const Opt: TOsrepOptions): TBytes;
function OsrepDecompressBytes(const Data: TBytes;
  const Opt: TOsrepOptions): TBytes;
procedure OsrepCompressFile(const InPath, OutPath: string;
  const Opt: TOsrepOptions);
procedure OsrepDecompressFile(const InPath, OutPath: string;
  const Opt: TOsrepOptions);

implementation

uses
  osrep_tempfile;

constructor EOsrepApiError.Create(ACode: Integer; const AMsg: string);
begin
  inherited Create(AMsg);
  FCode := ACode;
end;

function DefaultOsrepOptions: TOsrepOptions;
begin
  Result.Method := 3;
  Result.Format := OsrepVersion;
  Result.Dedup := 0;
  Result.Threads := 1;
  Result.Seed := 0;
  Result.BlockSize := OsrepDefaultBlockSize;
  Result.MaxOutput := 0;
  Result.MinMatch := 4;
  Result.ChainDepth := 16;
  Result.Stride := 1;
  Result.Digest := 1;
  Result.Align := 0;
  Result.Backend := 0;
  Result.WindowMB := 0;
  Result.MaxDistanceMB := 0;
end;

function DedupChunkerFor(Method: LongInt): TDedupChunker;
begin
  if Method = 1 then
    Result := dcFixedWindow
  else
    Result := dcOrder1;
end;

procedure OsrepCheckOptions(const Opt: TOsrepOptions; Encoding: Boolean);
begin
  if (Opt.Method < 0) or (Opt.Method > 7) then
    raise EOsrepApiError.Create(OsrepEUnsupported,
      Format('method %d is not implemented (only -m1..-m7)', [Opt.Method]));
  if (Opt.Format <> 0) and (Opt.Format <> OsrepVersion) and
     not ((Opt.Format = OsrepVersionV7) and (Opt.Method = 6)) and
     not ((Opt.Format = OsrepVersionV8) and (Opt.Method = 7)) then
    raise EOsrepApiError.Create(OsrepEUnsupported,
      Format('format %d is not implemented (6, 7 with method 6, or 8 with ' +
        'method 7)', [Opt.Format]));
  if (Opt.Dedup < -1) or (Opt.Dedup > 1) then
    raise EOsrepApiError.Create(OsrepEArg,
      Format('invalid dedup value %d', [Opt.Dedup]));
  if Opt.Threads < 0 then
    raise EOsrepApiError.Create(OsrepEArg,
      Format('invalid thread count %d', [Opt.Threads]));
  if (Opt.Digest < -1) or (Opt.Digest > 1) then
    raise EOsrepApiError.Create(OsrepEArg,
      Format('invalid digest value %d', [Opt.Digest]));
  if Encoding and (Opt.Method in [6, 7]) and (Opt.Dedup = 1) then
    raise EOsrepApiError.Create(OsrepEArg,
      Format('method %d does not combine with dedup', [Opt.Method]));
  if (Opt.Backend < 0) or (Opt.Backend > 3) then
    raise EOsrepApiError.Create(OsrepEUnsupported,
      Format('backend %d is not implemented (0 to 3)', [Opt.Backend]));
  if Encoding and (Opt.Backend <> 0) and (Opt.Method <> 6) then
    raise EOsrepApiError.Create(OsrepEArg, 'backend goes with method 6');
  if Encoding and (Opt.WindowMB <> 0) and not (Opt.Backend in [1, 2]) then
    raise EOsrepApiError.Create(OsrepEArg,
      'window_mb goes with the backends xz and zstd');
  if Encoding and (Opt.MaxDistanceMB <> 0) and not (Opt.Method in [6, 7]) then
    raise EOsrepApiError.Create(OsrepEArg,
      'max_distance_mb goes with methods 6 and 7');
  if Opt.Align > 4096 then
    raise EOsrepApiError.Create(OsrepEArg,
      Format('invalid align value %d (up to 4096)', [Opt.Align]));
  if Encoding and (Opt.BlockSize > QWord(High(LongInt))) then
    raise EOsrepApiError.Create(OsrepEArg, 'block size is too large');
end;

const
  BackendNames: array[1..3] of string = ('xz', 'zstd', 'zpaq');

{ with a backend, as without one in method 6, under 32 is the default }
function MinMatchFor(MinMatch: LongWord): LongWord;
begin
  Result := MinMatch;
  if Result < 32 then
    Result := 0;
end;

function OptionsToEncoder(const Opt: TOsrepOptions): TEncoderOptions;
begin
  Result := DefaultEncoderOptions;
  if Opt.Method <> 0 then
    Result.Method := Opt.Method;
  if Opt.BlockSize <> 0 then
    Result.BlockSize := Opt.BlockSize
  else if Opt.Method = 7 then
    Result.BlockSize := OsrepNearBlockSize;
  if Opt.MinMatch <> 0 then
    if Opt.MinMatch < 4 then
      Result.MinMatch := 4
    else
      Result.MinMatch := Opt.MinMatch;
  if Opt.ChainDepth <> 0 then
    Result.ChainDepth := Opt.ChainDepth;
  if Opt.Stride <> 0 then
    Result.Stride := Opt.Stride;
  if Opt.Threads > 0 then
    Result.Threads := Opt.Threads;
  if Opt.Seed = 0 then
    Result.Seed := SeedFromNumber(0)
  else
    Result.Seed := SeedFromNumber(Opt.Seed);
  if Opt.Align <> 0 then
    Result.Align := Opt.Align;
  if Opt.Backend <> 0 then
    ApplyLongRangeBackend(Result, BackendNames[Opt.Backend],
      MinMatchFor(Opt.MinMatch), Opt.Align, QWord(Opt.WindowMB) shl 20);
  Result.MaxDistance := QWord(Opt.MaxDistanceMB) shl 20;
  if Opt.Digest >= 0 then
    Result.UseHash := Opt.Digest <> 0;
end;

function OsrepCompressBytes(const Data: TBytes;
  const Opt: TOsrepOptions): TBytes;
var
  InStream, OutStream: TMemoryStream;
  Body: TStream;
  EncOpt: TEncoderOptions;
  Meta: TBytes;
begin
  OsrepCheckOptions(Opt, True);
  EncOpt := OptionsToEncoder(Opt);
  InStream := nil;
  Body := nil;
  OutStream := TMemoryStream.Create;
  try
    InStream := TBytesStream.Create(Data);   { reads Data itself, no copy }
    if (Opt.Dedup = 1) or (Opt.Method in [1, 2]) then
    begin
      Body := BuildDedup(InStream, DedupChunkerFor(Opt.Method), Meta);
      EncodeToStream(Body, OutStream, EncOpt, Meta);
    end
    else
      EncodeToStream(InStream, OutStream, EncOpt);
    if OutStream.Size > Int64(High(SizeInt)) then
      raise EOsrepApiError.Create(OsrepEMemory, 'output does not fit in memory');
    SetLength(Result, MemLen(OutStream.Size));
    if OutStream.Size > 0 then
    begin
      OutStream.Position := 0;
      StreamReadAll(OutStream, @Result[0], QWord(OutStream.Size));
    end;
  finally
    OutStream.Free;
    Body.Free;
    InStream.Free;
  end;
end;

function OsrepDecompressBytes(const Data: TBytes;
  const Opt: TOsrepOptions): TBytes;
var
  InStream: TMemoryStream;
  Reader: TArchiveReader;
  Info: TArchiveInfo;
begin
  OsrepCheckOptions(Opt, False);
  if (Length(Data) >= OsrepHeaderSize) and
     (GetU32LE(Data, 0) = OsrepMagicHeader) and
     (Data[4] > OsrepVersion) then
    raise EOsrepApiError.Create(OsrepEVersion,
      Format('archive version %d is newer than %d',
        [Data[4], OsrepVersion]));
  InStream := TBytesStream.Create(Data);
  try
    Reader := TArchiveReader.CreateFromStream(InStream, False);
    try
      Reader.MaxOutput := Opt.MaxOutput;
      Reader.ReadInfo(Info);
      if (Opt.MaxOutput > 0) and (Info.OutputSize > Opt.MaxOutput) then
        raise EOsrepApiError.Create(OsrepEMemory,
          Format('output size %d exceeds max_output %d',
            [Info.OutputSize, Opt.MaxOutput]));
      Reader.DecodeToBytes(Result);
    finally
      Reader.Free;
    end;
  finally
    InStream.Free;
  end;
end;

{ writing the output would destroy the input }
procedure CheckNotSameFile(const InPath, OutPath: string);
begin
  if SameExistingFile(InPath, OutPath) then
    raise EOsrepApiError.Create(OsrepEIo,
      'the output is the input file itself: ' + OutPath);
end;

{ An existing output is replaced only when the new one is complete, and a
  failed call leaves nothing behind, as in the command line. }
type
  TOutputFile = record
    Stream: THandleStream;
    Path: string;     { what is being written; '' = nothing to delete }
    Final: string;    { the file Path replaces, or '' }
  end;

procedure OpenOutput(out F: TOutputFile; const OutPath: string;
  Archive: TArchiveReader);
var
  Temp: TFileStream;
  Real: string;
begin
  F.Stream := nil;
  F.Path := '';
  F.Final := '';
  Real := OsrepResolveLink(OutPath);
  try
    if OsrepBeginReplace(Real, Temp, F.Path) then
    begin
      F.Stream := Temp;
      F.Final := Real;
      Exit;
    end;
  except
    on E: Exception do
      raise EOsrepApiError.Create(OsrepEIo,
        'cannot write output: ' + OutPath + ': ' + E.Message);
  end;
  if (Archive <> nil) and OsrepIsRegularFile(OutPath) then
    Archive.Verify;
  try
    F.Stream := OsrepCreateFile(OutPath);
  except
    on E: Exception do
      raise EOsrepApiError.Create(OsrepEIo,
        'cannot create output: ' + OutPath + ': ' + E.Message);
  end;
  if OsrepIsRegularFile(OutPath) then
    F.Path := OutPath;
end;

procedure KeepOutput(var F: TOutputFile);
begin
  FreeAndNil(F.Stream);
  if F.Final <> '' then
    OsrepEndReplace(F.Path, F.Final);
  F.Path := '';
end;

procedure DropOutput(var F: TOutputFile);
begin
  FreeAndNil(F.Stream);
  if F.Path <> '' then
    SysUtils.DeleteFile(F.Path);
end;

function OpenInput(const InPath: string): TFileStream;
begin
  if DirectoryExists(InPath) then
    raise EOsrepApiError.Create(OsrepEIo, 'the input is a directory: ' + InPath);
  try
    Result := TFileStream.Create(InPath, fmOpenRead or fmShareDenyWrite);
  except
    on E: Exception do
      raise EOsrepApiError.Create(OsrepEIo,
        'cannot open input: ' + InPath + ': ' + E.Message);
  end;
end;

procedure OsrepCompressFile(const InPath, OutPath: string;
  const Opt: TOsrepOptions);
var
  InStream: TFileStream;
  Src: TStream;
  F: TOutputFile;
  EncOpt: TEncoderOptions;
  Meta: TBytes;
  Snap: TFileSnap;
begin
  OsrepCheckOptions(Opt, True);
  CheckNotSameFile(InPath, OutPath);
  EncOpt := OptionsToEncoder(Opt);
  Meta := nil;
  Snap := SnapFile(InPath);
  InStream := OpenInput(InPath);
  Src := InStream;
  try
    OsrepCheckSized(InStream, InPath);
    if (Opt.Dedup = 1) or (Opt.Method in [1, 2]) then
      Src := BuildDedup(InStream, DedupChunkerFor(Opt.Method), Meta);
    OpenOutput(F, OutPath, nil);
    try
      EncodeToStream(Src, F.Stream, EncOpt, Meta);
      { it is read more than once: an archive of neither }
      if SnapChanged(Snap, SnapFile(InPath)) then
        raise EOsrepApiError.Create(OsrepEIo,
          'the input changed while it was being compressed: ' + InPath);
      KeepOutput(F);
    except
      DropOutput(F);
      raise;
    end;
  finally
    if Src <> InStream then
      Src.Free;
    InStream.Free;
  end;
end;

procedure OsrepDecompressFile(const InPath, OutPath: string;
  const Opt: TOsrepOptions);
var
  InStream: TFileStream;
  Reader: TArchiveReader;
  F: TOutputFile;
  Info: TArchiveInfo;
begin
  OsrepCheckOptions(Opt, False);
  CheckNotSameFile(InPath, OutPath);
  InStream := OpenInput(InPath);
  Reader := nil;
  try
    Reader := TArchiveReader.CreateFromStream(InStream, False);
    Reader.MaxOutput := Opt.MaxOutput;
    Reader.ReadInfo(Info);
    if (Opt.MaxOutput > 0) and (Info.OutputSize > Opt.MaxOutput) then
      raise EOsrepApiError.Create(OsrepEMemory,
        Format('output size %d exceeds max_output %d',
          [Info.OutputSize, Opt.MaxOutput]));
    OpenOutput(F, OutPath, Reader);
    try
      Reader.DecodeToStream(F.Stream);
      KeepOutput(F);
    except
      DropOutput(F);
      raise;
    end;
  finally
    Reader.Free;
    InStream.Free;
  end;
end;

end.
