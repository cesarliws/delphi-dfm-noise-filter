program App;

uses
  Vcl.Forms,
  {$IFDEF DEBUG}
  DebugTools in 'Debug\DebugTools.pas',
  Profiler in 'Debug\Profiler.pas',
  {$ENDIF}
  Main in 'Main.pas' {MainForm};

{$R *.res}

begin
  Application.Initialize;
  Application.Run;
end.
