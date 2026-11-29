-- Loads the Dual TV Remote driver under the shim and drives it the way the
-- page, the tab, and the two Samsung drivers would.
--
-- Run from the driver root:
--   make test

local T = require("testlib")
require("c4_shim")

local JSON = require("JSON")

local ME, LEFT, RIGHT, LEFT_PROXY, RIGHT_PROXY, ROOM = 900, 101, 102, 201, 202, 50

local sent = {}
function C4:SendToDevice(id, command, params)
  table.insert(sent, { id = id, command = command, params = params or {} })
end
local ui = {}
function C4:SendDataToUI(channel, params)
  table.insert(ui, { channel = channel, params = params })
end
function C4:GetDeviceID()
  return ME
end
function C4:RoomGetId()
  return ROOM
end
local roomVars = { [1011] = "30", [1018] = "0" }
function C4:GetDeviceVariable(id, var)
  return id == ROOM and roomVars[var] or nil
end
function C4:GetBoundConsumerDevices(id, binding)
  if binding == 5001 and id == LEFT then
    return { [LEFT_PROXY] = "Left TV" }
  elseif binding == 5001 and id == RIGHT then
    return { [RIGHT_PROXY] = "Right TV" }
  end
  return {}
end
-- Composer handed us the proxies? Each resolves to its Samsung driver.
local LEFT_PICKED = 635
function C4:GetBoundProviderDevice(id, binding)
  if id == LEFT_PICKED and binding == 5001 then
    return LEFT
  end
  return 0
end
function C4:UpdateProperty(name, value)
  Properties[name] = value
end
local propertyLists = {}
function C4:UpdatePropertyList(name, list)
  propertyLists[name] = list
end

Properties = {
  ["Driver Status"] = "",
  ["Driver Version"] = "",
  ["Log Mode"] = "Off",
  ["Log Level"] = "3 - Info",
  ["Left TV"] = tostring(LEFT_PICKED),
  ["Left TV Name"] = "Left",
  ["Right TV"] = tostring(RIGHT),
  ["Right TV Name"] = "Right",
  ["Audio From"] = "Left",
  ["Select Room Source"] = "Yes",
  ["Left Default App"] = "DIRECTV STREAM",
  ["Right Default App"] = "MLB",
  ["App 1"] = "YouTube",
  ["App 2"] = "None",
  ["App 3"] = "DIRECTV STREAM",
  ["App 4"] = "NBA",
  ["App 5"] = "",
  ["App 6"] = "None",
  ["App 7"] = "None",
  ["App 8"] = "Netflix",
}

local function find(command, id)
  local out = {}
  for _, s in ipairs(sent) do
    if s.command == command and (id == nil or s.id == id) then
      table.insert(out, s)
    end
  end
  return out
end

