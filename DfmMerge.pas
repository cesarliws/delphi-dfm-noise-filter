{******************************************************************************}
{*                                                                            *}
{* DFM Noise Filter - DFM merge                                               *}
{*                                                                            *}
{* Copyright (c) 2026 Cesar Romero <cesarliws@gmail.com>                      *}
{* Licensed under the MIT License. See LICENSE for details.                   *}
{*                                                                            *}
{* Combines the DFM text the IDE is about to save ("Saved") with the DFM      *}
{* text that was on disk when the form was opened ("Original"), keeping only  *}
{* the changes the user made in the designer:                                 *}
{*                                                                            *}
{*  - the object structure (which components exist, names, classes, [order]  *}
{*    index, order) comes from Saved;                                         *}
{*  - the properties of each object come from Original (values and order),    *}
{*    except the ones the user changed, or all of them for a component        *}
{*    marked dirty;                                                           *}
{*  - inherited objects that only appear in Saved because of IDE noise are    *}
{*    dropped;                                                                *}
{*  - objects missing from Saved are restored unless the user deleted them.   *}
{*                                                                            *}
{* Compiles with Delphi (2009+) and Free Pascal (mode delphi).                *}
{*                                                                            *}
{******************************************************************************}

unit DfmMerge;

{$IFDEF FPC}
  {$MODE DELPHI}
  {$H+}
{$ENDIF}

interface

uses
{$IFDEF FPC}
  SysUtils, Classes,
{$ELSE}
  System.SysUtils, System.Classes,
{$ENDIF}
  DfmText;

type
  /// <summary>What changed in the designer since the form was opened.
  /// Keys are object paths from the root: 'frContratos.pnForm.Grid'. Objects
  /// without a name use '#ClassName#n' (n-th unnamed object of that class in
  /// its parent). Renames are registered by name (MarkRenamed).</summary>
  TDfmChangeSet = class(TObject)
  private
    FDirtyComponents: TStringList;
    FDirtyProps: TStringList;
    FDeleted: TStringList;
    FRenamed: TStringList; // NewName=OriginalName
    FPassThrough: Boolean;
    FManaged: TStringList; // 'ParentClass|Prop' (not cleared by Clear)
  public
    constructor Create;
    destructor Destroy; override;
    procedure Clear;

    /// Properties of the children of ParentClass objects that the parent
    /// computes (e.g. positions inside a TdxLayoutControl): always kept as in
    /// Original, unless the child is new. PropNames is comma separated.
    procedure AddManagedProps(const ParentClass, PropNames: string);
    procedure ClearManagedProps;
    function IsManaged(const ParentClass, PropName: string): Boolean;

    /// every property of the component is taken from Saved
    procedure MarkComponent(const Key: string);
    /// only this property (and its sub-properties) is taken from Saved
    procedure MarkProperty(const Key, PropName: string);
    procedure MarkDeleted(const Key: string);
    procedure MarkRenamed(const OldName, NewName: string);

    function IsComponentDirty(const Key: string): Boolean;
    function IsPropertyDirty(const Key, PropName: string): Boolean;
    function IsDeleted(const Key: string): Boolean;
    /// path with every renamed segment replaced by its original name
    function OriginalKeyOf(const NewKey: string): string;
    function OriginalNameOf(const NewName: string): string;
    function IsEmpty: Boolean;
    /// short description for logs: 'Comp.Prop, Comp2 (all), ...'
    function Summary(MaxItems: Integer = 20): string;

    /// Saved is written unchanged (DFM edited as text, ancestor changed, ...)
    property PassThrough: Boolean read FPassThrough write FPassThrough;
  end;

  TDfmMergeStats = record
    PropsRestored: Integer;   // value differed, Original kept
    PropsReinserted: Integer; // missing in Saved, Original kept
    PropsDropped: Integer;    // only in Saved and not a user change
    PropsFromSaved: Integer;  // user changes taken from Saved
    ObjectsRestored: Integer; // missing in Saved, restored from Original
    ObjectsDropped: Integer;  // empty inherited objects only in Saved
    function Discarded: Integer;
  end;

/// <summary>Returns the merged DFM text. Log (optional) receives one line per
/// discarded IDE change. If either text is not a text DFM or cannot be parsed,
/// SavedText is returned unchanged and Log says why.</summary>
function MergeDfmText(const OriginalText, SavedText: AnsiString; Changes: TDfmChangeSet;
  Log: TStrings; out Stats: TDfmMergeStats): AnsiString; overload;
function MergeDfmText(const OriginalText, SavedText: AnsiString; Changes: TDfmChangeSet;
  Log: TStrings = nil): AnsiString; overload;

function DfmComponentKey(Node: TDfmNode): string;

/// <summary>Turns the tagged lines MergeDfmText writes to its Log into text.
/// Grouped: [order] indexes and properties computed by a layout are summarized
/// per container, other lines are listed up to MaxLines.</summary>
procedure FormatDfmMergeLog(Tagged, Output: TStrings; Grouped: Boolean; MaxLines: Integer = 40);

/// <summary>True if both DFM texts are the same, not counting the properties a
/// container computes for its children (Changes' managed properties, e.g.
/// positions inside a TdxLayoutControl).</summary>
function DfmEqualIgnoringManaged(const A, B: AnsiString; Changes: TDfmChangeSet): Boolean;

/// <summary>Short description of what differs between two DFM texts, not
/// counting what DfmEqualIgnoringManaged ignores (for logs).</summary>
function DfmDifferences(const A, B: AnsiString; Changes: TDfmChangeSet): string;

