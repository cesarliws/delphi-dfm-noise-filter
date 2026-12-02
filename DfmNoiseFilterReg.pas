{******************************************************************************}
{*                                                                            *}
{* DFM Noise Filter - IDE integration                                         *}
{*                                                                            *}
{* Copyright (c) 2026 Cesar Romero <cesarliws@gmail.com>                      *}
{* Licensed under the MIT License. See LICENSE for details.                   *}
{*                                                                            *}
{* When a form designer opens, the form is captured as the IDE would save it  *}
{* ("baseline", already containing the noise the IDE adds while loading) and  *}
{* the .dfm on disk is kept ("original"). After the IDE saves the module, the  *}
{* form is captured again ("current"): what differs between baseline and      *}
{* current is what changed in this session. The .dfm written by the IDE is    *}
{* then merged with the original so that only those changes are kept, and    *}
{* its file time is restored so that the IDE doesn't see an external change.  *}
{*                                                                            *}
{* Tools > DFM Noise Filter: enable/disable, log level, saving forms that      *}
{* only have IDE noise, tracking already open forms, reloading the settings.  *}
{* Settings: HKCU\Software\DfmNoiseFilter                                     *}
{*                                                                            *}
{******************************************************************************}

unit DfmNoiseFilterReg;

interface

procedure Register;

implementation

uses
  Winapi.Windows, Winapi.ShellAPI, System.SysUtils, System.Classes, System.Contnrs,
  System.IOUtils, System.StrUtils, System.Win.Registry, Vcl.Menus, Vcl.ExtCtrls, Vcl.Forms, ToolsAPI, DesignIntf,
  DfmText, DfmMerge, DprGuard;

const
  sGroupName = 'DFM Filter';
  sRegKey = 'Software\DfmNoiseFilter';

  // Opening a form doesn't end at once: TdxLayoutControl positions its controls,
  // TdxBarManager reorganizes its items, ... Designer notifications during this
  // time are not user edits, and the baseline is taken again when it's over.
  cSettleMs = 5000;

  // A designer notification counts as a user edit only if there was keyboard or
  // mouse input this recently.
  cUserInputMs = 2000;

  // Forms that only have IDE noise are saved silently (the file doesn't change)
  // so that the IDE doesn't ask to save them when they are closed.
  cAutoSaveCheckMs = 2000;
  cAutoSaveMinIntervalMs = 10000; // per form
  cAutoSaveMaxInARow = 3;         // per form, without a user edit in between

  // Properties of the children of a container that the container computes,
  // kept as in the file: 'Class=Prop,Prop;Class=Prop'
  sDefaultManagedProps =
    'TdxLayoutControl=Left,Top,Width,Height,TabOrder,ExplicitLeft,ExplicitTop,ExplicitWidth,ExplicitHeight';

type
  TLogLevel = (llQuiet, llNormal, llDetailed, llDiagnostic);

const
  cLogLevelNames: array[TLogLevel] of string = (
    'Log: errors only',
    'Log: one line per save',
    'Log: detailed',
    'Log: diagnostic (everything + copies of the files)');

type
  TFormTracker = class;
  TParkedForm = class;

  TDfmNoiseFilter = class(TObject)
  private
    FTrackers: TObjectList; // not owned: trackers are reference counted by the IDE
    FDesignNotification: IDesignNotification;
    FIDENotifierIndex: Integer;
    FMenuRoot: TMenuItem;
    FMenuEnabled: TMenuItem;
    FMenuAutoSave: TMenuItem;
    FMenuDpr: TMenuItem;
    FDprGuard: TDprGuard;
    FProtectDpr: Boolean;
    FMenuLog: array[TLogLevel] of TMenuItem;
    FAutoSaveTimer: TTimer;
    FOpenSettleTimer: TTimer; // takes the baselines again when forms finished opening
    FLogFileName: string;
    FWarnedUnresolved: TStringList;
    FEditCounter: Integer;   // designer edits in any form (Object Inspector, insert, delete, ...)
    FLastOpenTick: Cardinal; // last time a designer was opened
    // settings
    FEnabled: Boolean;
    FLogLevel: TLogLevel;
    FAutoSave: Boolean;
    FManagedProps: string;
    FPopupHooks: TObjectList; // owned: TPopupHook
    FHookedFormCount: Integer;
    FParked: TObjectList;     // owned: TParkedForm
    procedure CheckParked;
    procedure CreateMenu;
    procedure HookEditorMenus;
    procedure CloseAll(AllFiles: Boolean);
    procedure MenuCloseAllPagesClick(Sender: TObject);
    function AddMenu(Parent: TMenuItem; const Caption: string; Handler: TNotifyEvent;
      Tag: Integer = 0): TMenuItem;
    procedure UpdateMenu;
    procedure MenuEnabledClick(Sender: TObject);
    procedure MenuAutoSaveClick(Sender: TObject);
    procedure MenuDprClick(Sender: TObject);
    procedure UpdateDprGuard;
    procedure DprLog(const Msg: string; Level: TDprLogLevel);
    procedure SetLogLevel(Level: TLogLevel);
    procedure MenuLogQuietClick(Sender: TObject);
    procedure MenuLogNormalClick(Sender: TObject);
    procedure MenuLogDetailedClick(Sender: TObject);
    procedure MenuLogDiagnosticClick(Sender: TObject);
    procedure MenuTrackOpenClick(Sender: TObject);
    procedure MenuReloadClick(Sender: TObject);
    procedure MenuOpenLogClick(Sender: TObject);
    procedure MenuCloseAllClick(Sender: TObject);
    procedure AutoSaveTimer(Sender: TObject);
    procedure OpenSettleTimer(Sender: TObject);
    procedure LoadSettings;
    procedure SaveSettings;
  public
    constructor Create;
    destructor Destroy; override;
    function FindTracker(const ImplFileName: string): TFormTracker;
    function FindModule(const FileName: string): IOTAModule;
    function TrackModule(const Module: IOTAModule; const Reason: string): Boolean;
    procedure TrackOpenModules;
    procedure DesignerOpened(const ImplFileName, FormFileName: string; Resurrecting: Boolean);
    procedure DesignerEdited(const ADesigner: IDesigner; const What: string; AItem: TPersistent = nil);
    procedure ApplyManagedProps(Changes: TDfmChangeSet);
    procedure FormOpening;
    function FindParked(const FormFileName: string): TParkedForm;
    procedure Park(const FormFileName: string; const Original, Baseline: AnsiString);
    procedure TextSaved(const FormFileName: string);
    procedure ReadParkedText(const FormFileName: string);
    procedure DprFormRenamed;

    procedure Log(const Msg: string; Show: Boolean = False); // always
    procedure Info(const Msg: string);  // normal and up
    procedure Debug(const Msg: string); // detailed and up
    procedure Dump(const FileName: string; const Text: AnsiString); // diagnostic

    property Enabled: Boolean read FEnabled;
    property LogLevel: TLogLevel read FLogLevel;
  end;

  { Adds "Close All" to the editor tab menu (right click on a tab). }
  TPopupHook = class(TComponent)
  private
    FPopup: TPopupMenu;
    FOldOnPopup: TNotifyEvent;
    FItem: TMenuItem;
    FLogged: Boolean;
    procedure DoPopup(Sender: TObject);
  protected
    procedure Notification(AComponent: TComponent; Operation: TOperation); override;
  public
    constructor CreateHook(APopup: TPopupMenu);
    destructor Destroy; override;
    property Popup: TPopupMenu read FPopup;
  end;

  { State of a form whose designer was closed while its .dfm is open as text
    (View as Text / Alt+F12): saves of the text are filtered with it, and the
    designer takes it back when the form is shown again. }
  TParkedForm = class(TObject)
  public
    FormFileName: string;
    Original: AnsiString; // .dfm on disk without the IDE noise
    Baseline: AnsiString; // the same form as the IDE writes it
    TextBaseline: AnsiString; // the text when the text view was opened
    LastText: AnsiString;     // the text the last time it was read
    Tick: Cardinal;       // when the designer was closed
    Module: IOTAModule;   // module with the text editor, when found
    NotifierIndex: Integer;
    destructor Destroy; override;
    procedure Unwatch;
  end;

  { Module notifier of the text editor of a parked form. }
  TTextWatcher = class(TNotifierObject, IOTANotifier, IOTAModuleNotifier)
  private
    FFormFileName: string;
  public
    procedure AfterSave;
    procedure Destroyed;
    function CheckOverwrite: Boolean;
    procedure ModuleRenamed(const NewName: string);
  end;

  { Only forwards renames and activation. A separate object on purpose:
    IOTAFormNotifier is also an IOTANotifier, and its AfterSave must not run the
    merge (it may be called before the module has written the .dfm). }
  TFormNotifier = class(TNotifierObject, IOTANotifier, IOTAFormNotifier)
  private
    FTracker: TFormTracker;
  public
    procedure FormActivated;
    procedure FormSaving;
    procedure ComponentRenamed(ComponentHandle: TOTAHandle; const OldName, NewName: string);
    procedure Destroyed;
  end;

  TFormTracker = class(TNotifierObject, IOTANotifier, IOTAModuleNotifier)
  private
    FFilter: TDfmNoiseFilter;
    FImplFileName: string;
    FFormFileName: string;
    FOriginal: AnsiString;  // .dfm on disk when opened / after our last save
    FBaseline: AnsiString;  // form as the IDE saw it when opened / last saved
    FChanges: TDfmChangeSet;
    FModule: IOTAModule;
    FFormEditor: IOTAFormEditor;
    FModuleNotifierIndex: Integer;
    FFormNotifierIndex: Integer;
    FFormNotifier: TFormNotifier;
    FTouched: Boolean;              // its designer was edited since the baseline
    FIgnoredEdit: Boolean;          // a notification without user input was ignored since the baseline
    FShownTick: Cardinal;           // first time the form was shown in the designer (0 = not yet)
    FViewedAsText: Boolean;         // the .dfm was opened as text (Alt+F12) since the baseline
    FPremarked: Boolean;            // FChanges has the edits made as text before the designer came back
    FEditCounterAtBaseline: Integer;
    FSettleTimer: TTimer;
    FSilentSave: Boolean;           // AfterSave of a save we started
    FLastAutoSaveTick: Cardinal;
    FAutoSavesInARow: Integer;
    procedure SettleTimer(Sender: TObject);
    procedure Detach;
    procedure Gone(FormEditorGone: Boolean);
    function Name: string;
    function SourceModified: Boolean;
  public
    constructor Create(AFilter: TDfmNoiseFilter; const AModule: IOTAModule;
      const AFormEditor: IOTAFormEditor; const AFormFileName: string);
    destructor Destroy; override;
    procedure Reset;
    procedure Attach;
    procedure DesignerReopened;
    procedure RefreshBaseline(const Reason: string);
    function OnlyNoise: Boolean;
    function OnlyNoiseNow: Boolean;
    function SameAsBaseline(const Text: AnsiString): Boolean;
    procedure FirstShown;
    function HasTextView: Boolean;
    procedure AutoSave;

    { IOTANotifier }
    procedure AfterSave;
    procedure Destroyed;
    { IOTAModuleNotifier }
    function CheckOverwrite: Boolean;
    procedure ModuleRenamed(const NewName: string);

    procedure ComponentRenamed(const OldName, NewName: string);
    property ImplFileName: string read FImplFileName;
  end;

  TIDENotifier = class(TNotifierObject, IOTANotifier, IOTAIDENotifier)
  public
    procedure FileNotification(NotifyCode: TOTAFileNotification; const FileName: string;
      var Cancel: Boolean);
    procedure BeforeCompile(const Project: IOTAProject; var Cancel: Boolean);
    procedure AfterCompile(Succeeded: Boolean);
  end;

  TDesignNotification = class(TInterfacedObject, IDesignNotification)
  public
    procedure ItemDeleted(const ADesigner: IDesigner; AItem: TPersistent);
    procedure ItemInserted(const ADesigner: IDesigner; AItem: TPersistent);
    procedure ItemsModified(const ADesigner: IDesigner);
    procedure SelectionChanged(const ADesigner: IDesigner; const ASelection: IDesignerSelections);
    procedure DesignerOpened(const ADesigner: IDesigner; AResurrecting: Boolean);
    procedure DesignerClosed(const ADesigner: IDesigner; AGoingDormant: Boolean);
  end;

var
  Filter: TDfmNoiseFilter;

{ Helpers }

function FindFormEditor(const Module: IOTAModule): IOTAFormEditor;
var
  I: Integer;
begin
  Result := nil;
  if Module <> nil then
    for I := 0 to Module.GetModuleFileCount - 1 do
      if Supports(Module.GetModuleFileEditor(I), IOTAFormEditor, Result) then
        Exit;
end;

{ Text of the editor of FileName in Module (UTF-8, as the editor keeps it). }
function ReadEditorText(const Module: IOTAModule; const FileName: string): AnsiString;
const
  ChunkSize = 64 * 1024;
var
  I, Count, Position: Integer;
  Editor: IOTAEditor;
  Source: IOTASourceEditor;
  Reader: IOTAEditReader;
begin
  Result := '';
  if Module = nil then
    Exit;
  try
    for I := 0 to Module.GetModuleFileCount - 1 do
    begin
      Editor := Module.GetModuleFileEditor(I);
      if Supports(Editor, IOTASourceEditor, Source) and SameText(Editor.FileName, FileName) then
      begin
        Reader := Source.CreateReader;
        Position := 0;
        repeat
          SetLength(Result, Position + ChunkSize);
          Count := Reader.GetText(Position, PAnsiChar(Result) + Position, ChunkSize);
          Inc(Position, Count);
        until Count < ChunkSize;
        SetLength(Result, Position);
        Exit;
      end;
    end;
  except
    Result := '';
  end;
end;

{ Modules the form references that aren't loaded (e.g. ImagesModule when the
  active project doesn't contain it). Saving such a form makes the IDE ask
  "Module X links to module Y which cannot be found...". }
function UnresolvedModules(const FormEditor: IOTAFormEditor): string;
var
  NTA: INTAFormEditor;
  Root: TComponent;
  Names: TStringList;
begin
  Result := '';
  if not Supports(FormEditor, INTAFormEditor, NTA) or (NTA.FormDesigner = nil) then
    Exit;
  Root := NTA.FormDesigner.Root;
  if Root = nil then
    Exit;
  Names := TStringList.Create;
  try
    GetFixupReferenceNames(Root, Names);
    Names.Delimiter := ',';
    Names.StrictDelimiter := True;
    Result := Names.DelimitedText;
  finally
    Names.Free;
  end;
end;

type
  TMethodNamer = class(TObject)
  public
    Designer: IDesigner;
    procedure FindMethodName(Writer: TWriter; AMethod: TMethod; var MethodName: string);
  end;

procedure TMethodNamer.FindMethodName(Writer: TWriter; AMethod: TMethod; var MethodName: string);
begin
  try
    MethodName := Designer.GetMethodName(AMethod);
  except
    MethodName := '';
  end;
end;

{ The form in the designer as DFM text; '' if it can't be read. Never raises
  and never makes the IDE show a dialog: the form is written directly with a
  TWriter (event names from the designer), not with GetFormResource, which
  validates the form like a save does (missing modules, missing methods, ...).
  The text is written without ancestor (every property, inherited or not), so
  it is only compared with other texts from this function, never with files. }
function GetFormText(const FormEditor: IOTAFormEditor): AnsiString;
var
  NTA: INTAFormEditor;
  Designer: IDesigner;
  Root: TComponent;
  Binary, Text: TMemoryStream;
  Writer: TWriter;
  Namer: TMethodNamer;
begin
  Result := '';
  if not Supports(FormEditor, INTAFormEditor, NTA) then
    Exit;
  try
    Designer := NTA.FormDesigner;
    if Designer = nil then
      Exit;
    Root := Designer.Root;
    if Root = nil then
      Exit;
    Binary := TMemoryStream.Create;
    Text := TMemoryStream.Create;
    Namer := TMethodNamer.Create;
    try
      Namer.Designer := Designer;
      Writer := TWriter.Create(Binary, 4096);
      try
        Writer.OnFindMethodName := Namer.FindMethodName;
        Writer.WriteDescendent(Root, nil);
      finally
        Writer.Free; // flushes
      end;
      Binary.Position := 0;
      ObjectBinaryToText(Binary, Text);
      SetLength(Result, Text.Size);
      if Text.Size > 0 then
        Move(Text.Memory^, Result[1], Text.Size);
    finally
      Namer.Free;
      Text.Free;
      Binary.Free;
    end;
  except
    Result := '';
  end;
end;

function TicksSince(Tick: Cardinal): Cardinal;
begin
  Result := GetTickCount - Tick;
end;

{ Last keyboard/mouse input in the system (GetTickCount based). }
function LastUserInputTick: Cardinal;
var
  Info: TLastInputInfo;
begin
  Info.cbSize := SizeOf(Info);
  if GetLastInputInfo(Info) then
    Result := Info.dwTime
  else
    Result := GetTickCount; // unknown: assume there was input
end;

type
  TPersistentAccess = class(TPersistent);

{ False only if Item clearly belongs to another root (form/data module).
  An item without owner counts as Root's: when a component is deleted, the VCL
  removes it from its owner before the designer is notified. }
function BelongsTo(Item: TPersistent; Root: TComponent): Boolean;
var
  P, Last: TPersistent;
  Guard: Integer;
begin
  Result := True;
  if (Root = nil) or (Item = nil) then
    Exit;
  P := Item;
  Last := nil;
  Guard := 0;
  while (P <> nil) and (Guard < 100) do
  begin
    if P = Root then
      Exit(True);
    Last := P;
    if P is TComponent then
      P := TComponent(P).Owner
    else
      P := TPersistentAccess(P).GetOwner;
    Inc(Guard);
  end;
  // the chain ended: at the item itself (no owner, e.g. being deleted) -> ours;
  // at another top level component -> another form
  Result := Last = Item;
end;

{ TDfmNoiseFilter }

constructor TDfmNoiseFilter.Create;
begin
  inherited Create;
  FTrackers := TObjectList.Create(False);
  FPopupHooks := TObjectList.Create(True);
  FParked := TObjectList.Create(True);
  FWarnedUnresolved := TStringList.Create;
  FIDENotifierIndex := -1;
  FLogFileName := TPath.Combine(TPath.Combine(TPath.GetTempPath, 'DfmNoiseFilter'), 'DfmNoiseFilter.log');
  ForceDirectories(ExtractFilePath(FLogFileName));
  LoadSettings;
  CreateMenu;
  FDesignNotification := TDesignNotification.Create;
  RegisterDesignNotification(FDesignNotification);
  FIDENotifierIndex := (BorlandIDEServices as IOTAServices).AddNotifier(TIDENotifier.Create);
  FAutoSaveTimer := TTimer.Create(nil);
  FAutoSaveTimer.Interval := cAutoSaveCheckMs;
  FAutoSaveTimer.OnTimer := AutoSaveTimer;
  FAutoSaveTimer.Enabled := True;
  FOpenSettleTimer := TTimer.Create(nil);
  FOpenSettleTimer.Interval := cSettleMs + 500;
  FOpenSettleTimer.OnTimer := OpenSettleTimer;
  FOpenSettleTimer.Enabled := False;
  Info(Format('DFM Noise Filter loaded (enabled: %s, log file: %s)',
    [BoolToStr(FEnabled, True), FLogFileName]));
  Debug('managed properties: ' + FManagedProps);
  // forms restored with the desktop before the package was loaded
  TThread.ForceQueue(nil,
    procedure
    begin
      if Filter <> nil then
      begin
        Filter.TrackOpenModules;
        Filter.HookEditorMenus;
        Filter.UpdateDprGuard;
      end;
    end);
end;

destructor TDfmNoiseFilter.Destroy;
var
  I: Integer;
begin
  FreeAndNil(FAutoSaveTimer);
  FreeAndNil(FOpenSettleTimer);
  FreeAndNil(FDprGuard);
  FreeAndNil(FPopupHooks); // restores the menus
  FreeAndNil(FParked);     // removes the text watchers
  UnregisterDesignNotification(FDesignNotification);
  FDesignNotification := nil;
  if FIDENotifierIndex >= 0 then
    (BorlandIDEServices as IOTAServices).RemoveNotifier(FIDENotifierIndex);
  for I := FTrackers.Count - 1 downto 0 do
    TFormTracker(FTrackers[I]).Detach; // the IDE releases them
  FTrackers.Free;
  FWarnedUnresolved.Free;
  FMenuRoot.Free; // frees the sub items
  inherited Destroy;
end;

{ Settings }

procedure TDfmNoiseFilter.LoadSettings;
var
  Reg: TRegistry;
  Level: Integer;
begin
  FEnabled := True;
  FLogLevel := llNormal;
  FAutoSave := False; // saving one form marks related forms as modified again
  FManagedProps := sDefaultManagedProps;
  FProtectDpr := False;
  Reg := TRegistry.Create(KEY_READ);
  try
    if Reg.OpenKeyReadOnly(sRegKey) then
    begin
      if Reg.ValueExists('Enabled') then
        FEnabled := Reg.ReadBool('Enabled');
      if Reg.ValueExists('LogLevel') then
      begin
        Level := Reg.ReadInteger('LogLevel');
        if (Level >= Ord(Low(TLogLevel))) and (Level <= Ord(High(TLogLevel))) then
          FLogLevel := TLogLevel(Level);
      end
      else if Reg.ValueExists('Verbose') and Reg.ReadBool('Verbose') then
        FLogLevel := llDetailed; // setting of the first versions
      if Reg.ValueExists('AutoSaveNoise') then
        FAutoSave := Reg.ReadBool('AutoSaveNoise');
      if Reg.ValueExists('ManagedProps') then
        FManagedProps := Reg.ReadString('ManagedProps');
      if Reg.ValueExists('ProtectDpr') then
        FProtectDpr := Reg.ReadBool('ProtectDpr');
    end;
  finally
    Reg.Free;
  end;
  SaveSettings; // so that every value can be found and edited in the registry
end;

procedure TDfmNoiseFilter.SaveSettings;
var
  Reg: TRegistry;
begin
  Reg := TRegistry.Create;
  try
    if Reg.OpenKey(sRegKey, True) then
    begin
      Reg.WriteBool('Enabled', FEnabled);
      Reg.WriteInteger('LogLevel', Ord(FLogLevel));
      Reg.WriteBool('AutoSaveNoise', FAutoSave);
      Reg.WriteString('ManagedProps', FManagedProps);
      Reg.WriteBool('ProtectDpr', FProtectDpr);
      if Reg.ValueExists('Verbose') then
        Reg.DeleteValue('Verbose');
    end;
  finally
    Reg.Free;
  end;
end;

{ 'TdxLayoutControl=Left,Top;TOther=Width' }
procedure TDfmNoiseFilter.ApplyManagedProps(Changes: TDfmChangeSet);
var
  Rules: TStringList;
  I, P: Integer;
  Rule: string;
begin
  Changes.ClearManagedProps;
  Rules := TStringList.Create;
  try
    Rules.Delimiter := ';';
    Rules.StrictDelimiter := True;
    Rules.DelimitedText := FManagedProps;
    for I := 0 to Rules.Count - 1 do
    begin
      Rule := Trim(Rules[I]);
      P := Pos('=', Rule);
      if P > 1 then
        Changes.AddManagedProps(Trim(Copy(Rule, 1, P - 1)), Copy(Rule, P + 1, MaxInt));
    end;
  finally
    Rules.Free;
  end;
end;

{ Menu: Tools > DFM Noise Filter > ... }

function TDfmNoiseFilter.AddMenu(Parent: TMenuItem; const Caption: string;
  Handler: TNotifyEvent; Tag: Integer): TMenuItem;
begin
  Result := TMenuItem.Create(Parent);
  Result.Caption := Caption;
  Result.OnClick := Handler;
  Result.Tag := Tag;
  Parent.Add(Result);
end;

procedure TDfmNoiseFilter.CreateMenu;
var
  NTAServices: INTAServices;
  ToolsMenu: TMenuItem;
  I: Integer;
  Level: TLogLevel;
  Handler: TNotifyEvent;
begin
  if not Supports(BorlandIDEServices, INTAServices, NTAServices) then
    Exit;
  ToolsMenu := nil;
  for I := 0 to NTAServices.MainMenu.Items.Count - 1 do
    if SameText(NTAServices.MainMenu.Items[I].Name, 'ToolsMenu') then
      ToolsMenu := NTAServices.MainMenu.Items[I];
  if ToolsMenu = nil then
    Exit;

  FMenuRoot := TMenuItem.Create(nil);
  FMenuRoot.Caption := 'DFM Noise Filter';
  ToolsMenu.Add(FMenuRoot);

  FMenuEnabled := AddMenu(FMenuRoot, 'Enabled', MenuEnabledClick);
  AddMenu(FMenuRoot, 'Close all forms (no "save changes?" for forms with only IDE noise)', MenuCloseAllClick);
  FMenuAutoSave := AddMenu(FMenuRoot, 'Save forms that only have IDE noise (no "save changes?" when closing)',
    MenuAutoSaveClick);
  FMenuDpr := AddMenu(FMenuRoot, 'Keep the .dpr uses clause when the IDE rewrites it ({$IFDEF}, comments)',
    MenuDprClick);
  AddMenu(FMenuRoot, '-', nil);
  for Level := Low(TLogLevel) to High(TLogLevel) do
  begin
    // one handler per level: the IDE menu may pass an action as Sender
    case Level of
      llQuiet: Handler := MenuLogQuietClick;
      llNormal: Handler := MenuLogNormalClick;
      llDetailed: Handler := MenuLogDetailedClick;
    else
      Handler := MenuLogDiagnosticClick;
    end;
    FMenuLog[Level] := AddMenu(FMenuRoot, cLogLevelNames[Level], Handler, Ord(Level));
    FMenuLog[Level].RadioItem := True;
    FMenuLog[Level].GroupIndex := 1;
  end;
  AddMenu(FMenuRoot, 'Open log file', MenuOpenLogClick);
  AddMenu(FMenuRoot, '-', nil);
  AddMenu(FMenuRoot, 'Track forms already open', MenuTrackOpenClick);
  AddMenu(FMenuRoot, 'Reload settings from the registry', MenuReloadClick);
  UpdateMenu;
end;

procedure TDfmNoiseFilter.UpdateMenu;
var
  Level: TLogLevel;
begin
  if FMenuRoot = nil then
    Exit;
  FMenuEnabled.Checked := FEnabled;
  FMenuAutoSave.Checked := FAutoSave;
  FMenuDpr.Checked := FProtectDpr;
  for Level := Low(TLogLevel) to High(TLogLevel) do
    FMenuLog[Level].Checked := Level = FLogLevel;
end;

procedure TDfmNoiseFilter.MenuEnabledClick(Sender: TObject);
begin
  FEnabled := not FEnabled;
  SaveSettings;
  UpdateMenu;
  if FEnabled then
  begin
    Log('enabled', True);
    TrackOpenModules;
  end
  else
    Log('disabled: forms are saved as the IDE writes them', True);
  UpdateDprGuard;
end;

procedure TDfmNoiseFilter.MenuAutoSaveClick(Sender: TObject);
begin
  FAutoSave := not FAutoSave;
  SaveSettings;
  UpdateMenu;
end;

procedure TDfmNoiseFilter.MenuDprClick(Sender: TObject);
begin
  FProtectDpr := not FProtectDpr;
  SaveSettings;
  UpdateMenu;
  UpdateDprGuard;
end;

{ The .dpr guard runs when the filter is enabled and the option is on. }
procedure TDfmNoiseFilter.UpdateDprGuard;
begin
  try
    if FEnabled and FProtectDpr then
    begin
      if FDprGuard = nil then
      begin
        FDprGuard := TDprGuard.Create(DprLog);
        FDprGuard.TrackProjects;
        Info('.dpr uses clause: kept when the IDE rewrites it');
      end;
    end
    else if FDprGuard <> nil then
    begin
      FreeAndNil(FDprGuard);
      Info('.dpr uses clause: not watched');
    end;
  except
    on E: Exception do
      Log('error in the .dpr guard: ' + E.Message, True);
  end;
end;

procedure TDfmNoiseFilter.DprLog(const Msg: string; Level: TDprLogLevel);
begin
  if Level = dlNormal then
    Info(Msg)
  else
    Debug(Msg);
end;

procedure TDfmNoiseFilter.DprFormRenamed;
begin
  if FDprGuard <> nil then
    FDprGuard.FormRenamed;
end;

procedure TDfmNoiseFilter.MenuLogQuietClick(Sender: TObject);
begin
  SetLogLevel(llQuiet);
end;

procedure TDfmNoiseFilter.MenuLogNormalClick(Sender: TObject);
begin
  SetLogLevel(llNormal);
end;

procedure TDfmNoiseFilter.MenuLogDetailedClick(Sender: TObject);
begin
  SetLogLevel(llDetailed);
end;

procedure TDfmNoiseFilter.MenuLogDiagnosticClick(Sender: TObject);
begin
  SetLogLevel(llDiagnostic);
end;

procedure TDfmNoiseFilter.SetLogLevel(Level: TLogLevel);
begin
  FLogLevel := Level;
  SaveSettings;
  UpdateMenu;
  Log(cLogLevelNames[FLogLevel], True);
end;

procedure TDfmNoiseFilter.MenuTrackOpenClick(Sender: TObject);
begin
  TrackOpenModules;
  Log(Format('%d forms tracked', [FTrackers.Count]), True);
end;

procedure TDfmNoiseFilter.MenuReloadClick(Sender: TObject);
var
  I: Integer;
begin
  LoadSettings;
  UpdateMenu;
  for I := 0 to FTrackers.Count - 1 do
    ApplyManagedProps(TFormTracker(FTrackers[I]).FChanges);
  HookEditorMenus;
  UpdateDprGuard;
  Log('settings reloaded; managed properties: ' + FManagedProps, True);
end;

{ Closes every tracked form: the ones that are the same as when they were
  opened (not counting what layouts compute) and whose source isn't modified
  are closed without saving and without asking; the others normally, so the
  IDE asks. Forms opened last first: descendants before their ancestors. }
procedure TDfmNoiseFilter.MenuCloseAllClick(Sender: TObject);
begin
  CloseAll(False);
end;

procedure TDfmNoiseFilter.MenuCloseAllPagesClick(Sender: TObject);
begin
  // queued: the edit window that showed the menu may go away while closing
  TThread.ForceQueue(nil,
    procedure
    begin
      if Filter <> nil then
        Filter.CloseAll(True);
    end);
end;

{ Closes the open forms; the ones with only IDE noise without asking. With
  AllFiles, then closes the other open files too (not projects). }
procedure TDfmNoiseFilter.CloseAll(AllFiles: Boolean);
var
  List: TInterfaceList;
  Pending: TStringList;
  I, Silent, Asked: Integer;
  Tracker: TFormTracker;
  Module: IOTAModule;
  ModuleServices: IOTAModuleServices;
  Canceled: Boolean;
begin
  Silent := 0;
  Asked := 0;
  Canceled := False;
  if AllFiles then
    Info('Close all')
  else
    Info('Close all forms');
  try
    List := TInterfaceList.Create;
    try
      for I := FTrackers.Count - 1 downto 0 do
        List.Add(TFormTracker(FTrackers[I])); // keeps them alive while closing
      for I := 0 to List.Count - 1 do
      begin
        Tracker := TFormTracker(IInterface(List[I]) as TObject);
        Module := Tracker.FModule;
        if Module = nil then
          Continue; // already closed (e.g. with a descendant)
        try
          if Tracker.OnlyNoiseNow then
          begin
            Debug(Format('%s: closed without saving (only IDE noise)', [Tracker.Name]));
            if Module.CloseModule(True) then
              Inc(Silent);
          end
          else
          begin
            Debug(Format('%s: closed normally (the IDE may ask to save it)', [Tracker.Name]));
            if Module.Close then
              Inc(Asked)
            else
            begin
              Canceled := True; // the user canceled
              Break;
            end;
          end;
        except
          on E: Exception do
            Log(Format('%s: error while closing: %s', [Tracker.Name, E.Message]));
        end;
      end;
    finally
      List.Free;
    end;

    // forms that weren't tracked: closing one can close others, so the list of
    // file names is taken first and each module looked up again
    if not Canceled and Supports(BorlandIDEServices, IOTAModuleServices, ModuleServices) then
    begin
      Pending := TStringList.Create;
      try
        for I := 0 to ModuleServices.ModuleCount - 1 do
          if FindFormEditor(ModuleServices.Modules[I]) <> nil then
            Pending.Add(ModuleServices.Modules[I].FileName);
        for I := Pending.Count - 1 downto 0 do
        begin
          Module := ModuleServices.FindModule(Pending[I]);
          if Module = nil then
            Continue;
          try
            Debug(Format('%s: closed normally (not tracked)', [ExtractFileName(Pending[I])]));
            if Module.Close then
              Inc(Asked)
            else
            begin
              Canceled := True;
              Break;
            end;
          except
            on E: Exception do
              Log(Format('%s: error while closing: %s', [ExtractFileName(Pending[I]), E.Message]));
          end;
        end;
      finally
        Pending.Free;
      end;
    end;

    // the other files (units without form, text files, ...), not projects
    if AllFiles and not Canceled and Supports(BorlandIDEServices, IOTAModuleServices, ModuleServices) then
    begin
      Pending := TStringList.Create;
      try
        for I := 0 to ModuleServices.ModuleCount - 1 do
        begin
          Module := ModuleServices.Modules[I];
          if not Supports(Module, IOTAProject) and not Supports(Module, IOTAProjectGroup) and
            (Module.GetModuleFileCount > 0) then
            Pending.Add(Module.FileName);
        end;
        for I := Pending.Count - 1 downto 0 do
        begin
          Module := ModuleServices.FindModule(Pending[I]);
          if Module = nil then
            Continue;
          try
            if not Module.Close then
              Break;
          except
            on E: Exception do
              Log(Format('%s: error while closing: %s', [ExtractFileName(Pending[I]), E.Message]));
          end;
        end;
      finally
        Pending.Free;
      end;
    end;
  except
    on E: Exception do
      Log('Close all: error: ' + E.Message, True);
  end;
  Info(Format('Close all: %d forms closed without asking (only IDE noise), %d closed normally',
    [Silent, Asked]));
end;

{ Text view (View as Text / Alt+F12) }

function TDfmNoiseFilter.FindParked(const FormFileName: string): TParkedForm;
var
  I: Integer;
begin
  if FParked <> nil then
    for I := 0 to FParked.Count - 1 do
      if SameText(TParkedForm(FParked[I]).FormFileName, FormFileName) then
        Exit(TParkedForm(FParked[I]));
  Result := nil;
end;

procedure TDfmNoiseFilter.Park(const FormFileName: string; const Original, Baseline: AnsiString);
var
  Parked: TParkedForm;
begin
  if FParked = nil then
    Exit;
  Parked := FindParked(FormFileName);
  if Parked <> nil then
    FParked.Remove(Parked);
  Parked := TParkedForm.Create;
  Parked.FormFileName := FormFileName;
  Parked.Original := Original;
  Parked.Baseline := Baseline;
  Parked.Tick := GetTickCount;
  Parked.NotifierIndex := -1;
  FParked.Add(Parked);
end;

{ For the forms whose designer was closed: find the text editor of the .dfm
  and watch its saves. When there's none after a while, the form was closed. }
procedure TDfmNoiseFilter.CheckParked;
var
  I, J, K: Integer;
  Parked: TParkedForm;
  ModuleServices: IOTAModuleServices;
  Module: IOTAModule;
  Editor: IOTAEditor;
  Watcher: TTextWatcher;
  Found: Boolean;
begin
  if (FParked = nil) or (FParked.Count = 0) or
     not Supports(BorlandIDEServices, IOTAModuleServices, ModuleServices) then
    Exit;
  try
    for I := FParked.Count - 1 downto 0 do
    begin
      Parked := TParkedForm(FParked[I]);
      if Parked.Module <> nil then
      begin
        ReadParkedText(Parked.FormFileName); // keeps the latest edits
        Continue;
      end;
      Found := False;
      for J := 0 to ModuleServices.ModuleCount - 1 do
      begin
        Module := ModuleServices.Modules[J];
        for K := 0 to Module.GetModuleFileCount - 1 do
        begin
          Editor := Module.GetModuleFileEditor(K);
          if Supports(Editor, IOTASourceEditor) and SameText(Editor.FileName, Parked.FormFileName) then
          begin
            Watcher := TTextWatcher.Create;
            Watcher.FFormFileName := Parked.FormFileName;
            Parked.Module := Module;
            Parked.NotifierIndex := Module.AddNotifier(Watcher);
            Parked.TextBaseline := ReadEditorText(Module, Parked.FormFileName);
            Parked.LastText := Parked.TextBaseline;
            Found := True;
            Debug(Format('%s: open as text, its saves are filtered', [ExtractFileName(Parked.FormFileName)]));
            Break;
          end;
        end;
        if Found then
          Break;
      end;
      if not Found and (TicksSince(Parked.Tick) > 10000) then
        FParked.Delete(I); // closed
    end;
  except
    on E: Exception do
      Log('error while looking for the text view: ' + E.Message);
  end;
end;

procedure TDfmNoiseFilter.ReadParkedText(const FormFileName: string);
var
  Parked: TParkedForm;
  Text: AnsiString;
begin
  Parked := FindParked(FormFileName);
  if (Parked = nil) or (Parked.Module = nil) then
    Exit;
  Text := ReadEditorText(Parked.Module, Parked.FormFileName);
  if IsTextDfm(Text) then
    Parked.LastText := Text;
end;

{ The .dfm was saved from the text editor: the text has the IDE noise of the
  designer it came from plus the user's edits. The edits are what differs from
  the baseline. }
procedure TDfmNoiseFilter.TextSaved(const FormFileName: string);
var
  Parked: TParkedForm;
  Written, Saved, Merged: AnsiString;
  Changes: TDfmChangeSet;
  Tagged, Lines: TStringList;
  Stats: TDfmMergeStats;
  FileTime: TDateTime;
  I: Integer;
  Name: string;
begin
  Parked := FindParked(FormFileName);
  if (Parked = nil) or not FEnabled then
    Exit;
  Name := ExtractFileName(FormFileName);
  try
    Written := ReadFileBytes(FormFileName);
    if not IsTextDfm(Written) or (Written = Parked.Original) then
      Exit;
    Debug(Format('%s: saved as text', [Name]));
    Saved := Written; // the encoding is the IDE's: kept as it wrote it
    Changes := TDfmChangeSet.Create;
    Tagged := TStringList.Create;
    Lines := TStringList.Create;
    try
      ApplyManagedProps(Changes);
      // the text view writes the form its own way: compared with the text as
      // it was when opened, only the edits differ
      if Parked.TextBaseline <> '' then
        ComputeDfmChanges(Parked.TextBaseline, Saved, Changes)
      else
        ComputeDfmChanges(Parked.Baseline, Saved, Changes);
      Debug(Format('%s: changes kept: %s', [Name, Changes.Summary]));
      Merged := MergeDfmText(Parked.Original, Saved, Changes, Tagged, Stats);
      Dump(Name + '.1-original.dfm', Parked.Original);
      Dump(Name + '.2-baseline.dfm', Parked.Baseline);
      Dump(Name + '.2-text-baseline.dfm', Parked.TextBaseline);
      Dump(Name + '.4-saved-as-text.dfm', Written);
      Dump(Name + '.5-merged.dfm', Merged);
      if Merged <> Written then
      begin
        FileTime := TFile.GetLastWriteTime(FormFileName);
        WriteFileBytes(FormFileName, Merged);
        TFile.SetLastWriteTime(FormFileName, FileTime);
        Info(Format('%s (saved as text): %d IDE changes discarded, %d changes kept',
          [Name, Stats.Discarded, Stats.PropsFromSaved]));
        if FLogLevel >= llDetailed then
        begin
          FormatDfmMergeLog(Tagged, Lines, FLogLevel < llDiagnostic);
          for I := 0 to Lines.Count - 1 do
            Log('    ' + Lines[I]);
        end;
      end
      else
        Debug(Format('%s: nothing to discard', [Name]));
      // the file on disk now is the new reference; the text baseline stays, so
      // the edits made as text are still known when the designer comes back
      Parked.Original := Merged;
      Parked.LastText := Saved;
    finally
      Lines.Free;
      Tagged.Free;
      Changes.Free;
    end;
  except
    on E: Exception do
      Log(Format('%s: error, file saved as written by the IDE: %s', [Name, E.Message]), True);
  end;
end;

{ TParkedForm }

destructor TParkedForm.Destroy;
begin
  Unwatch;
  inherited Destroy;
end;

procedure TParkedForm.Unwatch;
var
  M: IOTAModule;
  Index: Integer;
begin
  M := Module;
  Index := NotifierIndex;
  Module := nil;
  NotifierIndex := -1;
  if (M <> nil) and (Index >= 0) then
    try
      M.RemoveNotifier(Index);
    except
    end;
end;

{ TTextWatcher }

procedure TTextWatcher.AfterSave;
begin
  if Filter <> nil then
    Filter.TextSaved(FFormFileName);
end;

procedure TTextWatcher.Destroyed;
var
  Parked: TParkedForm;
begin
  // the module with the text is closing: forget the notifier, the IDE drops it
  if Filter = nil then
    Exit;
  Parked := Filter.FindParked(FFormFileName);
  if Parked <> nil then
  begin
    Parked.Module := nil;
    Parked.NotifierIndex := -1;
    Parked.Tick := GetTickCount; // looked for again, then forgotten
  end;
end;

function TTextWatcher.CheckOverwrite: Boolean;
begin
  Result := True;
end;

procedure TTextWatcher.ModuleRenamed(const NewName: string);
begin
end;

{ Editor tab menu }

procedure TDfmNoiseFilter.HookEditorMenus;

  function Hooked(Popup: TPopupMenu): Boolean;
  var
    I: Integer;
  begin
    for I := 0 to FPopupHooks.Count - 1 do
      if TPopupHook(FPopupHooks[I]).Popup = Popup then
        Exit(True);
    Result := False;
  end;

  procedure Scan(Owner: TComponent; Depth: Integer);
  var
    I: Integer;
    C: TComponent;
  begin
    for I := 0 to Owner.ComponentCount - 1 do
    begin
      C := Owner.Components[I];
      if (C is TPopupMenu) and not Hooked(TPopupMenu(C)) then
        FPopupHooks.Add(TPopupHook.CreateHook(TPopupMenu(C)))
      else if (Depth < 4) and (C.ComponentCount > 0) then
        Scan(C, Depth + 1);
    end;
  end;

var
  I: Integer;
begin
  if FPopupHooks = nil then
    Exit;
  try
    // drop hooks of menus that were destroyed
    for I := FPopupHooks.Count - 1 downto 0 do
      if TPopupHook(FPopupHooks[I]).Popup = nil then
        FPopupHooks.Delete(I);
    // the tab menu belongs to the edit windows
    for I := 0 to Screen.FormCount - 1 do
      if SameText(Screen.Forms[I].ClassName, 'TEditWindow') then
        Scan(Screen.Forms[I], 0);
    FHookedFormCount := Screen.FormCount;
    Debug(Format('editor menus hooked: %d', [FPopupHooks.Count]));
  except
    on E: Exception do
      Log('error while hooking the editor menus: ' + E.Message);
  end;
end;

{ TPopupHook }

constructor TPopupHook.CreateHook(APopup: TPopupMenu);
begin
  inherited Create(nil);
  FPopup := APopup;
  FPopup.FreeNotification(Self);
  FOldOnPopup := FPopup.OnPopup;
  FPopup.OnPopup := DoPopup;
end;

destructor TPopupHook.Destroy;
var
  Current: TNotifyEvent;
begin
  if FItem <> nil then
  begin
    FItem.RemoveFreeNotification(Self);
    FreeAndNil(FItem);
  end;
  if FPopup <> nil then
  begin
    Current := FPopup.OnPopup;
    if TMethod(Current).Data = Pointer(Self) then
      FPopup.OnPopup := FOldOnPopup;
    FPopup.RemoveFreeNotification(Self);
    FPopup := nil;
  end;
  inherited Destroy;
end;

procedure TPopupHook.Notification(AComponent: TComponent; Operation: TOperation);
begin
  inherited Notification(AComponent, Operation);
  if Operation = opRemove then
  begin
    if AComponent = FItem then
      FItem := nil;
    if AComponent = FPopup then
    begin
      FPopup := nil;
      FItem := nil;
    end;
  end;
end;

procedure TPopupHook.DoPopup(Sender: TObject);

  function IsCloseOthers(Item: TMenuItem): Boolean;
  begin
    Result := (Item.ShortCut = ShortCut(VK_F4, [ssShift, ssCtrl])) or
      SameText(StripHotkey(Item.Caption), 'All Other Pages');
  end;

  function FindCloseOthers(Parent: TMenuItem): TMenuItem;
  var
    I: Integer;
  begin
    for I := 0 to Parent.Count - 1 do
    begin
      if Parent.Items[I] = FItem then
        Continue;
      if IsCloseOthers(Parent.Items[I]) then
        Exit(Parent.Items[I]);
      Result := FindCloseOthers(Parent.Items[I]);
      if Result <> nil then
        Exit;
    end;
    Result := nil;
  end;

  function Describe(Parent: TMenuItem): string;
  var
    I: Integer;
  begin
    Result := '';
    for I := 0 to Parent.Count - 1 do
    begin
      Result := Result + Format(' [%s "%s"]', [Parent.Items[I].Name, StripHotkey(Parent.Items[I].Caption)]);
      if Parent.Items[I].Count > 0 then
        Result := Result + ' {' + Describe(Parent.Items[I]) + ' }';
    end;
  end;

var
  Items, Others, Anchor: TMenuItem;
  I: Integer;
begin
  // the IDE rebuilds this menu in its own OnPopup and counts on finding it as
  // it left it: take our item out first, it goes back in afterwards
  if (FItem <> nil) and (FItem.Parent <> nil) then
    try
      FItem.Parent.Remove(FItem);
    except
      FItem := nil;
    end;
  if Assigned(FOldOnPopup) then
    FOldOnPopup(Sender);
  if (Filter = nil) or (FPopup = nil) then
    Exit;
  try
    Items := FPopup.Items;
    Others := FindCloseOthers(Items);
    if (Filter.LogLevel = llDiagnostic) and not FLogged then
    begin
      FLogged := True;
      Filter.Debug(Format('editor menu %s (tab menu: %s):%s',
        [FPopup.Name, BoolToStr(Others <> nil, True), Describe(Items)]));
    end;
    if Others = nil then
    begin
      if FItem <> nil then
        FItem.Visible := False;
      Exit;
    end;
    // right after "Close Page", or else after the "Close" submenu
    Anchor := nil;
    for I := 0 to Items.Count - 1 do
      if (Items[I] <> FItem) and ((Items[I].ShortCut = ShortCut(VK_F4, [ssCtrl])) or
        SameText(StripHotkey(Items[I].Caption), 'Close Page')) then
      begin
        Anchor := Items[I];
        Break;
      end;
    if Anchor = nil then
    begin
      Anchor := Others;
      while (Anchor.Parent <> nil) and (Anchor.Parent <> Items) do
        Anchor := Anchor.Parent;
      if Anchor.Parent <> Items then
        Exit;
    end;
    if FItem = nil then
    begin
      FItem := TMenuItem.Create(nil);
      FItem.Caption := 'Close All';
      FItem.Hint := 'Closes all files; forms with only IDE noise are closed without asking (DFM Noise Filter)';
      FItem.OnClick := Filter.MenuCloseAllPagesClick;
      FItem.FreeNotification(Self);
    end;
    FItem.Visible := True;
    if (FItem.Parent <> Items) or (Items.IndexOf(FItem) <> Items.IndexOf(Anchor) + 1) then
    begin
      if FItem.Parent <> nil then
        FItem.Parent.Remove(FItem);
      Items.Insert(Items.IndexOf(Anchor) + 1, FItem);
    end;
  except
    on E: Exception do
      Filter.Log('error in the editor menu: ' + E.Message);
  end;
end;

procedure TDfmNoiseFilter.MenuOpenLogClick(Sender: TObject);
begin
  if FileExists(FLogFileName) then
    ShellExecute(0, 'open', PChar(FLogFileName), nil, nil, SW_SHOWNORMAL);
end;

{ Log }

procedure TDfmNoiseFilter.Log(const Msg: string; Show: Boolean);
var
  Services: IOTAMessageServices;
  Group: IOTAMessageGroup;
begin
  try
    TFile.AppendAllText(FLogFileName,
      FormatDateTime('yyyy-mm-dd hh:nn:ss.zzz ', Now) + Msg + sLineBreak, TEncoding.UTF8);
  except
    // never fail because of the log file
  end;
  if not Supports(BorlandIDEServices, IOTAMessageServices, Services) then
    Exit;
  Group := Services.GetGroup(sGroupName);
  if Group = nil then
    Group := Services.AddMessageGroup(sGroupName);
  Services.AddTitleMessage(Msg, Group);
  if Show then
    Services.ShowMessageView(Group);
end;

procedure TDfmNoiseFilter.Info(const Msg: string);
begin
  if FLogLevel >= llNormal then
    Log(Msg);
end;

procedure TDfmNoiseFilter.Debug(const Msg: string);
begin
  if FLogLevel >= llDetailed then
    Log('  [debug] ' + Msg);
end;

procedure TDfmNoiseFilter.Dump(const FileName: string; const Text: AnsiString);
var
  Dir: string;
begin
  if FLogLevel < llDiagnostic then
    Exit;
  try
    Dir := TPath.Combine(TPath.GetTempPath, 'DfmNoiseFilter');
    ForceDirectories(Dir);
    WriteFileBytes(TPath.Combine(Dir, FileName), Text);
  except
    // diagnostics only
  end;
end;

{ Tracking }

function TDfmNoiseFilter.FindTracker(const ImplFileName: string): TFormTracker;
var
  I: Integer;
begin
  for I := 0 to FTrackers.Count - 1 do
  begin
    Result := TFormTracker(FTrackers[I]);
    if SameFileName(Result.ImplFileName, ImplFileName) then
      Exit;
  end;
  Result := nil;
end;

function TDfmNoiseFilter.FindModule(const FileName: string): IOTAModule;
var
  ModuleServices: IOTAModuleServices;
  I, J: Integer;
  Module: IOTAModule;
begin
  Result := nil;
  if (FileName = '') or not Supports(BorlandIDEServices, IOTAModuleServices, ModuleServices) then
    Exit;
  Result := ModuleServices.FindModule(FileName);
  if Result <> nil then
    Exit;
  // FindModule wants the exact name: look at every module and its files
  for I := 0 to ModuleServices.ModuleCount - 1 do
  begin
    Module := ModuleServices.Modules[I];
    if SameFileName(Module.FileName, FileName) then
      Exit(Module);
    for J := 0 to Module.GetModuleFileCount - 1 do
      if SameFileName(Module.GetModuleFileEditor(J).FileName, FileName) then
        Exit(Module);
  end;
end;

function TDfmNoiseFilter.TrackModule(const Module: IOTAModule; const Reason: string): Boolean;
var
  Tracker: TFormTracker;
  FormEditor: IOTAFormEditor;
  FormFileName, Missing: string;
  KeepAlive: IInterface;
  Parked: TParkedForm;
begin
  Result := False;
  if (Module = nil) or not FEnabled then
    Exit;
  if FindTracker(Module.FileName) <> nil then
    Exit(True);
  FormEditor := FindFormEditor(Module);
  if FormEditor = nil then
    Exit; // a unit without form, a project, ...
  FormFileName := FormEditor.FileName;
  if not SameText(ExtractFileExt(FormFileName), '.dfm') then
  begin
    Debug(Format('%s: not a .dfm (%s)', [ExtractFileName(FormFileName), Reason]));
    Exit;
  end;
  if not FileExists(FormFileName) then
  begin
    Debug(Format('%s: file not found (%s)', [FormFileName, Reason]));
    Exit;
  end;
  Missing := UnresolvedModules(FormEditor);
  if (Missing <> '') and (FWarnedUnresolved.IndexOf(FormFileName) < 0) then
  begin
    // still filtered (the links the IDE would remove are kept), but saving it
    // makes the IDE ask about them
    FWarnedUnresolved.Add(FormFileName);
    Info(Format('%s: links to %s, which is not loaded; if the IDE asks to remove the links ' +
      'when saving, the filter keeps them in the file', [ExtractFileName(FormFileName), Missing]));
  end;
  FormOpening;
  Tracker := TFormTracker.Create(Self, Module, FormEditor, FormFileName);
  if (Tracker.FOriginal = '') or (Tracker.FBaseline = '') then
  begin
    if Tracker.FOriginal = '' then
      Debug(Format('%s: binary or unreadable DFM, not filtered', [ExtractFileName(FormFileName)]))
    else
      Log(Format('%s: could not read the form from the designer, not filtered', [ExtractFileName(FormFileName)]));
    KeepAlive := Tracker; // no notifiers yet: freed when KeepAlive goes out of scope
    Exit;
  end;
  Tracker.Attach;
  FTrackers.Add(Tracker);
  Result := True;
  Debug(Format('%s: tracking (%s)', [ExtractFileName(FormFileName), Reason]));
  // back from the text view: the form as it was before, so that what was
  // changed as text counts as changes and the noise doesn't
  Parked := FindParked(FormFileName);
  if Parked <> nil then
  begin
    if Parked.Original = Tracker.FOriginal then
    begin
      if (Parked.TextBaseline <> '') and (Parked.LastText <> '') then
      begin
        // the designer was created from the text: what was edited as text
        // is in it, and counts as changes when saving
        ComputeDfmChanges(Parked.TextBaseline, Parked.LastText, Tracker.FChanges);
        Tracker.FPremarked := True;
        Info(Format('%s: back from the text view, changes made as text: %s',
          [ExtractFileName(FormFileName), Tracker.FChanges.Summary]));
      end
      else
      begin
        // the text wasn't read: compare with the form before the text view
        Tracker.FBaseline := Parked.Baseline;
        Tracker.FTouched := True;
        Info(Format('%s: back from the text view', [ExtractFileName(FormFileName)]));
      end;
    end
    else
      Debug(Format('%s: changed on disk while open as text, starting over', [ExtractFileName(FormFileName)]));
    FParked.Remove(Parked);
  end;
end;

procedure TDfmNoiseFilter.TrackOpenModules;
var
  ModuleServices: IOTAModuleServices;
  I: Integer;
begin
  if not FEnabled or not Supports(BorlandIDEServices, IOTAModuleServices, ModuleServices) then
    Exit;
  for I := 0 to ModuleServices.ModuleCount - 1 do
    try
      TrackModule(ModuleServices.Modules[I], 'open module');
    except
      on E: Exception do
        Log('error: ' + E.Message);
    end;
end;

procedure TDfmNoiseFilter.DesignerOpened(const ImplFileName, FormFileName: string; Resurrecting: Boolean);
var
  Tracker: TFormTracker;
  Module: IOTAModule;
begin
  if not FEnabled then
    Exit;
  Tracker := FindTracker(ImplFileName);
  if Tracker <> nil then
  begin
    if not Resurrecting then
      Tracker.DesignerReopened;
    Exit;
  end;
  Module := FindModule(ImplFileName);
  if Module = nil then
    Module := FindModule(FormFileName);
  if Module = nil then
  begin
    Debug(Format('%s: module not found', [ExtractFileName(ImplFileName)]));
    Exit;
  end;
  TrackModule(Module, 'designer opened');
end;

procedure TDfmNoiseFilter.DesignerEdited(const ADesigner: IDesigner; const What: string;
  AItem: TPersistent);
var
  ImplFileName, IntfFileName, FormFileName: string;
  Tracker: TFormTracker;
begin
  if TicksSince(FLastOpenTick) < cSettleMs then
    Exit; // a form is still opening: not a user edit
  // The IDE sends "item deleted/inserted" to every designer: only the one that
  // owns the item is edited.
  if (AItem <> nil) and (ADesigner <> nil) and not BelongsTo(AItem, ADesigner.Root) then
    Exit;
  Tracker := nil;
  if ADesigner <> nil then
  begin
    ImplFileName := '';
    IntfFileName := '';
    FormFileName := '';
    ADesigner.ModuleFileNames(ImplFileName, IntfFileName, FormFileName);
    Tracker := FindTracker(ImplFileName);
  end;
  // The first time a form is shown (F12) its controls are created and the
  // layouts calculated: not user edits, but its baseline isn't taken again.
  if (Tracker <> nil) and (Tracker.FShownTick <> 0) and
     (TicksSince(Tracker.FShownTick) < cSettleMs) then
  begin
    Tracker.FIgnoredEdit := True;
    Exit;
  end;
  // Components change things on their own (timers, layout, ...): a user edit
  // comes right after a key press or a mouse action. An ignored notification
  // still prevents the baseline from being taken again (see RefreshBaseline),
  // so that a slow user action can never become part of the baseline.
  if TicksSince(LastUserInputTick) > cUserInputMs then
  begin
    if Tracker <> nil then
    begin
      if not Tracker.FIgnoredEdit then
        Debug(Format('%s: "%s" without user input, not counted as an edit', [Tracker.Name, What]));
      Tracker.FIgnoredEdit := True;
    end;
    Exit;
  end;
  Inc(FEditCounter);
  if Tracker <> nil then
  begin
    Tracker.FAutoSavesInARow := 0;
    if not Tracker.FTouched then
    begin
      Tracker.FTouched := True;
      if AItem is TComponent then
        Debug(Format('%s: edited in the designer (%s: %s)',
          [Tracker.Name, What, TComponent(AItem).Name + ': ' + AItem.ClassName]))
      else
        Debug(Format('%s: edited in the designer (%s)', [Tracker.Name, What]));
    end;
  end;
end;

{ A form is opening: designer notifications are ignored for a while, and when
  it's over the baselines of the forms that weren't edited are taken again
  (opening a form can change its ancestors that are already open). }
procedure TDfmNoiseFilter.FormOpening;
begin
  FLastOpenTick := GetTickCount;
  if FOpenSettleTimer <> nil then
  begin
    FOpenSettleTimer.Enabled := False;
    FOpenSettleTimer.Enabled := True;
  end;
end;

procedure TDfmNoiseFilter.OpenSettleTimer(Sender: TObject);
var
  I: Integer;
  ModuleServices: IOTAModuleServices;
  Active: IOTAModule;
begin
  FOpenSettleTimer.Enabled := False;
  if TicksSince(FLastOpenTick) < cSettleMs then
  begin
    FOpenSettleTimer.Enabled := True; // another form opened meanwhile
    Exit;
  end;
  // not the form the user is working on: an edit made there while another form
  // was opening must never become part of its baseline
  if Supports(BorlandIDEServices, IOTAModuleServices, ModuleServices) then
    Active := ModuleServices.CurrentModule
  else
    Active := nil;
  for I := FTrackers.Count - 1 downto 0 do
    if (I < FTrackers.Count) and ((Active = nil) or
       not SameFileName(TFormTracker(FTrackers[I]).ImplFileName, Active.FileName)) then
      try
        TFormTracker(FTrackers[I]).RefreshBaseline('forms finished opening');
      except
        on E: Exception do
          Log('error: ' + E.Message);
      end;
end;

procedure TDfmNoiseFilter.AutoSaveTimer(Sender: TObject);
var
  I: Integer;
  Tracker: TFormTracker;
begin
  if Screen.FormCount <> FHookedFormCount then
    HookEditorMenus; // a new edit window may have been opened
  if FDprGuard <> nil then
    FDprGuard.Tick;
  CheckParked;
  if not FEnabled or not FAutoSave then
    Exit;
  FAutoSaveTimer.Enabled := False; // a save may show dialogs
  try
    for I := FTrackers.Count - 1 downto 0 do
      if I < FTrackers.Count then
      begin
        Tracker := TFormTracker(FTrackers[I]);
        try
          if Tracker.OnlyNoise then
            Tracker.AutoSave;
        except
          on E: Exception do
            Log(Format('%s: error while saving: %s', [Tracker.Name, E.Message]));
        end;
      end;
  finally
    if FAutoSaveTimer <> nil then
      FAutoSaveTimer.Enabled := True;
  end;
end;

{ TFormTracker }

constructor TFormTracker.Create(AFilter: TDfmNoiseFilter; const AModule: IOTAModule;
  const AFormEditor: IOTAFormEditor; const AFormFileName: string);
begin
  inherited Create;
  FFilter := AFilter;
  FModule := AModule;
  FFormEditor := AFormEditor;
  FImplFileName := AModule.FileName;
  FFormFileName := AFormFileName;
  FModuleNotifierIndex := -1;
  FFormNotifierIndex := -1;
  FChanges := TDfmChangeSet.Create;
  FFilter.ApplyManagedProps(FChanges);
  Reset; // never raises
end;

{ Registers the notifiers: the last step, so that nothing can fail after the
  IDE holds references to this object. }
procedure TFormTracker.Attach;
begin
  FModuleNotifierIndex := FModule.AddNotifier(Self);
  FFormNotifier := TFormNotifier.Create;
  FFormNotifier.FTracker := Self;
  FFormNotifierIndex := FFormEditor.AddNotifier(FFormNotifier);
  FSettleTimer := TTimer.Create(nil);
  FSettleTimer.Interval := cSettleMs + 500;
  FSettleTimer.OnTimer := SettleTimer;
  FSettleTimer.Enabled := True;
end;

destructor TFormTracker.Destroy;
begin
  FChanges.Free;
  inherited Destroy;
end;

function TFormTracker.Name: string;
begin
  Result := ExtractFileName(FFormFileName);
end;

procedure TFormTracker.Reset;
var
  Disk: AnsiString;
begin
  FChanges.Clear;
  FOriginal := '';
  FBaseline := '';
  FTouched := False;
  FIgnoredEdit := False;
  FViewedAsText := False;
  FAutoSavesInARow := 0;
  try
    Disk := ReadFileBytes(FFormFileName);
  except
    Exit;
  end;
  if not IsTextDfm(Disk) then
    Exit;
  FOriginal := Disk;
  FBaseline := GetFormText(FFormEditor);
  FEditCounterAtBaseline := FFilter.FEditCounter;
end;

procedure TFormTracker.SettleTimer(Sender: TObject);
begin
  FSettleTimer.Enabled := False;
  RefreshBaseline('opening finished');
end;

{ Take the baseline again, as long as nothing was edited in any designer since
  it was taken: whatever changed meanwhile was done by the IDE/components. }
procedure TFormTracker.RefreshBaseline(const Reason: string);
var
  NewBaseline: AnsiString;
begin
  if (FFilter = nil) or (FOriginal = '') or FTouched or FIgnoredEdit or FChanges.PassThrough or
     (FFilter.FEditCounter <> FEditCounterAtBaseline) then
    Exit;
  NewBaseline := GetFormText(FFormEditor);
  if (NewBaseline <> '') and (NewBaseline <> FBaseline) then
  begin
    FBaseline := NewBaseline;
    FFilter.Debug(Format('%s: baseline taken again (%s)', [Name, Reason]));
  end;
end;

procedure TFormTracker.DesignerReopened;
var
  Disk, CurrentText: AnsiString;
begin
  // The designer was recreated while the module stayed open:
  //  - the file changed on disk (reloaded after git pull/checkout): start over;
  //  - the DFM was opened as text (Alt+F12): don't filter the next save, text
  //    edits can't be told from IDE noise;
  //  - otherwise (e.g. recreated because another form was reloaded): whatever
  //    differs from the baseline is kept when saving, and the baseline isn't
  //    taken again, so nothing done before can be lost.
  try
    Disk := ReadFileBytes(FFormFileName);
  except
    Disk := '';
  end;
  if Disk <> FOriginal then
  begin
    Reset;
    FFilter.Debug(Format('%s: reloaded from disk', [Name]));
    Exit;
  end;
  if FViewedAsText then
  begin
    FViewedAsText := False;
    FChanges.PassThrough := True;
    FFilter.Log(Format('%s: edited as text, the next save is not filtered', [Name]));
    Exit;
  end;
  CurrentText := GetFormText(FFormEditor);
  if not SameAsBaseline(CurrentText) then
  begin
    FTouched := True;
    FIgnoredEdit := True;
    FFilter.Debug(Format('%s: recreated in the designer, differences are kept when saving: %s',
      [Name, DfmDifferences(FBaseline, CurrentText, FChanges)]));
  end;
end;

{ The .dfm is open as text in the code editor (View as Text / Alt+F12). }
function TFormTracker.HasTextView: Boolean;
var
  I: Integer;
  Editor: IOTAEditor;
begin
  Result := False;
  if FModule = nil then
    Exit;
  try
    for I := 0 to FModule.GetModuleFileCount - 1 do
    begin
      Editor := FModule.GetModuleFileEditor(I);
      if Supports(Editor, IOTASourceEditor) and SameText(ExtractFileExt(Editor.FileName), '.dfm') then
        Exit(True);
    end;
  except
    Result := False;
  end;
end;

procedure TFormTracker.FirstShown;
begin
  if FShownTick <> 0 then
    Exit;
  FShownTick := GetTickCount;
  if FShownTick = 0 then
    FShownTick := 1;
  FFilter.Debug(Format('%s: shown in the designer', [Name]));
end;

{ The form text is the baseline, not counting what layouts compute (positions
  inside a TdxLayoutControl change when a form is shown or a tab is clicked). }
function TFormTracker.SameAsBaseline(const Text: AnsiString): Boolean;
begin
  Result := DfmEqualIgnoringManaged(Text, FBaseline, FChanges);
end;

{ Modified in the IDE and the source isn't modified: maybe only IDE noise
  (AutoSave checks the form against the baseline). }
function TFormTracker.OnlyNoise: Boolean;
begin
  // Edits in other forms don't matter here: AutoSave only saves if the form in
  // memory is exactly the baseline.
  // Designer notifications aren't reliable (the IDE sends some of them to every
  // designer): AutoSave decides by comparing the form with the baseline.
  Result := (FFilter <> nil) and (FOriginal <> '') and (FBaseline <> '') and
    not FChanges.PassThrough and not FPremarked and
    ((FSettleTimer = nil) or not FSettleTimer.Enabled) and
    ((FShownTick = 0) or (TicksSince(FShownTick) >= cSettleMs)) and
    (TicksSince(FFilter.FLastOpenTick) >= cSettleMs) and
    (FFormEditor <> nil) and FFormEditor.Modified and not SourceModified and
    (FAutoSavesInARow < cAutoSaveMaxInARow) and
    ((FLastAutoSaveTick = 0) or (TicksSince(FLastAutoSaveTick) >= cAutoSaveMinIntervalMs));
end;

function TFormTracker.SourceModified: Boolean;
var
  I: Integer;
  Editor: IOTAEditor;
begin
  Result := False;
  if FModule = nil then
    Exit;
  for I := 0 to FModule.GetModuleFileCount - 1 do
  begin
    Editor := FModule.GetModuleFileEditor(I);
    if not Supports(Editor, IOTAFormEditor) and Editor.Modified then
      Exit(True);
  end;
end;

{ Right now, the form is the same as when it was opened (not counting what
  layouts compute) and its source isn't modified. }
function TFormTracker.OnlyNoiseNow: Boolean;
var
  Text: AnsiString;
begin
  Result := False;
  if (FFilter = nil) or (FOriginal = '') or (FBaseline = '') or FChanges.PassThrough or
     FPremarked or (FModule = nil) then
    Exit;
  if SourceModified then
  begin
    FFilter.Debug(Format('%s: source modified', [Name]));
    Exit;
  end;
  Text := GetFormText(FFormEditor);
  Result := SameAsBaseline(Text);
  if not Result and (FFilter.LogLevel >= llDetailed) then
    FFilter.Debug(Format('%s: changed since it was opened: %s',
      [Name, DfmDifferences(FBaseline, Text, FChanges)]));
end;

procedure TFormTracker.AutoSave;
var
  KeepAlive: IInterface;
begin
  KeepAlive := Self;
  FLastAutoSaveTick := GetTickCount;
  Inc(FAutoSavesInARow);
  // Safety net: the form in memory must be exactly the baseline, so a save can't
  // lose anything (e.g. an edit made while another form was still opening).
  if not OnlyNoiseNow then
  begin
    FAutoSavesInARow := cAutoSaveMaxInARow;
    FFilter.Debug(Format('%s: not saved automatically', [Name]));
    Exit;
  end;
  FSilentSave := True;
  try
    FModule.Save(False, True);
  finally
    FSilentSave := False;
  end;
  if FAutoSavesInARow = cAutoSaveMaxInARow then
    FFilter.Debug(Format('%s: the IDE keeps marking it as modified, no more automatic saves', [Name]));
end;

procedure TFormTracker.Detach;
var
  KeepAlive: IInterface;
begin
  KeepAlive := Self; // RemoveNotifier may release the last IDE reference
  FreeAndNil(FSettleTimer);
  if FFormNotifier <> nil then
    FFormNotifier.FTracker := nil;
  FFormNotifier := nil; // reference counted by the form editor
  if FFilter <> nil then
    FFilter.FTrackers.Remove(Self);
  FFilter := nil;
  try
    if (FFormEditor <> nil) and (FFormNotifierIndex >= 0) then
      FFormEditor.RemoveNotifier(FFormNotifierIndex);
  except
    // the form editor may already be gone while the module is destroyed
  end;
  FFormNotifierIndex := -1;
  try
    if (FModule <> nil) and (FModuleNotifierIndex >= 0) then
      FModule.RemoveNotifier(FModuleNotifierIndex);
  except
  end;
  FModuleNotifierIndex := -1;
  FFormEditor := nil;
  FModule := nil;
end;

procedure TFormTracker.AfterSave;
var
  Current, Saved, Merged: AnsiString;
  Tagged, Lines: TStringList;
  Stats: TDfmMergeStats;
  FileTime: TDateTime;
  I: Integer;
begin
  if (FFilter = nil) or (FOriginal = '') then
    Exit;
  FFilter.Debug(Format('%s: saved by the IDE%s', [Name, IfThen(FSilentSave, ' (only noise)', '')]));
  try
    Current := GetFormText(FFormEditor);
    Saved := ReadFileBytes(FFormFileName);
    if FFilter.Enabled and IsTextDfm(Saved) and (Current <> '') then
    begin
      Tagged := TStringList.Create;
      Lines := TStringList.Create;
      try
        if FChanges.PassThrough then
          // keep it
        else if not FPremarked and SameAsBaseline(Current) then
          // The form in memory is the baseline (not counting what layouts
          // compute): nothing changed in this session, whatever the IDE wrote
          // differently from the file is noise.
          FFilter.Debug(Format('%s: same as when it was opened, everything is restored', [Name]))
        else
        begin
          ComputeDfmChanges(FBaseline, Current, FChanges);
          FFilter.Debug(Format('%s: changes kept: %s', [Name, FChanges.Summary]));
        end;
        Merged := MergeDfmText(FOriginal, Saved, FChanges, Tagged, Stats);
        FFilter.Dump(Name + '.1-original.dfm', FOriginal);
        FFilter.Dump(Name + '.2-baseline.dfm', FBaseline);
        FFilter.Dump(Name + '.3-current.dfm', Current);
        FFilter.Dump(Name + '.4-saved.dfm', Saved);
        FFilter.Dump(Name + '.5-merged.dfm', Merged);
        if Merged <> Saved then
        begin
          FileTime := TFile.GetLastWriteTime(FFormFileName);
          WriteFileBytes(FFormFileName, Merged);
          TFile.SetLastWriteTime(FFormFileName, FileTime);
          if FSilentSave then
            FFilter.Info(Format('%s: only IDE noise (%d changes), file kept as it was', [Name, Stats.Discarded]))
          else
            FFilter.Info(Format('%s: %d IDE changes discarded, %d changes kept',
              [Name, Stats.Discarded, Stats.PropsFromSaved]));
          if FFilter.LogLevel >= llDetailed then
          begin
            FormatDfmMergeLog(Tagged, Lines, FFilter.LogLevel < llDiagnostic);
            for I := 0 to Lines.Count - 1 do
              FFilter.Log('    ' + Lines[I]);
          end;
        end
        else if FChanges.PassThrough then
          FFilter.Log(Format('%s: saved without filter', [Name]))
        else
          FFilter.Debug(Format('%s: nothing to discard', [Name]));
        Saved := Merged;
      finally
        Lines.Free;
        Tagged.Free;
      end;
    end;
    // what is on disk now, and what the IDE has in memory, are the new references
    FOriginal := Saved;
    FBaseline := Current;
    FChanges.Clear;
    FPremarked := False;
    FTouched := False;
    FIgnoredEdit := False;
    FEditCounterAtBaseline := FFilter.FEditCounter;
    if not FSilentSave then
      FAutoSavesInARow := 0;
  except
    on E: Exception do
      FFilter.Log(Format('%s: error, file saved as written by the IDE: %s', [Name, E.Message]), True);
  end;
end;

procedure TFormTracker.Destroyed;
begin
  Gone(False);
end;

{ The module or its form editor is going away: closed, or shown as text. }
procedure TFormTracker.Gone(FormEditorGone: Boolean);
begin
  if FFilter = nil then
    Exit;
  if FormEditorGone then
    FFormNotifierIndex := -1; // called from its Destroyed: the IDE drops the notifier
  FFilter.Debug(Format('%s: designer closed', [Name]));
  if FOriginal <> '' then
    FFilter.Park(FFormFileName, FOriginal, FBaseline);
  Detach;
end;

function TFormTracker.CheckOverwrite: Boolean;
begin
  Result := True;
end;

procedure TFormTracker.ModuleRenamed(const NewName: string);
begin
  FImplFileName := NewName;
  FFormFileName := ChangeFileExt(NewName, '.dfm');
end;

procedure TFormTracker.ComponentRenamed(const OldName, NewName: string);
begin
  FTouched := True;
  FAutoSavesInARow := 0;
  if FFilter <> nil then
    Inc(FFilter.FEditCounter);
  // OldName = '' when a component is created, NewName = '' when it is deleted
  if (OldName <> '') and (NewName <> '') then
    FChanges.MarkRenamed(OldName, NewName);
end;

{ TFormNotifier }

procedure TFormNotifier.Destroyed;
begin
  if FTracker <> nil then
    FTracker.Gone(True);
end;

procedure TFormNotifier.FormActivated;
begin
  if FTracker <> nil then
    FTracker.FirstShown;
end;

procedure TFormNotifier.FormSaving;
begin
end;

procedure TFormNotifier.ComponentRenamed(ComponentHandle: TOTAHandle; const OldName, NewName: string);
var
  NTA: INTAFormEditor;
begin
  if FTracker = nil then
    Exit;
  FTracker.ComponentRenamed(OldName, NewName);
  // the form itself renamed: the IDE changes its {Form} comment in the .dpr
  try
    if (Filter <> nil) and (OldName <> '') and Supports(FTracker.FFormEditor, INTAFormEditor, NTA) and
       (NTA.FormDesigner <> nil) and (NTA.FormDesigner.Root <> nil) and
       SameText(NTA.FormDesigner.Root.Name, NewName) then
      Filter.DprFormRenamed;
  except
  end;
end;

{ TIDENotifier }

procedure TIDENotifier.FileNotification(NotifyCode: TOTAFileNotification; const FileName: string;
  var Cancel: Boolean);
var
  Name: string;
begin
  if (NotifyCode <> ofnFileOpened) or (Filter = nil) or not Filter.Enabled then
    Exit;
  Name := FileName;
  TThread.ForceQueue(nil,
    procedure
    begin
      if Filter <> nil then
        try
          Filter.TrackModule(Filter.FindModule(Name), 'file opened');
        except
          on E: Exception do
            Filter.Log('error while opening ' + ExtractFileName(Name) + ': ' + E.Message);
        end;
    end);
end;

procedure TIDENotifier.BeforeCompile(const Project: IOTAProject; var Cancel: Boolean);
begin
end;

procedure TIDENotifier.AfterCompile(Succeeded: Boolean);
begin
end;

{ TDesignNotification }

procedure TDesignNotification.DesignerOpened(const ADesigner: IDesigner; AResurrecting: Boolean);
var
  ImplFileName, IntfFileName, FormFileName: string;
  Resurrecting: Boolean;
begin
  if (ADesigner = nil) or (Filter = nil) then
    Exit;
  ImplFileName := '';
  IntfFileName := '';
  FormFileName := '';
  ADesigner.ModuleFileNames(ImplFileName, IntfFileName, FormFileName);
  Resurrecting := AResurrecting;
  Filter.FormOpening;
  // back from the text view: the last edits made as text, if the text editor
  // is still there
  try
    if FormFileName <> '' then
      Filter.ReadParkedText(FormFileName)
    else if ImplFileName <> '' then
      Filter.ReadParkedText(ChangeFileExt(ImplFileName, '.dfm'));
  except
  end;
  // capture after the IDE has finished opening the form
  TThread.ForceQueue(nil,
    procedure
    begin
      if Filter <> nil then
        try
          Filter.DesignerOpened(ImplFileName, FormFileName, Resurrecting);
        except
          on E: Exception do
            Filter.Log('error while opening ' + ExtractFileName(ImplFileName) + ': ' + E.Message);
        end;
    end);
end;

procedure TDesignNotification.DesignerClosed(const ADesigner: IDesigner; AGoingDormant: Boolean);
var
  ImplFileName, IntfFileName, FormFileName: string;
begin
  if (ADesigner = nil) or (Filter = nil) or AGoingDormant then
    Exit;
  ImplFileName := '';
  IntfFileName := '';
  FormFileName := '';
  ADesigner.ModuleFileNames(ImplFileName, IntfFileName, FormFileName);
  // the form may be about to be shown as text (Alt+F12): check once the IDE
  // has finished switching
  TThread.ForceQueue(nil,
    procedure
    var
      Tracker: TFormTracker;
    begin
      if Filter = nil then
        Exit;
      Tracker := Filter.FindTracker(ImplFileName);
      if (Tracker <> nil) and Tracker.HasTextView then
      begin
        Tracker.FViewedAsText := True;
        Filter.Debug(Format('%s: opened as text', [Tracker.Name]));
      end;
    end);
end;

procedure TDesignNotification.ItemDeleted(const ADesigner: IDesigner; AItem: TPersistent);
begin
  if Filter <> nil then
    Filter.DesignerEdited(ADesigner, 'item deleted', AItem);
end;

procedure TDesignNotification.ItemInserted(const ADesigner: IDesigner; AItem: TPersistent);
begin
  if Filter <> nil then
    Filter.DesignerEdited(ADesigner, 'item inserted', AItem);
end;

procedure TDesignNotification.ItemsModified(const ADesigner: IDesigner);
begin
  if Filter <> nil then
    Filter.DesignerEdited(ADesigner, 'items modified');
end;

procedure TDesignNotification.SelectionChanged(const ADesigner: IDesigner;
  const ASelection: IDesignerSelections);
begin
end;

procedure Register;
begin
  if Filter = nil then
    Filter := TDfmNoiseFilter.Create;
end;

initialization

finalization
  FreeAndNil(Filter);

end.
