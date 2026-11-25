{******************************************************************************}
{*                                                                            *}
{* DFM Noise Filter - DFM text model                                          *}
{*                                                                            *}
{* Copyright (c) 2026 Cesar Romero <cesarliws@gmail.com>                      *}
{* Licensed under the MIT License. See LICENSE for details.                   *}
{*                                                                            *}
{* Parses a text DFM into a tree of objects and raw property blocks and       *}
{* writes it back byte-for-byte. Property values are never interpreted: the   *}
{* parser only finds where each property starts and ends, so any value the    *}
{* VCL can write (strings, sets, lists, collections, binary data) is kept as  *}
{* raw text.                                                                  *}
{*                                                                            *}
{* Compiles with Delphi (2009+) and Free Pascal (mode delphi).                *}
{*                                                                            *}
{******************************************************************************}

unit DfmText;

{$IFDEF FPC}
  {$MODE DELPHI}
  {$H+}
{$ENDIF}

interface

uses
{$IFDEF FPC}
  SysUtils, Classes, Contnrs;
{$ELSE}
  System.SysUtils, System.Classes, System.Contnrs;
{$ENDIF}

type
  EDfmParseError = class(Exception);

  TDfmNodeKind = (nkObject, nkInherited, nkInline);

  TDfmProperty = class(TObject)
  public
    Name: AnsiString;      // e.g. 'OptionsImage.ImageIndex'
    Raw: AnsiString;       // all lines of the property, joined with the file's EOL, no trailing EOL
    function ValueText: AnsiString; // Raw without the leading 'Name =' (for comparisons)
  end;

  TDfmNode = class(TObject)
  private
    FProps: TObjectList;
    FChildren: TObjectList;
    FParent: TDfmNode;
    function GetProp(Index: Integer): TDfmProperty;
    function GetPropCount: Integer;
    function GetChild(Index: Integer): TDfmNode;
    function GetChildCount: Integer;
  public
    Kind: TDfmNodeKind;
    Name: AnsiString;
    ClassName_: AnsiString;
    OrderIndex: AnsiString;  // the '[n]' part, without brackets; '' if none
    HeaderRaw: AnsiString;   // the complete header line as in the file
    EndRaw: AnsiString;      // the complete 'end' line as in the file
    Link: TDfmNode;          // free for algorithms (DfmMerge: matching node)
    Used: Boolean;           // free for algorithms

    constructor Create(AParent: TDfmNode);
    destructor Destroy; override;

    function AddProp(const AName, ARaw: AnsiString): TDfmProperty;
    procedure AddChild(Node: TDfmNode);
    procedure InsertChild(Index: Integer; Node: TDfmNode);
    function IndexOfChild(const AName: AnsiString): Integer;
    function IndexOfChildNode(Node: TDfmNode): Integer;
    procedure SetChildOrder(List: TList); // List: the same children, in the new order
    procedure KeepProps(List: TList);     // keeps only these properties (frees the others)
    function IndexOfProp(const AName: AnsiString): Integer;
    function FindProp(const AName: AnsiString): TDfmProperty;
    function FindChild(const AName: AnsiString): TDfmNode;
    function Path: AnsiString; // 'frContratos.pnForm.Grid'

    property Parent: TDfmNode read FParent;
    property PropCount: Integer read GetPropCount;
    property Props[Index: Integer]: TDfmProperty read GetProp;
    property ChildCount: Integer read GetChildCount;
    property Children[Index: Integer]: TDfmNode read GetChild;
  end;

  TDfmDocument = class(TObject)
  private
    FRoot: TDfmNode;
    FEol: AnsiString;
    FTrailingEol: Boolean;
    FTrailer: AnsiString;
    procedure WriteNode(Node: TDfmNode; var Buf: AnsiString; var Len: Integer);
  public
    destructor Destroy; override;
    procedure LoadFromText(const Text: AnsiString);
    function SaveToText: AnsiString;
    procedure LoadFromFile(const FileName: string);
    procedure SaveToFile(const FileName: string);
    function FindByPath(const APath: AnsiString): TDfmNode;
    procedure SetRoot(Node: TDfmNode); // takes ownership

    property Root: TDfmNode read FRoot;
    property Eol: AnsiString read FEol write FEol;
    property TrailingEol: Boolean read FTrailingEol write FTrailingEol;
  end;

function IsTextDfm(const Text: AnsiString): Boolean;
function ReadFileBytes(const FileName: string): AnsiString;
procedure WriteFileBytes(const FileName: string; const Data: AnsiString);