local function lastState()
  ShimFireTimers()
  local msg = ui[#ui]
  if not msg then
    return nil
  end
  return JSON:decode(C4:Base64Decode(msg.params.STATE))
end

local function page(command, data)
  return UIRequest(command, { DATA = C4:Base64Encode(JSON:encode(data or {})) })
end

T.section("The driver loads, subscribes to both TVs, and watches the room")
local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local ok, err = pcall(dofile, here .. "../drivers/dual_tv_remote/driver.lua")
T.check("driver.lua loads", ok, err)
ok, err = pcall(OnDriverInit)
T.check("OnDriverInit", ok, err)
ok, err = pcall(OnDriverLateInit)
T.check("OnDriverLateInit", ok, err)
T.eq("left subscribed", #find("REMOTE_SUBSCRIBE", LEFT), 1)
T.eq("right subscribed", #find("REMOTE_SUBSCRIBE", RIGHT), 1)
T.eq("apps asked for", #find("REMOTE_GET_APPS"), 2)

T.section("The page gets the state on hello")
ok, err = pcall(page, "DTV_HELLO")
T.check("hello", ok, err)
local st = lastState()
T.eq("channel", ui[#ui].channel, "DUAL_TV")
T.eq("room volume", st.room.volume, 30)
T.eq("audio side", st.audio, "L")
T.eq("left default", st.tvs.L.default, "DIRECTV STREAM")
T.eq("right default", st.tvs.R.default, "MLB")
T.eq("slots in order, empty ones skipped", st.slots, { "YouTube", "DIRECTV STREAM", "NBA", "Netflix" })

T.section("Samsung reports reach the page")
ExecuteCommand("SAMSUNG_APPS", { DEVICE_ID = tostring(LEFT), APPS = "DIRECTV STREAM|NBA|Netflix|YouTube" })
ExecuteCommand("SAMSUNG_APPS", { DEVICE_ID = tostring(RIGHT), APPS = "MLB|Netflix|YouTube" })
T.eq("slot dropdown lists both TVs' apps", propertyLists["App 1"], "None,DIRECTV STREAM,MLB,NBA,Netflix,YouTube")
T.eq("default dropdown too", propertyLists["Right Default App"], "None,DIRECTV STREAM,MLB,NBA,Netflix,YouTube")
ExecuteCommand("SAMSUNG_APPS", { DEVICE_ID = tostring(RIGHT), APPS = "" })
T.eq("an empty reply keeps the last list", propertyLists["App 1"], "None,DIRECTV STREAM,MLB,NBA,Netflix,YouTube")
ExecuteCommand("SAMSUNG_STATE", { DEVICE_ID = tostring(RIGHT), POWER = "on", APP = "Peacock" })
st = lastState()
T.eq("right power", st.tvs.R.power, "on")
T.eq("right app", st.tvs.R.app, "Peacock")
T.eq("left still off", st.tvs.L.power, "off")

T.section("Tab press: room source, both TVs on, defaults only on the TV that was off")
sent = {}
ok, err = pcall(ReceivedFromProxy, 5001, "SELECT", { ROOM_ID = tostring(ROOM) })
T.check("SELECT handled", ok, err)
local sel = find("SELECT_VIDEO_DEVICE", ROOM)
T.eq("room selects the audio TV", sel[1] and sel[1].params.deviceid, LEFT_PROXY)
T.eq("both powered on", #find("REMOTE_POWER"), 2)
ShimFireTimers()
ShimFireTimers()
T.eq("power re-sent after the room switch", #find("REMOTE_POWER"), 4)
local launches = find("REMOTE_LAUNCH")
T.eq("one default launched", #launches, 1)
T.eq("on the left TV", launches[1] and launches[1].id, LEFT)
T.eq("by its name", launches[1] and launches[1].params.APP, "DIRECTV STREAM")

T.section("Page commands")
sent = {}
page("DTV_LAUNCH", { tv = "B", app = "Netflix" })
T.eq("launched on both", #find("REMOTE_LAUNCH"), 2)
sent = {}
page("DTV_LAUNCH", { tv = "B", app = "nba" })
local nba = find("REMOTE_LAUNCH")
T.eq("only the TV that has it", #nba == 1 and nba[1].id, LEFT)
T.eq("with the TV's spelling", nba[1] and nba[1].params.APP, "NBA")
page("DTV_LAUNCH", { tv = "L", app = "Not An App" })
T.eq("unknown apps dropped", #find("REMOTE_LAUNCH"), 1)
local choices = GetAppsForProgramming()
T.eq("programming list", choices[1] and choices[1].value, "DIRECTV STREAM")
ExecuteCommand("LAUNCH_APP", { App = "MLB", TV = "Both" })
T.eq("programming launch only where present", find("REMOTE_LAUNCH", RIGHT)[1].params.APP, "MLB")
page("DTV_KEY", { tv = "R", key = "UP", action = "hold" })
local k = find("REMOTE_KEY", RIGHT)[1]
T.eq("hold to the right TV", k and k.params.ACTION, "hold")
page("DTV_KEY", { tv = "R", key = "rm -rf", action = "press" })
T.eq("unknown keys dropped", #find("REMOTE_KEY"), 1)
page("DTV_VOLUME", { level = 142.4 })
local v = find("SET_VOLUME_LEVEL", ROOM)[1]
T.eq("volume clamped", v and v.params.LEVEL, 100)
page("DTV_MUTE")
T.eq("mute toggled", #find("MUTE_TOGGLE", ROOM), 1)
page("DTV_SETTINGS", { L = "", R = "netflix" })
T.eq("left default cleared", Properties["Left Default App"], "None")
T.eq("right default set, TV spelling", Properties["Right Default App"], "Netflix")
page("DTV_ALL_OFF")
T.eq("both off", #find("REMOTE_POWER"), 2)
T.eq("room off", #find("ROOM_OFF", ROOM), 1)

T.section("After All off, opening an app brings the room's audio back")
-- ROOM_OFF leaves the room with no source (variable 1000 = 0).
roomVars[1000] = "0"
sent = {}
page("DTV_LAUNCH", { tv = "R", app = "Netflix" })
local reselect = find("SELECT_VIDEO_DEVICE", ROOM)
T.eq("room selects the audio TV again", reselect[1] and reselect[1].params.deviceid, LEFT_PROXY)
T.eq(
  "app opened on the right TV",
  find("REMOTE_LAUNCH", RIGHT)[1] and find("REMOTE_LAUNCH", RIGHT)[1].params.APP,
  "Netflix"
)
ShimFireTimers()
local again = find("REMOTE_POWER", RIGHT)
T.eq("the TV being used is powered on again after the switch", again[#again] and again[#again].params.STATE, "on")
T.eq("the TV that stayed off is left off", #find("REMOTE_POWER", LEFT), 0)

T.section("A page that fails to start is logged")
ok, err = pcall(page, "DTV_BOOT", { problem = "part of the page didn't load (app.js)", screen = "390x760" })
T.check("DTV_BOOT handled", ok, err)

T.section("No reselect when the room already has the audio TV")
roomVars[1000] = tostring(LEFT_PROXY)
sent = {}
page("DTV_LAUNCH", { tv = "L", app = "YouTube" })
page("DTV_POWER", { tv = "R", state = "on" })
T.eq("no SELECT_VIDEO_DEVICE", #find("SELECT_VIDEO_DEVICE"), 0)

T.section("Scan reports a TV that does not answer")
sent = {}
ExecuteCommand("SCAN_APPS", {})
T.eq("asked the driver behind the picked proxy", #find("REMOTE_GET_APPS", LEFT), 1)
ExecuteCommand("SAMSUNG_APPS", { DEVICE_ID = tostring(LEFT), APPS = "Netflix" })
local printed = {}
local realPrint = print
print = function(...)
  table.insert(printed, table.concat({ ... }, " "))
end
ShimFireTimers()
print = realPrint
local noAnswer = table.concat(printed, "\n")
T.contains("right TV reported", noAnswer, "No answer from the Right TV")
T.excludes("left TV answered", noAnswer, "No answer from the Left TV")

T.section("A restart keeps the scanned app lists")
local persist = require("lib.persist")
local before = persist:get("AppsLeft", {})
OnPropertyChanged("Left TV")
T.eq("left list kept when the TV did not change", persist:get("AppsLeft", {}), before)
T.truthy("and it is not empty", #before > 0)

T.section("Room volume changes reach the page")
OnWatchedVariableChanged(ROOM, 1011, "44")
T.eq("volume", lastState().room.volume, 44)

T.finish()
