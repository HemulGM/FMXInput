unit FMXInput.iOS;

interface

{$IFDEF IOS}

uses
  FMXInput;

type
  TIosInputBackend = class(TInputBackend)
  private
    FLibrary: NativeUInt;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Refresh; override;
    function Poll: TArray<TInputValue>; override;
  end;

{$ENDIF}

implementation

{$IFDEF IOS}

uses
  System.SysUtils, System.Generics.Collections, System.TypInfo, Posix.Dlfcn,
  Macapi.ObjectiveC, Macapi.ObjCRuntime, Macapi.Helpers, iOSapi.Foundation;

type
  GCControllerButtonInput = interface(NSObject)
    ['{DC75C0CB-CBCA-492C-8901-04B9490D094F}']
    function value: Single; cdecl;
  end;

  GCControllerAxisInput = interface(NSObject)
    ['{1C873A6F-055E-4E00-BA11-8578C94ADB43}']
    function value: Single; cdecl;
  end;

  GCControllerDirectionPad = interface(NSObject)
    ['{6BB9224E-B0E5-43AF-B24C-0D61E06BF847}']
    function xAxis: GCControllerAxisInput; cdecl;
    function yAxis: GCControllerAxisInput; cdecl;
  end;

  GCExtendedGamepad = interface(NSObject)
    ['{C2855D35-DE01-4E57-83E4-6C77852A9F57}']
    function buttonA: GCControllerButtonInput; cdecl;
    function buttonB: GCControllerButtonInput; cdecl;
    function buttonX: GCControllerButtonInput; cdecl;
    function buttonY: GCControllerButtonInput; cdecl;
    function leftShoulder: GCControllerButtonInput; cdecl;
    function rightShoulder: GCControllerButtonInput; cdecl;
    function leftTrigger: GCControllerButtonInput; cdecl;
    function rightTrigger: GCControllerButtonInput; cdecl;
    function buttonMenu: GCControllerButtonInput; cdecl;
    function buttonOptions: GCControllerButtonInput; cdecl;
    function buttonHome: GCControllerButtonInput; cdecl;
    function dpad: GCControllerDirectionPad; cdecl;
    function leftThumbstick: GCControllerDirectionPad; cdecl;
    function rightThumbstick: GCControllerDirectionPad; cdecl;
  end;

  GCControllerClass = interface(NSObjectClass)
    ['{7EA37604-8CE2-425F-8EE6-B03B0FECFB65}']
    function controllers: NSArray; cdecl;
  end;

  GCController = interface(NSObject)
    ['{7A005B72-632E-4AA6-A565-F1E8029FF760}']
    function vendorName: NSString; cdecl;
    function extendedGamepad: GCExtendedGamepad; cdecl;
  end;

  TGCController = class(TOCGenericImport<GCControllerClass, GCController>);

function ControllerId(Controller: Pointer): string;
begin
  Result := 'ios:gc:' + IntToHex(NativeUInt(Controller), SizeOf(Pointer) * 2);
end;

constructor TIosInputBackend.Create;
begin
  inherited;
  FLibrary := dlopen('/System/Library/Frameworks/GameController.framework/GameController', RTLD_LAZY);
  Refresh;
end;

destructor TIosInputBackend.Destroy;
begin
  if FLibrary <> 0 then
    dlclose(FLibrary);
  inherited;
end;

procedure TIosInputBackend.Refresh;

  procedure AddElement(var Device: TInputDevice; Kind: TInputElementKind; Code: Integer; const Name: string);
  begin
    var Element: TInputElement;
    Element.Kind := Kind;
    Element.Code := Code;
    Element.Name := Name;
    Device.Elements := Device.Elements + [Element];
  end;

