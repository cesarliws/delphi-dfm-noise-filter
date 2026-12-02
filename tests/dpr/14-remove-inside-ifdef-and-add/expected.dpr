program App;

uses
  Vcl.Forms,
  {$IFDEF DEBUG}
  DebugTools in 'Debug\DebugTools.pas',
  {$ENDIF}
  Main in 'Main.pas' {MainForm},
  Login in 'Login.pas' {LoginForm};

{$R *.res}

begin
  Application.Initialize;
  Application.Run;
end.
