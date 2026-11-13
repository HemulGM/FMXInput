unit FMXInput.Android;

interface

{$IFDEF ANDROID}
uses
  System.Generics.Collections, Androidapi.AppGlue, Androidapi.Input, FMXInput;

type
  // NativeActivity delivers controller events on the same thread as Poll.
  // Discovery uses Android descriptors, which survive a Bluetooth reconnect.
  TAndroidInputBackend = class(TInputBackend)
  private
    FValues: TDictionary<string, TInputValue>;
    FRestValues: TDictionary<string, TInputValue>;
    FIds: TDictionary<Integer, string>;
    function HandleInput(const Event: PAInputEvent): Boolean;
    procedure PutValue(const Id: string; Kind: TInputElementKind; Code: Integer; Value: Single);
  public
    constructor Create;
    destructor Destroy; override;
    procedure Refresh; override;
    procedure Reset; override;
    function Poll: TArray<TInputValue>; override;
  end;
{$ENDIF}

implementation

{$IFDEF ANDROID}
uses
  System.SysUtils, System.Math, Androidapi.Helpers, Androidapi.JNIBridge,
  Androidapi.Jni, Androidapi.KeyCodes, Androidapi.JNI.JavaTypes, Androidapi.JNI.Os,
  Androidapi.JNI.GraphicsContentViewText;

type
  // Several managers (gameplay and settings) can coexist without stealing
  // each other's hook or leaving a callback pointing at a destroyed backend.
  TAndroidInputHub = class
    Backends: TList<TAndroidInputBackend>;
    Previous: TOnInputEvent;
    constructor Create;
    destructor Destroy; override;
    function HandleInput(const App: TAndroidApplicationGlue; const Event: PAInputEvent): Int32;
  end;

var
  Hub: TAndroidInputHub;

function IsController(Device: JInputDevice): Boolean;
begin
  Result := False;
  if (Device = nil) or Device.isVirtual then
    Exit;
  if Device.supportsSource(AINPUT_SOURCE_GAMEPAD) or
    Device.supportsSource(AINPUT_SOURCE_JOYSTICK) then
    Exit(True);
  if not Device.supportsSource(AINPUT_SOURCE_DPAD) then
    Exit;
  // isExternal became public in API 29. Calling it on API 23..28 can
  // fail while the main form is being constructed (for example on TVs).
  // Older Android still discovers actual GAMEPAD/JOYSTICK devices above;
  // do not guess that built-in DPAD interfaces are external controllers.
  if TJBuild_VERSION.JavaClass.SDK_INT >= 29 then
    Result := Device.isExternal;
end;

function IsControllerKey(Code: Integer): Boolean;
begin
  Result := (Code in [3, 82]) or ((Code >= 19) and (Code <= 23)) or
    ((Code >= 96) and (Code <= 110)) or ((Code >= 188) and (Code <= 203));
end;

function KeyName(Code: Integer): string;
begin
  case Code of
    19:
      Result := 'D-pad Up';
    20:
      Result := 'D-pad Down';
    21:
      Result := 'D-pad Left';
    22:
      Result := 'D-pad Right';
    23:
      Result := 'D-pad Center';
    96:
      Result := 'A';
    97:
      Result := 'B';
    98:
      Result := 'C';
    99:
      Result := 'X';
    100:
      Result := 'Y';
    101:
      Result := 'Z';
    102:
      Result := 'L1';
    103:
      Result := 'R1';
    104:
      Result := 'L2';
    105:
      Result := 'R2';
    106:
      Result := 'Left stick';
    107:
      Result := 'Right stick';
    108:
      Result := 'Start';
    109:
      Result := 'Select';
    110:
      Result := 'Mode';
  else
    Result := 'Button ' + IntToStr(Code);
  end;
end;

constructor TAndroidInputHub.Create;
begin
  inherited;
  Backends := TList<TAndroidInputBackend>.Create;
  Previous := TAndroidApplicationGlue.Current.OnInputEvent;
  TAndroidApplicationGlue.Current.OnInputEvent := HandleInput;
end;

destructor TAndroidInputHub.Destroy;
begin
  var Current := TMethod(TAndroidApplicationGlue.Current.OnInputEvent);
  if Current.Data = Pointer(Self) then
    TAndroidApplicationGlue.Current.OnInputEvent := Previous;
  Backends.Free;
  inherited;