begin
  FDevices := nil;
  if FLibrary = 0 then
    Exit;
  var Controllers := TGCController.OCClass.controllers;
  if Controllers = nil then
    Exit;
  for var Index := 1 to Controllers.count do
  begin
    var Handle := Controllers.objectAtIndex(Index - 1);
    var Controller := TGCController.Wrap(Handle);
    var Pad := Controller.extendedGamepad;
    if Pad = nil then
      Continue;
    var Device := Default(TInputDevice);
    Device.Id := ControllerId(Handle);
    Device.Kind := TInputDeviceKind.Controller;
    Device.Available := True;
    Device.Name := NSStrToStr(Controller.vendorName);
    if Device.Name = '' then
      Device.Name := 'Game Controller'
    else if Device.Name.ToLower.Contains('dualshock') or Device.Name.ToLower.Contains('dualsense') then
      Device.VendorId := $054C;
    for var Code := TGamepadButton.South to TGamepadButton.RightTrigger do
      AddElement(Device, TInputElementKind.Button, Ord(Code), GetEnumName(TypeInfo(TGamepadButton), Ord(Code)));
    if Pad.respondsToSelector(sel_getUid('buttonMenu')) then
      AddElement(Device, TInputElementKind.Button, Ord(TGamepadButton.Start), 'Menu');
    if Pad.respondsToSelector(sel_getUid('buttonOptions')) and (Pad.buttonOptions <> nil) then
      AddElement(Device, TInputElementKind.Button, Ord(TGamepadButton.Select), 'Options');
    if Pad.respondsToSelector(sel_getUid('buttonHome')) and (Pad.buttonHome <> nil) then
      AddElement(Device, TInputElementKind.Button, Ord(TGamepadButton.Home), 'Home');
    for var Axis := Low(TGamepadAxis) to High(TGamepadAxis) do
      AddElement(Device, TInputElementKind.Axis, Ord(Axis), GetEnumName(TypeInfo(TGamepadAxis), Ord(Axis)));
    FDevices := FDevices + [Device];
  end;
end;

function TIosInputBackend.Poll: TArray<TInputValue>;
var
  Id: string;
  Values: TList<TInputValue>;

  procedure Button(Code: TGamepadButton; Element: GCControllerButtonInput);
  begin
    if (Element <> nil) and (Element.value > 0.5) then
      Values.Add(TInputValue.Create(Id, TInputElementKind.Button, Ord(Code), 1));
  end;

  procedure Axis(Code: TGamepadAxis; Value: Single);
  begin
    Values.Add(TInputValue.Create(Id, TInputElementKind.Axis, Ord(Code), Value));
  end;

begin
  Result := nil;
  if FLibrary = 0 then
    Exit;
  var Controllers := TGCController.OCClass.controllers;
  if Controllers = nil then
    Exit;
  Values := TList<TInputValue>.Create;
  try
    for var Index := 1 to Controllers.count do
    begin
      var Handle := Controllers.objectAtIndex(Index - 1);
      var Pad := TGCController.Wrap(Handle).extendedGamepad;
      if Pad = nil then
        Continue;
      Id := ControllerId(Handle);
      Button(TGamepadButton.South, Pad.buttonA);
      Button(TGamepadButton.East, Pad.buttonB);
      Button(TGamepadButton.West, Pad.buttonX);
      Button(TGamepadButton.North, Pad.buttonY);
      Button(TGamepadButton.LeftShoulder, Pad.leftShoulder);
      Button(TGamepadButton.RightShoulder, Pad.rightShoulder);
      Button(TGamepadButton.LeftTrigger, Pad.leftTrigger);
      Button(TGamepadButton.RightTrigger, Pad.rightTrigger);
      if Pad.respondsToSelector(sel_getUid('buttonMenu')) then
        Button(TGamepadButton.Start, Pad.buttonMenu);
      if Pad.respondsToSelector(sel_getUid('buttonOptions')) then
        Button(TGamepadButton.Select, Pad.buttonOptions);
      if Pad.respondsToSelector(sel_getUid('buttonHome')) then
        Button(TGamepadButton.Home, Pad.buttonHome);
      Axis(TGamepadAxis.DpadX, Pad.dpad.xAxis.value);
      Axis(TGamepadAxis.DpadY, -Pad.dpad.yAxis.value);
      Axis(TGamepadAxis.LeftX, Pad.leftThumbstick.xAxis.value);
      Axis(TGamepadAxis.LeftY, -Pad.leftThumbstick.yAxis.value);
      Axis(TGamepadAxis.RightX, Pad.rightThumbstick.xAxis.value);
      Axis(TGamepadAxis.RightY, -Pad.rightThumbstick.yAxis.value);
      Axis(TGamepadAxis.LeftTrigger, 2 * Pad.leftTrigger.value - 1);
      Axis(TGamepadAxis.RightTrigger, 2 * Pad.rightTrigger.value - 1);
    end;
    Result := PublishValues(Values.ToArray);
  finally
    Values.Free;
  end;
end;

{$ENDIF}

end.

