program App;

uses
  {$IFDEF madExcept}
  madExcept,
  madLinkDisAsm,
  {$ENDIF}
  Vcl.Forms,
  Main in 'Main.pas' {MainForm},
  Orders in 'Orders.pas' {OrdersForm},
  OrderItems in 'OrderItems.pas' {OrderItemsFrame: TFrame};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
