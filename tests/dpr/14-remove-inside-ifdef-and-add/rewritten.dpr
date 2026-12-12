program App;

uses
  Vcl.Forms,
  DebugTools in 'Debug\DebugTools.pas',
  Main in 'Main.pas' {MainForm},
  Login in 'Login.pas' {LoginForm};

{$R *.res}

begin
  Application.Initialize;
  Application.Run;
end.
