program App;

uses
  Vcl.Forms,
  {$IFDEF DEBUG}
  DebugTools in 'Debug\DebugTools.pas',
  {$ENDIF}
  Main in 'Main.pas' {MainForm},
  Customers in 'Customers.pas' {CustomersForm},
  Data in 'Data.pas' {DM: TDataModule},
  Vcl.Themes,
  Vcl.Styles;

{$R *.res}

begin
  Application.Initialize;
  TStyleManager.TrySetStyle('Windows10 Dark');
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