/// <summary>Fills Changes with the differences between two DFM texts produced
/// by the IDE for the same form: Baseline right after the form was opened and
/// Current when it is saved. Everything that differs was done in this session
/// (by the user, a component editor, or a change in an ancestor), and is what
/// MergeDfmText must take from the saved text. Renames must be registered in
/// Changes before calling this (MarkRenamed).</summary>
procedure ComputeDfmChanges(const BaselineText, CurrentText: AnsiString; Changes: TDfmChangeSet);

implementation

function NewSortedList: TStringList;
begin
  Result := TStringList.Create;
  Result.CaseSensitive := False;
  Result.Sorted := True;
  Result.Duplicates := dupIgnore;
end;

{ TDfmMergeStats }

function TDfmMergeStats.Discarded: Integer;
begin
  Result := PropsRestored + PropsReinserted + PropsDropped + ObjectsRestored + ObjectsDropped;
end;

{ TDfmChangeSet }

constructor TDfmChangeSet.Create;
begin
  inherited Create;
  FDirtyComponents := NewSortedList;
  FDirtyProps := NewSortedList;
  FDeleted := NewSortedList;
  FRenamed := TStringList.Create;
  FRenamed.CaseSensitive := False;
  FManaged := NewSortedList;
  // controls inside a layout control: position, size and tab order are
  // computed by the layout (the size is stored in the layout item)
  AddManagedProps('TdxLayoutControl',
    'Left,Top,Width,Height,TabOrder,ExplicitLeft,ExplicitTop,ExplicitWidth,ExplicitHeight');
end;

procedure TDfmChangeSet.AddManagedProps(const ParentClass, PropNames: string);
var
  List: TStringList;
  I: Integer;
begin
  List := TStringList.Create;
  try
    List.CommaText := PropNames;
    for I := 0 to List.Count - 1 do
      if Trim(List[I]) <> '' then
        FManaged.Add(Trim(ParentClass) + '|' + Trim(List[I]));
  finally
    List.Free;
  end;
end;

procedure TDfmChangeSet.ClearManagedProps;
begin
  FManaged.Clear;
end;

function TDfmChangeSet.IsManaged(const ParentClass, PropName: string): Boolean;
var
  Idx: Integer;
begin
  Result := (FManaged.Count > 0) and FManaged.Find(ParentClass + '|' + PropName, Idx);
end;

destructor TDfmChangeSet.Destroy;
begin
  FManaged.Free;
  FRenamed.Free;
  FDeleted.Free;
  FDirtyProps.Free;
  FDirtyComponents.Free;
  inherited Destroy;
end;

procedure TDfmChangeSet.Clear;
begin
  FDirtyComponents.Clear;
  FDirtyProps.Clear;
  FDeleted.Clear;
  FRenamed.Clear;
  FPassThrough := False;
end;

procedure TDfmChangeSet.MarkComponent(const Key: string);
begin
  FDirtyComponents.Add(Key);
end;

procedure TDfmChangeSet.MarkProperty(const Key, PropName: string);
begin
  FDirtyProps.Add(Key + '|' + PropName);
end;

procedure TDfmChangeSet.MarkDeleted(const Key: string);
begin
  FDeleted.Add(OriginalKeyOf(Key));
end;

procedure TDfmChangeSet.MarkRenamed(const OldName, NewName: string);
var
  Orig: string;
  Idx: Integer;
begin
  Orig := OriginalNameOf(OldName); // A -> B -> C maps C to A
  Idx := FRenamed.IndexOfName(OldName);
  if Idx >= 0 then
    FRenamed.Delete(Idx);
  if not SameText(Orig, NewName) then
    FRenamed.Add(NewName + '=' + Orig);
end;

function TDfmChangeSet.IsComponentDirty(const Key: string): Boolean;
var
  Idx: Integer;
begin
  Result := FDirtyComponents.Find(Key, Idx);
end;

function TDfmChangeSet.IsPropertyDirty(const Key, PropName: string): Boolean;
var
  Idx: Integer;
  S: string;
begin
  // 'Font' covers 'Font.Name', 'Font.Style', ...
  S := PropName;
  repeat
    if FDirtyProps.Find(Key + '|' + S, Idx) then
    begin
      Result := True;
      Exit;
    end;
    Idx := LastDelimiter('.', S);
    if Idx = 0 then
      Break;
    S := Copy(S, 1, Idx - 1);
  until False;
  Result := False;
end;

function TDfmChangeSet.IsDeleted(const Key: string): Boolean;
var
  Idx: Integer;
begin
  Result := FDeleted.Find(Key, Idx);
end;

function TDfmChangeSet.OriginalNameOf(const NewName: string): string;
var
  Idx: Integer;
begin
  Idx := -1;
  if FRenamed.Count > 0 then
    Idx := FRenamed.IndexOfName(NewName);
  if Idx >= 0 then
    Result := FRenamed.ValueFromIndex[Idx]
  else
    Result := NewName;
end;

function TDfmChangeSet.OriginalKeyOf(const NewKey: string): string;
var
  P, Start: Integer;
begin
  if FRenamed.Count = 0 then
  begin
    Result := NewKey;
    Exit;
  end;
  Result := '';
  Start := 1;
  for P := 1 to Length(NewKey) + 1 do
    if (P > Length(NewKey)) or (NewKey[P] = '.') then
    begin
      if Result <> '' then
        Result := Result + '.';
      Result := Result + OriginalNameOf(Copy(NewKey, Start, P - Start));
      Start := P + 1;
    end;
