program App;

uses
  Vcl.Forms,
  // OldReports in 'OldReports.pas',
  Main in 'Main.pas' {MainForm}, { main window }
  (* Legacy in 'Legacy.pas', *)
  Data in 'Data.pas' {DM: TDataModule},
  Settings in 'Settings.pas' {SettingsForm};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
