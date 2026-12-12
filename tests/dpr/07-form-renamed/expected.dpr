program App;

uses
  Vcl.Forms,
  {$IFDEF DEBUG}
  DebugTools in 'Debug\DebugTools.pas',
  {$ENDIF}
  Main in 'Main.pas' {MainForm},
  Customers in 'Customers.pas' {CustomerListForm},
  Data in 'Data.pas' {DM: TDataModule};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