end;

function TDfmChangeSet.IsEmpty: Boolean;
begin
  Result := (FDirtyComponents.Count = 0) and (FDirtyProps.Count = 0) and
    (FDeleted.Count = 0) and (FRenamed.Count = 0) and not FPassThrough;
end;

function TDfmChangeSet.Summary(MaxItems: Integer): string;
var
  I, N: Integer;

  procedure Add(const S: string);
  begin
    Inc(N);
    if N > MaxItems then
      Exit;
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + S;
  end;

begin
  Result := '';
  N := 0;
  if FPassThrough then
    Add('(pass through)');
  for I := 0 to FDirtyComponents.Count - 1 do
    Add(FDirtyComponents[I] + ' (all)');
  for I := 0 to FDirtyProps.Count - 1 do
    Add(StringReplace(FDirtyProps[I], '|', '.', []));
  for I := 0 to FDeleted.Count - 1 do
    Add(FDeleted[I] + ' (deleted)');
  for I := 0 to FRenamed.Count - 1 do
    Add(FRenamed.ValueFromIndex[I] + ' -> ' + FRenamed.Names[I]);
  if N > MaxItems then
    Result := Result + Format(' ... (%d in total)', [N]);
  if Result = '' then
    Result := '(none)';
end;

{ Keys }

function LocalKey(Node: TDfmNode): string;
var
  I, N: Integer;
  C: TDfmNode;
begin
  if Node.Name <> '' then
  begin
    Result := string(Node.Name);
    Exit;
  end;
  // unnamed object: n-th unnamed object of this class in the parent
  N := 0;
  if Node.Parent <> nil then
    for I := 0 to Node.Parent.ChildCount - 1 do
    begin
      C := Node.Parent.Children[I];
      if C = Node then
        Break;
      if (C.Name = '') and DfmSameText(C.ClassName_, Node.ClassName_) then
        Inc(N);
    end;
  Result := Format('#%s#%d', [string(Node.ClassName_), N]);
end;

function DfmComponentKey(Node: TDfmNode): string;
begin
  Result := LocalKey(Node);
  Node := Node.Parent;
  while Node <> nil do
  begin
    Result := LocalKey(Node) + '.' + Result;
    Node := Node.Parent;
  end;
end;

function FindChildByLocalKey(Parent: TDfmNode; const Key: string): TDfmNode;
var
  I: Integer;
begin
  for I := 0 to Parent.ChildCount - 1 do
  begin
    Result := Parent.Children[I];
    if SameText(LocalKey(Result), Key) then
      Exit;
  end;
  Result := nil;
end;

{ Name -> node for names that occur once (to follow components moved to
  another parent); duplicated names map to nil. }
procedure IndexUniqueNames(Node: TDfmNode; List: TStringList);
var
  I, Idx: Integer;
begin
  if Node.Name <> '' then
  begin
    if List.Find(string(Node.Name), Idx) then
      List.Objects[Idx] := nil
    else
      List.AddObject(string(Node.Name), Node);
  end;
  for I := 0 to Node.ChildCount - 1 do
    IndexUniqueNames(Node.Children[I], List);
end;

function LastSegment(const Key: string): string;
begin
  Result := Copy(Key, LastDelimiter('.', Key) + 1, MaxInt);
end;

function ParentKeyOf(const Key: string): string;
begin
  Result := Copy(Key, 1, LastDelimiter('.', Key) - 1);
end;

const
  sHeaderProp = '(header)'; // pseudo property: kind, class and [order] index
  sOrderProp = '(order)';   // pseudo property: order of the child objects

function ReplaceHeaderName(const Header, OldName, NewName: AnsiString): AnsiString;
var
  I, J: Integer;
begin
  Result := Header;
  if (OldName = '') or DfmSameText(OldName, NewName) then
    Exit;
  // header: <indent><keyword> <Name>: <Class>
  for I := 1 to Length(Header) - Length(OldName) do
    if (Header[I] = ' ') and DfmSameText(Copy(Header, I + 1, Length(OldName)), OldName) then
    begin
      J := I + 1 + Length(OldName);
      if (J <= Length(Header)) and (Header[J] = ':') then
      begin
        Result := Copy(Header, 1, I) + NewName + Copy(Header, J, MaxInt);
        Exit;
      end;
    end;
end;

{ TMerger }

type
  TMerger = class(TObject)
  private
    FChanges: TDfmChangeSet;
    FLog: TStrings;
    FOrigByName: TStringList;
    procedure AddLog(const Msg: string; const Category: string = 'other'; const Group: string = '');
    procedure IndexOriginal(Node: TDfmNode);
    procedure Match(SavedNode, OrigParent: TDfmNode);
    function CloneNode(Src: TDfmNode): TDfmNode;
    function MergeNode(SavedNode: TDfmNode): TDfmNode;
    procedure CopyAllProps(Src, Target: TDfmNode);
    procedure MergeProps(SavedNode, OrigNode, Target: TDfmNode; const Key: string);
    procedure RestoreMissingChildren(OrigNode, Target: TDfmNode);
    procedure ReorderLikeOriginal(OrigNode, Target: TDfmNode; const Key: string);
  public
    Stats: TDfmMergeStats;
    constructor Create(AChanges: TDfmChangeSet; ALog: TStrings);
    destructor Destroy; override;
    function Merge(Original, Saved: TDfmDocument): TDfmNode;
  end;

