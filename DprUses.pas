{******************************************************************************}
{*                                                                            *}
{* DFM Noise Filter - .dpr uses clause                                        *}
{*                                                                            *}
{* Copyright (c) 2026 Cesar Romero <cesarliws@gmail.com>                      *}
{* Licensed under the MIT License. See LICENSE for details.                   *}
{*                                                                            *}
{* When the project structure changes (a unit is added, removed or renamed,  *}
{* a form is renamed), the IDE regenerates the whole uses clause of the .dpr  *}
{* from its own list of project units. Conditional directives, comments and   *}
{* units it doesn't manage can be lost or moved.                              *}
{*                                                                            *}
{* MergeDprUses takes the uses clause as it was before (Original) and applies *}
{* to it only what really changed in the project:                             *}
{*  - a unit removed from the project: its entry is deleted;                  *}
{*  - a unit added (to the project, or by the IDE, as Vcl.Themes): its entry *}
{*    as the IDE wrote it goes after the last entry outside any conditional   *}
{*    directive;                                                              *}
{*  - a unit renamed (one removed and one added): replaced in place;          *}
{*  - a path or form comment changed: that entry is replaced in place.        *}
{* Everything else (directives, comments, units without "in", duplicates in   *}
{* IFDEF/ELSE branches) stays as it was. The rest of the file comes from the  *}
{* rewritten text.                                                            *}
{*                                                                            *}
{* Compiles with Delphi (2009+) and Free Pascal (mode delphi).                *}
{*                                                                            *}
{******************************************************************************}

unit DprUses;

{$IFDEF FPC}
  {$MODE DELPHI}
  {$H+}
{$ENDIF}

interface

uses
{$IFDEF FPC}
  SysUtils, Classes;
{$ELSE}
  System.SysUtils, System.Classes;
{$ENDIF}

type
  TUsesEntry = class(TObject)
  public
    Name: AnsiString;        // unit name, as written
    Path: AnsiString;        // text of the 'in' string, without quotes ('' when none)
    FormComment: AnsiString; // {Form1} after the path, braces included ('' when none)
    HasIn: Boolean;          // "Name in 'path'": a project unit managed by the IDE
    StartPos: Integer;       // first character of the name (1-based)
    EndPos: Integer;         // after the last character of the entry
    CommaPos: Integer;       // the comma after the entry (0 when the clause ends)
    Depth: Integer;          // conditional directives the entry is inside of
    function Raw(const Text: AnsiString): AnsiString;
  end;

  TUsesClause = class(TObject)
  private
    FEntries: TList;
    function GetCount: Integer;
    function GetEntry(Index: Integer): TUsesEntry;
  public
    StartPos: Integer; // the "uses" keyword
    EndPos: Integer;   // after the ";" that ends the clause
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    function Parse(const Text: AnsiString): Boolean;
    function IndexOfName(const Name: AnsiString; StartIndex: Integer = 0): Integer;
    function NameCount(const Name: AnsiString): Integer;
    property Count: Integer read GetCount;
    property Entries[Index: Integer]: TUsesEntry read GetEntry; default;
  end;

{ Original: the .dpr before the IDE rewrote it. Rewritten: the .dpr now.
  Members: unit names that are in the project now (nil: the "in" entries of
  Rewritten). Renames: "OldName=NewName" for units renamed (nil: none; a
  unit out and a unit in with the same form are also taken as a rename).
  Log receives one line per change. Changed is True when the
  result differs from Rewritten. When the changes can't be applied safely,
  the result is Rewritten and Log says why. }
function MergeDprUses(const Original, Rewritten: AnsiString; Members, Renames: TStrings;
  Log: TStrings; out Changed: Boolean): AnsiString;

implementation

function SameName(const A, B: AnsiString): Boolean;
begin
  Result := SameText(string(A), string(B));
end;

{ TUsesEntry }

function TUsesEntry.Raw(const Text: AnsiString): AnsiString;
begin
  Result := Copy(Text, StartPos, EndPos - StartPos);
end;

{ Scanner }

type
  TTokenKind = (tkNone, tkIdent, tkString, tkComment, tkDirective, tkSymbol, tkEnd);

  TScanner = record
    Text: AnsiString;
    Pos: Integer;
    TokenStart: Integer;
    Kind: TTokenKind;
    Value: AnsiString;
    procedure Init(const AText: AnsiString; APos: Integer);
    procedure Next;
  end;

procedure TScanner.Init(const AText: AnsiString; APos: Integer);
begin
  Text := AText;
  Pos := APos;
  Kind := tkNone;
end;

procedure TScanner.Next;
var
  N: Integer;
  C: AnsiChar;
begin
  N := Length(Text);
  while (Pos <= N) and (Text[Pos] <= ' ') do
    Inc(Pos);
  TokenStart := Pos;
  if Pos > N then
  begin
    Kind := tkEnd;
    Value := '';
    Exit;
  end;
  C := Text[Pos];
  if C = '{' then
  begin
    while (Pos <= N) and (Text[Pos] <> '}') do
      Inc(Pos);
    Inc(Pos);
    Value := Copy(Text, TokenStart, Pos - TokenStart);
    if (Length(Value) > 1) and (Value[2] = '$') then
      Kind := tkDirective
    else
      Kind := tkComment;
  end
  else if (C = '(') and (Pos < N) and (Text[Pos + 1] = '*') then
  begin
    Inc(Pos, 2);
    while (Pos < N) and not ((Text[Pos] = '*') and (Text[Pos + 1] = ')')) do
      Inc(Pos);
    Inc(Pos, 2);
    Value := Copy(Text, TokenStart, Pos - TokenStart);
    if (Length(Value) > 2) and (Value[3] = '$') then
      Kind := tkDirective
    else
      Kind := tkComment;
  end
  else if (C = '/') and (Pos < N) and (Text[Pos + 1] = '/') then
  begin
    while (Pos <= N) and not (Text[Pos] in [#10, #13]) do
      Inc(Pos);
    Value := Copy(Text, TokenStart, Pos - TokenStart);
    Kind := tkComment;
  end
  else if C = '''' then
  begin
    Inc(Pos);
    while Pos <= N do
    begin
      if Text[Pos] = '''' then
      begin
        if (Pos < N) and (Text[Pos + 1] = '''') then
          Inc(Pos, 2)
        else
        begin
          Inc(Pos);
          Break;
        end;
      end
      else
        Inc(Pos);
    end;
    Value := Copy(Text, TokenStart, Pos - TokenStart);
    Kind := tkString;
  end
  else if C in ['A'..'Z', 'a'..'z', '_', '&'] then
  begin
    Inc(Pos);
    while (Pos <= N) and (Text[Pos] in ['A'..'Z', 'a'..'z', '0'..'9', '_', '.']) do
      Inc(Pos);
    Value := Copy(Text, TokenStart, Pos - TokenStart);
    Kind := tkIdent;
  end
  else
  begin
    Inc(Pos);
    Value := C;
    Kind := tkSymbol;
  end;
end;

{ Directive name in upper case: IFDEF, ENDIF, ... }
function DirectiveName(const Value: AnsiString): AnsiString;
var
  I, J: Integer;
begin
  if Copy(Value, 1, 2) = '(*' then
    I := 4
  else
    I := 3;
  J := I;
  while (J <= Length(Value)) and (Value[J] in ['A'..'Z', 'a'..'z']) do
    Inc(J);
  Result := AnsiString(UpperCase(string(Copy(Value, I, J - I))));
end;

function DirectiveDepthChange(const Value: AnsiString): Integer;
var
  D: AnsiString;
begin
  D := DirectiveName(Value);
  if (D = 'IF') or (D = 'IFDEF') or (D = 'IFNDEF') or (D = 'IFOPT') then
    Result := 1
  else if (D = 'ENDIF') or (D = 'IFEND') then
    Result := -1
  else
    Result := 0;
end;

function Unquote(const S: AnsiString): AnsiString;
begin
  Result := Copy(S, 2, Length(S) - 2);
  Result := AnsiString(StringReplace(string(Result), '''''', '''', [rfReplaceAll]));
end;

{ TUsesClause }

constructor TUsesClause.Create;
begin
  inherited Create;
  FEntries := TList.Create;
end;

destructor TUsesClause.Destroy;
begin
  Clear;
  FEntries.Free;
  inherited Destroy;
end;

procedure TUsesClause.Clear;
var
  I: Integer;
begin
  for I := 0 to FEntries.Count - 1 do
    TObject(FEntries[I]).Free;
  FEntries.Clear;
  StartPos := 0;
  EndPos := 0;
end;

function TUsesClause.GetCount: Integer;
begin
  Result := FEntries.Count;
end;

function TUsesClause.GetEntry(Index: Integer): TUsesEntry;
begin
  Result := TUsesEntry(FEntries[Index]);
end;

function TUsesClause.IndexOfName(const Name: AnsiString; StartIndex: Integer): Integer;
var
  I: Integer;
begin
  for I := StartIndex to Count - 1 do
    if SameName(Entries[I].Name, Name) then
      Exit(I);
  Result := -1;
end;

function TUsesClause.NameCount(const Name: AnsiString): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Count - 1 do
    if SameName(Entries[I].Name, Name) then
      Inc(Result);
end;

{ The first "uses" of the file (program/library) up to its ";". }
function TUsesClause.Parse(const Text: AnsiString): Boolean;
type
  TState = (sName, sAfterName, sPath, sAfterPath);
var
  S: TScanner;
  State: TState;
  Depth: Integer;
  Entry: TUsesEntry;
begin
  Clear;
  Result := False;
  S.Init(Text, 1);
  repeat
    S.Next;
  until (S.Kind = tkEnd) or ((S.Kind = tkIdent) and SameName(S.Value, 'uses'));
  if S.Kind = tkEnd then
    Exit;
  StartPos := S.TokenStart;
  State := sName;
  Depth := 0;
  Entry := nil;
  repeat
    S.Next;
    case S.Kind of
      tkEnd:
        begin
          Clear;
          Exit;
        end;
      tkDirective:
        Inc(Depth, DirectiveDepthChange(S.Value));
      tkComment:
        // {Form1} right after the path belongs to the entry
        if (State = sAfterPath) and (Entry <> nil) and (Entry.FormComment = '') and
           (S.Value[1] = '{') then
        begin
          Entry.FormComment := S.Value;
          Entry.EndPos := S.Pos;
        end;
      tkIdent:
        if State = sName then
        begin
          Entry := TUsesEntry.Create;
          Entry.Name := S.Value;
          Entry.StartPos := S.TokenStart;
          Entry.EndPos := S.Pos;
          Entry.Depth := Depth;
          FEntries.Add(Entry);
          State := sAfterName;
        end
        else if (State = sAfterName) and SameName(S.Value, 'in') then
          State := sPath;
      tkString:
        if (State = sPath) and (Entry <> nil) then
        begin
          Entry.Path := Unquote(S.Value);
          Entry.HasIn := True;
          Entry.EndPos := S.Pos;
          State := sAfterPath;
        end;
      tkSymbol:
        if S.Value = ',' then
        begin
          if Entry <> nil then
            Entry.CommaPos := S.TokenStart;
          Entry := nil;
          State := sName;
        end
        else if S.Value = ';' then
        begin
          EndPos := S.Pos;
          Result := True;
          Exit;
        end;
    end;
  until False;
end;

{ Merge }

type
  TEdit = record
    StartPos, EndPos: Integer; // replaced range [StartPos, EndPos)
    Text: AnsiString;
  end;

function DetectEol(const Text: AnsiString): AnsiString;
begin
  if Pos(#13#10, string(Text)) > 0 then
    Result := #13#10
  else
    Result := #10;
end;

function LineStart(const Text: AnsiString; P: Integer): Integer;
begin
  Result := P;
  while (Result > 1) and not (Text[Result - 1] in [#10, #13]) do
    Dec(Result);
end;

function OnlySpaces(const Text: AnsiString; FromPos, ToPos: Integer): Boolean;
var
  I: Integer;
begin
  for I := FromPos to ToPos - 1 do
    if not (Text[I] in [' ', #9]) then
      Exit(False);
  Result := True;
end;

function MergeDprUses(const Original, Rewritten: AnsiString; Members, Renames: TStrings;
  Log: TStrings; out Changed: Boolean): AnsiString;
var
  Orig, Rew: TUsesClause;
  Edits: array of TEdit;
  MemberList: TStringList;
  Removed, Added: TList;
  I, J, K, Anchor: Integer;
  E, R: TUsesEntry;
  Clause, Eol, Indent: AnsiString;
  Failed: Boolean;

  procedure Note(const S: string);
  begin
    if Log <> nil then
      Log.Add(S);
  end;

  procedure AddEdit(AStart, AEnd: Integer; const AText: AnsiString);
  var
    N: Integer;
  begin
    N := Length(Edits);
    SetLength(Edits, N + 1);
    Edits[N].StartPos := AStart;
    Edits[N].EndPos := AEnd;
    Edits[N].Text := AText;
  end;

  function IsMember(const Name: AnsiString): Boolean;
  begin
    Result := MemberList.IndexOf(string(Name)) >= 0;
  end;

  { Range that deletes the entry and one comma next to it. }
  function DeleteRange(Entry: TUsesEntry; out AStart, AEnd: Integer): Boolean;
  var
    P, LS: Integer;
  begin
    Result := False;
    if Entry.CommaPos > 0 then
    begin
      // "Entry," : the entry and its comma; the whole line when it's alone on it
      if Pos('{$', string(Copy(Original, Entry.EndPos, Entry.CommaPos - Entry.EndPos))) > 0 then
        Exit;
      AStart := Entry.StartPos;
      AEnd := Entry.CommaPos + 1;
      LS := LineStart(Original, AStart);
      P := AEnd;
      while (P <= Length(Original)) and (Original[P] in [' ', #9]) do
        Inc(P);
      if OnlySpaces(Original, LS, AStart) and
         ((P > Length(Original)) or (Original[P] in [#10, #13])) then
      begin
        AStart := LS;
        if (P <= Length(Original)) and (Original[P] = #13) then
          Inc(P);
        if (P <= Length(Original)) and (Original[P] = #10) then
          Inc(P);
      end;
      AEnd := P;
      Result := True;
    end
    else
    begin
      // last entry: the comma before it goes too, if nothing but spaces and
      // comments are between them
      P := Entry.StartPos - 1;
      while P >= 1 do
      begin
        if Original[P] <= ' ' then
          Dec(P)
        else if Original[P] = ',' then
          Break
        else
          Exit;
      end;
      if P < 1 then
        Exit;
      AStart := P;
      AEnd := Entry.EndPos;
      Result := True;
    end;
  end;

  procedure Apply;
  var
    A, B: Integer;
    T: TEdit;
    S: AnsiString;
  begin
    // from the end of the text to the start, so positions stay valid
    for A := 0 to High(Edits) - 1 do
      for B := A + 1 to High(Edits) do
        if Edits[B].StartPos > Edits[A].StartPos then
        begin
          T := Edits[A];
          Edits[A] := Edits[B];
          Edits[B] := T;
        end;
    for A := 0 to High(Edits) - 1 do
      if Edits[A + 1].EndPos > Edits[A].StartPos then
      begin
        Failed := True;
        Note('overlapping changes');
        Exit;
      end;
    S := Original;
    for A := 0 to High(Edits) do
      S := Copy(S, 1, Edits[A].StartPos - 1) + Edits[A].Text + Copy(S, Edits[A].EndPos, MaxInt);
    Clause := S;
  end;

begin
  Result := Rewritten;
  Changed := False;
  Failed := False;
  Orig := TUsesClause.Create;
  Rew := TUsesClause.Create;
  MemberList := TStringList.Create;
  Removed := TList.Create;
  Added := TList.Create;
  try
    if not Orig.Parse(Original) or not Rew.Parse(Rewritten) then
      Exit;
    MemberList.CaseSensitive := False;
    if Members <> nil then
      MemberList.AddStrings(Members)
    else
      for I := 0 to Rew.Count - 1 do
        if Rew[I].HasIn then
          MemberList.Add(string(Rew[I].Name));
    MemberList.Sorted := True;

    // removed: a project unit no longer in the project, nor in the new clause
    for I := 0 to Orig.Count - 1 do
    begin
      E := Orig[I];
      if E.HasIn and (Rew.IndexOfName(E.Name) < 0) and not IsMember(E.Name) then
        Removed.Add(E);
    end;
    // added: a unit that wasn't anywhere in the clause (project units, and
    // units the IDE adds itself, as Vcl.Themes for the styles)
    for I := 0 to Rew.Count - 1 do
    begin
      R := Rew[I];
      if (Orig.IndexOfName(R.Name) < 0) and (Rew.IndexOfName(R.Name) = I) then
        Added.Add(R);
    end;

    // renamed (Save As): replaced in place
    for I := Removed.Count - 1 downto 0 do
    begin
      E := TUsesEntry(Removed[I]);
      R := nil;
      if Renames <> nil then
        for J := 0 to Added.Count - 1 do
          if SameName(AnsiString(Renames.Values[string(E.Name)]), TUsesEntry(Added[J]).Name) then
          begin
            R := TUsesEntry(Added[J]);
            Break;
          end;
      if (R = nil) and (Removed.Count = 1) and (Added.Count = 1) and TUsesEntry(Added[0]).HasIn and
         (E.FormComment <> '') and (E.FormComment = TUsesEntry(Added[0]).FormComment) then
        R := TUsesEntry(Added[0]);
      if R <> nil then
      begin
        AddEdit(E.StartPos, E.EndPos, R.Raw(Rewritten));
        Note(Format('renamed: %s -> %s', [E.Name, R.Name]));
        Removed.Delete(I);
        Added.Remove(R);
      end;
    end;

    for I := 0 to Removed.Count - 1 do
    begin
      E := TUsesEntry(Removed[I]);
      if not DeleteRange(E, J, K) then
      begin
        Note(Format('removed %s, but its entry can''t be deleted safely', [E.Name]));
        Exit;
      end;
      AddEdit(J, K, '');
      Note(Format('removed: %s', [E.Name]));
    end;

    // path or form comment changed (only for units listed once)
    for I := 0 to Orig.Count - 1 do
    begin
      E := Orig[I];
      if not E.HasIn or (Orig.NameCount(E.Name) > 1) then
        Continue;
      J := Rew.IndexOfName(E.Name);
      if (J < 0) or not Rew[J].HasIn or (Rew.NameCount(E.Name) > 1) then
        Continue;
      R := Rew[J];
      if not SameText(string(E.Path), string(R.Path)) or (E.FormComment <> R.FormComment) then
      begin
        AddEdit(E.StartPos, E.EndPos, R.Raw(Rewritten));
        Note(Format('changed: %s', [R.Raw(Rewritten)]));
      end;
    end;

    // added: after the last entry outside any conditional directive
    if Added.Count > 0 then
    begin
      Anchor := -1;
      for I := Orig.Count - 1 downto 0 do
        if Orig[I].Depth = 0 then
        begin
          Anchor := I;
          Break;
        end;
      if Anchor < 0 then
      begin
        Note('units added, but there''s no entry outside a conditional directive to put them after');
        Exit;
      end;
      E := Orig[Anchor];
      Eol := DetectEol(Original);
      J := LineStart(Original, E.StartPos);
      Indent := Copy(Original, J, E.StartPos - J);
      if not OnlySpaces(Original, J, E.StartPos) then
        Indent := '  ';
      Clause := '';
      for I := 0 to Added.Count - 1 do
      begin
        R := TUsesEntry(Added[I]);
        Clause := Clause + ',' + Eol + Indent + R.Raw(Rewritten);
        Note(Format('added: %s', [R.Raw(Rewritten)]));
      end;
      AddEdit(E.EndPos, E.EndPos, Clause);
    end;

    Clause := Copy(Original, Orig.StartPos, Orig.EndPos - Orig.StartPos);
    if Length(Edits) > 0 then
    begin
      Apply;
      if Failed then
        Exit;
      Clause := Copy(Clause, Orig.StartPos, Length(Clause) - (Length(Original) - Orig.EndPos) - Orig.StartPos);
    end;
    Result := Copy(Rewritten, 1, Rew.StartPos - 1) + Clause + Copy(Rewritten, Rew.EndPos, MaxInt);
    Changed := Result <> Rewritten;
  finally
    Added.Free;
    Removed.Free;
    MemberList.Free;
    Rew.Free;
    Orig.Free;
  end;
end;

end.
