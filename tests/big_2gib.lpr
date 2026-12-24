{ tests/big_2gib.sh: OsrepCompressBytes / OsrepDecompressBytes (what
  osrep_compress and osrep_decompress call) on an input over 2^31 bytes, and
  archives with one block of 3 GiB. }
program big_2gib;

{$mode objfpc}{$H+}

uses
  {$ifdef unix}cthreads,{$endif} SysUtils, Classes, osrep_format, osrep_crc,
  osrep_codec, osrep_decoder;

type
  { counts what is written, and checks that it is all the byte Want }
  TSink = class(TStream)
  public
    Count: QWord;
    Want: Byte;
    Bad: Boolean;
    function Write(const Buffer; ACount: LongInt): LongInt; override;
  end;

function TSink.Write(const Buffer; ACount: LongInt): LongInt;
begin
  if (ACount > 0) and ((PByte(@Buffer)[0] <> Want) or
     (CompareByte(PByte(@Buffer)[0], PByte(@Buffer)[1], ACount - 1) <> 0)) then
    Bad := True;
  Inc(Count, QWord(ACount));
  Result := ACount;
end;

procedure Fail(const Msg: string);
begin
  WriteLn(StdErr, 'FAIL: ', Msg);
  Halt(1);
end;

procedure LibraryInMemory(const Name: string);
var
  F: TFileStream;
  Data, Arc, Back: TBytes;
  Opt: TOsrepOptions;
begin
  F := TFileStream.Create(Name, fmOpenRead or fmShareDenyNone);
  SetLength(Data, F.Size);
  StreamReadAll(F, @Data[0], QWord(Length(Data)));
  F.Free;
  Opt := DefaultOsrepOptions;
  Opt.Method := 1;
  Arc := OsrepCompressBytes(Data, Opt);
  Back := OsrepDecompressBytes(Arc, Opt);
  if (Length(Back) <> Length(Data)) or
     (CompareByte(Back[0], Data[0], Length(Data)) <> 0) then
    Fail('in memory, method 1');
end;

{ a v7 archive of 3 GiB of one byte: one literal and one overlapped match }
procedure OneBigBlock;
const
  Size = QWord(3) shl 30;
var
  A, T: TBytes;
  S: TBytesStream;
  R: TArchiveReader;
  Sink: TSink;
  P, TabLen: SizeInt;
  Crc: LongWord;

  procedure Varint(V: QWord);
  begin
    while V >= 128 do
    begin
      T[P] := Byte(V) or 128;
      Inc(P);
      V := V shr 7;
    end;
    T[P] := Byte(V);
    Inc(P);
  end;

begin
  SetLength(T, 64);
  PutU64LE(T, 0, 1);
  P := 8;
  Varint(1);           { gap }
  Varint(Size - 1);    { length }
  Varint(1);           { distance }
  PutU32LE(T, P, Crc32C(T, 0, P));
  TabLen := P + 4;
  SetLength(A, OsrepHeaderSize + TabLen + OsrepBlockHeaderSize + 1 +
    OsrepFooterSize);
  FillChar(A[0], Length(A), 0);
  A[0] := Ord('O'); A[1] := Ord('S'); A[2] := Ord('R'); A[3] := Ord('7');
  A[4] := 7;
  A[6] := 1;           { no digest }
  PutU32LE(A, 8, LongWord(Size));
  PutU32LE(A, 12, 1);
  PutU64LE(A, 16, Size);
  PutU32LE(A, 24, Crc32C(A, 0, 24));
  P := OsrepHeaderSize;
  Move(T[0], A[P], TabLen);
  Inc(P, TabLen);
  A[P + OsrepBlockHeaderSize] := 77;
  PutU32LE(A, P, 1);
  PutU32LE(A, P + 4, LongWord(Size));
  Crc := Crc32C(A, P + OsrepBlockHeaderSize, 1);
  PutU32LE(A, P + 12, Crc);
  PutU32LE(T, 0, Crc);
  Crc := Crc32C(T, 0, 4);
  Inc(P, OsrepBlockHeaderSize + 1);
  PutU32LE(A, P, OsrepMagicFooter);
  PutU32LE(A, P + 4, 1);
  PutU64LE(A, P + 8, QWord(TabLen));
  PutU32LE(A, P + 28, Crc);
  PutU32LE(A, P + 32, Crc32C(A, P, 32));
  S := TBytesStream.Create(A);
  R := TArchiveReader.CreateFromStream(S, False);
  Sink := TSink.Create;
  Sink.Want := 77;
  { either the whole output or an error, never less }
  try
    R.DecodeToStream(Sink);
    if (Sink.Count <> Size) or Sink.Bad then
      Fail(Format('a 3 GiB block gave %d bytes', [Sink.Count]));
  except
    on E: EOsrepError do
      Fail('a 3 GiB block: ' + E.Message);
  end;
  Sink.Free;
  R.Free;
  S.Free;
end;

begin
  OneBigBlock;
  LibraryInMemory(ParamStr(1));
  WriteLn('  library ok');
end.