end;

function TAndroidInputHub.HandleInput(const App: TAndroidApplicationGlue; const Event: PAInputEvent): Int32;
begin
  Result := 0;
  // Keep hardware volume with NativeActivity's default key dispatch, even
  // while FMX dialogs, focused controls or binding capture consume other keys.
  if (AInputEvent_getType(Event) = AINPUT_EVENT_TYPE_KEY) and
    (AKeyEvent_getKeyCode(Event) in [AKEYCODE_VOLUME_UP, AKEYCODE_VOLUME_DOWN, AKEYCODE_VOLUME_MUTE]) then
    Exit;
  for var Backend in Backends do
    if Backend.HandleInput(Event) then
      Result := 1;
  // Leave touchscreen, keyboard, volume and Android Back events with FMX.
  if (Result = 0) and Assigned(Previous) then
    Result := Previous(App, Event);
end;

constructor TAndroidInputBackend.Create;
begin
  inherited;
  FValues := TDictionary<string, TInputValue>.Create;
  FRestValues := TDictionary<string, TInputValue>.Create;
  FIds := TDictionary<Integer, string>.Create;
  if Hub = nil then
    Hub := TAndroidInputHub.Create;
  Hub.Backends.Add(Self);
end;

destructor TAndroidInputBackend.Destroy;
begin
  if Hub <> nil then
  begin
    Hub.Backends.Remove(Self);
    if Hub.Backends.Count = 0 then
      FreeAndNil(Hub);
  end;
  FIds.Free;
  FRestValues.Free;
  FValues.Free;
  inherited;
end;

procedure TAndroidInputBackend.PutValue(const Id: string; Kind: TInputElementKind; Code: Integer; Value: Single);
begin
  FValues.AddOrSetValue(InputValueKey(Id, Kind, Code), TInputValue.Create(Id, Kind, Code, Value));
end;

procedure TAndroidInputBackend.Refresh;
var
  Device: TInputDevice;
  Element: TInputElement;
begin
  var OldIds := FIds.ToArray;
  FIds.Clear;
  FRestValues.Clear;
  FDevices := nil;
  var Ids := TJInputDevice.JavaClass.getDeviceIds;
  try
    for var i := 0 to Ids.Length - 1 do
    begin
      var Native := TJInputDevice.JavaClass.getDevice(Ids[i]);
      if not IsController(Native) then
        Continue;
      Device := Default(TInputDevice);
      Device.Id := 'android:' + JStringToString(Native.getDescriptor);
      Device.Name := JStringToString(Native.getName);
      Device.VendorId := Native.getVendorId;
      Device.ProductId := Native.getProductId;
      Device.Kind := TInputDeviceKind.Controller;
      Device.Available := True;
      FIds.AddOrSetValue(Ids[i], Device.Id);
      var Keys := TJavaArray<Integer>.Create(256);
      try
        for var K := 0 to Keys.Length - 1 do
          Keys[K] := K;
        var Supported := Native.hasKeys(Keys);
        try
          for var K := 0 to Supported.Length - 1 do
            if Supported[K] and IsControllerKey(K) then
            begin
              Element.Kind := TInputElementKind.Button;
              Element.Code := K;
              Element.Name := KeyName(K);
              Device.Elements := Device.Elements + [Element];
              FRestValues.AddOrSetValue(InputValueKey(Device.Id, Element.Kind, Element.Code),
                TInputValue.Create(Device.Id, Element.Kind, Element.Code, 0));
            end;
        finally
          Supported.Free;
        end;
      finally
        Keys.Free;
      end;
      var Ranges := Native.getMotionRanges;
      for var R := 0 to Ranges.size - 1 do
      begin
        var Range := TJInputDevice_MotionRange.Wrap(Ranges.get(R));
        if not Range.isFromSource(AINPUT_SOURCE_JOYSTICK) or (Range.getMax <= Range.getMin) then
          Continue;
        Element.Kind := TInputElementKind.Axis;
        Element.Code := Range.getAxis;
        Element.Name := JStringToString(TJMotionEvent.JavaClass.axisToString(Element.Code));
        Device.Elements := Device.Elements + [Element];
        var Rest: Single := 0;
        if Range.getMin >= 0 then
          Rest := -1;
        FRestValues.AddOrSetValue(InputValueKey(Device.Id, Element.Kind, Element.Code),
          TInputValue.Create(Device.Id, Element.Kind, Element.Code, Rest));
      end;
      FDevices := FDevices + [Device];
    end;
  finally
    Ids.Free;
  end;
  // An Android runtime ID can change even though the descriptor is unchanged.
  // Discard that connection's state so held buttons cannot survive reconnects.
  for var Old in OldIds do
  begin
    var NewId: string;
    if FIds.TryGetValue(Old.Key, NewId) and (NewId = Old.Value) then
      Continue;
    for var Key in FValues.Keys.ToArray do
      if FValues[Key].DeviceId = Old.Value then
        FValues.Remove(Key);
  end;
