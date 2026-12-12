{******************************************************************************}
{*                                                                            *}
{* DFM Noise Filter - .dpr uses clause guard                                  *}
{*                                                                            *}
{* Copyright (c) 2026 Cesar Romero <cesarliws@gmail.com>                      *}
{* Licensed under the MIT License. See LICENSE for details.                   *}
{*                                                                            *}
{* Keeps the uses clause of the open .dpr files as they were written, when   *}
{* the IDE regenerates them after a change in the project structure (unit    *}
{* added, removed or renamed, form renamed, Project Options).                *}
{*                                                                            *}
{* For each open project (.dpr), the text of the project source is kept      *}
{* ("original") and followed while the user edits it. When the IDE changes   *}
{* the uses clause by itself, the clause is rebuilt from the original with   *}
{* only the real change (see DprUses), directly in the editor buffer, so     *}
{* that what the user sees is what will be saved.                            *}
{*                                                                            *}
{* A change counts as the IDE's when a project notification came in the last *}
{* seconds, or when the .dpr isn't the file in the active editor (the user   *}
{* can't have typed it). Otherwise it's the user's and becomes the original.  *}
{*                                                                            *}
{******************************************************************************}

unit DprGuard;

interface

uses
  System.SysUtils, System.Classes, System.Contnrs, System.IOUtils, ToolsAPI;

type
  TDprLogLevel = (dlNormal, dlDetailed);
  TDprLogEvent = procedure(const Msg: string; Level: TDprLogLevel) of object;

  TDprGuard = class;

  TDprTracker = class(TObject)
  private
    FGuard: TDprGuard;
    FProject: IOTAProject;
    FDprFileName: string;
    FOriginal: AnsiString;
    FNotifierIndex: Integer;
    FEventTick: Cardinal;   // last project notification
    FRenames: TStringList;  // OldUnit=NewUnit since the last check
    FNotifier: TObject;     // TProjectNotifier, owned by the IDE
    function SourceEditor: IOTASourceEditor;
    function ReadText: AnsiString;
    procedure WriteText(const Current, NewText: AnsiString);
    function Members: TStringList;
    function UsesClauseOf(const Text: AnsiString): AnsiString;
  public
    constructor Create(AGuard: TDprGuard; const AProject: IOTAProject; const ADprFileName: string);
    destructor Destroy; override;
    procedure Attach;
    procedure Detach;
    procedure ProjectChanged;
    procedure UnitRenamed(const OldFileName, NewFileName: string);
    procedure Check(Force: Boolean);
    procedure SavedToDisk;
    property DprFileName: string read FDprFileName;
  end;

  TDprGuard = class(TObject)
  private
    FTrackers: TObjectList; // not owned: the IDE releases the notifiers
    FOnLog: TDprLogEvent;
    FModuleCount: Integer;
    procedure Log(const Msg: string; Level: TDprLogLevel = dlNormal);
    function FindTracker(const DprFileName: string): TDprTracker;
  public
    constructor Create(AOnLog: TDprLogEvent);
    destructor Destroy; override;
    procedure TrackProjects;
    procedure Tick;             // every few seconds
    procedure FormRenamed;      // a form root was renamed in the designer
    procedure Remove(Tracker: TDprTracker);
  end;

implementation

uses
  DfmText, DprUses;

const
  cEventWindowMs = 5000; // after a project notification, uses changes are the IDE's

var
  Guard: TDprGuard; // the live instance, to check queued calls against

type
  TProjectNotifier = class(TNotifierObject, IOTANotifier, IOTAModuleNotifier, IOTAProjectNotifier)
  private
    FTracker: TDprTracker;
  public
    constructor Create(ATracker: TDprTracker);
    procedure AfterSave;
    procedure Destroyed;
    function CheckOverwrite: Boolean;
    procedure ModuleRenamed(const NewName: string); overload;
    procedure ModuleAdded(const AFileName: string);
    procedure ModuleRemoved(const AFileName: string);
    procedure ModuleRenamed(const AOldFileName, ANewFileName: string); overload;
  end;

function TicksSince(Tick: Cardinal): Cardinal;
begin
  Result := TThread.GetTickCount - Tick;
end;

function UnitNameOf(const FileName: string): string;
begin
  Result := ChangeFileExt(ExtractFileName(FileName), '');
end;

{ TProjectNotifier }

constructor TProjectNotifier.Create(ATracker: TDprTracker);
begin
  inherited Create;
  FTracker := ATracker;
end;

procedure TProjectNotifier.AfterSave;
begin
  if FTracker <> nil then
    FTracker.SavedToDisk;
end;

procedure TProjectNotifier.Destroyed;
var
  Tracker: TDprTracker;
begin
  Tracker := FTracker;
  FTracker := nil;
  if Tracker <> nil then
  begin
    Tracker.FNotifierIndex := -1; // the IDE drops it
    Tracker.FNotifier := nil;
    if Tracker.FGuard <> nil then
      Tracker.FGuard.Remove(Tracker);
  end;
end;

function TProjectNotifier.CheckOverwrite: Boolean;
begin
  Result := True;
end;

procedure TProjectNotifier.ModuleRenamed(const NewName: string);
begin
end;

procedure TProjectNotifier.ModuleAdded(const AFileName: string);
begin
  if FTracker <> nil then
    FTracker.ProjectChanged;
end;

procedure TProjectNotifier.ModuleRemoved(const AFileName: string);
begin
  if FTracker <> nil then
    FTracker.ProjectChanged;
end;

procedure TProjectNotifier.ModuleRenamed(const AOldFileName, ANewFileName: string);
begin
  if FTracker <> nil then
    FTracker.UnitRenamed(AOldFileName, ANewFileName);
end;

{ TDprTracker }

constructor TDprTracker.Create(AGuard: TDprGuard; const AProject: IOTAProject; const ADprFileName: string);
begin
  inherited Create;
  FGuard := AGuard;
  FProject := AProject;
  FDprFileName := ADprFileName;
  FNotifierIndex := -1;
  FRenames := TStringList.Create;
end;

destructor TDprTracker.Destroy;
begin
  FRenames.Free;
  inherited Destroy;
end;

procedure TDprTracker.Attach;
begin
  FOriginal := ReadText;
  if FOriginal = '' then
    try
      FOriginal := ReadFileBytes(FDprFileName);
    except
      FOriginal := '';
    end;
  FNotifier := TProjectNotifier.Create(Self);
  FNotifierIndex := FProject.AddNotifier(TProjectNotifier(FNotifier));
end;

procedure TDprTracker.Detach;
var
  Index: Integer;
begin
  if FNotifier <> nil then
    TProjectNotifier(FNotifier).FTracker := nil;
  FNotifier := nil;
  Index := FNotifierIndex;
  FNotifierIndex := -1;
  if Index >= 0 then
    try
      FProject.RemoveNotifier(Index);
    except
    end;
  FProject := nil;
end;

function TDprTracker.SourceEditor: IOTASourceEditor;
var
  I: Integer;
  Editor: IOTAEditor;
begin
  Result := nil;
  if FProject = nil then
    Exit;
  try
    for I := 0 to FProject.GetModuleFileCount - 1 do
    begin
      Editor := FProject.GetModuleFileEditor(I);
      if Supports(Editor, IOTASourceEditor, Result) and SameText(Editor.FileName, FDprFileName) then
        Exit;
      Result := nil;
    end;
  except
    Result := nil;
  end;
end;

{ The project source as the editor has it (UTF-8), '' when there's no buffer. }
function TDprTracker.ReadText: AnsiString;
const
  ChunkSize = 64 * 1024;
var
  Source: IOTASourceEditor;
  Reader: IOTAEditReader;
  Count, Position: Integer;
begin
  Result := '';
  Source := SourceEditor;
  if Source = nil then
    Exit;
  try
    Reader := Source.CreateReader;
    Position := 0;
    repeat
      SetLength(Result, Position + ChunkSize);
      Count := Reader.GetText(Position, PAnsiChar(Result) + Position, ChunkSize);
      Inc(Position, Count);
    until Count < ChunkSize;
    SetLength(Result, Position);
  except
    Result := '';
  end;
end;

{ Replaces in the editor only the part that differs, as one undoable change. }
procedure TDprTracker.WriteText(const Current, NewText: AnsiString);
var
  Source: IOTASourceEditor;
  Writer: IOTAEditWriter;
  Prefix, Suffix: Integer;
begin
  Source := SourceEditor;
  if Source = nil then
    raise Exception.Create('no editor for the project source');
  Prefix := 0;
  while (Prefix < Length(Current)) and (Prefix < Length(NewText)) and
        (Current[Prefix + 1] = NewText[Prefix + 1]) do
    Inc(Prefix);
  Suffix := 0;
  while (Suffix < Length(Current) - Prefix) and (Suffix < Length(NewText) - Prefix) and
        (Current[Length(Current) - Suffix] = NewText[Length(NewText) - Suffix]) do
    Inc(Suffix);
  Writer := Source.CreateUndoableWriter;
  Writer.CopyTo(Prefix);
  Writer.DeleteTo(Length(Current) - Suffix);
  Writer.Insert(PAnsiChar(Copy(NewText, Prefix + 1, Length(NewText) - Prefix - Suffix)));
  Writer := nil; // applies the change
end;

function TDprTracker.Members: TStringList;
var
  I: Integer;
  Info: IOTAModuleInfo;
  Name: string;
begin
  Result := TStringList.Create;
  Result.CaseSensitive := False;
  if FProject = nil then
    Exit;
  for I := 0 to FProject.GetModuleCount - 1 do
  begin
    Info := FProject.GetModule(I);
    if (Info = nil) or not SameText(ExtractFileExt(Info.FileName), '.pas') then
      Continue;
    Name := Info.Name;
    if Name = '' then
      Name := UnitNameOf(Info.FileName);
    Result.Add(Name);
  end;
end;

function TDprTracker.UsesClauseOf(const Text: AnsiString): AnsiString;
var
  Clause: TUsesClause;
begin
  Result := '';
  Clause := TUsesClause.Create;
  try
    if Clause.Parse(Text) then
      Result := Copy(Text, Clause.StartPos, Clause.EndPos - Clause.StartPos);
  finally
    Clause.Free;
  end;
end;

procedure TDprTracker.ProjectChanged;
var
  Tracker: TDprTracker;
begin
  FEventTick := TThread.GetTickCount;
  if FEventTick = 0 then
    FEventTick := 1;
  // the IDE rewrites the source right after notifying
  Tracker := Self;
  TThread.ForceQueue(nil,
    procedure
    begin
      if (Guard <> nil) and (Guard.FTrackers.IndexOf(Tracker) >= 0) then
        Tracker.Check(True);
    end);
end;

procedure TDprTracker.UnitRenamed(const OldFileName, NewFileName: string);
begin
  if SameText(ExtractFileExt(OldFileName), '.pas') then
    FRenames.Values[UnitNameOf(OldFileName)] := UnitNameOf(NewFileName);
  ProjectChanged;
end;

{ Force: a project notification asked for it. }
procedure TDprTracker.Check(Force: Boolean);
var
  Current, Merged: AnsiString;
  Log, MemberList: TStringList;
  Changed, ByIDE: Boolean;
  EditorServices: IOTAEditorServices;
  I: Integer;
begin
  Current := ReadText;
  if (Current = '') or (Current = FOriginal) then
    Exit;
  if FOriginal = '' then
  begin
    FOriginal := Current;
    Exit;
  end;
  // the uses clause didn't change: the user edited something else
  if UsesClauseOf(Current) = UsesClauseOf(FOriginal) then
  begin
    FOriginal := Current;
    Exit;
  end;
  ByIDE := Force or ((FEventTick <> 0) and (TicksSince(FEventTick) < cEventWindowMs));
  if not ByIDE then
  begin
    // the .dpr in the active editor: the user is editing it
    ByIDE := True;
    if Supports(BorlandIDEServices, IOTAEditorServices, EditorServices) and
       (EditorServices.TopBuffer <> nil) and SameText(EditorServices.TopBuffer.FileName, FDprFileName) then
      ByIDE := False;
  end;
  if not ByIDE then
  begin
    FOriginal := Current;
    FGuard.Log(Format('%s: uses clause edited by the user', [ExtractFileName(FDprFileName)]), dlDetailed);
    Exit;
  end;

  Log := TStringList.Create;
  MemberList := Members;
  try
    Merged := MergeDprUses(FOriginal, Current, MemberList, FRenames, Log, Changed);
    FRenames.Clear;
    if Changed then
    begin
      WriteText(Current, Merged);
      FGuard.Log(Format('%s: uses clause rewritten by the IDE, kept as it was with only the project changes',
        [ExtractFileName(FDprFileName)]));
    end
    else
      FGuard.Log(Format('%s: uses clause changed, nothing to keep', [ExtractFileName(FDprFileName)]), dlDetailed);
    for I := 0 to Log.Count - 1 do
      FGuard.Log('    ' + Log[I], dlDetailed);
    if Changed then
      FOriginal := Merged
    else
      FOriginal := Current;
  except
    on E: Exception do
    begin
      FOriginal := Current;
      FGuard.Log(Format('%s: error, the uses clause stays as the IDE wrote it: %s',
        [ExtractFileName(FDprFileName), E.Message]));
    end;
  end;
  MemberList.Free;
  Log.Free;
end;

{ The project was saved: with an editor buffer the check already happened; without one,
  the file on disk is checked. }
procedure TDprTracker.SavedToDisk;
var
  Disk, Merged: AnsiString;
  Log, MemberList: TStringList;
  Changed: Boolean;
  FileTime: TDateTime;
  I: Integer;
begin
  if SourceEditor <> nil then
  begin
    Check(False);
    Exit;
  end;
  try
    Disk := ReadFileBytes(FDprFileName);
  except
    Exit;
  end;
  if (Disk = FOriginal) or (FOriginal = '') or (UsesClauseOf(Disk) = UsesClauseOf(FOriginal)) then
  begin
    FOriginal := Disk;
    Exit;
  end;
  Log := TStringList.Create;
  MemberList := Members;
  try
    try
      Merged := MergeDprUses(FOriginal, Disk, MemberList, FRenames, Log, Changed);
      FRenames.Clear;
      if Changed then
      begin
        FileTime := TFile.GetLastWriteTime(FDprFileName);
        WriteFileBytes(FDprFileName, Merged);
        TFile.SetLastWriteTime(FDprFileName, FileTime);
        FGuard.Log(Format('%s: uses clause rewritten by the IDE, kept as it was with only the project changes',
          [ExtractFileName(FDprFileName)]));
        FOriginal := Merged;
      end
      else
        FOriginal := Disk;
      for I := 0 to Log.Count - 1 do
        FGuard.Log('    ' + Log[I], dlDetailed);
    except
      on E: Exception do
      begin
        FOriginal := Disk;
        FGuard.Log(Format('%s: error, the file stays as the IDE wrote it: %s',
          [ExtractFileName(FDprFileName), E.Message]));
      end;
    end;
  finally
    MemberList.Free;
    Log.Free;
  end;
end;

{ TDprGuard }

constructor TDprGuard.Create(AOnLog: TDprLogEvent);
begin
  inherited Create;
  FOnLog := AOnLog;
  FTrackers := TObjectList.Create(False);
  FModuleCount := -1;
  Guard := Self;
end;

destructor TDprGuard.Destroy;
var
  I: Integer;
  Tracker: TDprTracker;
begin
  Guard := nil;
  for I := FTrackers.Count - 1 downto 0 do
  begin
    Tracker := TDprTracker(FTrackers[I]);
    Tracker.Detach;
    Tracker.FGuard := nil;
    Tracker.Free;
  end;
  FTrackers.Free;
  inherited Destroy;
end;

procedure TDprGuard.Log(const Msg: string; Level: TDprLogLevel);
begin
  if Assigned(FOnLog) then
    FOnLog(Msg, Level);
end;

function TDprGuard.FindTracker(const DprFileName: string): TDprTracker;
var
  I: Integer;
begin
  for I := 0 to FTrackers.Count - 1 do
    if SameText(TDprTracker(FTrackers[I]).DprFileName, DprFileName) then
      Exit(TDprTracker(FTrackers[I]));
  Result := nil;
end;

procedure TDprGuard.Remove(Tracker: TDprTracker);
begin
  if FTrackers.IndexOf(Tracker) < 0 then
    Exit;
  FTrackers.Remove(Tracker);
  if Tracker.FNotifier <> nil then
    TProjectNotifier(Tracker.FNotifier).FTracker := nil;
  Tracker.FNotifier := nil;
  Tracker.FProject := nil;
  Tracker.FGuard := nil;
  // freed once the IDE is done with the notification
  TThread.ForceQueue(nil,
    procedure
    begin
      Tracker.Free;
    end);
end;

{ Every open program or library project (.dpr). }
procedure TDprGuard.TrackProjects;
var
  ModuleServices: IOTAModuleServices;
  Project: IOTAProject;
  I: Integer;
  DprFileName: string;
  Tracker: TDprTracker;
begin
  if not Supports(BorlandIDEServices, IOTAModuleServices, ModuleServices) then
    Exit;
  FModuleCount := ModuleServices.ModuleCount;
  for I := 0 to ModuleServices.ModuleCount - 1 do
  try
    if not Supports(ModuleServices.Modules[I], IOTAProject, Project) then
      Continue;
    DprFileName := ChangeFileExt(Project.FileName, '.dpr');
    if not FileExists(DprFileName) or (FindTracker(DprFileName) <> nil) then
      Continue;
    Tracker := TDprTracker.Create(Self, Project, DprFileName);
    try
      Tracker.Attach;
    except
      Tracker.Free;
      raise;
    end;
    FTrackers.Add(Tracker);
    Log(Format('%s: watching the uses clause', [ExtractFileName(DprFileName)]), dlDetailed);
  except
    on E: Exception do
      Log('error while watching a project: ' + E.Message);
  end;
end;

procedure TDprGuard.Tick;
var
  ModuleServices: IOTAModuleServices;
  I: Integer;
begin
  if Supports(BorlandIDEServices, IOTAModuleServices, ModuleServices) and
     (ModuleServices.ModuleCount <> FModuleCount) then
    TrackProjects;
  for I := FTrackers.Count - 1 downto 0 do
    try
      TDprTracker(FTrackers[I]).Check(False);
    except
      on E: Exception do
        Log('error while checking a project: ' + E.Message);
    end;
end;

procedure TDprGuard.FormRenamed;
var
  I: Integer;
begin
  for I := 0 to FTrackers.Count - 1 do
    TDprTracker(FTrackers[I]).ProjectChanged;
end;

end.
