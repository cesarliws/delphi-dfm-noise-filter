program App;

uses
  Vcl.Forms,
  Main in 'Main.pas' {MainForm},
  Data in 'Data.pas' {DM: TDataModule},
  Customers in 'Customers.pas' {CustomersForm}
  {$IFDEF DEBUG}
  , DebugTools in 'Debug\DebugTools.pas'
  {$ENDIF}
  ;

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
