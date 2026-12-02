{******************************************************************************}
{*                                                                            *}
{* DFM Noise Filter - .dpr uses clause tests                                  *}
{*                                                                            *}
{* Copyright (c) 2026 Cesar Romero <cesarliws@gmail.com>                      *}
{* Licensed under the MIT License. See LICENSE for details.                   *}
{*                                                                            *}
{* Each folder under the given folder is a case:                              *}
{*   original.dpr  - before the IDE rewrote the uses clause                   *}
{*   rewritten.dpr - as the IDE left it                                       *}
{*   members.txt   - the units in the project after the change               *}
{*   renames.txt   - optional: OldName=NewName of units renamed               *}
{*   expected.dpr  - the result MergeDprUses must give                        *}
{*                                                                            *}
{* Usage: TestDpr <folder> [-v]                                               *}
{*                                                                            *}
{******************************************************************************}

program TestDpr;

{$IFDEF FPC}
  {$MODE DELPHI}
  {$H+}
{$ENDIF}
{$APPTYPE CONSOLE}

uses
{$IFDEF FPC}
  SysUtils, Classes,
{$ELSE}
  System.SysUtils, System.Classes,
{$ENDIF}
  DfmText, DprUses;

var
  Root, Dir: string;
  Verbose: Boolean;
  SR: TSearchRec;
  Members, Renames, Log, Cases: TStringList;
  Original, Rewritten, Expected, Merged: AnsiString;
  Changed: Boolean;
  I, J, Passed, Failed: Integer;

begin
  if ParamCount < 1 then
  begin
    WriteLn('Usage: TestDpr <folder> [-v]');
    Halt(2);
  end;
  Root := IncludeTrailingPathDelimiter(ParamStr(1));
  Verbose := (ParamCount > 1) and (ParamStr(2) = '-v');
  Passed := 0;
  Failed := 0;
  Cases := TStringList.Create;
  Members := TStringList.Create;
  Renames := TStringList.Create;
  Log := TStringList.Create;
  try
    if FindFirst(Root + '*', faDirectory, SR) = 0 then
    begin
      repeat
        if (SR.Name <> '.') and (SR.Name <> '..') and ((SR.Attr and faDirectory) <> 0) then
          Cases.Add(SR.Name);
      until FindNext(SR) <> 0;
      FindClose(SR);
    end;
    Cases.Sort;
    for I := 0 to Cases.Count - 1 do
    begin
      Dir := Root + Cases[I] + PathDelim;
      Original := ReadFileBytes(Dir + 'original.dpr');
      Rewritten := ReadFileBytes(Dir + 'rewritten.dpr');
      Expected := ReadFileBytes(Dir + 'expected.dpr');
      Members.LoadFromFile(Dir + 'members.txt');
      Renames.Clear;
      if FileExists(Dir + 'renames.txt') then
        Renames.LoadFromFile(Dir + 'renames.txt');
      Log.Clear;
      Merged := MergeDprUses(Original, Rewritten, Members, Renames, Log, Changed);
      if Merged = Expected then
      begin
        Inc(Passed);
        WriteLn('ok    ', Cases[I]);
      end
      else
      begin
        Inc(Failed);
        WriteLn('FAIL  ', Cases[I]);
        WriteFileBytes(Dir + 'actual.dpr', Merged);
      end;
      if Verbose or (Merged <> Expected) then
        for J := 0 to Log.Count - 1 do
          WriteLn('        ', Log[J]);
    end;
    WriteLn;
    WriteLn(Format('passed: %d  failed: %d', [Passed, Failed]));
  finally
    Log.Free;
    Renames.Free;
    Members.Free;
    Cases.Free;
  end;
  if Failed > 0 then
    Halt(1);
end.
