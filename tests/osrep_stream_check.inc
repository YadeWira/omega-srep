{ Shared by osrep_m6_test and osrep_v6_test: the stream-to-stream decoder
  against the one in memory.  Before it: StreamDecode, StreamSize
  and StreamMem (Exact: not a bound), which call the unit under test, and
  Check. }

type
  { fails after some bytes, as a full or a failing disk }
  TFlaky = class(TMemoryStream)
    ReadLeft, WriteLeft: Int64;
    Raises, Short: Boolean;
    function Read(var Buffer; Count: LongInt): LongInt; override;
    function Write(const Buffer; Count: LongInt): LongInt; override;
  end;

  TPipe = class(TStream)
    Raises: Boolean;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
    function GetSize: Int64; override;
  end;

var
  NoStreamCheck: Boolean = False;   { the hooks count the calls }
  StreamRounds: LongInt = 0;
  { v6 archives not made by OSREP: their memory may not be known (0) }
  ForeignStreams: Boolean = False;

function TPipe.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
begin
  if Raises then
    raise Exception.Create('no seek');
  Result := -1;
end;

function TPipe.GetSize: Int64;
begin
  Result := Seek(0, soEnd);
end;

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
  Size, Mem: QWord;
  Exact: Boolean;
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
  if Q = OSREP_M6_OK then
    Check(A.Position = A.Size, 'the input is left at its end')
  else
    Check(A.Position = 4, 'the input is left where it was');
  Check(Q = R, Format('stream decode: %d, in memory: %d', [Q, R]));
  if (Q = OSREP_M6_OK) and (R = OSREP_M6_OK) then
    Check((QWord(B.Size) = Orig + 4) and (B.Position = B.Size) and
      (CompareByte(B.Memory^, 'out:', 4) = 0) and ((Orig = 0) or
      (CompareByte((PByte(B.Memory) + 4)^, D[0], Orig) = 0)),
      'stream decode: other bytes');
  { the memory it says is enough, and a byte less is not }
  if R = OSREP_M6_OK then
  begin
    A.Position := 4;
    B.Position := 4;
    Check((StreamMem(A, Mem, Exact) = OSREP_M6_OK) and
      ((Mem > 0) or ForeignStreams) and (A.Position = 4),
      'memory of a stream');
    if Mem = 0 then
      Exact := False;
    if Exact then
      Check((StreamDecode(A, B, Orig, Mem - 1) = OSREP_M6_E_MEM) and
        (B.Position = 4), 'a byte less than the memory it says');
    A.Position := 4;
    Check(StreamDecode(A, B, Orig, Mem) = OSREP_M6_OK, 'the memory it says');
  end;
  A.Free;
  B.Free;
end;

{ S decodes to D, which is not empty, and reads its output back }
procedure StreamErrors(const S, D: TBytes; const What: string);
var
  A, B: TFlaky;
  P: TPipe;
  Size: QWord;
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
  Check(StreamDecode(A, A, Length(D), 0) = OSREP_M6_E_ARG, 'the same stream');
  Check((A.Position = 0) and (A.Size = Length(S)), 'the same stream: changed');
  Check(StreamDecode(A, B, Length(D) + 1, 0) = OSREP_M6_E_DST, 'other size');
  Check(A.Position = 0, 'other size: the input moved');
  { the other unit refuses it and leaves it as it was }
  Check(OtherSize(A, Size) = OSREP_M6_E_VERSION, 'the other unit');
  Check((A.Position = 0) and (StreamSize(A, Size) = OSREP_M6_OK) and
    (Size = Length(D)), 'after the other unit');
  { a pipe has no size; an exception that is not of a stream }
  P := TPipe.Create;
  Check(StreamSize(P, Size) = OSREP_M6_E_IO, 'a pipe as input');
  Check(StreamDecode(A, P, Length(D), 0) = OSREP_M6_E_IO, 'a pipe as output');
  P.Raises := True;
  Check(StreamSize(P, Size) = OSREP_M6_E_IO, 'input that raises');
  Check(StreamDecode(A, P, Length(D), 0) = OSREP_M6_E_IO, 'output that raises');
  P.Free;
  Check((StreamDecode(A, B, Length(D), 1000) = OSREP_M6_E_MEM) and
    (B.Size = 0), What + ': a limit of 1000 bytes');
  A.Position := 0;
  Check(StreamDecode(A, B, Length(D), 80 shl 20) = OSREP_M6_OK,
    What + ': a limit of 80 MiB');
  A.Free;
  B.Free;
end;

{ MaxMem > 0: prints the most the heap held, or 'mem' if it is refused }
procedure DecodeFiles(const InName, OutName: string; MaxMem: QWord = 0);
var
  A, B: TFileStream;
  Size: QWord;
  Q: LongInt;
begin
  A := TFileStream.Create(InName, fmOpenRead);
  B := TFileStream.Create(OutName, fmCreate);
  Q := StreamSize(A, Size);
  if Q = OSREP_M6_OK then
    Q := StreamDecode(A, B, Size, MaxMem);
  A.Free;
  B.Free;
  if (MaxMem > 0) and (Q = OSREP_M6_E_MEM) then
    WriteLn('mem ', GetFPCHeapStatus.MaxHeapUsed)
  else if MaxMem > 0 then
    WriteLn('ok ', GetFPCHeapStatus.MaxHeapUsed);
  if (Q <> OSREP_M6_OK) and ((MaxMem = 0) or (Q <> OSREP_M6_E_MEM)) then
  begin
    WriteLn(StdErr, 'error ', Q);
    Halt(1);
  end;
end;
