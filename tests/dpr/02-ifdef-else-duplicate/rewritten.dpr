program App;

uses
  FastMM4,
  Vcl.Forms,
  License in 'Trial\License.pas',
  Main in 'Main.pas' {MainForm},
  Reports in 'Reports.pas' {ReportsForm};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
