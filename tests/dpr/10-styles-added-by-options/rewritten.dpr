program App;

uses
  Vcl.Forms,
  DebugTools in 'Debug\DebugTools.pas',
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