function DfmSameText(const A, B: AnsiString): Boolean;
function DfmTrim(const S: AnsiString): AnsiString;

implementation

{ Helpers (own implementations: AnsiString overloads differ between Delphi and FPC) }

function LowerA(C: AnsiChar): AnsiChar; inline;
begin
  if (C >= 'A') and (C <= 'Z') then
    Result := AnsiChar(Ord(C) + 32)
  else
    Result := C;
end;

function DfmSameText(const A, B: AnsiString): Boolean;
var
  I: Integer;
begin
  Result := Length(A) = Length(B);
  if Result then
    for I := 1 to Length(A) do
      if LowerA(A[I]) <> LowerA(B[I]) then
      begin
        Result := False;
        Exit;
      end;
end;

function DfmTrim(const S: AnsiString): AnsiString;
var
  L, R: Integer;
begin
  L := 1;
  R := Length(S);
  while (L <= R) and (S[L] <= ' ') do Inc(L);
  while (R >= L) and (S[R] <= ' ') do Dec(R);
  Result := Copy(S, L, R - L + 1);
end;

function StartsWithWord(const S, Word: AnsiString): Boolean;
var
  I: Integer;
begin
  Result := False;
  if Length(S) <= Length(Word) then
    Exit;
  for I := 1 to Length(Word) do
    if LowerA(S[I]) <> LowerA(Word[I]) then
      Exit;
  Result := S[Length(Word) + 1] = ' ';
end;

function IsTextDfm(const Text: AnsiString): Boolean;
var
  S: AnsiString;