end;

function TAndroidInputBackend.HandleInput(const Event: PAInputEvent): Boolean;
begin
  Result := False;
  var Source := AInputEvent_getSource(Event);
  if ((Source and AINPUT_SOURCE_GAMEPAD) <> AINPUT_SOURCE_GAMEPAD) and
    ((Source and AINPUT_SOURCE_JOYSTICK) <> AINPUT_SOURCE_JOYSTICK) and
    ((Source and AINPUT_SOURCE_DPAD) <> AINPUT_SOURCE_DPAD) then
    Exit;
  var RuntimeId := AInputEvent_getDeviceId(Event);
  var Id: string;
  if not FIds.TryGetValue(RuntimeId, Id) then
  begin
    Refresh;
    if not FIds.TryGetValue(RuntimeId, Id) then
      Exit;
  end;
  if AInputEvent_getType(Event) = AINPUT_EVENT_TYPE_KEY then
  begin
    var Code := AKeyEvent_getKeyCode(Event);
    if not IsControllerKey(Code) then
      Exit;
    var Action := AKeyEvent_getAction(Event);
    if (Action <> AKEY_EVENT_ACTION_DOWN) and (Action <> AKEY_EVENT_ACTION_UP) then
      Exit;
    PutValue(Id, TInputElementKind.Button, Code, Ord(Action = AKEY_EVENT_ACTION_DOWN));
    Result := True;
  end
  else if (AInputEvent_getType(Event) = AINPUT_EVENT_TYPE_MOTION) and
    ((Source and AINPUT_SOURCE_JOYSTICK) = AINPUT_SOURCE_JOYSTICK) then
  begin
    var Native := TJInputDevice.JavaClass.getDevice(RuntimeId);
    if Native = nil then
      Exit;
    var Ranges := Native.getMotionRanges;
    for var R := 0 to Ranges.size - 1 do
    begin
      var Range := TJInputDevice_MotionRange.Wrap(Ranges.get(R));
      if not Range.isFromSource(AINPUT_SOURCE_JOYSTICK) or (Range.getMax <= Range.getMin) then
        Continue;
      var Raw := AMotionEvent_getAxisValue(Event, Range.getAxis, 0);
      var Value: Single;
      if Range.getMin < 0 then
      begin
        if Abs(Raw) <= Range.getFlat then
          Value := 0
        else if Raw < 0 then
          Value := -Raw / Range.getMin
        else
          Value := Raw / Range.getMax;
      end
      else
        Value := 2 * (Raw - Range.getMin) / Range.getRange - 1;
      if (AMotionEvent_getAction(Event) and AMOTION_EVENT_ACTION_MASK) = AMOTION_EVENT_ACTION_CANCEL then
        if Range.getMin < 0 then
          Value := 0
        else
          Value := -1;
      PutValue(Id, TInputElementKind.Axis, Range.getAxis, EnsureRange(Value, -1.0, 1.0));
    end;
    Result := True;
  end;
end;

procedure TAndroidInputBackend.Reset;
begin
  FValues.Clear;
end;

function TAndroidInputBackend.Poll: TArray<TInputValue>;
begin
  var Values := TList<TInputValue>.Create;
  try
    for var Rest in FRestValues do
    begin
      var Value: TInputValue;
      if not FValues.TryGetValue(Rest.Key, Value) then
        Value := Rest.Value;
      Values.Add(Value);
    end;
    Result := PublishValues(Values.ToArray);
  finally
    Values.Free;
  end;
end;
{$ENDIF}

end.

