program App;

uses
  Vcl.Forms,
  Main in 'Main.pas' {MainForm},
  Data in 'Data.pas' {DM: TDataModule}
  {$IFDEF DEBUG}
  , DebugTools in 'Debug\DebugTools.pas'
  {$ENDIF},
  Customers in 'Customers.pas' {CustomersForm};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
