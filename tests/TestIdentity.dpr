program TestIdentity;

{ Round-trip test: parse each DFM given on the command line (or every *.dfm in
  a folder) and write it back; the output must be byte-identical. }

{$IFDEF FPC}
  {$MODE DELPHI}
  {$H+}
{$ENDIF}
{$APPTYPE CONSOLE}

uses
  SysUtils, Classes, DfmText;

var
  Passed, Failed, Skipped, Objects, Props: Integer;

procedure CountNode(Node: TDfmNode);
var
  I: Integer;
begin
  Inc(Objects);
  Inc(Props, Node.PropCount);
  for I := 0 to Node.ChildCount - 1 do
    CountNode(Node.Children[I]);
end;

function FirstDiff(const A, B: AnsiString): Integer;
var
  I: Integer;
begin
  for I := 1 to Length(A) do
    if (I > Length(B)) or (A[I] <> B[I]) then
    begin
      Result := I;
      Exit;
    end;
  if Length(B) > Length(A) then
    Result := Length(A) + 1
  else
    Result := 0;
end;

procedure TestFile(const FileName: string);
var
  Doc: TDfmDocument;
  Original, Written: AnsiString;
  D: Integer;
begin
  Original := ReadFileBytes(FileName);
  if not IsTextDfm(Original) then
  begin
    Inc(Skipped);
    WriteLn('SKIP (binary) ', ExtractFileName(FileName));
    Exit;
  end;
  Doc := TDfmDocument.Create;
  try
    try
      Doc.LoadFromText(Original);
      Written := Doc.SaveToText;
      D := FirstDiff(Original, Written);
      if D = 0 then
      begin
        Inc(Passed);
        CountNode(Doc.Root);
      end
      else
      begin
        Inc(Failed);
        WriteLn('FAIL ', ExtractFileName(FileName), ' first difference at byte ', D);
        WriteLn('  original: ', Copy(Original, D - 40, 80));
        WriteLn('  written : ', Copy(Written, D - 40, 80));
      end;
    except
      on E: Exception do
      begin
        Inc(Failed);
        WriteLn('FAIL ', ExtractFileName(FileName), ': ', E.Message);
      end;
    end;
  finally
    Doc.Free;
  end;
end;

procedure TestDir(const Dir: string);
var
  SR: TSearchRec;
begin
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then
        Continue;
      if (SR.Attr and faDirectory) <> 0 then
        TestDir(IncludeTrailingPathDelimiter(Dir) + SR.Name)
      else if SameText(ExtractFileExt(SR.Name), '.dfm') then
        TestFile(IncludeTrailingPathDelimiter(Dir) + SR.Name);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

var
  I: Integer;
begin
  for I := 1 to ParamCount do
    if DirectoryExists(ParamStr(I)) then
      TestDir(ParamStr(I))
    else
      TestFile(ParamStr(I));
  WriteLn(Format('passed: %d  failed: %d  skipped: %d  objects: %d  properties: %d',
    [Passed, Failed, Skipped, Objects, Props]));
  if Failed > 0 then
    ExitCode := 1;
end.
