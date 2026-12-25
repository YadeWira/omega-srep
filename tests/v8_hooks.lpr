program v8_hooks;
{ -m7 with the hooks: v8_hooks INPUT THREADS.  The progress never goes back,
  and a cancel during any pass ends the call with the cancelled error. }
{$mode objfpc}{$H+}
uses
  {$ifdef unix}cthreads,{$endif} SysUtils, Classes, osrep_format, osrep_encoder;
var
  LastPass, Pass4, StopPass: LongWord;
  LastDone, StopAt: QWord;
  Calls: array[1..4] of LongInt;

procedure OnStep(User: Pointer; Pass, Passes: LongWord; Done, Total: QWord);
begin
  if (Passes <> 4) or (Pass < LastPass) or (Done > Total) or
     ((Pass = LastPass) and (Done < LastDone)) then
  begin
    WriteLn('progress: pass ', Pass, '/', Passes, ' ', Done, ' of ', Total,
      ' after ', LastPass, ' ', LastDone);
    Halt(1);
  end;
  LastPass := Pass;
  LastDone := Done;
  Inc(Calls[Pass]);
end;

function OnCancel(User: Pointer): LongInt;
begin
  Result := Ord((LastPass = StopPass) and (LastDone >= StopAt));
end;

var
  Opt: TEncoderOptions;
  S: TFileStream;
  M: TMemoryStream;
  Size: QWord;
  P, K: Integer;
  Got: Integer;
begin
  Opt := DefaultEncoderOptions;
  Opt.Method := 7;
  Opt.MinMatch := 0;
  Opt.BlockSize := 1 shl 20;
  Opt.Align := 16;
  Opt.Seed := SeedFromNumber(1);
  Opt.Threads := StrToInt(ParamStr(2));
  S := TFileStream.Create(ParamStr(1), fmOpenRead);
  Size := QWord(S.Size);
  for P := 0 to 4 do
    for K := 0 to 2 do
    begin
      LastPass := 0;
      LastDone := 0;
      StopPass := P;
      StopAt := Size div 3 * QWord(K);
      if P = 0 then
        StopPass := 99;
      OsrepSetHooks(@OnStep, @OnCancel, nil);
      S.Position := 0;
      M := TMemoryStream.Create;
      Got := 0;
      try
        EncodeToStream(S, M, Opt);
      except
        on E: EOsrepError do
          Got := E.Code;
      end;
      M.Free;
      OsrepClearHooks;
      if (P = 0) <> (Got = 0) then
      begin
        WriteLn('pass ', P, ' stop ', K, ': code ', Got);
        Halt(1);
      end;
      if (P > 0) and (Got <> OsrepErrorCancelled) then
        Halt(2);
    end;
  Pass4 := Calls[4];
  if (Calls[3] < 4) or (Pass4 = 0) then
    Halt(3);
  S.Free;
  WriteLn('hooks ok, ', Calls[3], ' calls in the near pass');
end.
