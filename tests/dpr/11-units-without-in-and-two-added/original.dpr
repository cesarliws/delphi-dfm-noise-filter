program App;

uses
  {$IFDEF madExcept}
  madExcept,
  madLinkDisAsm,
  {$ENDIF}
  Vcl.Forms,
  Main in 'Main.pas' {MainForm};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
