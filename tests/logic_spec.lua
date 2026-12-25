-- Tests for the code that never calls Rex: the saver kit, the screen, input, the idle policy,
-- idle providers, options, the saver registry, savers started by hand, and the savers that ship.
--
--   luajit tests/logic_spec.lua
--   lua tests/logic_spec.lua
--   rex config check tests/logic_spec.lua

local script_path = debug.getinfo(1, "S").source:gsub("^@", "")
local root_dir = script_path:match("^(.*)/tests/[^/]+$") or "."
package.path = root_dir .. "/?.lua;" .. root_dir .. "/lua/?.lua;" .. root_dir .. "/lua/?/init.lua;" .. package.path

local check = require("tests.helpers.check")
local Bundle = require("screensaver.bundle")
local ByHand = require("screensaver.byhand")
local Idle = require("screensaver.idle")
local Input = require("screensaver.input")
local Kit = require("screensaver.kit")
local Options = require("screensaver.options")
local Platform = require("screensaver.platform")
local Policy = require("screensaver.policy")
local Layout = require("screensaver.layout")
local Registry = require("screensaver.registry")
local Screen = require("screensaver.screen")
local Token = require("screensaver.token")
local Tty = require("screensaver.tty")

-- Options that touch nothing outside the checkout.
local function options(opts)
  local all = { dir = false, state_dir = "/nonexistent/screensaver-test" }
  for key, value in pairs(opts or {}) do
    all[key] = value
  end
  return Options.resolve(all)
end

---Run `fn` as if on Windows, or on anything else, with these environment variables.
---@param windows boolean
---@param env table<string, string>
---@param fn fun()
local function on_platform(windows, env, fn)
  local was_windows, getenv = Platform.windows, os.getenv
  Platform.windows = windows
  ---@diagnostic disable-next-line: duplicate-set-field
  os.getenv = function(name) -- luacheck: ignore 122
    return env[name]
  end
  local ok, err = pcall(fn)
  Platform.windows, os.getenv = was_windows, getenv -- luacheck: ignore 122
  if not ok then
    error(err, 0)
  end
end

local WINDOWS_ENV = {
  USERPROFILE = "C:\\Users\\me",
  APPDATA = "C:\\Users\\me\\AppData\\Roaming",
  LOCALAPPDATA = "C:\\Users\\me\\AppData\\Local",
  SystemRoot = "C:\\Windows",
}

-- Platform

check.test("files are under the home directory, or where XDG says", function()
  on_platform(false, { HOME = "/home/me" }, function()
    check.eq(Platform.config_dir(), "/home/me/.config/rex")
    check.eq(Platform.state_dir(), "/home/me/.local/state/rex/screensaver")
    check.eq(Platform.directory("@/plug/lua/init.lua"), "/plug/lua/")
    check.eq(Platform.slashes("/a\\b"), "/a\\b")
  end)
  on_platform(false, { HOME = "/home/me", XDG_CONFIG_HOME = "/c", XDG_STATE_HOME = "/s" }, function()
    check.eq({ Platform.config_dir(), Platform.state_dir() }, { "/c/rex", "/s/rex/screensaver" })
  end)
end)

check.test("on Windows they are where Rex keeps its own, with forward slashes", function()
  on_platform(true, WINDOWS_ENV, function()
    check.eq(Platform.home(), "C:/Users/me")
    check.eq(Platform.config_dir(), "C:/Users/me/AppData/Roaming/rex")
    check.eq(Platform.state_dir(), "C:/Users/me/AppData/Local/rex/state/screensaver")
    check.eq(Platform.directory("@C:\\plug\\lua\\init.lua"), "C:/plug/lua/")
    check.eq(Options.expand("~\\savers"), "C:/Users/me/savers")
  end)
end)

-- Terminal

