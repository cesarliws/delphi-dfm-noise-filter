program App;

uses
  Vcl.Forms,
  Main in 'Main.pas' {MainForm},
  {$IFDEF DEBUG}
  DebugTools in 'Debug\DebugTools.pas',
  {$ENDIF}
  Data in 'Data.pas' {DM: TDataModule};

{$R *.res}

begin
  Application.Initialize;
  Application.Run;
end.
