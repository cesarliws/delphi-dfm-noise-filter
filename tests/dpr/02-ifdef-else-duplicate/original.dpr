program App;

uses
  {$IFDEF USE_FASTMM}
  FastMM4,
  {$ENDIF}
  Vcl.Forms,
  {$IFDEF TRIAL}
  License in 'Trial\License.pas',
  {$ELSE}
  License in 'Full\License.pas',
  {$ENDIF}
  Main in 'Main.pas' {MainForm};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