begin
  // binary DFM resources start with $FF $0A (resource header) or 'TPF0'
  if (Length(Text) >= 4) and ((Text[1] = #$FF) or (Copy(Text, 1, 4) = 'TPF0')) then
  begin
    Result := False;
    Exit;
  end;
  S := DfmTrim(Copy(Text, 1, 64));
  Result := StartsWithWord(S, 'object') or StartsWithWord(S, 'inherited') or StartsWithWord(S, 'inline');
end;

function ReadFileBytes(const FileName: string): AnsiString;
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Result[1], Stream.Size);
  finally
    Stream.Free;
  end;
end;

procedure WriteFileBytes(const FileName: string; const Data: AnsiString);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(FileName, fmCreate);
  try
    if Data <> '' then
      Stream.WriteBuffer(Data[1], Length(Data));
  finally
    Stream.Free;
  end;
end;

{ TDfmProperty }

function TDfmProperty.ValueText: AnsiString;
var
  I: Integer;
begin
  I := 1;
  while (I <= Length(Raw)) and (Raw[I] <> '=') do
    Inc(I);
  Result := DfmTrim(Copy(Raw, I + 1, MaxInt));
end;

{ TDfmNode }

constructor TDfmNode.Create(AParent: TDfmNode);
begin
  inherited Create;
  FParent := AParent;
  FProps := TObjectList.Create(True);
  FChildren := TObjectList.Create(True);
end;

destructor TDfmNode.Destroy;
begin
  FChildren.Free;
  FProps.Free;
  inherited Destroy;
end;

function TDfmNode.AddProp(const AName, ARaw: AnsiString): TDfmProperty;
begin
  Result := TDfmProperty.Create;
  Result.Name := AName;
  Result.Raw := ARaw;
  FProps.Add(Result);
end;

procedure TDfmNode.AddChild(Node: TDfmNode);
begin
  Node.FParent := Self;
  FChildren.Add(Node);
end;

procedure TDfmNode.InsertChild(Index: Integer; Node: TDfmNode);
begin
  Node.FParent := Self;
  if (Index < 0) or (Index > FChildren.Count) then
    FChildren.Add(Node)
  else
    FChildren.Insert(Index, Node);
end;

function TDfmNode.IndexOfChild(const AName: AnsiString): Integer;
begin
  if AName <> '' then
    for Result := 0 to FChildren.Count - 1 do
      if DfmSameText(Children[Result].Name, AName) then
        Exit;
  Result := -1;
end;

function TDfmNode.IndexOfChildNode(Node: TDfmNode): Integer;
begin
  Result := FChildren.IndexOf(Node);
end;

procedure TDfmNode.SetChildOrder(List: TList);
var
  I: Integer;
begin
  FChildren.OwnsObjects := False;
  try
    FChildren.Clear;
    for I := 0 to List.Count - 1 do
      FChildren.Add(TDfmNode(List[I]));
  finally
    FChildren.OwnsObjects := True;
  end;
end;

procedure TDfmNode.KeepProps(List: TList);
var
  I: Integer;
begin
  for I := FProps.Count - 1 downto 0 do
    if List.IndexOf(FProps[I]) < 0 then
      FProps.Delete(I); // owned: freed
end;

function TDfmNode.GetProp(Index: Integer): TDfmProperty;
begin
  Result := TDfmProperty(FProps[Index]);
end;

function TDfmNode.GetPropCount: Integer;
begin
  Result := FProps.Count;
end;

function TDfmNode.GetChild(Index: Integer): TDfmNode;
begin
  Result := TDfmNode(FChildren[Index]);
end;

function TDfmNode.GetChildCount: Integer;
begin
  Result := FChildren.Count;
end;

function TDfmNode.IndexOfProp(const AName: AnsiString): Integer;
begin
  for Result := 0 to FProps.Count - 1 do
    if DfmSameText(Props[Result].Name, AName) then
      Exit;
  Result := -1;
end;

function TDfmNode.FindProp(const AName: AnsiString): TDfmProperty;
var
  Idx: Integer;
begin
  Idx := IndexOfProp(AName);
  if Idx >= 0 then
    Result := Props[Idx]
  else
    Result := nil;
end;

function TDfmNode.FindChild(const AName: AnsiString): TDfmNode;
var
  I: Integer;
begin
  for I := 0 to FChildren.Count - 1 do
  begin
    Result := Children[I];
    if DfmSameText(Result.Name, AName) then
      Exit;
  end;
  Result := nil;
end;

function TDfmNode.Path: AnsiString;
begin
  if FParent <> nil then
    Result := FParent.Path + '.' + Name
  else
    Result := Name;
end;

{ Parser }

type
  TLineReader = class(TObject)
  private
    FText: AnsiString;
    FPos: Integer;
    FLineNo: Integer;
  public
    Eol: AnsiString;
    TrailingEol: Boolean;
    constructor Create(const AText: AnsiString);
    function Eof: Boolean;
    function ReadLine: AnsiString;
    property LineNo: Integer read FLineNo;
  end;

constructor TLineReader.Create(const AText: AnsiString);
var
  I: Integer;
begin
  inherited Create;
  FText := AText;
  FPos := 1;
  Eol := #13#10;
  for I := 1 to Length(FText) do
    if FText[I] = #10 then
    begin
      if (I > 1) and (FText[I - 1] = #13) then
        Eol := #13#10
      else
        Eol := #10;
      Break;
    end;
  TrailingEol := (Length(FText) > 0) and (FText[Length(FText)] = #10);
end;

function TLineReader.Eof: Boolean;
begin
  Result := FPos > Length(FText);
end;

function TLineReader.ReadLine: AnsiString;
var
  Start: Integer;
begin
  Start := FPos;
  while (FPos <= Length(FText)) and (FText[FPos] <> #10) do
    Inc(FPos);
  Result := Copy(FText, Start, FPos - Start);
  if (Result <> '') and (Result[Length(Result)] = #13) then
    SetLength(Result, Length(Result) - 1);
  if FPos <= Length(FText) then
    Inc(FPos); // skip #10
  Inc(FLineNo);
end;

type
  // Tracks whether a property value is complete after scanning some text.
  TValueScanner = record
    Depth: Integer;
    InString: Boolean;
    HasValue: Boolean;
    EndsWithPlus: Boolean;
    procedure Init;
    procedure Scan(const S: AnsiString; StartIdx: Integer);
    function Complete: Boolean;
  end;

procedure TValueScanner.Init;
begin
  Depth := 0;
  InString := False;
  HasValue := False;
  EndsWithPlus := False;
end;

procedure TValueScanner.Scan(const S: AnsiString; StartIdx: Integer);
var
  I: Integer;
  C: AnsiChar;
begin
  EndsWithPlus := False;
  for I := StartIdx to Length(S) do
  begin
    C := S[I];
    if InString then
    begin
      if C = '''' then
        InString := False; // a doubled '' re-enters on the next char
      Continue;
    end;
    case C of
      '''':
        begin
          InString := True;
          HasValue := True;
          EndsWithPlus := False;
        end;
      '(', '[', '<', '{':
        begin
          Inc(Depth);
          HasValue := True;
          EndsWithPlus := False;
        end;
      ')', ']', '>', '}':
        begin
          Dec(Depth);
          EndsWithPlus := False;
        end;
      '+':
        EndsWithPlus := True;
      ' ', #9:
        ;
    else
      HasValue := True;
      EndsWithPlus := False;
    end;
  end;
  // a string can never span lines in a DFM: an unterminated quote is an error,
  // but we leave that to the caller via Complete = False until EOF.
end;

function TValueScanner.Complete: Boolean;
begin
  Result := HasValue and (Depth <= 0) and not InString and not EndsWithPlus;
end;

procedure ParseHeader(Node: TDfmNode; const Line: AnsiString; LineNo: Integer);
var
  S, Rest: AnsiString;
  P, Q: Integer;
begin
  S := DfmTrim(Line);
  if StartsWithWord(S, 'object') then
  begin
    Node.Kind := nkObject;
    Rest := DfmTrim(Copy(S, 7, MaxInt));
  end
  else if StartsWithWord(S, 'inherited') then
  begin
    Node.Kind := nkInherited;
    Rest := DfmTrim(Copy(S, 10, MaxInt));
  end
  else
  begin
    Node.Kind := nkInline;
    Rest := DfmTrim(Copy(S, 7, MaxInt));
  end;

  // Rest = 'Name: TClass [n]'  or  'TClass' (unnamed object)
  P := 1;
  while (P <= Length(Rest)) and (Rest[P] <> ':') do
    Inc(P);
  if P <= Length(Rest) then
  begin
    Node.Name := DfmTrim(Copy(Rest, 1, P - 1));
    Rest := DfmTrim(Copy(Rest, P + 1, MaxInt));
  end
  else
    Node.Name := '';

  Q := 1;
  while (Q <= Length(Rest)) and (Rest[Q] <> '[') do
    Inc(Q);
  Node.ClassName_ := DfmTrim(Copy(Rest, 1, Q - 1));
  if Q <= Length(Rest) then
  begin
    P := Q + 1;
    while (P <= Length(Rest)) and (Rest[P] <> ']') do
      Inc(P);
    Node.OrderIndex := DfmTrim(Copy(Rest, Q + 1, P - Q - 1));
  end;
  if Node.ClassName_ = '' then
    raise EDfmParseError.CreateFmt('Line %d: invalid object header', [LineNo]);
end;

{ TDfmDocument }

destructor TDfmDocument.Destroy;
begin
  FRoot.Free;
  inherited Destroy;
end;

procedure TDfmDocument.LoadFromText(const Text: AnsiString);
var
  Reader: TLineReader;
  Line, Trimmed, PropName, PropRaw, Pending: AnsiString;
  Current, Node: TDfmNode;
  Scanner: TValueScanner;
  EqPos, StartLine: Integer;
begin
  FreeAndNil(FRoot);
  if not IsTextDfm(Text) then
    raise EDfmParseError.Create('Not a text DFM');

  Reader := TLineReader.Create(Text);
  try
    FEol := Reader.Eol;
    FTrailingEol := Reader.TrailingEol;
    FTrailer := '';
    Current := nil;
    Pending := '';

    while not Reader.Eof do
    begin
      Line := Reader.ReadLine;
      Trimmed := DfmTrim(Line);

      if Trimmed = '' then
      begin
        // Blank (or whitespace-only) lines are accepted by the VCL parser.
        // Keep them attached to whatever comes next so the output is identical.
        Pending := Pending + Line + FEol;
        Continue;
      end;
      if Pending <> '' then
      begin
        if (Current = nil) and (FRoot <> nil) then
          raise EDfmParseError.CreateFmt('Line %d: text after the root object', [Reader.LineNo]);
        Line := Pending + Line;
        Pending := '';
      end;

      if StartsWithWord(Trimmed, 'object') or StartsWithWord(Trimmed, 'inherited') or
         StartsWithWord(Trimmed, 'inline') then
      begin
        Node := TDfmNode.Create(Current);
        Node.HeaderRaw := Line;
        try
          ParseHeader(Node, Line, Reader.LineNo);
        except
          Node.Free;
          raise;
        end;
        if Current = nil then
        begin
          if FRoot <> nil then
          begin
            Node.Free;
            raise EDfmParseError.CreateFmt('Line %d: more than one root object', [Reader.LineNo]);
          end;
          FRoot := Node;
        end
        else
          Current.AddChild(Node);
        Current := Node;
        Continue;
      end;

      if DfmSameText(Trimmed, 'end') then
      begin
        if Current = nil then
          raise EDfmParseError.CreateFmt('Line %d: unexpected end', [Reader.LineNo]);
        Current.EndRaw := Line;
        Current := Current.Parent;
        Continue;
      end;

      // property
      if Current = nil then
        raise EDfmParseError.CreateFmt('Line %d: property outside object', [Reader.LineNo]);
      EqPos := 1;
      while (EqPos <= Length(Line)) and (Line[EqPos] <> '=') do
        Inc(EqPos);
      if EqPos > Length(Line) then
        raise EDfmParseError.CreateFmt('Line %d: expected "Name = Value"', [Reader.LineNo]);
      PropName := DfmTrim(Copy(Line, 1, EqPos - 1));
      PropRaw := Line;
      StartLine := Reader.LineNo;

      Scanner.Init;
      Scanner.Scan(Line, EqPos + 1);
      while not Scanner.Complete do
      begin
        if Reader.Eof then
          raise EDfmParseError.CreateFmt('Line %d: unterminated value of %s', [StartLine, PropName]);
        if Scanner.InString then
          raise EDfmParseError.CreateFmt('Line %d: unterminated string in %s', [Reader.LineNo, PropName]);
        Line := Reader.ReadLine;
        PropRaw := PropRaw + FEol + Line;
        Scanner.Scan(Line, 1);
      end;
      Current.AddProp(PropName, PropRaw);
    end;

    if Current <> nil then
      raise EDfmParseError.Create('Unexpected end of file: missing "end"');
    if Pending <> '' then
    begin
      // blank lines after the final 'end': the last FEol of Pending stands for
      // the file's trailing EOL (or not), so keep the rest verbatim
      FTrailer := Pending;
      if not FTrailingEol then
        // the last line had no EOL: remove the one we added
        SetLength(FTrailer, Length(FTrailer) - Length(FEol));
    end;
    if FRoot = nil then
      raise EDfmParseError.Create('No root object');
  finally
    Reader.Free;
  end;
end;

procedure AppendStr(var Buf: AnsiString; var Len: Integer; const S: AnsiString);
var
  L: Integer;
begin
  L := Length(S);
  if L = 0 then
    Exit;
  if Len + L > Length(Buf) then
    SetLength(Buf, (Len + L) * 2 + 1024);
  Move(S[1], Buf[Len + 1], L);
  Inc(Len, L);
end;

procedure TDfmDocument.WriteNode(Node: TDfmNode; var Buf: AnsiString; var Len: Integer);
var
  I: Integer;
begin
  AppendStr(Buf, Len, Node.HeaderRaw);
  AppendStr(Buf, Len, FEol);
  for I := 0 to Node.PropCount - 1 do
  begin
    AppendStr(Buf, Len, Node.Props[I].Raw);
    AppendStr(Buf, Len, FEol);
  end;
  for I := 0 to Node.ChildCount - 1 do
    WriteNode(Node.Children[I], Buf, Len);
  AppendStr(Buf, Len, Node.EndRaw);
  if Node <> FRoot then
    AppendStr(Buf, Len, FEol)
  else if FTrailer <> '' then
  begin
    AppendStr(Buf, Len, FEol);
    AppendStr(Buf, Len, FTrailer);
  end
  else if FTrailingEol then
    AppendStr(Buf, Len, FEol);
end;

function TDfmDocument.SaveToText: AnsiString;
var
  Len: Integer;
begin
  Result := '';
  Len := 0;
  if FRoot <> nil then
    WriteNode(FRoot, Result, Len);
  SetLength(Result, Len);
end;

procedure TDfmDocument.LoadFromFile(const FileName: string);
begin
  LoadFromText(ReadFileBytes(FileName));
end;

procedure TDfmDocument.SaveToFile(const FileName: string);
begin
  WriteFileBytes(FileName, SaveToText);
end;

procedure TDfmDocument.SetRoot(Node: TDfmNode);
begin
  if Node <> FRoot then
    FRoot.Free;
  FRoot := Node;
  FTrailer := '';
end;

function TDfmDocument.FindByPath(const APath: AnsiString): TDfmNode;
var
  Part: AnsiString;
  P, Start: Integer;
begin
  Result := nil;
  if FRoot = nil then
    Exit;
  Start := 1;
  P := 1;
  while (P <= Length(APath)) and (APath[P] <> '.') do
    Inc(P);
  Part := Copy(APath, Start, P - Start);
  if not DfmSameText(Part, FRoot.Name) then
    Exit;
  Result := FRoot;
  while (Result <> nil) and (P <= Length(APath)) do
  begin
    Start := P + 1;
    P := Start;
    while (P <= Length(APath)) and (APath[P] <> '.') do
      Inc(P);
    Part := Copy(APath, Start, P - Start);
    Result := Result.FindChild(Part);
  end;
end;

end.
