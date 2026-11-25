program TestMerge;

{ Runs every case folder (original.dfm, baseline.dfm, saved.dfm, expected.dfm)
  found under the given directories:
    Changes := ComputeDfmChanges(baseline, saved)
    Result  := MergeDfmText(original, saved, Changes)
  and compares Result with expected. }

{$IFDEF FPC}
  {$MODE DELPHI}
  {$H+}
{$ENDIF}
{$APPTYPE CONSOLE}

uses
  SysUtils, Classes, DfmText, DfmMerge;

var
  Passed, Failed: Integer;
  ShowLog: string; // -log <case dir>: print the grouped log of one case
  Total: TDfmMergeStats;
  Verbose: Boolean;

function FirstDiffLine(const A, B: AnsiString): string;
var
  LA, LB: TStringList;
  I: Integer;
begin
  LA := TStringList.Create;
  LB := TStringList.Create;
  try
    LA.Text := string(A);
    LB.Text := string(B);
    for I := 0 to LA.Count - 1 do
      if (I >= LB.Count) or (LA[I] <> LB[I]) then
      begin
        Result := Format('line %d'#10'    expected: %s'#10'    got     : %s', [I + 1, LA[I],
          Copy(LB.Text, 1, 0) + LB[I]]);
        Exit;
      end;
    Result := Format('expected %d lines, got %d', [LA.Count, LB.Count]);
  finally
    LB.Free;
    LA.Free;
  end;
end;

procedure RunCase(const Dir: string);
var
  Changes: TDfmChangeSet;
  Log: TStringList;
  Stats: TDfmMergeStats;
  Original, Baseline, Saved, Expected, Merged: AnsiString;
  D: string;
  I: Integer;
  Lines: TStringList;
begin
  D := IncludeTrailingPathDelimiter(Dir);
  Original := ReadFileBytes(D + 'original.dfm');
  Baseline := ReadFileBytes(D + 'baseline.dfm');
  Saved := ReadFileBytes(D + 'saved.dfm');
  Expected := ReadFileBytes(D + 'expected.dfm');
  Changes := TDfmChangeSet.Create;
  Log := TStringList.Create;
  try
    if FileExists(D + 'renames.txt') then
    begin
      Log.LoadFromFile(D + 'renames.txt');
      for I := 0 to Log.Count - 1 do
        if Log.Names[I] <> '' then
          Changes.MarkRenamed(Log.Names[I], Log.ValueFromIndex[I]);
      Log.Clear;
    end;
    ComputeDfmChanges(Baseline, Saved, Changes);
    Merged := MergeDfmText(Original, Saved, Changes, Log, Stats);
    Inc(Total.PropsRestored, Stats.PropsRestored);
    Inc(Total.PropsReinserted, Stats.PropsReinserted);
    Inc(Total.PropsDropped, Stats.PropsDropped);
    Inc(Total.PropsFromSaved, Stats.PropsFromSaved);
    Inc(Total.ObjectsRestored, Stats.ObjectsRestored);
    Inc(Total.ObjectsDropped, Stats.ObjectsDropped);
    if Merged = Expected then
      Inc(Passed)
    else
    begin
      Inc(Failed);
      WriteFileBytes(D + 'merged.dfm', Merged);
      WriteLn('FAIL ', Dir);
      WriteLn('  ', FirstDiffLine(Expected, Merged));
      if Verbose then
      begin
        Lines := TStringList.Create;
        try
          FormatDfmMergeLog(Log, Lines, True);
          WriteLn(Lines.Text);
        finally
          Lines.Free;
        end;
      end;
    end;
  finally
    Log.Free;
    Changes.Free;
  end;
end;

procedure RunDir(const Dir: string);
var
  SR: TSearchRec;
begin
  if FileExists(IncludeTrailingPathDelimiter(Dir) + 'expected.dfm') then
  begin
    RunCase(Dir);
    Exit;
  end;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faDirectory, SR) = 0 then
  try
    repeat
      if (SR.Name <> '.') and (SR.Name <> '..') and ((SR.Attr and faDirectory) <> 0) then
        RunDir(IncludeTrailingPathDelimiter(Dir) + SR.Name);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

var
  I: Integer;
begin
  FillChar(Total, SizeOf(Total), 0);
  for I := 1 to ParamCount do
    if ParamStr(I) = '-v' then
      Verbose := True
    else
      RunDir(ParamStr(I));
  WriteLn(Format('passed: %d  failed: %d', [Passed, Failed]));
  WriteLn(Format('discarded IDE changes: %d values restored, %d properties put back, %d properties dropped, ' +
    '%d objects put back, %d empty objects dropped; %d user changes kept',
    [Total.PropsRestored, Total.PropsReinserted, Total.PropsDropped, Total.ObjectsRestored,
     Total.ObjectsDropped, Total.PropsFromSaved]));
  if Failed > 0 then
    ExitCode := 1;
end.
