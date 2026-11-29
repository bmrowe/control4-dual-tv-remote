--- Dual TV Remote: one Control4 tab that controls two Samsung TVs in the same
--- room. The tab opens a web page (www/remote/index.html) where you launch
--- apps on either TV, drive either TV's remote, and set the room volume.
---
--- The TVs are not contacted directly. Commands go to the two Samsung driver
--- instances (REMOTE_* commands), which report back with SAMSUNG_STATE and
--- SAMSUNG_APPS.
---
--- Page -> driver: C4.sendCommand("DTV_*", {DATA = base64 JSON}) arrives in
---   UIRequest. The same command also arrives on the tab proxy; that copy is
---   dropped.
--- Driver -> page: C4:SendDataToUI("DUAL_TV", {STATE = base64 JSON}) with the
---   whole state each time (it is small).

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local log = require("lib.logging")
local persist = require("lib.persist")
local JSON = require("JSON")
local apps = require("dualtv.apps")

local UI_BINDING = 5001
local UI_CHANNEL = "DUAL_TV"
local TV_PROXY_BINDING = 5001
local LAST_ROOM = "LastRoom"

--- Room variable ids (Snap One's ROOM_VARS).
local ROOM_SELECTED = 1000
local ROOM_VOLUME = 1011
local ROOM_MUTED = 1018

--- After Watch TVs selects the room source, wait this long before powering the
--- other TV on again and opening default apps: switching the room's source can
--- send OFF to the TV that was the source before.
local REASSERT_MS = 4000
local DEFAULTS_MS = 5500

local SIDES = { "L", "R" }
local TV_PROPERTY = { L = "Left TV", R = "Right TV" }
local NAME_PROPERTY = { L = "Left TV Name", R = "Right TV Name" }
local DEFAULT_PROPERTY = { L = "Left Default App", R = "Right Default App" }
local APPS_KEY = { L = "AppsLeft", R = "AppsRight" }
local SLOTS = 8
local NONE = "None"

--- Keys the page may send, as Samsung driver proxy command names.
local KEYS = {
  UP = true,
  DOWN = true,
  LEFT = true,
  RIGHT = true,
  ENTER = true,
  CANCEL = true,
  ["HOME SCREEN"] = true,
  PLAY = true,
  PAUSE = true,
  SCAN_REV = true,
  SCAN_FWD = true,
}

--- What each Samsung driver last told us.
local tvs = {
  L = { power = "off", app = "", apps = {} },
  R = { power = "off", app = "", apps = {} },
}

local room = { id = nil, volume = nil, muted = false }

--- TVs the page has turned on or opened an app on since the last All off.
local wanted = { L = false, R = false }

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------

local function truthy(v)
  v = tostring(v or ""):lower()
  return v == "1" or v == "true"
end

--- The device picked in a side's Left TV / Right TV property. Composer may
--- give the TV proxy or the Samsung driver itself.
--- @return integer|nil
local function pickedId(side)
  local id = tonumber(Properties[TV_PROPERTY[side]])
  if id and id > 0 then
    return id
  end
  return nil
end

--- The Samsung driver for a side: the picked device, or the driver behind it
--- when a proxy was picked. Commands must go to the driver, since only it runs
--- ExecuteCommand; a proxy would treat them as TV buttons.
--- @return integer|nil
local function tvId(side)
  local picked = pickedId(side)
  if not picked then
    return nil
  end
  local ok, provider = pcall(C4.GetBoundProviderDevice, C4, picked, TV_PROXY_BINDING)
  provider = ok and tonumber(provider) or nil
  if provider and provider > 0 and provider ~= picked then
    return provider
  end
  return picked
end

--- The TV proxy (the device rooms know) of a side's Samsung driver.
local function tvProxy(side)
  local id = tvId(side)
  if not id then
    return nil
  end
  local proxy = next(C4:GetBoundConsumerDevices(id, TV_PROXY_BINDING) or {})
  return proxy or (pickedId(side) ~= id and pickedId(side) or nil)
end

--- The side a Samsung driver report came from, matched against the driver,
--- the picked device, or the proxy.
--- @return "L"|"R"|nil
local function sideOf(deviceId)
  deviceId = tonumber(deviceId)
  if not deviceId then
    return nil
  end
  for _, side in ipairs(SIDES) do
    if tvId(side) == deviceId or pickedId(side) == deviceId or tvProxy(side) == deviceId then
      return side
    end
  end
  return nil
end

local function audioSide()
  return Properties["Audio From"] == "Right" and "R" or "L"
end

local function tvName(side)
  local name = Properties[NAME_PROPERTY[side]]
  if IsEmpty(name) then
    return side == "L" and "Left" or "Right"
  end
  return name
end

--- A list property's app, or nil for None/empty.
local function propertyApp(property)
  local value = apps.clean(Properties[property])
  if value == "" or value == NONE then
    return nil
  end
  return value
end

--- @return string|nil
local function defaultApp(side)
  return propertyApp(DEFAULT_PROPERTY[side])
end

local function slotProperty(i)
  return "App " .. i
end

--- The apps in the slots, in order, skipping empty ones.
--- @return string[]
local function slotApps()
  local out = {}
  for i = 1, SLOTS do
    local app = propertyApp(slotProperty(i))
    if app then
      table.insert(out, app)
    end
  end
  return out
end

--- Every app either TV reported.
local function allApps()
  return apps.merge(tvs.L.apps, tvs.R.apps)
end

--- Fill the slot and default-app dropdowns from the scanned apps. A property's
--- current value stays in its list even if no TV reports it right now.
local function refreshPropertyLists()
  local all = allApps()
  local function update(property)
    local items = { NONE }
    for _, name in ipairs(all) do
      table.insert(items, name)
    end
    local current = propertyApp(property)
    if current and not apps.find(all, current) then
      table.insert(items, current)
    end
    UpdatePropertyList(property, table.concat(items, ","))
  end
  for i = 1, SLOTS do
    update(slotProperty(i))
  end
  for _, side in ipairs(SIDES) do
    update(DEFAULT_PROPERTY[side])
  end
end

-------------------------------------------------------------------------------
-- Page state
-------------------------------------------------------------------------------

local function uiState()
  local state = {
    v = 2,
    audio = audioSide(),
    room = { id = room.id, volume = room.volume, muted = room.muted },
    slots = slotApps(),
    all = allApps(),
    tvs = {},
  }
  for _, side in ipairs(SIDES) do
    state.tvs[side] = {
      name = tvName(side),
      configured = tvId(side) ~= nil,
      power = tvs[side].power,
      app = tvs[side].app,
      apps = tvs[side].apps,
      default = defaultApp(side) or "",
    }
  end
  return state
end

local function sendUi()
  local ok, json = pcall(JSON.encode, JSON, uiState())
  if not ok or type(json) ~= "string" then
    log:error("Could not encode page state: %s", json)
    return
  end
  C4:SendDataToUI(UI_CHANNEL, { STATE = C4:Base64Encode(json) })
end

--- Coalesce changes into one message.
local function uiChanged()
  SetTimer("PushUi", 100, sendUi)
end

local function updateTabIcon()
  local on = tvs.L.power == "on" or tvs.R.power == "on"
  C4:SendToProxy(UI_BINDING, "ICON_CHANGED", { icon = on and "on" or "", icon_description = on and "On" or "Off" })
end

-------------------------------------------------------------------------------
-- TVs
-------------------------------------------------------------------------------

local function subscribe(side)
  local id = tvId(side)
  if not id then
    return
  end
  C4:SendToDevice(id, "REMOTE_SUBSCRIBE", { DEVICE_ID = C4:GetDeviceID() })
  C4:SendToDevice(id, "REMOTE_GET_APPS", { DEVICE_ID = C4:GetDeviceID() })
end

local function power(side, state)
  wanted[side] = state == "on"
  local id = tvId(side)
  if id then
    C4:SendToDevice(id, "REMOTE_POWER", { STATE = state })
  end
end

--- Open an app by its home-screen name. A TV whose scanned list lacks the
--- app is skipped; one that has never been scanned is sent the name as is.
--- @param side "L"|"R"
--- @param app string
local function launch(side, app)
  local id = tvId(side)
  if not id or apps.clean(app) == "" then
    return
  end
  local name = app
  if #tvs[side].apps > 0 then
    name = apps.find(tvs[side].apps, app)
    if not name then
      log:info("%s TV does not have %s; not opening it there", tvName(side), app)
      return
    end
  end
  wanted[side] = true
  log:info("%s TV: open %s", tvName(side), name)
  C4:SendToDevice(id, "REMOTE_LAUNCH", { APP = name, LABEL = name })
  tvs[side].app = name
  uiChanged()
end

local function key(side, name, action)
  local id = tvId(side)
  if id and KEYS[name] then
    C4:SendToDevice(id, "REMOTE_KEY", { KEY = name, ACTION = action or "press" })
  end
end

-------------------------------------------------------------------------------
-- Room
-------------------------------------------------------------------------------

local function setRoom(id)
  id = tonumber(id)
  if not id or id <= 0 or id == room.id then
    return
  end
  if room.id then
    UnregisterVariableListener(room.id, ROOM_VOLUME)
    UnregisterVariableListener(room.id, ROOM_MUTED)
  end
  room.id = id
  persist:set(LAST_ROOM, id)
  room.volume = tonumber(C4:GetDeviceVariable(id, ROOM_VOLUME))
  room.muted = truthy(C4:GetDeviceVariable(id, ROOM_MUTED))
  RegisterVariableListener(id, ROOM_VOLUME, function(_, _, value)
    room.volume = tonumber(value)
    uiChanged()
  end)
  RegisterVariableListener(id, ROOM_MUTED, function(_, _, value)
    room.muted = truthy(value)
    uiChanged()
  end)
  uiChanged()
end

--- The room a tab press came from.
local function pressRoom(tParams)
  for _, k in ipairs({ "ROOM_ID", "ROOMID", "Room", "ROOM", "DEVICE_ID" }) do
    local id = tonumber(tParams and tParams[k])
    if id and id > 0 then
      return id
    end
  end
  return nil
end

local function ensureRoom()
  if room.id then
    return room.id
  end
  setRoom(persist:get(LAST_ROOM, nil) or C4:RoomGetId())
  return room.id
end

-------------------------------------------------------------------------------
-- Activities
-------------------------------------------------------------------------------

--- Make the audio TV the room's source unless it already is. All off sends
--- ROOM_OFF, which takes the room's audio path down, and opening an app on a TV
--- does not bring it back by itself; selecting the TV in the room does.
--- @return boolean selected true when the room was told to select it.
local function ensureRoomSource()
  if Properties["Select Room Source"] == "No" or not ensureRoom() then
    return false
  end
  local proxy = tvProxy(audioSide())
  if not proxy then
    log:warn("No TV proxy found for the %s TV; not selecting a room source", tvName(audioSide()))
    return false
  end
  if tonumber(C4:GetDeviceVariable(room.id, ROOM_SELECTED)) == proxy then
    return false
  end
  log:info("Selecting the %s TV as the source in room %d", tvName(audioSide()), room.id)
  C4:SendToDevice(room.id, "SELECT_VIDEO_DEVICE", { deviceid = proxy })
  -- Switching the room's source can turn off the TV that was the source before.
  SetTimer("WatchReassert", REASSERT_MS, function()
    for _, side in ipairs(SIDES) do
      if wanted[side] then
        power(side, "on")
      end
    end
  end)
  return true
end

--- Open an app on one TV, making sure the room's audio is up first.
local function launchWithAudio(side, app)
  ensureRoomSource()
  launch(side, app)
end

--- Watch TVs: turn both TVs on, select the audio TV as the room's source, and
--- open each TV's default app if it was off.
local function watch(roomId)
  if roomId then
    setRoom(roomId)
  end
  ensureRoom()
  local wasOff = { L = tvs.L.power ~= "on", R = tvs.R.power ~= "on" }
  log:info("Watch TVs in room %s", tostring(room.id))
  for _, side in ipairs(SIDES) do
    power(side, "on")
  end
  local selected = ensureRoomSource()

  local function openDefaults()
    for _, side in ipairs(SIDES) do
      local app = defaultApp(side)
      if app and wasOff[side] then
        launch(side, app)
      end
    end
  end
  if selected then
    SetTimer("WatchDefaults", DEFAULTS_MS, openDefaults)
  else
    openDefaults()
  end
end

local function allOff()
  CancelTimer("WatchReassert")
  CancelTimer("WatchDefaults")
  for _, side in ipairs(SIDES) do
    power(side, "off")
  end
  if room.id then
    C4:SendToDevice(room.id, "ROOM_OFF", {})
  end
end

-------------------------------------------------------------------------------
-- Init
-------------------------------------------------------------------------------

function OnDriverInit()
  gInitialized = false
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")
  for _, side in ipairs(SIDES) do
    tvs[side].apps = persist:get(APPS_KEY[side], {})
  end
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  for p, _ in pairs(Properties) do
    local ok, err = pcall(OnPropertyChanged, p)
    if not ok and err then
      log:error("Error in OnPropertyChanged for property '%s': %s", p, err)
    end
  end
  gInitialized = true
  UpdateProperty("Driver Status", "Running")
  refreshPropertyLists()
  for _, side in ipairs(SIDES) do
    subscribe(side)
  end
  ensureRoom()
  updateTabIcon()
end

function OnDriverDestroyed()
  for _, side in ipairs(SIDES) do
    local id = tvId(side)
    if id then
      C4:SendToDevice(id, "REMOTE_UNSUBSCRIBE", { DEVICE_ID = C4:GetDeviceID() })
    end
  end
end

-------------------------------------------------------------------------------
-- Properties
-------------------------------------------------------------------------------

function OPC.Driver_Version()
  C4:UpdateProperty("Driver Version", C4:GetDriverConfigInfo("version"))
end

function OPC.Log_Mode(propertyValue)
  log:setLogMode(propertyValue)
  CancelTimer("LogMode")
  if not log:isEnabled() then
    return
  end
  log:warn("Log mode '%s' will expire in 3 hours", propertyValue)
  SetTimer("LogMode", 3 * ONE_HOUR, function()
    log:warn("Setting log mode to 'Off' (timer expired)")
    UpdateProperty("Log Mode", "Off", true)
  end)
  OnPropertyChanged("Log Level")
end

function OPC.Log_Level(propertyValue)
  log:setLogLevel(propertyValue)
  DEBUGPRINT = log:getLogLevel() >= 6 and log:isPrintEnabled()
end

--- Startup replays every property through here, so only a real change of TV
--- forgets the saved app list.
local function tvChanged(side)
  local key = "Picked" .. side
  local picked = pickedId(side) or 0
  if persist:get(key, nil) == picked then
    return
  end
  persist:set(key, picked)
  tvs[side] = { power = "off", app = "", apps = {} }
  persist:set(APPS_KEY[side], {})
  if gInitialized then
    subscribe(side)
  end
  uiChanged()
end

function OPC.Left_TV()
  tvChanged("L")
end

function OPC.Right_TV()
  tvChanged("R")
end

OPC.Left_TV_Name = uiChanged
OPC.Right_TV_Name = uiChanged
OPC.Audio_From = uiChanged
OPC.Left_Default_App = uiChanged
OPC.Right_Default_App = uiChanged
for i = 1, SLOTS do
  OPC["App_" .. i] = uiChanged
end

-------------------------------------------------------------------------------
-- Reports from the Samsung drivers
-------------------------------------------------------------------------------

function EC.SAMSUNG_STATE(tParams)
  local side = sideOf(tParams.DEVICE_ID)
  if not side then
    log:warn("State from device %s, which is not the Left or Right TV", tostring(tParams.DEVICE_ID))
    return
  end
  local t = tvs[side]
  local was = t.power
  t.power = tParams.POWER or "off"
  t.app = tParams.APP or ""
  if t.power == "on" and was ~= "on" and #t.apps == 0 then
    -- From a timer, not from inside the Samsung driver's own SendToDevice.
    local id = tvId(side)
    SetTimer("AskApps" .. side, 50, function()
      C4:SendToDevice(id, "REMOTE_GET_APPS", { DEVICE_ID = C4:GetDeviceID() })
    end)
  end
  updateTabIcon()
  uiChanged()
end

function EC.SAMSUNG_APPS(tParams)
  local side = sideOf(tParams.DEVICE_ID)
  if not side then
    log:warn("Apps from device %s, which is not the Left or Right TV", tostring(tParams.DEVICE_ID))
    return
  end
  CancelTimer("ScanWait" .. side)
  local list = apps.parse(tParams.APPS)
  if #list == 0 then
    log:print("%s TV sent no apps; turn it on and run Scan TV Apps", tvName(side))
    return
  end
  tvs[side].apps = list
  persist:set(APPS_KEY[side], list)
  refreshPropertyLists()
  log:print("%s TV apps (%d): %s", tvName(side), #list, table.concat(list, ", "))
  uiChanged()
end

-------------------------------------------------------------------------------
-- Actions and programming commands
-------------------------------------------------------------------------------

function EC.WATCH_TVS()
  watch(nil)
end

function EC.ALL_OFF()
  allOff()
end

function EC.LAUNCH_APP(tParams)
  local app = apps.clean(tParams.App)
  if app == "" then
    return
  end
  local target = tParams.TV or "Both"
  if target ~= "Right" then
    launchWithAudio("L", app)
  end
  if target ~= "Left" then
    launchWithAudio("R", app)
  end
end

function EC.SCAN_APPS()
  for _, side in ipairs(SIDES) do
    local id = tvId(side)
    if not id then
      log:print("%s TV is not set", tvName(side))
    else
      log:print("Asking the %s TV (Samsung driver %d, picked %d) for its apps", tvName(side), id, pickedId(side))
      subscribe(side)
      SetTimer("ScanWait" .. side, 8 * ONE_SECOND, function()
        log:print(
          "No answer from the %s TV's Samsung driver (%d). Update it to the version with companion remote support.",
          tvName(side),
          id
        )
      end)
    end
  end
end

--- CUSTOM_SELECT source for the Launch App command.
function GetAppsForProgramming()
  local list = {}
  for _, name in ipairs(allApps()) do
    table.insert(list, { text = name, value = name })
  end
  if #list == 0 then
    table.insert(list, { text = "Run Scan TV Apps first", value = "" })
  end
  return list
end

-------------------------------------------------------------------------------
-- Tab proxy
-------------------------------------------------------------------------------

RFP[UI_BINDING] = function(_, strCommand, tParams)
  if strCommand == "SELECT" then
    watch(pressRoom(tParams))
  end
  -- DTV_* copies of page commands also land here; UIRequest handles them.
end

-------------------------------------------------------------------------------
-- Page commands
-------------------------------------------------------------------------------

local function pageData(tParams)
  local raw = tParams and tParams.DATA
  if IsEmpty(raw) then
    return {}
  end
  local ok, json = pcall(C4.Base64Decode, C4, raw)
  if not ok or type(json) ~= "string" then
    return {}
  end
  local ok2, data = pcall(JSON.decode, JSON, json)
  return (ok2 and type(data) == "table") and data or {}
end

local function validSide(s)
  return (s == "L" or s == "R") and s or nil
end

local PAGE = {}

--- The page's start-up check (scripts/split_webview.py) found a problem.
function PAGE.DTV_BOOT(data)
  log:warn("Watch TVs page did not start: %s (screen %s)", tostring(data.problem), tostring(data.screen))
end

function PAGE.DTV_HELLO()
  ensureRoom()
  sendUi()
end

function PAGE.DTV_KEY(data)
  local side = validSide(data.tv)
  if side then
    key(side, data.key, data.action)
  end
end

function PAGE.DTV_LAUNCH(data)
  local app = apps.find(allApps(), data.app) or apps.find(slotApps(), data.app)
  if not app then
    return
  end
  if data.tv == "L" or data.tv == "B" then
    launchWithAudio("L", app)
  end
  if data.tv == "R" or data.tv == "B" then
    launchWithAudio("R", app)
  end
end

function PAGE.DTV_POWER(data)
  local side = validSide(data.tv)
  if side and (data.state == "on" or data.state == "off") then
    power(side, data.state)
    if data.state == "on" then
      ensureRoomSource()
    end
  end
end

function PAGE.DTV_VOLUME(data)
  local level = tonumber(data.level)
  if not level or not ensureRoom() then
    return
  end
  level = math.floor(math.max(0, math.min(100, level)) + 0.5)
  room.volume = level
  C4:SendToDevice(room.id, "SET_VOLUME_LEVEL", { LEVEL = level })
end

function PAGE.DTV_MUTE()
  if ensureRoom() then
    C4:SendToDevice(room.id, "MUTE_TOGGLE", {})
  end
end

function PAGE.DTV_ALL_OFF()
  allOff()
end

function PAGE.DTV_SETTINGS(data)
  for _, side in ipairs(SIDES) do
    local value = data[side]
    if value ~= nil then
      UpdateProperty(DEFAULT_PROPERTY[side], apps.find(allApps(), value) or NONE)
    end
  end
  uiChanged()
end

for command, fn in pairs(PAGE) do
  UIR[command] = function(tParams)
    fn(pageData(tParams))
  end
end
