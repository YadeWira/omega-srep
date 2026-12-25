{ Shared by osrep_m6_test and osrep_v6_test: the stream-to-stream decoder
  against the one in memory.  Before it: StreamDecode and StreamSize, which
  call the unit under test, and Check. }

type
  { fails after some bytes, as a full or a failing disk }
  TFlaky = class(TMemoryStream)
    ReadLeft, WriteLeft: Int64;
    Raises, Short: Boolean;
    function Read(var Buffer; Count: LongInt): LongInt; override;
    function Write(const Buffer; Count: LongInt): LongInt; override;
  end;

var
  NoStreamCheck: Boolean = False;   { the hooks count the calls }
  StreamRounds: LongInt = 0;

function TFlaky.Read(var Buffer; Count: LongInt): LongInt;
begin
  { as many bytes as it likes: not an error }
  if Short and (Count > 1) then
    Count := Count div 2;
  if Count > ReadLeft then
  begin
    if Raises then
      raise EReadError.Create('disk error');
    Exit(0);
  end;
  Dec(ReadLeft, Count);
  Result := inherited Read(Buffer, Count);
end;

function TFlaky.Write(const Buffer; Count: LongInt): LongInt;
begin
  if Short and (Count > 1) then
    Count := Count div 2;
  if Count > WriteLeft then
  begin
    if Raises then
      raise EWriteError.Create('disk full');
    Exit(0);
  end;
  Dec(WriteLeft, Count);
  Result := inherited Write(Buffer, Count);
end;

function NewFlaky(const Head: string; const Data: TBytes): TFlaky;
begin
  Result := TFlaky.Create;
  Result.ReadLeft := High(Int64);
  Result.WriteLeft := High(Int64);
  if Head <> '' then
    Result.WriteBuffer(Head[1], Length(Head));
  if Length(Data) > 0 then
    Result.WriteBuffer(Data[0], Length(Data));
  Result.Position := Length(Head);
end;

{ R and D: what the decoder in memory gave for S }
procedure StreamCheck(const S, D: TBytes; Orig: QWord; R: LongInt);
var
  A, B: TFlaky;
  Q: LongInt;
  Size: QWord;
begin
  if NoStreamCheck then
    Exit;
  Inc(StreamRounds);
  { most of the damaged streams differ in a byte: a sample is enough }
  if (R <> OSREP_M6_OK) and (StreamRounds mod 4 <> 0) then
    Exit;
  A := NewFlaky('head', S);
  B := NewFlaky('out:', nil);
  A.Short := StreamRounds mod 7 = 0;
  B.Short := A.Short;
  Q := StreamSize(A, Size);
  Check((Q = OSREP_M6_OK) and (Size = Orig) and (A.Position = 4),
    'size of a stream');
  Q := StreamDecode(A, B, Orig, 0);
  Check(Q = R, Format('stream decode: %d, in memory: %d', [Q, R]));
  if (Q = OSREP_M6_OK) and (R = OSREP_M6_OK) then
    Check((QWord(B.Size) = Orig + 4) and (B.Position = B.Size) and
      (CompareByte(B.Memory^, 'out:', 4) = 0) and ((Orig = 0) or
      (CompareByte((PByte(B.Memory) + 4)^, D[0], Orig) = 0)),
      'stream decode: other bytes');
  A.Free;
  B.Free;
end;

{ S decodes to D, which is not empty, and reads its output back }
procedure StreamErrors(const S, D: TBytes; const What: string);
var
  A, B: TFlaky;
  K, Q, Kind: LongInt;
begin
  for K := 0 to 19 do
    for Kind := 0 to 5 do
    begin
      A := NewFlaky('', S);
      B := NewFlaky('', nil);
      A.Raises := Odd(Kind);
      B.Raises := Odd(Kind);
      case Kind div 2 of
        0: A.ReadLeft := Int64(Length(S)) * K div 20;
        1: B.WriteLeft := Int64(Length(D)) * K div 20;
        2: B.ReadLeft := K * 40;
      end;
      Q := StreamDecode(A, B, Length(D), 0);
      Check(Q = OSREP_M6_E_IO, Format('%s: error %d at %d: %d',
        [What, Kind, K, Q]));
      A.Free;
      B.Free;
    end;
  A := NewFlaky('', S);
  B := NewFlaky('', nil);
  Check(StreamDecode(nil, B, Length(D), 0) = OSREP_M6_E_ARG, 'nil source');
  Check(StreamDecode(A, nil, Length(D), 0) = OSREP_M6_E_ARG, 'nil output');
  Check(StreamDecode(A, B, Length(D) + 1, 0) = OSREP_M6_E_DST, 'other size');
  A.Position := 0;
  Check((StreamDecode(A, B, Length(D), 1000) = OSREP_M6_E_MEM) and
    (B.Size = 0), What + ': a limit of 1000 bytes');
  A.Position := 0;
  Check(StreamDecode(A, B, Length(D), 80 shl 20) = OSREP_M6_OK,
    What + ': a limit of 80 MiB');
  A.Free;
  B.Free;
end;

procedure DecodeFiles(const InName, OutName: string);
var
  A, B: TFileStream;
  Size: QWord;
  Q: LongInt;
begin
  A := TFileStream.Create(InName, fmOpenRead);
  B := TFileStream.Create(OutName, fmCreate);
  Q := StreamSize(A, Size);
  if Q = OSREP_M6_OK then
    Q := StreamDecode(A, B, Size, 0);
  A.Free;
  B.Free;
  if Q <> OSREP_M6_OK then
  begin
    WriteLn(StdErr, 'error ', Q);
    Halt(1);
  end;
end;