constructor TMerger.Create(AChanges: TDfmChangeSet; ALog: TStrings);
begin
  inherited Create;
  FChanges := AChanges;
  FLog := ALog;
  FillChar(Stats, SizeOf(Stats), 0);
  FOrigByName := NewSortedList;
end;

destructor TMerger.Destroy;
begin
  FOrigByName.Free;
  inherited Destroy;
end;

{ Log lines are tagged: Category #9 Group #9 Message (see FormatDfmMergeLog). }
procedure TMerger.AddLog(const Msg: string; const Category, Group: string);
begin
  if FLog <> nil then
    FLog.Add(Category + #9 + Group + #9 + Msg);
end;

procedure TMerger.IndexOriginal(Node: TDfmNode);
var
  I: Integer;
begin
  Node.Used := False;
  Node.Link := nil;
  for I := 0 to Node.ChildCount - 1 do
    IndexOriginal(Node.Children[I]);
end;

{ Pass 1: link every Saved node to its Original node (Saved.Link) and flag the
  used Original nodes, before anything is merged, so that a component moved to
  another parent is not restored at its old place. }
procedure TMerger.Match(SavedNode, OrigParent: TDfmNode);
var
  Idx, I: Integer;
  Found: TDfmNode;
  OrigName: string;
begin
  Found := nil;
  if OrigParent <> nil then
  begin
    if SavedNode.Name <> '' then
      Found := FindChildByLocalKey(OrigParent, FChanges.OriginalNameOf(string(SavedNode.Name)))
    else
      Found := FindChildByLocalKey(OrigParent, LocalKey(SavedNode));
  end;
  if (Found = nil) and (SavedNode.Name <> '') then
  begin
    // moved to another parent: follow it if its name is unique
    OrigName := FChanges.OriginalNameOf(string(SavedNode.Name));
    if FOrigByName.Find(OrigName, Idx) then
      Found := TDfmNode(FOrigByName.Objects[Idx]);
  end;
  if (Found <> nil) and Found.Used then
    Found := nil;
  SavedNode.Link := Found;
  if Found <> nil then
    Found.Used := True;
  for I := 0 to SavedNode.ChildCount - 1 do
    Match(SavedNode.Children[I], Found);
end;

function TMerger.CloneNode(Src: TDfmNode): TDfmNode;
var
  I: Integer;
begin
  Result := TDfmNode.Create(nil);
  Result.Kind := Src.Kind;
  Result.Name := Src.Name;
  Result.ClassName_ := Src.ClassName_;
  Result.OrderIndex := Src.OrderIndex;
  Result.HeaderRaw := Src.HeaderRaw;
  Result.EndRaw := Src.EndRaw;
  CopyAllProps(Src, Result);
  for I := 0 to Src.ChildCount - 1 do
    Result.AddChild(CloneNode(Src.Children[I]));
end;

procedure TMerger.CopyAllProps(Src, Target: TDfmNode);
var
  I: Integer;
begin
  for I := 0 to Src.PropCount - 1 do
    Target.AddProp(Src.Props[I].Name, Src.Props[I].Raw);
end;

procedure TMerger.MergeProps(SavedNode, OrigNode, Target: TDfmNode; const Key: string);
var
  I, J, InsertAt: Integer;
  OP, SP: TDfmProperty;
  Props: TList; // of TDfmProperty (owned by Original/Saved, copied at the end)
  ParentClass: string;

  function UserChanged(const PropName: AnsiString): Boolean;
  begin
    Result := (FChanges.IsComponentDirty(Key) or FChanges.IsPropertyDirty(Key, string(PropName))) and
      not ((ParentClass <> '') and FChanges.IsManaged(ParentClass, string(PropName)));
  end;

  function IndexInProps(const AName: AnsiString): Integer;
  begin
    for Result := 0 to Props.Count - 1 do
      if DfmSameText(TDfmProperty(Props[Result]).Name, AName) then
        Exit;
    Result := -1;
  end;

begin
  if SavedNode.Parent <> nil then
    ParentClass := string(SavedNode.Parent.ClassName_)
  else
    ParentClass := '';
  Props := TList.Create;
  try
    // 1) Original order and values, replacing/removing what the user changed
    if OrigNode <> nil then
      for I := 0 to OrigNode.PropCount - 1 do
      begin
        OP := OrigNode.Props[I];
        SP := SavedNode.FindProp(OP.Name);
        if UserChanged(OP.Name) then
        begin
          if SP <> nil then
            Props.Add(SP);
          // SP = nil: the user reset it to its default -> it goes away
          Inc(Stats.PropsFromSaved);
        end
        else
        begin
          Props.Add(OP);
          if SP = nil then
          begin
            Inc(Stats.PropsReinserted);
            AddLog(Format('%s.%s: kept %s (the IDE removed it)',
              [Key, string(OP.Name), string(OP.ValueText)]));
          end
          else if SP.ValueText <> OP.ValueText then
          begin
            Inc(Stats.PropsRestored);
            if (ParentClass <> '') and FChanges.IsManaged(ParentClass, string(OP.Name)) then
              AddLog(Format('%s.%s: kept %s (computed by the %s, the IDE wrote %s)',
                [Key, string(OP.Name), string(OP.ValueText), ParentClass, string(SP.ValueText)]),
                'layout', ParentKeyOf(Key) + '|' + string(OP.Name))
            else
              AddLog(Format('%s.%s: kept %s (the IDE wrote %s)',
                [Key, string(OP.Name), string(OP.ValueText), string(SP.ValueText)]));
          end;
        end;
      end;

    // 2) Properties only in Saved: keep the user's, drop the noise.
    //    A kept one goes right after the property that precedes it in Saved.
    for I := 0 to SavedNode.PropCount - 1 do
    begin
      SP := SavedNode.Props[I];
      if (OrigNode <> nil) and (OrigNode.FindProp(SP.Name) <> nil) then
        Continue;
      if UserChanged(SP.Name) then
      begin
        InsertAt := 0;
        for J := I - 1 downto 0 do
        begin
          InsertAt := IndexInProps(SavedNode.Props[J].Name);
          if InsertAt >= 0 then
          begin
            Inc(InsertAt);
            Break;
          end;
          InsertAt := 0;
        end;
        Props.Insert(InsertAt, SP);
        Inc(Stats.PropsFromSaved);
      end
      else
      begin
        Inc(Stats.PropsDropped);
        AddLog(Format('%s.%s: dropped %s (added by the IDE)',
          [Key, string(SP.Name), string(SP.ValueText)]));
      end;
    end;

    for I := 0 to Props.Count - 1 do
      Target.AddProp(TDfmProperty(Props[I]).Name, TDfmProperty(Props[I]).Raw);
  finally
    Props.Free;
  end;
end;

procedure TMerger.RestoreMissingChildren(OrigNode, Target: TDfmNode);
var
  J, K, InsertAt: Integer;
  OC: TDfmNode;
  Key: string;
begin
  for J := 0 to OrigNode.ChildCount - 1 do
  begin
    OC := OrigNode.Children[J];
    if OC.Used then
      Continue; // present in Saved (maybe under another parent)
    Key := DfmComponentKey(OC);
    if FChanges.IsDeleted(Key) then
      Continue;
    // put it after the closest preceding original sibling that is present
    InsertAt := 0;
    for K := J - 1 downto 0 do
    begin
      InsertAt := Target.IndexOfChild(OrigNode.Children[K].Name);
      if InsertAt >= 0 then
      begin
        Inc(InsertAt);
        Break;
      end;
      InsertAt := 0;
    end;
    Target.InsertChild(InsertAt, CloneNode(OC));
    Target.Children[InsertAt].Link := OC;
    Inc(Stats.ObjectsRestored);
    AddLog(Format('%s: object kept (the IDE removed it)', [Key]));
  end;
end;

{ Children that exist in Original go back to their original order (the IDE or
  a component like TdxBarManager may reorder them while loading); children
  added in this session stay right after the child that precedes them in Saved. }
procedure TMerger.ReorderLikeOriginal(OrigNode, Target: TDfmNode; const Key: string);
var
  Items, Output: TList;
  I, J, Pos, OrigIdx, Best: Integer;
  Child, Prev: TDfmNode;
  Changed: Boolean;

  function OrigIndexOf(Node: TDfmNode): Integer;
  begin
    if (Node.Link <> nil) and (Node.Link.Parent = OrigNode) then
      Result := OrigNode.IndexOfChildNode(Node.Link)
    else
      Result := -1;
  end;

begin
  Items := TList.Create;
  Output := TList.Create;
  try
    for I := 0 to Target.ChildCount - 1 do
      Items.Add(Target.Children[I]);

    // 1) matched children, sorted by their original index (insertion sort, stable)
    for I := 0 to Items.Count - 1 do
    begin
      Child := TDfmNode(Items[I]);
      OrigIdx := OrigIndexOf(Child);
      if OrigIdx < 0 then
        Continue;
      Pos := Output.Count;
      while (Pos > 0) and (OrigIndexOf(TDfmNode(Output[Pos - 1])) > OrigIdx) do
        Dec(Pos);
      Output.Insert(Pos, Child);
    end;

    // 2) new children after their predecessor in Saved
    for I := 0 to Items.Count - 1 do
    begin
      Child := TDfmNode(Items[I]);
      if OrigIndexOf(Child) >= 0 then
        Continue;
      Best := 0;
      for J := I - 1 downto 0 do
      begin
        Prev := TDfmNode(Items[J]);
        Pos := Output.IndexOf(Prev);
        if Pos >= 0 then
        begin
          Best := Pos + 1;
          Break;
        end;
      end;
      Output.Insert(Best, Child);
    end;

    Changed := False;
    for I := 0 to Items.Count - 1 do
      if Items[I] <> Output[I] then
        Changed := True;
    if Changed then
    begin
      Target.SetChildOrder(Output);
      Inc(Stats.PropsRestored);
      AddLog(Format('%s: kept the original order of its objects', [Key]));
    end;
  finally
    Output.Free;
    Items.Free;
  end;
end;

function TMerger.MergeNode(SavedNode: TDfmNode): TDfmNode;
var
  OrigNode, Child: TDfmNode;
  Key: string;
  I: Integer;
  Dirty: Boolean;
begin
  OrigNode := SavedNode.Link;
  Key := FChanges.OriginalKeyOf(DfmComponentKey(SavedNode));
  Dirty := FChanges.IsComponentDirty(Key);

  // a brand new object (added by the user): keep it as saved
  if (OrigNode = nil) and (SavedNode.Kind <> nkInherited) then
  begin
    Result := CloneNode(SavedNode);
    Exit;
  end;

  Result := TDfmNode.Create(nil);
  Result.Link := OrigNode;
  Result.Kind := SavedNode.Kind;
  Result.Name := SavedNode.Name;
  Result.ClassName_ := SavedNode.ClassName_;
  Result.OrderIndex := SavedNode.OrderIndex;
  Result.HeaderRaw := SavedNode.HeaderRaw;
  Result.EndRaw := SavedNode.EndRaw;
  if (OrigNode <> nil) and not Dirty and not FChanges.IsPropertyDirty(Key, sHeaderProp) then
  begin
    // Kind, class and [order] index as in Original: an index shifted because
    // the ancestor has more/less components is noise unless it changed in
    // this session. A rename only changes the name.
    Result.Kind := OrigNode.Kind;
    Result.ClassName_ := OrigNode.ClassName_;
    Result.OrderIndex := OrigNode.OrderIndex;
    Result.HeaderRaw := ReplaceHeaderName(OrigNode.HeaderRaw, OrigNode.Name, SavedNode.Name);
    Result.EndRaw := OrigNode.EndRaw;
    if (SavedNode.OrderIndex <> OrigNode.OrderIndex) or (SavedNode.Kind <> OrigNode.Kind) or
       not DfmSameText(SavedNode.ClassName_, OrigNode.ClassName_) then
    begin
      Inc(Stats.PropsRestored);
      AddLog(Format('%s: kept header "%s" (the IDE wrote "%s")',
        [Key, string(DfmTrim(OrigNode.HeaderRaw)), string(DfmTrim(SavedNode.HeaderRaw))]),
        'index', ParentKeyOf(Key));
    end;
  end;

  // Dirty (whole component changed): MergeProps takes every property from
  // Saved except the ones its container computes (see UserChanged).
  MergeProps(SavedNode, OrigNode, Result, Key);

  for I := 0 to SavedNode.ChildCount - 1 do
  begin
    Child := MergeNode(SavedNode.Children[I]);
    if Child <> nil then
      Result.AddChild(Child);
  end;
  if OrigNode <> nil then
  begin
    RestoreMissingChildren(OrigNode, Result);
    if not Dirty and not FChanges.IsPropertyDirty(Key, sOrderProp) then
      ReorderLikeOriginal(OrigNode, Result, Key);
  end;

  // an inherited object that is not in Original and has nothing left to say
  // was only written because of noise (e.g. Explicit* or a changed default)
  // (it only matters if its [order] index changed in this session)
  if (OrigNode = nil) and (Result.PropCount = 0) and (Result.ChildCount = 0) and
     ((Result.OrderIndex = '') or not (Dirty or FChanges.IsPropertyDirty(Key, sHeaderProp))) then
  begin
    FreeAndNil(Result);
    Inc(Stats.ObjectsDropped);
    AddLog(Format('%s: dropped empty inherited object (added by the IDE)', [Key]));
  end;
end;

function TMerger.Merge(Original, Saved: TDfmDocument): TDfmNode;
begin
  IndexOriginal(Original.Root);
  IndexUniqueNames(Original.Root, FOrigByName);
  Match(Saved.Root, nil);
  if Saved.Root.Link = nil then
    Saved.Root.Link := Original.Root; // the form itself (may have been renamed)
  Original.Root.Used := True;
  Result := MergeNode(Saved.Root);
  if Result = nil then
    Result := CloneNode(Saved.Root);
end;

{ FormatDfmMergeLog }

procedure FormatDfmMergeLog(Tagged, Output: TStrings; Grouped: Boolean; MaxLines: Integer);
var
  I, P1, P2, Idx, Listed, Skipped: Integer;
  Line, Category, Group, Msg, Container, Prop: string;
  Indexes, Layout: TStringList;

  procedure Count(List: TStringList; const Key: string);
  var
    K: Integer;
  begin
    K := List.IndexOf(Key);
    if K < 0 then
      List.AddObject(Key, TObject(1))
    else
      List.Objects[K] := TObject(NativeInt(List.Objects[K]) + 1);
  end;

begin
  Indexes := TStringList.Create;
  Layout := TStringList.Create;
  try
    Listed := 0;
    Skipped := 0;
    for I := 0 to Tagged.Count - 1 do
    begin
      Line := Tagged[I];
      P1 := Pos(#9, Line);
      if P1 = 0 then
      begin
        Output.Add(Line); // not tagged (e.g. parse error message)
        Continue;
      end;
      Category := Copy(Line, 1, P1 - 1);
      P2 := P1 + 1;
      while (P2 <= Length(Line)) and (Line[P2] <> #9) do
        Inc(P2);
      Group := Copy(Line, P1 + 1, P2 - P1 - 1);
      Msg := Copy(Line, P2 + 1, MaxInt);
      if Grouped and (Category = 'index') then
        Count(Indexes, Group)
      else if Grouped and (Category = 'layout') then
        Count(Layout, Group)
      else if not Grouped or (Listed < MaxLines) then
      begin
        Output.Add(Msg);
        Inc(Listed);
      end
      else
        Inc(Skipped);
    end;
    for I := 0 to Indexes.Count - 1 do
      Output.Add(Format('%s: [n] index of %d objects kept as in the file (shifted by the IDE)',
        [Indexes[I], NativeInt(Indexes.Objects[I])]));
    // Layout: 'Container|Prop' -> one line per container
    Layout.Sort;
    I := 0;
    while I < Layout.Count do
    begin
      Idx := Pos('|', Layout[I]);
      Container := Copy(Layout[I], 1, Idx - 1);
      Msg := '';
      while (I < Layout.Count) and (Copy(Layout[I], 1, Idx - 1) = Container) and
            (Copy(Layout[I], Idx, 1) = '|') do
      begin
        Prop := Copy(Layout[I], Idx + 1, MaxInt);
        if Msg <> '' then
          Msg := Msg + ', ';
        Msg := Msg + Format('%s x%d', [Prop, NativeInt(Layout.Objects[I])]);
        Inc(I);
      end;
      Output.Add(Format('%s: values computed by the layout kept as in the file (%s)', [Container, Msg]));
    end;
    if Skipped > 0 then
      Output.Add(Format('... and %d more', [Skipped]));
  finally
    Layout.Free;
    Indexes.Free;
  end;
end;

{ DfmEqualIgnoringManaged }

{ Properties the VCL recalculates when a form is shown, never a user edit by
  themselves: ignored when deciding whether a form changed (but merged as
  usual: DesignSize matters for anchors). }
function IsRecalculatedProp(const Name: AnsiString): Boolean;
begin
  Result := DfmSameText(Name, 'DesignSize') or DfmSameText(Name, 'ExplicitLeft') or
    DfmSameText(Name, 'ExplicitTop') or DfmSameText(Name, 'ExplicitWidth') or
    DfmSameText(Name, 'ExplicitHeight');
end;

procedure StripManaged(Node: TDfmNode; Changes: TDfmChangeSet);
var
  I, J: Integer;
  Child: TDfmNode;
  Keep: TList;
begin
  for I := 0 to Node.ChildCount - 1 do
  begin
    Child := Node.Children[I];
    Keep := TList.Create;
    try
      for J := 0 to Child.PropCount - 1 do
        if not Changes.IsManaged(string(Node.ClassName_), string(Child.Props[J].Name)) and
           not IsRecalculatedProp(Child.Props[J].Name) then
          Keep.Add(Child.Props[J]);
      if Keep.Count <> Child.PropCount then
        Child.KeepProps(Keep);
    finally
      Keep.Free;
    end;
    StripManaged(Child, Changes);
  end;
end;

function DfmEqualIgnoringManaged(const A, B: AnsiString; Changes: TDfmChangeSet): Boolean;
var
  DA, DB: TDfmDocument;
begin
  Result := A = B;
  if Result or (A = '') or (B = '') then
    Exit;
  DA := TDfmDocument.Create;
  DB := TDfmDocument.Create;
  try
    try
      DA.LoadFromText(A);
      DB.LoadFromText(B);
    except
      on EDfmParseError do
        Exit(False);
    end;
    StripManaged(DA.Root, Changes);
    StripManaged(DB.Root, Changes);
    Result := DA.SaveToText = DB.SaveToText;
  finally
    DB.Free;
    DA.Free;
  end;
end;

{ DfmDifferences }

function DfmDifferences(const A, B: AnsiString; Changes: TDfmChangeSet): string;
var
  DA, DB: TDfmDocument;
  Diff: TDfmChangeSet;
begin
  Result := '';
  DA := TDfmDocument.Create;
  DB := TDfmDocument.Create;
  Diff := TDfmChangeSet.Create;
  try
    try
      DA.LoadFromText(A);
      DB.LoadFromText(B);
      StripManaged(DA.Root, Changes);
      StripManaged(DB.Root, Changes);
      ComputeDfmChanges(DA.SaveToText, DB.SaveToText, Diff);
      Result := Diff.Summary(8);
    except
      on E: Exception do
        Result := E.Message;
    end;
  finally
    Diff.Free;
    DB.Free;
    DA.Free;
  end;
end;

{ ComputeDfmChanges }


procedure MarkSubtreeDeleted(Node: TDfmNode; Changes: TDfmChangeSet);
var
  I: Integer;
begin
  Changes.MarkDeleted(DfmComponentKey(Node));
  for I := 0 to Node.ChildCount - 1 do
    MarkSubtreeDeleted(Node.Children[I], Changes);
end;

{ True if the children present in both nodes are not in the same relative order. }
function ChildOrderChanged(Base, Cur: TDfmNode; Changes: TDfmChangeSet): Boolean;
var
  A, B: TStringList;
  I: Integer;
  K: string;
begin
  A := TStringList.Create;
  B := TStringList.Create;
  try
    for I := 0 to Cur.ChildCount - 1 do
    begin
      if Cur.Children[I].Name <> '' then
        K := Changes.OriginalNameOf(string(Cur.Children[I].Name))
      else
        K := LocalKey(Cur.Children[I]);
      if FindChildByLocalKey(Base, K) <> nil then
        A.Add(LowerCase(K));
    end;
    for I := 0 to Base.ChildCount - 1 do
    begin
      K := LowerCase(LocalKey(Base.Children[I]));
      if A.IndexOf(K) >= 0 then
        B.Add(K);
    end;
    Result := A.Text <> B.Text;
  finally
    B.Free;
    A.Free;
  end;
end;

procedure CompareNodes(BaseParent, Cur: TDfmNode; ByName: TStringList; Changes: TDfmChangeSet;
  ForcedBase: TDfmNode = nil);
var
  I, Idx: Integer;
  Key: string;
  BaseNode: TDfmNode;
  BP, CP: TDfmProperty;
begin
  BaseNode := nil;
  if BaseParent <> nil then
  begin
    if Cur.Name <> '' then
      BaseNode := FindChildByLocalKey(BaseParent, Changes.OriginalNameOf(string(Cur.Name)))
    else
      BaseNode := FindChildByLocalKey(BaseParent, LocalKey(Cur));
  end;
  if (BaseNode = nil) and (Cur.Name <> '') and
     ByName.Find(Changes.OriginalNameOf(string(Cur.Name)), Idx) then
    BaseNode := TDfmNode(ByName.Objects[Idx]); // moved to another parent
  if (BaseNode <> nil) and BaseNode.Used then
    BaseNode := nil;
  if ForcedBase <> nil then
    BaseNode := ForcedBase;

  // changes are keyed by the path in the ORIGINAL file
  if BaseNode <> nil then
    Key := DfmComponentKey(BaseNode)
  else
    Key := Changes.OriginalKeyOf(DfmComponentKey(Cur));

  if BaseNode = nil then
    Changes.MarkComponent(Key) // created in this session
  else
  begin
    BaseNode.Used := True;
    if (BaseNode.Kind <> Cur.Kind) or (BaseNode.OrderIndex <> Cur.OrderIndex) or
       not DfmSameText(BaseNode.ClassName_, Cur.ClassName_) then
      Changes.MarkProperty(Key, sHeaderProp);
    if (ForcedBase = nil) and (Cur.Parent <> nil) and (BaseNode.Parent <> nil) and
       not SameText(DfmComponentKey(BaseNode.Parent),
                    Changes.OriginalKeyOf(DfmComponentKey(Cur.Parent))) then
      Changes.MarkComponent(Key); // moved: take it as it is now
    for I := 0 to Cur.PropCount - 1 do
    begin
      CP := Cur.Props[I];
      BP := BaseNode.FindProp(CP.Name);
      if (BP = nil) or (BP.ValueText <> CP.ValueText) then
        Changes.MarkProperty(Key, string(CP.Name));
    end;
    for I := 0 to BaseNode.PropCount - 1 do
    begin
      BP := BaseNode.Props[I];
      if Cur.FindProp(BP.Name) = nil then
        Changes.MarkProperty(Key, string(BP.Name));
    end;
  end;

  for I := 0 to Cur.ChildCount - 1 do
    CompareNodes(BaseNode, Cur.Children[I], ByName, Changes);

  if (BaseNode <> nil) and ChildOrderChanged(BaseNode, Cur, Changes) then
    Changes.MarkProperty(Key, sOrderProp);
end;

procedure CollectUnused(Node: TDfmNode; Changes: TDfmChangeSet);
var
  I: Integer;
begin
  if not Node.Used then
    MarkSubtreeDeleted(Node, Changes)
  else
    for I := 0 to Node.ChildCount - 1 do
      CollectUnused(Node.Children[I], Changes);
end;

procedure ClearUsed(Node: TDfmNode);
var
  I: Integer;
begin
  Node.Used := False;
  for I := 0 to Node.ChildCount - 1 do
    ClearUsed(Node.Children[I]);
end;

procedure ComputeDfmChanges(const BaselineText, CurrentText: AnsiString; Changes: TDfmChangeSet);
var
  Base, Cur: TDfmDocument;
  BaseIndex: TStringList;
begin
  if BaselineText = CurrentText then
    Exit;
  Base := TDfmDocument.Create;
  Cur := TDfmDocument.Create;
  BaseIndex := NewSortedList;
  try
    try
      Base.LoadFromText(BaselineText);
      Cur.LoadFromText(CurrentText);
    except
      on E: EDfmParseError do
      begin
        Changes.PassThrough := True; // can't tell what changed: don't filter
        Exit;
      end;
    end;
    ClearUsed(Base.Root);
    IndexUniqueNames(Base.Root, BaseIndex);
    // the roots always correspond (the form may have been renamed)
    Base.Root.Used := True;
    CompareNodes(nil, Cur.Root, BaseIndex, Changes, Base.Root);
    CollectUnused(Base.Root, Changes);
  finally
    BaseIndex.Free;
    Cur.Free;
    Base.Free;
  end;
end;

{ MergeDfmText }

function MergeDfmText(const OriginalText, SavedText: AnsiString; Changes: TDfmChangeSet;
  Log: TStrings; out Stats: TDfmMergeStats): AnsiString;
var
  Original, Saved, Output: TDfmDocument;
  Merger: TMerger;
  OwnChanges: Boolean;
begin
  FillChar(Stats, SizeOf(Stats), 0);
  Result := SavedText;
  OwnChanges := Changes = nil;
  if OwnChanges then
    Changes := TDfmChangeSet.Create;
  Original := TDfmDocument.Create;
  Saved := TDfmDocument.Create;
  Output := TDfmDocument.Create;
  Merger := TMerger.Create(Changes, Log);
  try
    if Changes.PassThrough then
      Exit;
    if not IsTextDfm(OriginalText) or not IsTextDfm(SavedText) then
    begin
      if Log <> nil then
        Log.Add('not a text DFM: saved unchanged');
      Exit;
    end;
    try
      Original.LoadFromText(OriginalText);
      Saved.LoadFromText(SavedText);
    except
      on E: EDfmParseError do
      begin
        if Log <> nil then
          Log.Add('DFM parse error, saved unchanged: ' + E.Message);
        Exit;
      end;
    end;
    // keep the line breaks of the file on disk
    Output.Eol := Saved.Eol;
    Output.TrailingEol := Saved.TrailingEol;
    Output.SetRoot(Merger.Merge(Original, Saved));
    Result := Output.SaveToText;
    Stats := Merger.Stats;
  finally
    Merger.Free;
    Output.Free;
    Saved.Free;
    Original.Free;
    if OwnChanges then
      Changes.Free;
  end;
end;

function MergeDfmText(const OriginalText, SavedText: AnsiString; Changes: TDfmChangeSet;
  Log: TStrings): AnsiString;
var
  Stats: TDfmMergeStats;
begin
  Result := MergeDfmText(OriginalText, SavedText, Changes, Log, Stats);
end;

end.