check.test("the terminal's first words are taken off, with the modes that Windows says", function()
  check.eq({ Tty.ready("Rabc") }, { "abc" })
  check.eq({ Tty.ready("R") }, { "" })
  check.eq({ Tty.ready("R503,7 \27[8;24;80t") }, { "\27[8;24;80t", "503,7" })
  on_platform(true, WINDOWS_ENV, function()
    local argv = Tty.restore("503,7")
    ---@cast argv -nil
    check.eq(argv[#argv]:match("SetConsoleMode%(%$in, (%d+)%)"), "503")
    check.eq(Tty.restore("nonsense"), nil)
    check.eq(Tty.save(), nil)
  end)
end)

-- Bundles

-- Put a bundle's variables together the way a pane on another host does.
local function unbundle(env)
  local code, index = "", 1
  while env[Bundle.VARIABLE .. index] do
    code = code .. env[Bundle.VARIABLE .. index]
    index = index + 1
  end
  return code
end

check.test("every saver that ships can be sent to another host, in parts that fit", function()
  for _, name in ipairs(Registry.builtin) do
    local path = Registry.builtin_dir .. "/" .. name .. ".lua"
    local env, err = Bundle.env(path)
    if not env then
      error(name .. ": " .. tostring(err))
    end
    for variable, part in pairs(env) do
      if #part > Bundle.PART_SIZE then
        error(name .. ": " .. variable .. " is " .. #part .. " bytes")
      end
    end
    local code = unbundle(env)
    check.eq(code, (Bundle.build(path)))
    assert((loadstring or load)(code))
    check.eq(code:find('package.preload["screensaver.bundled_saver"]', 1, true) ~= nil, true)
  end
  check.eq(Bundle.BOOT:find('"', 1, true), nil)
end)

check.test("a bundle carries every module that the script and the savers load", function()
  local carried = {}
  for _, module in ipairs(Bundle.modules) do
    carried["screensaver." .. module] = true
  end
  local code = assert(Bundle.build(Registry.builtin_dir .. "/fire.lua"))
  for module in code:gmatch('require%("([%w_.]+)"%)') do
    if not carried[module] then
      error("a bundle requires " .. module .. " but doesn't carry it")
    end
  end
end)

check.test("a saver that can't be sent says why", function()
  local path = os.tmpname()
  local function saver(text)
    local file = assert(io.open(path, "w"))
    file:write(text)
    file:close()
    return select(2, Bundle.env(path))
  end
  local syntax, long = saver("return {"), saver("return { frame = '" .. ("x"):rep(Bundle.PART_SIZE) .. "' }")
  os.remove(path)
  check.eq(syntax:find("expected", 1, true) ~= nil or syntax:find("EOF", 1, true) ~= nil, true, syntax)
  check.eq(long, "a line of the saver is too long to send to another host")
  check.eq(Bundle.env("/nonexistent/saver.lua"), nil)
end)

-- Kit

check.test("hsl gives the primaries", function()
  check.eq(Kit.hsl(0, 1, 0.5), 0xFF0000)
  check.eq(Kit.hsl(120, 1, 0.5), 0x00FF00)
  check.eq(Kit.hsl(240, 1, 0.5), 0x0000FF)
  check.eq(Kit.hsl(0, 0, 1), 0xFFFFFF)
end)

check.test("rgb splits a color", function()
  check.eq({ Kit.rgb(0xFF8001) }, { 255, 128, 1 })
  check.eq({ Kit.rgb(0) }, { 0, 0, 0 })
end)

check.test("hsl wraps the hue", function()
  check.eq(Kit.hsl(-120, 1, 0.5), Kit.hsl(240, 1, 0.5))
  check.eq(Kit.hsl(360 + 30, 1, 0.5), Kit.hsl(30, 1, 0.5))
end)

check.test("a gradient runs through its stops, end to end", function()
  check.eq(Kit.gradient({ 0x000000, 0xFF8000 }, 3), { 0x000000, 0x804000, 0xFF8000 })
  check.eq(Kit.gradient({ 0x000000, 0x0000FF, 0x00FF00 }, 3), { 0x000000, 0x0000FF, 0x00FF00 })
end)

check.test("bounce moves, and turns at each wall", function()
  check.eq({ Kit.bounce(3, 1, 10, 1) }, { 4, 1, false })
  check.eq({ Kit.bounce(9.5, 1, 10, 1) }, { 10, -1, true })
  check.eq({ Kit.bounce(0.5, -1, 10, 1) }, { 0, 1, true })
end)

check.test("bounce stays put with no room, and counts no hits", function()
  check.eq({ Kit.bounce(4, 1, 0, 1) }, { 0, 1, false })
end)

check.test("glyphs splits text into characters", function()
  check.eq(Kit.glyphs("a█ ╗"), { "a", "█", " ", "╗" })
end)

-- Screen

-- What a flush wrote, without the synchronized-output wrapper.
local function flushed(screen)
  local text = screen:flush()
  return (text:gsub("^\27%[%?2026h", ""):gsub("\27%[0m\27%[%?2026l$", ""))
end

check.test("the first flush repaints, then draws at the cell in color", function()
  local screen = Screen.new(10, 4)
  screen:put(3, 2, "X", 0xFF8000)
  check.eq(flushed(screen), "\27[0m\27[2J\27[2;3H\27[38;2;255;128;0mX")
end)

check.test("nothing changed means nothing written", function()
  local screen = Screen.new(10, 4)
  screen:put(3, 2, "X", 0xFF8000)
  screen:flush()
  screen:clear()
  screen:put(3, 2, "X", 0xFF8000)
  check.eq(screen:flush(), "")
end)

check.test("a moved glyph is erased where it was", function()
  local screen = Screen.new(10, 4)
  screen:put(3, 2, "X")
  screen:flush()
  screen:clear()
  screen:put(4, 2, "X")
  -- Cell 3 becomes a blank and cell 4 the glyph, in one run from one cursor move.
  check.eq(flushed(screen), "\27[2;3H X")
end)

check.test("a blank after a colored glyph goes back to the terminal's own color", function()
  local screen = Screen.new(10, 4)
  screen:put(1, 1, "AB", 0x0000FF)
  screen:flush()
  screen:clear()
  screen:put(1, 1, "A", 0x00FF00)
  check.eq(flushed(screen), "\27[1;1H\27[38;2;0;255;0mA\27[39m ")
end)

check.test("a glyph that only changes color is written again", function()
  local screen = Screen.new(10, 4)
  screen:put(1, 1, "X", 0x0000FF)
  screen:flush()
  screen:clear()
  screen:put(1, 1, "X", 0x00FF00)
  check.eq(flushed(screen), "\27[1;1H\27[38;2;0;255;0mX")
end)

check.test("text takes a cell per character, and what falls outside is dropped", function()
  local screen = Screen.new(4, 2)
  screen:put(3, 1, "█╗██")
  screen:put(1, 5, "below")
  screen:put(-1, 2, "abc")
  check.eq(flushed(screen), "\27[0m\27[2J\27[1;3H█╗\27[2;1Hc")
end)

check.test("a fraction of a cell rounds down", function()
  local screen = Screen.new(10, 4)
  screen:put(3.9, 2.5, "X")
  check.eq(flushed(screen), "\27[0m\27[2J\27[2;3HX")
end)

check.test("a new size repaints from nothing", function()
  local screen = Screen.new(10, 4)
  screen:put(1, 1, "X")
  screen:flush()
  screen.resized = false
  screen:resize(20, 8)
  check.eq(screen.resized, true)
  check.eq({ screen.columns, screen.rows }, { 20, 8 })
  check.eq(flushed(screen), "\27[0m\27[2J")
end)

check.test("a background fills every row, and is set again for each later flush", function()
  local screen = Screen.new(3, 2)
  screen.background = 0x000010
  screen:put(2, 1, "X", 0xFF0000)
  check.eq(flushed(screen), "\27[0m\27[48;2;0;0;16m\27[2J\27[1;1H   \27[2;1H   \27[1;2H\27[38;2;255;0;0mX")
  screen:clear()
  screen:put(3, 1, "X", 0xFF0000)
  -- The blank left behind is written with the background still set.
  check.eq(flushed(screen), "\27[48;2;0;0;16m\27[1;2H \27[38;2;255;0;0mX")
  screen:clear()
  screen:put(3, 1, "X", 0xFF0000)
  check.eq(screen:flush(), "")
end)

check.test("changing the background repaints", function()
  local screen = Screen.new(2, 1)
  screen:put(1, 1, "X")
  screen:flush()
  screen.background = 0xFFFFFF
  check.eq(flushed(screen), "\27[0m\27[48;2;255;255;255m\27[2J\27[1;1H  \27[1;1HX")
  screen.background = nil
  check.eq(flushed(screen), "\27[0m\27[2J\27[1;1HX")
end)

check.test("two pixels share a cell: the glyph's color, and the one behind it", function()
  local screen = Screen.new(4, 2)
  screen:pixel(2, 1, 0xFF0000)
  screen:pixel(2, 2, 0x0000FF)
  screen:pixel(3, 2, 0x00FF00)
  -- The cell after goes back to the terminal's own background.
  check.eq(flushed(screen), "\27[0m\27[2J\27[1;2H\27[48;2;0;0;255m\27[38;2;255;0;0m▀\27[49m\27[38;2;0;255;0m▄")
  -- Only the lower pixel changes, and only its cell is written.
  screen:pixel(2, 2, 0x00FF00)
  check.eq(flushed(screen), "\27[1;2H\27[48;2;0;255;0m\27[38;2;255;0;0m▀")
  check.eq(screen:flush(), "")
end)

check.test("an erased pixel leaves the other one in its cell", function()
  local screen = Screen.new(1, 1)
  screen.background = 0x000010
  screen:pixel(1, 1, 0xFF0000)
  screen:pixel(1, 2, 0x0000FF)
  screen:flush()
  screen:pixel(1, 1)
  check.eq(flushed(screen), "\27[48;2;0;0;16m\27[1;1H\27[38;2;0;0;255m▄")
  screen:pixel(1, 2)
  check.eq(flushed(screen), "\27[48;2;0;0;16m\27[1;1H ")
end)

check.test("text over a pixel sits on the screen's background again", function()
  local screen = Screen.new(1, 1)
  screen:pixel(1, 1, 0xFF0000)
  screen:pixel(1, 2, 0x0000FF)
  screen:flush()
  screen:put(1, 1, "X", 0xFF0000)
  check.eq(flushed(screen), "\27[1;1H\27[38;2;255;0;0mX")
end)

check.test("eight dots share a cell, and its last color", function()
  local screen = Screen.new(2, 1)
  screen:dot(1, 1, 0xFF0000)
  screen:dot(1, 1, 0xFF0000)
  check.eq(screen.glyphs, { "⠁" })
  for y = 1, 4 do
    for x = 1, 2 do
      screen:dot(x, y, 0x0000FF)
    end
  end
  screen:dot(4, 4, 0x00FF00)
  check.eq({ screen.glyphs, screen.colors }, { { "⣿", "⢀" }, { 0x0000FF, 0x00FF00 } })
  screen:dot(2, 1)
  check.eq({ screen.glyphs[1], screen.colors[1] }, { "⣷", 0x0000FF })
  screen:dot(4, 4)
  check.eq(screen.glyphs[2], nil)
end)

check.test("pixels and dots outside the screen are dropped", function()
  local screen = Screen.new(3, 2)
  for _, at in ipairs({ { 0, 1 }, { 4, 1 }, { 1, 0 }, { 1, 5 } }) do
    screen:pixel(at[1], at[2], 0xFF0000)
  end
  for _, at in ipairs({ { 0, 1 }, { 7, 1 }, { 1, 0 }, { 1, 9 } }) do
    screen:dot(at[1], at[2], 0xFF0000)
  end
  check.eq(next(screen.glyphs), nil)
end)

-- Input

check.test("a size report is read, whole or in pieces", function()
  local input = Input.new()
  check.eq(input:feed("\27[8;40;120t"), { { type = "size", rows = 40, columns = 120 } })
  check.eq(input:feed("\27[8;4"), {})
  check.eq(input:pending(), true)
  check.eq(input:feed("0;12"), {})
  check.eq(input:feed("0t"), { { type = "size", rows = 40, columns = 120 } })
  check.eq(input:pending(), false)
end)

check.test("mouse reports tell a move, a click, and the wheel apart", function()
  local input = Input.new()
  check.eq(input:feed("\27[<35;10;20M"), { { type = "move", x = 10, y = 20 } })
  -- Moved with a button held.
  check.eq(input:feed("\27[<32;10;20M"), { { type = "move", x = 10, y = 20 } })
  check.eq(input:feed("\27[<0;10;20M"), { { type = "click", x = 10, y = 20 } })
  check.eq(input:feed("\27[<64;1;1M"), { { type = "scroll", x = 1, y = 1 } })
end)

check.test("anything else is a key", function()
  local input = Input.new()
  check.eq(input:feed("a"), { { type = "key" } })
  check.eq(input:feed("\27[A"), { { type = "key" } })
  check.eq(input:feed("\3"), { { type = "key" } })
  check.eq(input:feed("\27[8;24;80tq"), { { type = "size", rows = 24, columns = 80 }, { type = "key" } })
end)

check.test("Escape alone waits for more, then is a key", function()
  local input = Input.new()
  check.eq(input:feed("\27"), {})
  check.eq(input:flush(), { { type = "key" } })
  check.eq(input:flush(), {})
end)

-- Policy

check.test("below the threshold nothing happens until it could be reached", function()
  local state = Policy.new(300)
  check.eq({ Policy.tick(state, 10, 1000) }, { nil, 30 })
  check.eq({ Policy.tick(state, 290, 1000) }, { nil, 10 })
  check.eq({ Policy.tick(state, 299.8, 1000) }, { nil, 1 })
end)

check.test("idle past the threshold starts savers once", function()
  local state = Policy.new(300)
  check.eq((Policy.tick(state, 300, 1000)), "show")
  -- Closed, or never opened, while the person is still away: no second start.
  check.eq((Policy.tick(state, 400, 1100)), nil)
  -- Active again, then idle again: a new start.
  check.eq((Policy.tick(state, 5, 1200)), nil)
  check.eq((Policy.tick(state, 301, 1500)), "show")
end)

check.test("input after a saver appeared wakes it", function()
  local state = Policy.new(300)
  Policy.shown(state, "block:a", 1000)
  -- Idle for longer than the saver has been up: nobody has touched anything.
  check.eq((Policy.tick(state, 400, 1010)), nil)
  -- Idle for 1 s, with the saver up for 10 s: someone is back.
  check.eq((Policy.tick(state, 1, 1010)), "wake")
end)

check.test("the input that started a saver doesn't wake it", function()
  local state = Policy.new(300)
  Policy.shown(state, "block:a", 1000)
  check.eq((Policy.tick(state, 0.2, 1000)), nil)
  check.eq((Policy.tick(state, 1.2, 1001)), nil)
  check.eq((Policy.tick(state, 3.4, 1003)), nil)
end)

check.test("when only some input wakes, other input is looked into once and left alone", function()
  local state = Policy.new(300)
  Policy.shown(state, "block:a", 1000)
  local asked, answer = 0, 400
  local function waking()
    asked = asked + 1
    return answer
  end
  -- Nothing touched: no need to ask.
  check.eq((Policy.tick(state, 310, 1010, waking)), nil)
  check.eq(asked, 0)
  -- The pointer moved at 1010, and the last key is from before the saver.
  check.eq((Policy.tick(state, 1, 1011, waking)), nil)
  check.eq(asked, 1)
  for now = 1012, 1060 do
    check.eq((Policy.tick(state, now - 1010, now, waking)), nil)
  end
  -- Once more or twice in case the clocks disagree, and then not again.
  check.eq(asked <= 4, true)
  -- A key, right after another move.
  answer = 0.4
  check.eq((Policy.tick(state, 0.1, 1061, waking)), "wake")
end)

check.test("input that can't be told apart doesn't wake, and is asked about again", function()
  local state = Policy.new(300)
  Policy.shown(state, "block:a", 1000)
  local answer
  local function waking()
    return answer
  end
  check.eq((Policy.tick(state, 1, 1010, waking)), nil)
  answer = 11
  check.eq((Policy.tick(state, 11, 1020, waking)), "wake")
end)

check.test("a saver that someone touched takes the others with it", function()
  local state = Policy.new(300)
  Policy.shown(state, "block:a", 1000)
  Policy.shown(state, "block:b", 1000)
  check.eq(state.count, 2)
  check.eq(Policy.closed(state, "block:a", "exit"), true)
  check.eq(Policy.closed(state, "block:b", "exit"), false)
  check.eq(state.count, 0)
end)

check.test("savers that wake apart leave each other up, and more start once idle again", function()
  local state = Policy.new(300, true)
  check.eq((Policy.tick(state, 300, 1000)), "show")
  Policy.shown(state, "block:a", 1000)
  Policy.shown(state, "block:b", 1000)
  check.eq((Policy.tick(state, 400, 1100)), nil)
  -- Someone is back, and touches one.
  check.eq((Policy.tick(state, 1, 1200)), nil)
  check.eq(Policy.closed(state, "block:a", "exit"), false)
  check.eq((Policy.tick(state, 200, 1400)), nil)
  check.eq((Policy.tick(state, 300, 1500)), "show")
end)

check.test("a saver closed by request, or a block that isn't a saver, wakes nothing", function()
  local state = Policy.new(300)
  Policy.shown(state, "block:a", 1000)
  Policy.shown(state, "block:b", 1000)
  check.eq(Policy.closed(state, "block:a", "request"), false)
  check.eq(Policy.closed(state, "block:other", "exit"), false)
  check.eq(state.count, 1)
end)

check.test("a threshold of zero, or no idle time, never starts a saver", function()
  check.eq((Policy.tick(Policy.new(0), 99999, 1000)), nil)
  check.eq((Policy.tick(Policy.new(300), nil, 1000)), nil)
end)

-- Idle providers

local IOREG = [[
+-o IOHIDSystem  <class IOHIDSystem, id 0x100000456, registered, matched, active, busy 0 (0 ms), retain 9>
    {
      "HIDIdleTime" = 336034399208
    }
]]

-- A stand-in for rex.exec that answers by program.
local function exec_with(answers)
  return function(argv)
    local answer = answers[argv[1]]
    if answer == nil then
      return nil, "no such program"
    end
    return { ok = answer ~= false, code = answer == false and 1 or 0, stdout = answer or "" }
  end
end

check.test("the Mac's idle time is read from ioreg, in seconds", function()
  check.eq(Idle.parse_ioreg(IOREG), 336.034399208)
  check.eq(Idle.parse_ioreg("nothing here"), nil)
end)

check.test("an idle command's first number is its answer", function()
  check.eq(Idle.parse_seconds("42\n"), 42)
  check.eq(Idle.parse_seconds("idle: 3.5 s"), 3.5)
  check.eq(Idle.parse_seconds(""), nil)
end)

check.test("auto uses the Mac provider where ioreg answers", function()
  local provider = Idle.pick(options(), exec_with({ ["/usr/sbin/ioreg"] = IOREG }))
  ---@cast provider -nil
  check.eq({ provider.name, provider.platform }, { "mac", "macos" })
  check.eq(provider.seconds(), 336.034399208)
end)

check.test("the Mac provider asks for only the kinds of input it is given", function()
  local asked
  local answer = exec_with({ ["/usr/sbin/ioreg"] = IOREG, ["/usr/bin/osascript"] = "12.345\n" })
  local provider = Idle.pick(options(), function(argv)
    asked = argv
    return answer(argv)
  end)
  ---@cast provider -nil
  check.eq(provider.since({ "key", "click" }), 12.345)
  local events = {}
  for index = 6, #asked do
    events[#events + 1] = asked[index]
  end
  check.eq(events, { "10", "12", "1", "3", "25" })
  -- Every kind that the option takes has events behind it.
  for _, kind in ipairs(Options.WAKE_KINDS) do
    check.eq(provider.since({ kind }), 12.345)
    check.eq(#asked > 5, true)
  end
end)

check.test("auto prefers an idle command, and passes on its platform", function()
  local exec = exec_with({ ["/usr/sbin/ioreg"] = IOREG, ["my-idle"] = "7\n" })
  local provider = Idle.pick(options({ idle_command = { "my-idle" }, idle_platform = "windows" }), exec)
  ---@cast provider -nil
  check.eq({ provider.name, provider.platform, provider.seconds() }, { "command", "windows", 7 })
end)

check.test("no provider, and why, where nothing can tell", function()
  local provider, why = Idle.pick(options(), exec_with({}))
  check.eq(provider, nil)
  check.eq(why, "no idle provider works on this machine; set idle_command")
  provider, why = Idle.pick(options({ idle = "none" }), exec_with({ ["/usr/sbin/ioreg"] = IOREG }))
  check.eq({ provider, why }, { nil, "idle detection is turned off" })
end)

check.test("a failing idle command reports why", function()
  local provider = Idle.pick(options({ idle_command = { "my-idle" } }), exec_with({ ["my-idle"] = false }))
  ---@cast provider -nil
  check.eq({ provider.seconds() }, { nil, "my-idle exited with status 1" })
end)

-- What idle.ps1 prints, through a stand-in for rex.exec. Returns the provider, and a function
-- that has the helper print something.
local function windows_provider(opts)
  local print_line
  local exec = setmetatable({
    start = function(_, start_opts)
      print_line = start_opts.stdout
      return {
        running = function()
          return true
        end,
      }
    end,
  }, {
    __call = function()
      return nil, "no such program"
    end,
  })
  local provider, why = Idle.pick(options(opts), exec)
  if not provider then
    error(why)
  end
  return provider, print_line
end

check.test("on Windows a helper says the idle time, and tells the pointer from the rest", function()
  on_platform(true, WINDOWS_ENV, function()
    local provider, says = windows_provider()
    check.eq({ provider.name, provider.platform }, { "windows", "windows" })
    check.eq({ provider.seconds() }, { nil, "Windows hasn't said yet" })
    says("3.5 120.5\r\n")
    says("4.5 121.5\r\n5.5 122.5\r\n")
    check.eq(provider.seconds(), 5.5)
    check.eq(provider.since({ "key", "click", "scroll" }), 122.5)
    check.eq((provider.since({ "key", "click" })), nil)
    check.eq((provider.since({ "key", "move" })), nil)
  end)
end)

check.test("in a Windows service the idle time comes from the reporter's file, while it is fresh", function()
  on_platform(true, WINDOWS_ENV, function()
    local provider, says = windows_provider()
    says("service\r\n")
    local _, why = provider.seconds()
    check.eq(tostring(why):find("windows/idle-reporter.ps1", 1, true) ~= nil, true)
    -- The report's name is always the same, so stand in a file that no other run of this shares.
    local path, read = os.tmpname(), Token.read
    ---@diagnostic disable-next-line: duplicate-set-field
    Token.read = function(name)
      return read(name == "/nonexistent/screensaver-test/idle.txt" and path or name)
    end
    local function reported(time)
      local file = assert(io.open(path, "w"))
      file:write(time .. " 61.5 300.5\n")
      file:close()
      return (provider.seconds())
    end
    local fresh, rest = reported(os.time()), provider.since({ "key", "click", "scroll" })
    local stale = reported(os.time() - 60)
    Token.read = read
    os.remove(path)
    check.eq({ fresh, rest, stale }, { 61.5, 300.5, nil })
  end)
end)

check.test("there is no Windows provider elsewhere", function()
  on_platform(false, { HOME = "/home/me" }, function()
    check.eq((Idle.pick(options({ idle = "windows" }), exec_with({}))), nil)
  end)
end)

-- Options

check.test("the defaults start the DVD saver after five minutes, over the whole window", function()
  local resolved = Options.resolve()
  check.eq({ resolved.idle_minutes, resolved.saver, resolved.bounds }, { 5, "dvd", { 0, 0, 1, 1 } })
  check.eq({ resolved.cover, resolved.wake_all }, { "window", true })
  check.eq({ resolved.idle, resolved.sessions, resolved.watch, resolved.key }, { "auto", "attached", true, false })
end)

check.test("resolving resolved options changes nothing", function()
  local savers = { pipes = { command = { "pipes.sh" } }, field = { block = "a.b.c", options = { seed = 101 } } }
  local once = options({ saver = { "dvd", "pipes" }, savers = savers, key = "f6" })
  check.eq(Options.resolve(once), once)
end)

check.test("a typo is an error that names the option", function()
  check.raises(function()
    Options.resolve({ idle_minuts = 3 })
  end, 'there is no "idle_minuts" option')
  check.raises(function()
    Options.resolve({ idle_minutes = -1 })
  end, "the idle_minutes option must be")
  check.raises(function()
    Options.resolve({ bounds = { 0.5, 0, 0.8, 1 } })
  end, "the bounds option must be")
  check.raises(function()
    Options.resolve({ savers = { ["bad name"] = "x.lua" } })
  end, "the savers option must be")
  check.raises(function()
    Options.resolve({ savers = { both = { command = { "a" }, path = "b.lua" } } })
  end, 'see "both"')
  check.raises(function()
    Options.resolve({ sessions = "some" })
  end, "the sessions option must be")
  check.raises(function()
    Options.resolve({ cover = "tabs" })
  end, 'the cover option must be "window" or "panes"')
  check.raises(function()
    Options.resolve({ wake_all = "no" })
  end, "the wake_all option must be true or false")
  check.raises(function()
    Options.resolve({ hosts = "build" })
  end, "the hosts option must be")
end)

check.test("a saver is a path, a command, or a block, with only what goes with that", function()
  local TYPE = "dev.swiber.hubble.field"
  for name, right in pairs({
    bare = { block = TYPE },
    whole = { block = TYPE, options = { seed = 101 }, title = "Hubble" },
    plain = { block = TYPE, options = {} },
    deep = { block = "a-b.c_d.e.f" },
    lua = { path = "a.lua", title = "A" },
    program = { command = { "a" }, pause_file = true },
  }) do
    check.eq(options({ savers = { [name] = right } }).savers[name], right)
  end
  for name, wrong in pairs({
    two_kinds = { block = TYPE, command = { "a" } },
    two_others = { block = TYPE, path = "a.lua" },
    all_three = { block = TYPE, path = "a.lua", command = { "a" } },
    no_kind = { title = "Hubble" },
    only_options = { options = { seed = 101 } },
    short = { block = "swiber.hubble" },
    one_word = { block = "hubble" },
    empty = { block = "" },
    empty_label = { block = "dev..field" },
    trailing_dot = { block = "dev.hubble." },
    leading_dot = { block = ".hubble.field" },
    spaced = { block = "dev.swiber.hubble field" },
    not_text = { block = { TYPE } },
    not_a_table = { block = TYPE, options = "seed=101" },
    options_of_command = { command = { "a" }, options = { seed = 101 } },
    options_of_path = { path = "a.lua", options = { seed = 101 } },
    paused = { block = TYPE, pause_file = true },
    not_paused = { block = TYPE, pause_file = false },
    paused_path = { path = "a.lua", pause_file = true },
    bad_title = { block = TYPE, title = 5 },
  }) do
    check.raises(function()
      Options.resolve({ savers = { [name] = wrong } })
    end, '{ block = "a.block.type", options = { ... } }, or false (see "' .. name .. '")')
  end
end)

check.test("everything wakes a saver unless the wake option says what does", function()
  check.eq(Options.wakes_on_all(options().wake), true)
  check.eq(options({ wake = "key" }).wake, { "key" })
  local some = options({ wake = { "key", "click" } })
  check.eq(some.wake, { "key", "click" })
  check.eq(Options.wakes_on_all(some.wake), false)
  for _, wrong in ipairs({ "mouse", {}, { "key", "mouse" }, false }) do
    check.raises(function()
      Options.resolve({ wake = wrong })
    end, "the wake option must be")
  end
end)

check.test("a leading ~ is the home directory", function()
  local home = Platform.home()
  check.eq(Options.resolve({ dir = "~/savers", state_dir = "~" }).dir, home .. "/savers")
  check.eq(Options.expand("~x/y"), "~x/y")
end)

-- Registry

check.test("the DVD saver ships with the plugin", function()
  local saver = Registry.find(options(), "dvd")
  ---@cast saver -nil
  check.eq({ saver.name, saver.source }, { "dvd", "builtin" })
  check.eq(saver.path, root_dir .. "/lua/screensaver/savers/dvd.lua")
end)

check.test("the savers option adds a Lua saver or a command, and hides a saver", function()
  local resolved = options({
    savers = {
      mine = "~/mine.lua",
      pipes = { command = { "pipes.sh", "-t", "1" }, title = "Pipes" },
      dvd = false,
    },
  })
  local mine = Registry.find(resolved, "mine")
  ---@cast mine -nil
  check.eq({ mine.source, mine.path }, { "option", Platform.home() .. "/mine.lua" })
  local pipes = Registry.find(resolved, "pipes")
  ---@cast pipes -nil
  check.eq({ pipes.title, pipes.command, pipes.path }, { "Pipes", { "pipes.sh", "-t", "1" }, nil })
  check.eq({ Registry.find(resolved, "dvd") }, { nil, 'The "dvd" saver is turned off' })
end)

check.test("the savers option adds a block, with its options as they were given", function()
  local given = { seed = 101, colors = { "red", "blue" } }
  local resolved = options({
    savers = {
      hubble = { block = "dev.swiber.hubble.field", options = given, title = "Hubble" },
      bare = { block = "a.b.c" },
    },
  })
  check.eq({ Registry.find(resolved, "hubble") }, {
    { name = "hubble", title = "Hubble", source = "option", block = "dev.swiber.hubble.field", options = given },
  })
  check.eq(
    { Registry.find(resolved, "bare") },
    { { name = "bare", title = "bare", source = "option", block = "a.b.c" } }
  )
end)

check.test("an unknown or malformed name is an error", function()
  check.eq({ Registry.find(options(), "nope") }, { nil, 'There is no saver named "nope"' })
  check.eq({ Registry.find(options(), "../etc/passwd") }, { nil, "\"../etc/passwd\" isn't a saver's name" })
end)

check.test("names lists what ships, the directory's Lua files, and the option", function()
  local listed
  local function exec(argv)
    listed = argv
    return { ok = true, stdout = "pulse.lua\nnotes.txt\nbad name.lua\nrain.lua\n" }
  end
  local resolved = options({ dir = "/savers", savers = { bonsai = { command = { "cbonsai" } }, rain = false } })
  check.eq(Registry.names(resolved, exec), { "bonsai", "dvd", "fire", "life", "matrix", "pipes", "pulse", "starfield" })
  on_platform(false, {}, function()
    Registry.names(resolved, exec)
    check.eq(listed, { "/bin/ls", "-1", "/savers" })
  end)
end)

check.test("on Windows cmd lists the directory, whose name never reaches its command line", function()
  local listed, with
  local function exec(argv, opts)
    listed, with = argv, opts
    return { ok = true, stdout = "pulse.lua\r\nnotes.txt\r\n" }
  end
  on_platform(true, WINDOWS_ENV, function()
    local names = Registry.names(options({ dir = "C:/me & you/savers" }), exec)
    check.eq(names, { "dvd", "fire", "life", "matrix", "pipes", "pulse", "starfield" })
  end)
  check.eq(table.concat(listed, " "):find("me & you", 1, true), nil)
  check.eq(with.env.SCREENSAVER_DIR, '"C:\\me & you\\savers"')
end)

check.test("choose takes the option's saver, one of its list, or any saver at random", function()
  local function exec()
    return { ok = false, stdout = "" }
  end
  local function last(count)
    return count
  end
  check.eq(Registry.choose(options({ saver = "pulse" }), exec, last), { "pulse" })
  check.eq(Registry.choose(options({ saver = { "a", "b", "c" } }), exec, last), { "c" })
  check.eq(Registry.choose(options({ saver = "random", savers = { zed = "z.lua" } }), exec, last), { "zed" })
end)

check.test("savers for each pane are all of the ones to pick from, shuffled", function()
  local function exec()
    return { ok = false, stdout = "" }
  end
  local function first()
    return 1
  end
  local list = { "a", "b", "c" }
  check.eq(Registry.choose(options({ cover = "panes", saver = list }), exec, first), { "b", "c", "a" })
  check.eq(list, { "a", "b", "c" }, "the option itself")
  check.eq(Registry.choose(options({ cover = "panes", saver = "pulse" }), exec, first), { "pulse" })
  local every = Registry.choose(options({ cover = "panes", saver = "random" }), exec, math.random)
  table.sort(every)
  check.eq(every, Registry.builtin)
  local savers = { clock = { command = { "tty-clock" } } }
  local sent = options({ cover = "panes", saver = { "fire", "clock", "life" }, savers = savers })
  check.eq(Registry.choose_portable(sent, exec, first), { "life", "fire" })
end)

check.test("savers that can't be found are left out, and said", function()
  local savers, err = Registry.find_all(options(), { "nope", "fire", "dvd" })
  check.eq({ #savers, savers[1].name, savers[2].name }, { 2, "fire", "dvd" })
  check.eq(err, 'There is no saver named "nope"')
  check.eq({ Registry.find_all(options(), {}) }, { {}, "There are no savers to choose from" })
end)

check.test("another host gets a saver that can be sent there", function()
  local function exec()
    return { ok = false, stdout = "" }
  end
  local function last(count)
    return count
  end
  local savers = { clock = { command = { "tty-clock" } }, zed = { command = { "zed" } } }
  local function portable(saver)
    return Registry.choose_portable(options({ saver = saver, savers = savers }), exec, last)
  end
  check.eq(portable("pipes"), { "pipes" })
  check.eq(portable({ "fire", "clock" }), { "fire" })
  check.eq(portable("clock"), { "dvd" })
  check.eq(portable("random"), { "starfield" })
  -- Nor is the plugin that provides a block.
  savers.zoom = { block = "a.b.c" }
  check.eq(portable({ "fire", "zoom" }), { "fire" })
  check.eq(portable("zoom"), { "dvd" })
  check.eq(portable("random"), { "starfield" })
end)

-- Layout

check.test("saver panes are the floating blocks with the saver's label", function()
  local view = {
    windows = {
      {
        window_id = "window:1",
        layers = {
          { kind = "tiled", blocks = { { block_id = "block:shell", label = "Screensaver" } } },
          { kind = "floating", layer_id = "layer:f", blocks = { { block_id = "block:saver", label = "Screensaver" } } },
          { kind = "floating", layer_id = "layer:g", blocks = { { block_id = "block:notes", label = "notes" } } },
        },
      },
      { window_id = "window:2", layers = { { kind = "tiled" } } },
    },
  }
  check.eq(Layout.find(view), { { block_id = "block:saver", layer_id = "layer:f", window_id = "window:1" } })
  check.eq(Layout.find({}), {})
end)

-- A window with a pane on the left, two on the right, and one that floats over them.
local function split_window()
  return {
    window_id = "window:1",
    focused_block_id = "block:low",
    layers = {
      {
        kind = "tiled",
        layout = {
          rect = { 0, 0, 1, 1 },
          split = {
            before = { rect = { 0, 0, 0.5, 1 }, block_id = "block:left" },
            after = {
              rect = { 0.5, 0, 0.5, 1 },
              split = {
                before = { rect = { 0.5, 0, 0.5, 0.25 }, block_id = "block:high" },
                after = { rect = { 0.5, 0.25, 0.5, 0.75 }, block_id = "block:low" },
              },
            },
          },
        },
      },
      { kind = "floating", layout = { rect = { 0.25, 0.25, 0.5, 0.5 }, block_id = "block:notes" } },
    },
  }
end

check.test("one saver goes over the window, however it is split", function()
  local whole = options({ bounds = { 0.1, 0.1, 0.8, 0.8 } })
  check.eq(Layout.spots(split_window(), whole), { { bounds = { 0.1, 0.1, 0.8, 0.8 }, focus = true } })
end)

check.test("or one over each pane, from back to front, with the focus where it was", function()
  check.eq(Layout.spots(split_window(), options({ cover = "panes" })), {
    { bounds = { 0, 0, 0.5, 1 }, focus = false, block_id = "block:left" },
    { bounds = { 0.5, 0, 0.5, 0.25 }, focus = false, block_id = "block:high" },
    { bounds = { 0.5, 0.25, 0.5, 0.75 }, focus = true, block_id = "block:low" },
    { bounds = { 0.25, 0.25, 0.5, 0.5 }, focus = false, block_id = "block:notes" },
  })
end)

check.test("bounds are a part of each pane, and never reach past the window", function()
  local spots = Layout.spots(split_window(), options({ cover = "panes", bounds = { 0.5, 0, 0.5, 1 } }))
  check.eq({ spots[1].bounds, spots[2].bounds }, { { 0.25, 0, 0.25, 1 }, { 0.75, 0, 0.25, 0.25 } })
  for parts = 1, 60 do
    for part = 0, parts - 1 do
      local rect = { part / parts, part / parts, 1 / parts, 1 / parts }
      local window = { layers = { { kind = "tiled", layout = { rect = rect, block_id = "block:a" } } } }
      local bounds = Layout.spots(window, options({ cover = "panes" }))[1].bounds
      if bounds[1] + bounds[3] > 1 or bounds[2] + bounds[4] > 1 then
        error("part " .. part .. " of " .. parts .. " reaches past the window")
      end
    end
  end
end)

-- The panes that savers would go over, and which of those savers gets the focus.
local function covered(window, opts, covers)
  local found = {}
  for index, spot in ipairs(Layout.spots(window, opts, covers)) do
    found[index] = spot.block_id .. (spot.focus and " focused" or "")
  end
  return found
end

check.test("only what a zoomed pane leaves in sight gets a saver", function()
  local panes = options({ cover = "panes" })
  -- A floating pane covers everything, but only until a saver has the focus. So they all get one.
  local window = split_window()
  window.focused_block_id, window.zoomed_block_id = "block:notes", "block:notes"
  check.eq(covered(window, panes), { "block:left", "block:high", "block:low", "block:notes focused" })
  local spots, zoomed = Layout.spots(window, panes)
  check.eq({ spots[4].bounds, zoomed }, { { 0.25, 0.25, 0.5, 0.5 }, "block:notes" })
  check.eq(select(2, Layout.spots(window, options({}))), nil)
  -- A tile covers the other tiles, and floating panes stay in front of it.
  window = split_window()
  window.zoomed_block_id, window.tiled_zoomed_block_id = "block:low", "block:low"
  check.eq(covered(window, panes), { "block:low focused", "block:notes" })
  spots, zoomed = Layout.spots(window, panes)
  check.eq({ spots[1].bounds, zoomed == nil }, { { 0, 0, 1, 1 }, true })
  window.zoomed_block_id, window.focused_block_id = nil, "block:notes"
  check.eq(covered(window, panes), { "block:low", "block:notes focused" })
end)

check.test("a minimized pane gets no saver, and some saver always has the focus", function()
  local window = split_window()
  window.layers[2].state = "minimized"
  window.focused_block_id = "block:notes"
  local spots = Layout.spots(window, options({ cover = "panes" }))
  check.eq({ #spots, spots[1].focus, spots[2].focus, spots[3].focus }, { 3, true, false, false })
  -- A window whose layers are empty still gets one.
  local empty = { layers = { { kind = "tiled" } } }
  check.eq(Layout.spots(empty, options({ cover = "panes" })), { { bounds = { 0, 0, 1, 1 }, focus = true } })
end)

-- Put a saver over a place in a window.
local function put_saver(window, block_id, bounds)
  window.layers[#window.layers + 1] = {
    kind = "floating",
    layer_id = "layer:" .. block_id,
    bounds = bounds,
    blocks = { { block_id = block_id, label = "Screensaver" } },
    layout = { rect = bounds, block_id = block_id },
  }
end

check.test("a window that shows a saver gets no more, unless they wake apart", function()
  local window = split_window()
  put_saver(window, "block:s1", { 0, 0, 0.5, 1 })
  put_saver(window, "block:s2", { 0.5, 0.25, 0.5, 0.7499 })
  check.eq(Layout.spots(window, options({ cover = "panes" })), {})
  check.eq(Layout.spots(window, options({ wake_all = false })), {}, "one over the window")
  local apart = options({ cover = "panes", wake_all = false })
  local bare = {}
  for index, spot in ipairs(Layout.spots(window, apart)) do
    bare[index] = { spot.block_id, spot.focus }
  end
  -- Neither had the focus, and what does is covered, so the first of the new ones gets it.
  check.eq(bare, { { "block:high", true }, { "block:notes", false } })
  window.focused_block_id = "block:s2"
  check.eq(Layout.spots(window, apart)[1].focus, false, "with the focus in a saver already")
  put_saver(window, "block:s3", { 0.5, 0, 0.5, 0.25 })
  put_saver(window, "block:s4", { 0.25, 0.25, 0.5, 0.5 })
  check.eq(Layout.spots(window, apart), {})
end)

check.test("savers that wake apart follow their panes, and close with them", function()
  local apart = options({ cover = "panes", wake_all = false })
  local window, covers = split_window(), {}
  put_saver(window, "block:s1", { 0, 0, 0.5, 1 })
  put_saver(window, "block:s2", { 0.5, 0.25, 0.5, 0.75 })
  put_saver(window, "block:lost", { 0.1, 0.1, 0.1, 0.1 })
  check.eq(Layout.moved(window, apart, covers, {}), {})
  check.eq(covers, { ["block:s1"] = "block:left", ["block:s2"] = "block:low" })
  -- The border between the two on the right moves up.
  local right = window.layers[1].layout.split.after.split
  right.before.rect, right.after.rect = { 0.5, 0, 0.5, 0.1 }, { 0.5, 0.1, 0.5, 0.9 }
  check.eq(Layout.moved(window, apart, covers, {}), {
    { block_id = "block:s2", layer_id = "layer:block:s2", bounds = { 0.5, 0.1, 0.5, 0.9 } },
  })
  -- The pane below closes, and the one above gets its place.
  window.layers[1].layout.split.after = { rect = { 0.5, 0, 0.5, 1 }, block_id = "block:high" }
  check.eq(Layout.moved(window, apart, covers, {}), { { block_id = "block:s2", layer_id = "layer:block:s2" } })
  -- The pane on the left is zoomed, over all the others.
  window.tiled_zoomed_block_id = "block:left"
  check.eq(Layout.moved(window, apart, covers, {}), {
    { block_id = "block:s1", layer_id = "layer:block:s1", bounds = { 0, 0, 1, 1 } },
    { block_id = "block:s2", layer_id = "layer:block:s2" },
  })
  -- And then a floating one, which is in front of that too.
  window.tiled_zoomed_block_id, window.zoomed_block_id = nil, "block:notes"
  check.eq(Layout.moved(window, apart, covers, {}), {
    { block_id = "block:s1", layer_id = "layer:block:s1" },
    { block_id = "block:s2", layer_id = "layer:block:s2" },
  })
end)

check.test("panes in the same place each keep a saver of their own", function()
  local apart = options({ cover = "panes", wake_all = false })
  local function stacked()
    local window = split_window()
    window.layers[2].layout.rect = { 0, 0, 0.5, 1 }
    return window
  end
  local left = { 0, 0, 0.5, 1 }
  -- One saver there leaves one of the two bare: the one in front, unless it is known to be covered.
  local window = stacked()
  put_saver(window, "block:s1", left)
  check.eq(covered(window, apart), { "block:high", "block:low focused", "block:notes" })
  check.eq(
    covered(window, apart, { ["block:s1"] = "block:notes" }),
    { "block:left", "block:high", "block:low focused" }
  )
  -- With both up, the floating pane takes only its own saver with it.
  put_saver(window, "block:s2", left)
  local covers = {}
  check.eq(Layout.moved(window, apart, covers, {}), {})
  check.eq(covers, { ["block:s1"] = "block:left", ["block:s2"] = "block:notes" })
  window.layers[2].layout.rect = { 0, 0, 0.25, 1 }
  check.eq(Layout.moved(window, apart, covers, {}), {
    { block_id = "block:s2", layer_id = "layer:block:s2", bounds = { 0, 0, 0.25, 1 } },
  })
  table.remove(window.layers, 2)
  check.eq(Layout.moved(window, apart, covers, {}), { { block_id = "block:s2", layer_id = "layer:block:s2" } })
end)

check.test("a saver whose pane was split is still a saver, and isn't resized under the other half", function()
  local window = split_window()
  put_saver(window, "block:s1", { 0, 0, 0.5, 1 })
  local layer = window.layers[3]
  table.insert(layer.blocks, 1, { block_id = "block:new", label = "shell" })
  layer.layout = {
    rect = { 0, 0, 0.5, 1 },
    split = {
      before = { rect = { 0, 0, 0.25, 1 }, block_id = "block:new" },
      after = { rect = { 0.25, 0, 0.25, 1 }, block_id = "block:s1" },
    },
  }
  check.eq(Layout.spots(window, options()), {})
  check.eq(Layout.spots(window, options({ cover = "panes" })), {})
  local apart, covers = options({ cover = "panes", wake_all = false }), {}
  check.eq(covered(window, apart, covers), { "block:high", "block:low focused", "block:notes", "block:new" })
  check.eq(covers, { ["block:s1"] = "block:left" })
  window.layers[1].layout.split.before.rect = { 0, 0, 0.4, 1 }
  check.eq(Layout.moved(window, apart, covers, {}), {})
end)

-- Do to a window what Rex would: move its borders and its layers.
local function apply(window, moved, resized)
  local function lay_out(node, rect)
    node.rect = rect
    local split = node.split
    if split then
      local at = split.direction == "vertical" and 2 or 1
      local before, after = { rect[1], rect[2], rect[3], rect[4] }, { rect[1], rect[2], rect[3], rect[4] }
      before[at + 2] = rect[at + 2] * split.ratio
      after[at], after[at + 2] = rect[at] + before[at + 2], rect[at + 2] - before[at + 2]
      lay_out(split.before, before)
      lay_out(split.after, after)
    end
  end
  local function has(node, block_id)
    return node.block_id == block_id
      or node.split ~= nil and (has(node.split.before, block_id) or has(node.split.after, block_id))
  end
  local function move_border(node, change)
    local split = node.split
    if split and has(split.before, change.before_block_id) and has(split.after, change.after_block_id) then
      check.eq(split.direction, change.direction)
      split.ratio = change.ratio
    elseif split then
      move_border(split.before, change)
      move_border(split.after, change)
    end
  end
  for _, layer in ipairs(window.layers) do
    for _, change in ipairs(resized) do
      if change.layer_id == nil then
        move_border(layer.layout, change)
      elseif change.layer_id == layer.layer_id then
        layer.layout.rect = change.bounds
      end
    end
    for _, saver in ipairs(moved) do
      if saver.layer_id == layer.layer_id then
        layer.bounds = saver.bounds
      end
    end
    if not layer.bounds then
      lay_out(layer.layout, layer.layout.rect)
    end
  end
end

---Put a saver over each pane of a window, and keep them there the way the watcher does.
---@param window table
---@param part? number[] The part of each pane to cover.
---@return table bench
local function covered_window(window, part)
  local apart = options({ cover = "panes", wake_all = false, bounds = part })
  local bench = { window = window, covers = {}, holds = {}, savers = {} }
  for index, spot in ipairs(Layout.spots(window, apart)) do
    put_saver(window, "block:s" .. index, spot.bounds)
    bench.savers[index] = window.layers[#window.layers]
  end
  -- Look at the window, change what that says, and return it.
  function bench.look(settled, failing)
    local moved, resized, dragging = Layout.moved(window, apart, bench.covers, bench.holds, settled)
    apply(window, failing and {} or moved, resized)
    for _, saver in ipairs(failing and {} or moved) do
      if saver.bounds then
        bench.holds[saver.block_id].seen = saver.bounds
      else
        for index = #window.layers, 1, -1 do
          if window.layers[index].layer_id == saver.layer_id then
            table.remove(window.layers, index)
          end
        end
      end
    end
    return moved, resized, dragging
  end
  -- Drag a saver to somewhere, as one event.
  function bench.drag(index, bounds)
    bench.savers[index].bounds = bounds
    return bench.look()
  end
  -- Nobody has dragged anything for a while. Then all is still.
  function bench.rest()
    bench.look()
    local moved, resized = bench.look(true)
    check.eq(resized, {})
    check.eq({ bench.look() }, { {}, {}, false })
    check.eq({ bench.look(true) }, { {}, {}, false })
    return moved
  end
  -- Drag one side of a saver, as an index into { left, top, right, bottom }, to one place after another.
  -- An app goes by where the saver was when that began, whatever has become of it since.
  function bench.pull(index, side, places, pause)
    local saver = bench.savers[index]
    local from, axis = saver.bounds, (side - 1) % 2 + 1
    for step, at in ipairs(places) do
      local to = { from[1], from[2], from[3], from[4] }
      if side > 2 then
        to[axis + 2] = at - from[axis]
      else
        to[axis], to[axis + 2] = at, from[axis] + from[axis + 2] - at
      end
      for _, moved in ipairs((bench.drag(index, to))) do
        check.eq(moved.block_id ~= "block:s" .. index, true, "the saver is left to whoever drags it")
      end
      bench.look()
      if step == pause then
        bench.rest()
      end
    end
  end
  -- Where that side of a saver is.
  function bench.side(index, side)
    local bounds, axis = bench.savers[index].bounds, (side - 1) % 2 + 1
    return bounds[axis] + (side > 2 and bounds[axis + 2] or 0)
  end
  check.eq({ bench.look() }, { {}, {}, false })
  return bench
end

-- `split_window` with a way to change it.
local function resizable_window()
  local window = split_window()
  local tiled = window.layers[1].layout
  tiled.split.direction, tiled.split.ratio = "horizontal", 0.5
  tiled.split.after.split.direction, tiled.split.after.split.ratio = "vertical", 0.25
  window.layers[2].layer_id = "layer:notes"
  return window
end

-- Three panes side by side, where moving the border on the right also moves the one on the left.
local function columns()
  local window = resizable_window()
  window.focused_block_id = "block:b"
  window.layers = {
    {
      kind = "tiled",
      layout = {
        rect = { 0, 0, 1, 1 },
        split = {
          direction = "horizontal",
          ratio = 0.5,
          before = {
            rect = { 0, 0, 0.5, 1 },
            split = {
              direction = "horizontal",
              ratio = 0.5,
              before = { rect = { 0, 0, 0.25, 1 }, block_id = "block:a" },
              after = { rect = { 0.25, 0, 0.25, 1 }, block_id = "block:b" },
            },
          },
          after = { rect = { 0.5, 0, 0.5, 1 }, block_id = "block:c" },
        },
      },
    },
  }
  return window
end

check.test("dragging a saver's edge moves the border of the pane under it", function()
  local bench = covered_window(resizable_window())
  local moved, resized, dragging = bench.drag(1, { 0, 0, 0.6, 1 })
  check.eq({ moved, dragging }, { {}, true })
  check.eq(resized, {
    { direction = "horizontal", before_block_id = "block:left", after_block_id = "block:high", ratio = 0.6 },
  })
  -- From the other side of the same border, and a corner, which is on two.
  bench = covered_window(resizable_window())
  moved, resized = bench.drag(3, { 0.4, 0.5, 0.6, 0.5 })
  check.eq(moved, {})
  check.eq(resized, {
    { direction = "horizontal", before_block_id = "block:left", after_block_id = "block:low", ratio = 0.4 },
    { direction = "vertical", before_block_id = "block:high", after_block_id = "block:low", ratio = 0.5 },
  })
end)

check.test("the savers next to one that was dragged follow at once, and then all is still", function()
  local bench = covered_window(resizable_window())
  bench.drag(1, { 0, 0, 0.6, 1 })
  local moved, resized, dragging = bench.look()
  check.eq({ #moved, moved[1].bounds, moved[2].bounds }, { 2, { 0.6, 0, 0.4, 0.25 }, { 0.6, 0.25, 0.4, 0.75 } })
  check.eq({ resized, dragging }, { {}, false })
  check.eq(bench.rest(), {})
  -- The pane under it can still be dragged itself.
  bench.window.layers[1].layout.split.ratio = 0.3
  apply(bench.window, {}, {})
  moved, resized = bench.look()
  check.eq({ #moved, moved[1].bounds, resized }, { 3, { 0, 0, 0.3, 1 }, {} })
end)

check.test("a tile's saver goes back when there is no border to move, once it is let go", function()
  for name, bounds in pairs({
    ["the window's edge"] = { 0, 0.2, 0.5, 0.8 },
    ["its header"] = { 0.2, 0, 0.5, 1 },
  }) do
    local bench = covered_window(resizable_window())
    check.eq({ bench.drag(1, bounds) }, { {}, {}, true }, name)
    check.eq({ bench.look() }, { {}, {}, false }, name)
    local moved = bench.rest()
    check.eq({ #moved, moved[1].bounds }, { 1, { 0, 0, 0.5, 1 } }, name)
  end
  -- Nor can a border reach the other end of its split.
  local bench = covered_window(resizable_window())
  local _, resized = bench.drag(1, { 0, 0, 0.99, 1 })
  check.eq({ resized[1].ratio, bench.rest()[1].bounds }, { 0.95, { 0, 0, 0.95, 1 } })
end)

check.test("a floating pane goes wherever its saver is dragged", function()
  for name, bounds in pairs({
    header = { 0.4, 0.1, 0.5, 0.5 },
    edge = { 0.25, 0.25, 0.7, 0.5 },
    corner = { 0.1, 0.1, 0.65, 0.65 },
  }) do
    local bench = covered_window(resizable_window())
    local moved, resized = bench.drag(4, bounds)
    for index, value in ipairs(resized[1].bounds) do
      resized[1].bounds[index] = math.floor(value * 1000 + 0.5) / 1000
    end
    check.eq({ moved, resized }, { {}, { { layer_id = "layer:notes", bounds = bounds } } }, name)
    check.eq(bench.rest(), {}, name)
  end
end)

check.test("nobody dragged a saver over a zoomed pane, or one that was never seen before", function()
  local bench = covered_window(resizable_window())
  bench.window.tiled_zoomed_block_id = "block:left"
  bench.look()
  check.eq(bench.savers[1].bounds, { 0, 0, 1, 1 })
  local _, resized = bench.drag(1, { 0, 0, 0.6, 1 })
  check.eq({ resized, bench.rest()[1].bounds }, { {}, { 0, 0, 1, 1 } })
  check.eq(options({}).bounds, { 0, 0, 1, 1 })
  local window = split_window()
  put_saver(window, "block:s1", { 0, 0, 0.6, 1 })
  local apart = options({ cover = "panes", wake_all = false })
  local moved
  moved, resized = Layout.moved(window, apart, { ["block:s1"] = "block:left" }, {})
  check.eq({ moved[1].bounds, resized }, { { 0, 0, 0.5, 1 }, {} })
end)

check.test("a dragged edge stays where it was dropped, however the drag went", function()
  -- Each window, and the edges of its savers that are on a border or a floating pane.
  local cases = {
    { resizable_window, { { 1, 3 }, { 2, 1 }, { 2, 4 }, { 3, 2 }, { 4, 1 }, { 4, 4 } } },
    { columns, { { 1, 3 }, { 2, 1 }, { 2, 3 }, { 3, 1 } } },
  }
  local function ratios(node, found)
    if node.split then
      found[#found + 1] = node.split.ratio
      ratios(node.split.before, found)
      ratios(node.split.after, found)
    end
    return found
  end
  for number, case in ipairs(cases) do
    for _, part in ipairs({ { 0, 0, 1, 1 }, { 0.1, 0.1, 0.8, 0.8 }, { 0.25, 0, 0.5, 1 }, { 0, 0.5, 1, 0.5 } }) do
      for _, edge in ipairs(case[2]) do
        for _, by in ipairs({ -0.08, -0.03, 0.03, 0.08 }) do
          -- Without a stop, and with one after each step, where the saver goes back over its pane. The
          -- last step is there twice, since letting go can say again where the saver was.
          for pause = 0, 4 do
            local index, side = edge[1], edge[2]
            local bench = covered_window(case[1](), part)
            local before, start = ratios(bench.window.layers[1].layout, {}), bench.side(index, side)
            local at = start + by
            bench.pull(index, side, { start + by / 4, start + by / 2, at, at }, pause)
            bench.rest()
            local what = string.format(
              "window %d, %s, saver %d, edge %d, by %g, pause %d",
              number,
              table.concat(part, " "),
              index,
              side,
              by,
              pause
            )
            check.eq(math.abs(bench.side(index, side) - at) < 0.002, true, what .. ": " .. bench.side(index, side))
            local changed = 0
            for split, ratio in ipairs(ratios(bench.window.layers[1].layout, {})) do
              changed = changed + (math.abs(ratio - before[split]) > 0.0001 and 1 or 0)
            end
            check.eq(changed, number == 1 and index == 4 and 0 or 1, what .. ": one border moves")
          end
        end
      end
    end
  end
end)

check.test("a drag by the header isn't taken for more of an earlier one by an edge", function()
  -- Covering a part of its pane, a saver is moved once its edge is let go. Back past where it began:
  for _, steps in ipairs({ { 0.375, 0.36, 0.3 }, { 0.39, 0.375, 0.3 } }) do
    local bench = covered_window(resizable_window(), { 0.25, 0, 0.5, 1 })
    bench.pull(4, 3, { 0.65, 0.7 })
    bench.rest()
    local from = bench.savers[4].bounds
    for _, left in ipairs(steps) do
      bench.drag(4, { left, from[2], from[3], from[4] })
      bench.look()
    end
    bench.rest()
    local bounds = bench.savers[4].bounds
    check.eq(
      math.abs(bounds[1] - 0.3) < 0.002 and math.abs(bounds[3] - from[3]) < 0.002,
      true,
      "at " .. bounds[1] .. ", " .. bounds[3] .. " wide"
    )
  end
end)

check.test("an edge that is dragged back after a pause is still that edge", function()
  -- Both ends of the middle saver are then as far from where it was put, as if it had been moved.
  local bench = covered_window(columns())
  bench.pull(2, 3, { 0.6, 0.55 }, 1)
  bench.rest()
  check.eq(math.abs(bench.side(2, 3) - 0.55) < 0.002, true, "at " .. bench.side(2, 3))
end)

check.test("a tile's header isn't taken for the other edge of an earlier drag", function()
  local bench = covered_window(columns())
  bench.pull(2, 3, { 0.55, 0.6 })
  bench.rest()
  local there = bench.savers[2].bounds
  local _, resized = bench.drag(2, { 0.2, there[2], there[3], there[4] })
  check.eq(resized, {})
  check.eq({ select(2, bench.drag(2, { 0.1, there[2], there[3], there[4] })) }, { {}, true })
  check.eq(bench.rest()[1].bounds, there)
end)

check.test("no drag is taken for more of an earlier one, once something else has moved the pane", function()
  local bench = covered_window(columns(), { 0.1, 0, 0.8, 1 })
  bench.pull(2, 3, { 0.52, 0.55 })
  bench.rest()
  check.eq(bench.holds["block:s2"].put, true)
  bench.window.layers[1].layout.split.ratio = 0.7
  apply(bench.window, {}, {})
  bench.look()
  check.eq(bench.holds["block:s2"].put, nil)
end)

check.test("a drag that is slow along one axis still gets there", function()
  local bench = covered_window(resizable_window())
  -- The corner that the low pane has in common with the two others.
  for step = 1, 200 do
    local left, top = 0.5 - step * 0.0004, 0.25 + step * 0.002
    bench.drag(3, { left, top, 1 - left, 1 - top })
  end
  bench.rest()
  check.eq(math.abs(bench.side(3, 1) - 0.42) < 0.002, true, "left is " .. bench.side(3, 1))
  check.eq(math.abs(bench.side(3, 2) - 0.65) < 0.002, true, "top is " .. bench.side(3, 2))
end)

check.test("a saver that couldn't be moved is not taken for one that was dragged", function()
  local bench = covered_window(resizable_window())
  bench.window.layers[1].layout.split.ratio = 0.65
  apply(bench.window, {}, {})
  local moved, resized = bench.look(false, true)
  check.eq({ #moved, resized }, { 3, {} })
  moved, resized = bench.look()
  check.eq({ #moved, moved[1].bounds, resized }, { 3, { 0, 0, 0.65, 1 }, {} })
  check.eq(bench.window.layers[1].layout.split.ratio, 0.65)
end)

check.test("nor is one whose layer was resized while there was more in it", function()
  local bench = covered_window(resizable_window())
  local layer = bench.savers[1]
  local alone, layout = layer.blocks, layer.layout
  layer.blocks = { alone[1], { block_id = "block:beside" } }
  layer.layout = {
    rect = { 0, 0, 0.5, 1 },
    split = {
      before = { rect = { 0, 0, 0.25, 1 }, block_id = "block:s1" },
      after = { rect = { 0.25, 0, 0.25, 1 }, block_id = "block:beside" },
    },
  }
  bench.look()
  layer.bounds = { 0, 0, 0.7, 1 }
  check.eq({ select(2, bench.look()) }, { {}, false })
  layer.blocks, layer.layout = alone, layout
  local moved, resized = bench.look()
  check.eq({ moved[1].bounds, resized }, { { 0, 0, 0.5, 1 }, {} })
end)

check.test("a zoomed saver changes nothing for the others", function()
  local apart = options({ cover = "panes", wake_all = false })
  local window = split_window()
  put_saver(window, "block:s1", { 0, 0, 0.5, 1 })
  window.focused_block_id, window.zoomed_block_id = "block:s1", "block:s1"
  check.eq(Layout.moved(window, apart, {}, {}), {})
  check.eq(covered(window, apart), { "block:high", "block:low", "block:notes" })
end)

-- Savers started by hand

check.test("a saver's command typed at a shell is that saver", function()
  local savers = {
    hd = { command = { "/opt/bin/luajit", "/savers/hd.lua" } },
    bonsai = { command = { "cbonsai", "--screensaver" } },
    clock = { command = { "/bin/sh", "-c", "while :; do date; sleep 1; done" } },
    spaced = { command = { "luajit", "/home/me/My Savers/spaced.lua" } },
    tool = { command = { "/Apps/My Tool/bin/tool", "--saver" } },
    mine = "/savers/mine.lua",
    off = false,
  }
  local resolved = options({ savers = savers })
  local function saver(line, process)
    process = process or {}
    process.line = line
    return ByHand.is_saver(process, resolved, "/plugin/run.lua")
  end
  check.eq(saver("/opt/bin/luajit /savers/hd.lua"), true)
  check.eq(saver("luajit /savers/hd.lua"), true, "the program found on the PATH")
  check.eq(saver("luajit hd.lua", { cwd = "/savers" }), true, "the file named from its directory")
  check.eq(saver("luajit ./hd.lua", { cwd = "/savers" }), true)
  check.eq(saver("luajit hd.lua", { cwd = "/elsewhere" }), false)
  check.eq(saver("/opt/bin/luajit /savers/hd.lua --fast"), true, "with more arguments")
  check.eq(saver("/opt/bin/luajit"), false, "the interpreter alone")
  check.eq(saver("/opt/bin/luajit /savers/other.lua"), false)
  check.eq(saver("vim /savers/hd.lua"), false, "an editor with the saver's file open")
  check.eq(saver("/usr/local/bin/cbonsai --screensaver"), true)
  check.eq(saver("cbonsai --live"), false)
  check.eq(saver("/bin/sh -c while :; do date; sleep 1; done"), true)
  check.eq(saver("-zsh"), false)
  check.eq(saver(""), false)
  -- An argument with spaces in it stays whole.
  check.eq(saver("luajit /home/me/My Savers/spaced.lua"), true)
  check.eq(saver("luajit spaced.lua", { cwd = "/home/me/My Savers" }), true, "named from its directory")
  check.eq(saver("luajit ./spaced.lua --fast", { cwd = "/home/me/My Savers" }), true)
  check.eq(saver("luajit My Savers/spaced.lua", { cwd = "/home/me" }), true, "named from the one above")
  check.eq(saver("luajit Savers/spaced.lua", { cwd = "/home/me" }), false)
  check.eq(saver("luajit spaced.lua.bak", { cwd = "/home/me/My Savers" }), false)
  check.eq(saver("luajit savers/hd.lua", { cwd = "/" }), true, "named from the root")
  -- A path is the same file however it gets there.
  check.eq(saver("luajit ../savers/hd.lua", { cwd = "/work" }), true, "named from a directory beside it")
  check.eq(saver("luajit ../../savers/hd.lua --fast", { cwd = "/home/me" }), true)
  check.eq(saver("luajit ./../savers/./hd.lua", { cwd = "/work" }), true)
  check.eq(saver("luajit /savers/old/../hd.lua"), true)
  check.eq(saver("luajit ../My Savers/spaced.lua", { cwd = "/home/me/work" }), true)
  check.eq(saver("luajit ../other/hd.lua", { cwd = "/work" }), false)
  check.eq(saver("luajit ../savers/hd.lua", { cwd = "/home/me/work" }), false)
  check.eq(saver("luajit ../savers/hd.lua"), false, "from a directory that isn't known")
  check.eq(saver("cbonsai ./--screensaver", { cwd = "/" }), false, "an option is not a path")
  check.eq(saver("/Apps/My Tool/bin/tool --saver"), true, "a program with spaces in its path")
  check.eq(saver("/My Apps/bin/tool --saver", { argv0 = "/My Apps/bin/tool" }), true, "as Rex names it")
  check.eq(saver("/My Apps/bin/tool --saver"), false)
  check.eq(saver("/Apps/My Tool/bin/tool"), false)
end)

check.test("a saver that env starts is known by the command env runs", function()
  local savers = {
    ttfx = { command = { "/usr/bin/env", "TTFX_EFFECTS=matrix beams", "/bin/sh", "/savers/ttfx.sh" } },
    rain = { command = { "env", "-i", "-u", "LANG", "TERM=xterm", "--", "env", "LINES=24", "cmatrix", "-s" } },
    split = { command = { "env", "-S", "asciiquarium -t" } },
    bare = { command = { "env", "COLUMNS=80" } },
  }
  local resolved = options({ savers = savers })
  local function saver(line, cwd)
    return ByHand.is_saver({ line = line, cwd = cwd }, resolved, "/plugin/run.lua")
  end
  check.eq(saver("/bin/sh /savers/ttfx.sh"), true)
  check.eq(saver("sh ttfx.sh", "/savers"), true)
  check.eq(saver("/usr/bin/env TTFX_EFFECTS=matrix beams /bin/sh /savers/ttfx.sh"), true, "before env is gone")
  check.eq(saver("/bin/sh /savers/other.sh"), false)
  check.eq(saver("/bin/sh"), false)
  check.eq(saver("cmatrix -s"), true, "behind env's options, and a second env")
  check.eq(saver("cmatrix"), false)
  check.eq(saver("asciiquarium -t"), false, "a command that env splits from a string isn't known")
  check.eq(saver("-zsh"), false)

  check.eq(ByHand.behind_env({ "/usr/bin/env", "A=1", "--chdir=/tmp", "-C", "/", "cmatrix" }), { "cmatrix" })
  check.eq(ByHand.behind_env({ "cmatrix", "env", "A=1" }), nil)
  check.eq(ByHand.behind_env({ "env", "A=1" }), nil)
  check.eq(ByHand.behind_env({ "env", "--split-string=cmatrix -s" }), nil)
  check.eq(ByHand.behind_env({}), nil)
end)

check.test("a script that names its interpreter is known by the script", function()
  local resolved = options({ savers = { fish = { command = { "asciiquarium" } } } })
  local process = { line = "perl /opt/bin/asciiquarium", script = "/opt/bin/asciiquarium" }
  check.eq(ByHand.is_saver(process, resolved, "/plugin/run.lua"), true)
  check.eq(ByHand.is_saver({ line = "perl /opt/bin/asciiquarium" }, resolved, "/plugin/run.lua"), false)
  process = { line = "perl ../bin/asciiquarium", script = "/opt/bin/asciiquarium", cwd = "/opt/lib" }
  check.eq(ByHand.is_saver(process, resolved, "/plugin/run.lua"), true, "named from the directory above")
  process = { line = "perl -w ../bin/asciiquarium", script = "/opt/bin/asciiquarium" }
  check.eq(ByHand.is_saver(process, resolved, "/plugin/run.lua"), true, "from a directory that isn't known")
  process = { line = "perl /opt/bin/other", script = "/opt/bin/other" }
  check.eq(ByHand.is_saver(process, resolved, "/plugin/run.lua"), false)

  resolved = options({ savers = { mine = { command = { "/my savers/mine.sh", "--slow" } } } })
  process = { line = "/bin/sh ./mine.sh --slow", script = "/my savers/mine.sh", cwd = "/my savers" }
  check.eq(ByHand.is_saver(process, resolved, "/plugin/run.lua"), true, "a script with spaces in its path")
  process.line = "/bin/sh /my savers/mine.sh --slow"
  check.eq(ByHand.is_saver(process, resolved, "/plugin/run.lua"), true)
  process.line = "/bin/sh ./mine.sh --fast"
  check.eq(ByHand.is_saver(process, resolved, "/plugin/run.lua"), false)
end)

check.test("rex do run.lua is a Lua saver", function()
  local resolved = options()
  local function saver(line, name, cwd)
    return ByHand.is_saver({ line = line, name = name, cwd = cwd }, resolved, "/my plugin/screensaver/run.lua")
  end
  check.eq(saver("/Apps/Rex Server.app/rex do /my plugin/screensaver/run.lua saver=dvd", "rex"), true)
  check.eq(saver("rex do screensaver/run.lua saver=dvd", "rex", "/my plugin"), true)
  check.eq(saver("rex do my plugin/screensaver/run.lua saver=dvd", "rex", "/"), true)
  check.eq(saver("rex do ./my plugin/screensaver/run.lua", "rex", "/"), true)
  check.eq(saver("rex do plugin/screensaver/run.lua", "rex", "/"), false)
  check.eq(saver("rex do ../my plugin/screensaver/run.lua saver=dvd", "rex", "/work"), true)
  check.eq(saver("rex do ../screensaver/run.lua saver=dvd", "rex", "/my plugin/lua"), true)
  check.eq(saver("rex do ../screensaver/run.lua saver=dvd", "rex", "/work"), false)
  check.eq(saver("/my plugin/screensaver/run.lua", "rex"), false, "the program is not an argument")
  check.eq(saver("rex do /other/run.lua saver=dvd", "rex"), false)
  check.eq(saver("rex do /my plugin/screensaver/run.lua.bak", "rex"), false)
  check.eq(saver("vim /my plugin/screensaver/run.lua", "vim"), false)
end)

check.test("only what the active window shows, on this host, is looked at", function()
  local function floating(block_id, label, state)
    return { kind = "floating", state = state, blocks = { { block_id = block_id, label = label } } }
  end
  local view = {
    active_window_id = "window:2",
    windows = {
      { window_id = "window:1", layers = { { kind = "tiled", blocks = { { block_id = "block:hidden" } } } } },
      {
        window_id = "window:2",
        layers = {
          {
            kind = "tiled",
            blocks = {
              { block_id = "block:shell", host_id = "here" },
              { block_id = "block:far", host_id = "there" },
              { block_id = "block:any" },
            },
          },
          floating("block:saver", "Screensaver"),
          floating("block:notes", "notes"),
          floating("block:away", "notes", "minimized"),
        },
      },
    },
  }
  check.eq(ByHand.blocks(view, "here"), { "block:shell", "block:any", "block:notes" })
  check.eq(ByHand.blocks(view), { "block:shell", "block:far", "block:any", "block:notes" })
  check.eq(ByHand.blocks({}), {})

  -- A zoomed tile hides the other tiles, and floating panes stay in front of it.
  local window = view.windows[2]
  window.tiled_zoomed_block_id, window.zoomed_block_id = "block:far", "block:far"
  check.eq(ByHand.blocks(view), { "block:far", "block:notes" })
  check.eq(ByHand.blocks(view, "here"), { "block:notes" })
  -- A zoomed floating pane hides everything else, unless it is a saver's.
  window.tiled_zoomed_block_id, window.zoomed_block_id = nil, "block:notes"
  check.eq(ByHand.blocks(view), { "block:notes" })
  window.zoomed_block_id = "block:saver"
  check.eq(ByHand.blocks(view), { "block:shell", "block:far", "block:any", "block:notes" })
end)

check.test("command lines come from /proc, and from ps where there is none", function()
  local asked
  local function exec(argv)
    asked = argv
    return { ok = false, stdout = "   12 /bin/sh /savers/ttfx.sh\n  345 -zsh\n" }
  end
  local function open(path)
    if path ~= "/proc/7/cmdline" then
      return nil
    end
    return {
      read = function()
        return "luajit\0/savers/hd.lua\0"
      end,
      close = function() end,
    }
  end
  check.eq(
    ByHand.command_lines({ 7, 12, 345, 9 }, exec, open),
    { ["7"] = "luajit /savers/hd.lua", ["12"] = "/bin/sh /savers/ttfx.sh", ["345"] = "-zsh" }
  )
  check.eq(asked, { "/bin/ps", "-ww", "-o", "pid=", "-o", "args=", "-p", "12,345,9" })
  asked = nil
  check.eq(ByHand.command_lines({ 7 }, exec, open), { ["7"] = "luajit /savers/hd.lua" })
  check.eq(asked, nil)
end)

-- The DVD saver

local dvd = dofile(root_dir .. "/lua/screensaver/savers/dvd.lua")

-- The cells a frame drew, as a list of { x, y, color }.
local function frame(screen, state)
  screen.tick = screen.tick + 1
  screen:clear()
  dvd.frame(screen, state)
  screen.resized = false
  local cells = {}
  for index, color in pairs(screen.colors) do
    local x = (index - 1) % screen.columns + 1
    cells[#cells + 1] = { x = x, y = (index - x) / screen.columns + 1, color = color }
  end
  return cells
end

check.test("the logo sits on black, whatever the terminal's colors are", function()
  check.eq(dvd.background, 0x000000)
end)

check.test("the logo is drawn whole, inside the screen, a rainbow of pixels", function()
  local screen = Screen.new(80, 24)
  local state = dvd.start(screen)
  local cells = frame(screen, state)
  -- 25 columns by 9 rows, less the blanks in the art.
  check.eq(#cells, 185)
  local colors, count = {}, 0
  for _, cell in ipairs(cells) do
    if cell.x < 1 or cell.x > 80 or cell.y < 1 or cell.y > 24 then
      error("a pixel fell outside the screen at " .. cell.x .. "," .. cell.y)
    end
    if not colors[cell.color] then
      colors[cell.color] = true
      count = count + 1
    end
  end
  if count < 30 then
    error("expected a rainbow, got " .. count .. " colors")
  end
end)

check.test("the logo moves, and its colors change, every frame", function()
  local screen = Screen.new(80, 24)
  local state = dvd.start(screen)
  state.x, state.y, state.dx, state.dy = 10, 5, 1, 1
  frame(screen, state)
  local x, y, first = state.x, state.y, screen.colors
  frame(screen, state)
  check.eq(math.abs(state.x - x), 1)
  check.eq(math.abs(state.y - y), 0.5)
  local same = true
  for index, color in pairs(screen.colors) do
    same = same and first[index] == color
  end
  check.eq(same, false)
end)

check.test("the logo stays on screen for a thousand frames, and through a smaller window", function()
  local screen = Screen.new(60, 20)
  local state = dvd.start(screen)
  for step = 1, 1000 do
    if step == 500 then
      screen:resize(30, 12)
    end
    frame(screen, state)
    if state.x < 0 or state.x > screen.columns - 25 or state.y < 0 or state.y > screen.rows - 9 then
      error("the logo left the screen at frame " .. step .. ": " .. state.x .. "," .. state.y)
    end
  end
end)

check.test("a window smaller than the logo still draws what fits", function()
  local screen = Screen.new(10, 4)
  local cells = frame(screen, dvd.start(screen))
  if #cells == 0 or #cells > 40 then
    error("expected some of the logo, got " .. #cells .. " cells")
  end
end)

-- The pipes

local pipes = dofile(root_dir .. "/lua/screensaver/savers/pipes.lua")

-- The directions each piece opens to, as steps to the next cell.
local UP, RIGHT, DOWN, LEFT = "0,-1", "1,0", "0,1", "-1,0"
local OPENINGS = {
  ["┃"] = { [UP] = true, [DOWN] = true },
  ["━"] = { [LEFT] = true, [RIGHT] = true },
  ["┏"] = { [DOWN] = true, [RIGHT] = true },
  ["┓"] = { [DOWN] = true, [LEFT] = true },
  ["┗"] = { [UP] = true, [RIGHT] = true },
  ["┛"] = { [UP] = true, [LEFT] = true },
}

-- Run a saver the way run.lua does, for a number of frames.
local function play(saver, screen, state, frames, each)
  for _ = 1, frames do
    screen.tick = screen.tick + 1
    if not saver.retained then
      screen:clear()
    end
    saver.frame(screen, state)
    screen.resized = false
    if each then
      each()
    end
  end
end

-- Record what a saver puts on a screen, and fail on anything outside it.
local function watch_puts(screen)
  local puts = {}
  local put = screen.put
  screen.put = function(self, x, y, text, color)
    if x < 1 or x + #Kit.glyphs(text) - 1 > self.columns or y < 1 or y > self.rows then
      error("drew outside the screen at " .. x .. "," .. y)
    end
    if text:sub(1, 1) ~= " " then
      puts[#puts + 1] = { x = x, y = y, glyph = text }
    end
    return put(self, x, y, text, color)
  end
  local pixel = screen.pixel
  screen.pixel = function(self, x, y, color)
    if x < 1 or x > self.columns or y < 1 or y > self.rows * 2 then
      error("drew a pixel outside the screen at " .. x .. "," .. y)
    end
    return pixel(self, x, y, color)
  end
  return puts
end

check.test("every saver that ships loads, draws, and sits on black", function()
  for _, name in ipairs(Registry.builtin) do
    local found = Registry.find(options(), name)
    ---@cast found -nil
    local saver = dofile(found.path)
    check.eq({ name, type(saver.frame), saver.background }, { name, "function", 0x000000 })
    local screen = Screen.new(80, 24)
    play(saver, screen, saver.start(screen), 10)
    check.eq({ name, next(screen.glyphs) ~= nil }, { name, true })
  end
end)

check.test("a pipe's pieces join up, cell after cell", function()
  local screen = Screen.new(60, 20)
  local state = pipes.start(screen)
  play(pipes, screen, state, 1)
  -- One pipe, so that what is drawn next always belongs to it.
  state.pipes = { state.pipes[1] }
  local puts = watch_puts(screen)
  local joins, turns = 0, 0
  local drawn, pipe = 0, state.pipes[1]
  play(pipes, screen, state, 400, function()
    -- A new pipe waits for the next frame, so all that this one drew is the same pipe's.
    for index = drawn + 1, #puts do
      puts[index].pipe = pipe
    end
    drawn, pipe = #puts, state.pipes[1]
  end)
  for index = 2, #puts do
    local from, to = puts[index - 1], puts[index]
    local dx, dy = to.x - from.x, to.y - from.y
    -- A new pipe begins anywhere, even right beside the end of the last one.
    if from.pipe == to.pipe then
      local step, back = string.format("%d,%d", dx, dy), string.format("%d,%d", -dx, -dy)
      if not (OPENINGS[from.glyph][step] and OPENINGS[to.glyph][back]) then
        error(from.glyph .. " doesn't join " .. to.glyph .. " going " .. step)
      end
      joins = joins + 1
      turns = turns + ((to.glyph == "━" or to.glyph == "┃") and 0 or 1)
    end
  end
  if joins < 300 or turns < 20 then
    error("expected a long pipe with turns, got " .. joins .. " joins and " .. turns .. " turns")
  end
end)

check.test("pipes fill the screen, wipe it, and start over", function()
  local screen = Screen.new(40, 12)
  local state = pipes.start(screen)
  local most, emptied, restarted = 0, false, false
  play(pipes, screen, state, 1500, function()
    local count = 0
    for _ in pairs(screen.glyphs) do
      count = count + 1
    end
    most = math.max(most, count)
    emptied = emptied or (most > 100 and count == 0)
    restarted = restarted or (emptied and count > 0)
  end)
  check.eq({ emptied, restarted }, { true, true })
end)

check.test("every saver but the logo stays on any screen, and through a new size", function()
  for _, name in ipairs({ "fire", "life", "matrix", "pipes", "starfield" }) do
    local saver = dofile(root_dir .. "/lua/screensaver/savers/" .. name .. ".lua")
    for _, size in ipairs({ { 1, 1 }, { 2, 1 }, { 1, 5 }, { 7, 3 }, { 120, 40 } }) do
      local screen = Screen.new(size[1], size[2])
      local state = saver.start(screen)
      watch_puts(screen)
      play(saver, screen, state, size[1] > 100 and 60 or 300)
      screen:resize(30, 10)
      play(saver, screen, state, 100)
      screen:resize(3, 2)
      play(saver, screen, state, 100)
    end
  end
end)

-- The starfield

local starfield = dofile(root_dir .. "/lua/screensaver/savers/starfield.lua")

check.test("stars only come closer, and a new one starts far off", function()
  local screen = Screen.new(80, 24)
  local state = starfield.start(screen)
  play(starfield, screen, state, 1)
  local before, passed = {}, 0
  for _ = 1, 400 do
    for index, star in ipairs(state.stars) do
      before[index] = { star = star, depth = star.depth }
    end
    play(starfield, screen, state, 1)
    for index, star in ipairs(state.stars) do
      if star ~= before[index].star then
        check.eq(star.depth, 1)
        passed = passed + 1
      elseif star.depth >= before[index].depth then
        error("a star stood still or went away")
      end
    end
  end
  if passed < 100 then
    error("expected stars to keep passing, got " .. passed)
  end
end)

check.test("there are as many stars as the window has room for", function()
  local screen = Screen.new(80, 24)
  local state = starfield.start(screen)
  play(starfield, screen, state, 1)
  check.eq(#state.stars, 120)
  screen:resize(20, 5)
  play(starfield, screen, state, 1)
  check.eq(#state.stars, 10)
  screen:resize(400, 100)
  play(starfield, screen, state, 1)
  check.eq(#state.stars, 500)
end)

-- The color of a pixel, or nil where there is none.
local function pixel_at(screen, x, y)
  local index = math.floor((y - 1) / 2) * screen.columns + x
  local glyph = screen.glyphs[index]
  if glyph == "▀" then
    return y % 2 == 1 and screen.colors[index] or screen.behinds[index]
  end
  return glyph == "▄" and y % 2 == 0 and screen.colors[index] or nil
end

-- The fire

check.test("the fire burns along the bottom, and leaves the top dark", function()
  local fire = dofile(root_dir .. "/lua/screensaver/savers/fire.lua")
  local screen = Screen.new(80, 24)
  local bottom, top, frames = 0, 0, 0
  local state = fire.start(screen)
  play(fire, screen, state, 100)
  play(fire, screen, state, 100, function()
    frames = frames + 1
    for x = 1, 80 do
      bottom = bottom + (pixel_at(screen, x, 48) and 1 or 0)
      top = top + (pixel_at(screen, x, 1) and 1 or 0)
    end
  end)
  check.eq(bottom, frames * 80)
  if top > frames * 80 * 0.05 then
    error("the fire fills the screen: " .. top .. " pixels lit along the top in " .. frames .. " frames")
  end
end)

-- The Game of Life

local life = dofile(root_dir .. "/lua/screensaver/savers/life.lua")

-- The next generation worked out the slow way, from a set of live cells.
local function next_generation(alive, width, height)
  local after = {}
  for y = 0, height - 1 do
    for x = 0, width - 1 do
      local count = 0
      for dy = -1, 1 do
        for dx = -1, 1 do
          if (dx ~= 0 or dy ~= 0) and alive[(y + dy) % height * width + (x + dx) % width + 1] then
            count = count + 1
          end
        end
      end
      local index = y * width + x + 1
      after[index] = (count == 3 or (count == 2 and alive[index])) or nil
    end
  end
  return after
end

local function set_of(list)
  local set = {}
  for _, index in ipairs(list) do
    set[index] = true
  end
  return set
end

check.test("life follows the rules, edges and all, and draws every live cell", function()
  local screen = Screen.new(21, 9)
  local state = life.start(screen)
  play(life, screen, state, 1)
  local alive = set_of(state.live)
  for generation = 1, 60 do
    alive = next_generation(alive, 21, 18)
    -- However soon this colony starts to repeat, no other is sown over it.
    state.ends_at = math.huge
    play(life, screen, state, 1)
    check.eq(state.generation, generation)
    check.eq(set_of(state.live), alive)
    for index in pairs(alive) do
      local x = (index - 1) % 21
      check.eq(pixel_at(screen, x + 1, (index - 1 - x) / 21 + 1) ~= nil, true)
    end
  end
end)

check.test("a colony that loops is sown over, and what died fades away", function()
  local screen = Screen.new(30, 10)
  local state = life.start(screen)
  play(life, screen, state, 1)
  -- In place of the colony, a lone blinker, which repeats every two generations.
  screen:clear()
  for index in pairs(state.age) do
    state.age[index] = 0
  end
  state.live = { 310, 311, 312 }
  for _, index in ipairs(state.live) do
    state.age[index] = 1
  end
  play(life, screen, state, 20)
  check.eq(#state.live, 3)
  check.eq(state.generation, 20)
  local lit = 0
  for y = 1, 20 do
    for x = 1, 30 do
      lit = lit + (pixel_at(screen, x, y) and 1 or 0)
    end
  end
  -- Its three cells, and the two that just died and are fading.
  check.eq(lit, 5)
  local frames = 0
  while state.generation > 0 and frames < 100 do
    play(life, screen, state, 1)
    frames = frames + 1
  end
  -- A few seconds after it started to repeat, and not at once.
  check.eq({ state.generation, frames > 10 and frames < 40 }, { 0, true })
  check.eq(#state.live > 3, true)
end)

check.test("a glider still on its way around is no loop", function()
  local screen = Screen.new(16, 5)
  local state = life.start(screen)
  play(life, screen, state, 1)
  for index in pairs(state.age) do
    state.age[index] = 0
  end
  state.live = { 2, 19, 33, 34, 35 }
  for _, index in ipairs(state.live) do
    state.age[index] = 1
  end
  -- It moves one cell every four generations, so it is back where it began after 320.
  play(life, screen, state, 300)
  check.eq({ state.generation, #state.live }, { 300, 5 })
end)

-- The Matrix

check.test("glyphs rain in every column, and no drop runs into the one below", function()
  local matrix = dofile(root_dir .. "/lua/screensaver/savers/matrix.lua")
  local screen = Screen.new(60, 20)
  local state = matrix.start(screen)
  local wet = {}
  play(matrix, screen, state, 600, function()
    for x, drops in ipairs(state.columns) do
      for index = 2, #drops do
        if drops[index].y >= drops[index - 1].y - drops[index - 1].tail then
          error("a drop caught the one below it in column " .. x)
        end
      end
    end
    for index in pairs(screen.glyphs) do
      wet[(index - 1) % 60 + 1] = true
    end
  end)
  check.eq(#wet, 60)
end)

check.finish("logic_spec")
