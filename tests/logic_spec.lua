-- Tests for the code that never calls Rex: the saver kit, the screen, input, the idle policy,
-- idle providers, options, the saver registry, and the savers that ship.
--
--   luajit tests/logic_spec.lua
--   lua tests/logic_spec.lua
--   rex config check tests/logic_spec.lua

local script_path = debug.getinfo(1, "S").source:gsub("^@", "")
local root_dir = script_path:match("^(.*)/tests/[^/]+$") or "."
package.path = root_dir .. "/?.lua;" .. root_dir .. "/lua/?.lua;" .. root_dir .. "/lua/?/init.lua;" .. package.path

local check = require("tests.helpers.check")
local Idle = require("screensaver.idle")
local Input = require("screensaver.input")
local Kit = require("screensaver.kit")
local Options = require("screensaver.options")
local Pane = require("screensaver.pane")
local Policy = require("screensaver.policy")
local Registry = require("screensaver.registry")
local Screen = require("screensaver.screen")

-- Options that touch nothing outside the checkout.
local function options(opts)
  local all = { dir = false, state_dir = "/nonexistent/screensaver-test" }
  for key, value in pairs(opts or {}) do
    all[key] = value
  end
  return Options.resolve(all)
end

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

-- Options

check.test("the defaults start the DVD saver after five minutes, over the whole window", function()
  local resolved = Options.resolve()
  check.eq({ resolved.idle_minutes, resolved.saver, resolved.bounds }, { 5, "dvd", { 0, 0, 1, 1 } })
  check.eq({ resolved.idle, resolved.sessions, resolved.watch, resolved.key }, { "auto", "attached", true, false })
end)

check.test("resolving resolved options changes nothing", function()
  local once = options({ saver = { "dvd", "pipes" }, savers = { pipes = { command = { "pipes.sh" } } }, key = "f6" })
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
  local home = os.getenv("HOME") or ""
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
  check.eq({ mine.source, mine.path }, { "option", (os.getenv("HOME") or "") .. "/mine.lua" })
  local pipes = Registry.find(resolved, "pipes")
  ---@cast pipes -nil
  check.eq({ pipes.title, pipes.command, pipes.path }, { "Pipes", { "pipes.sh", "-t", "1" }, nil })
  check.eq({ Registry.find(resolved, "dvd") }, { nil, 'The "dvd" saver is turned off' })
end)

check.test("an unknown or malformed name is an error", function()
  check.eq({ Registry.find(options(), "nope") }, { nil, 'There is no saver named "nope"' })
  check.eq({ Registry.find(options(), "../etc/passwd") }, { nil, "\"../etc/passwd\" isn't a saver's name" })
end)

check.test("names lists what ships, the directory's Lua files, and the option", function()
  local listed
  local function exec(argv)
    listed = argv
    return { ok = true, stdout = "matrix.lua\nnotes.txt\nbad name.lua\nrain.lua\n" }
  end
  local resolved = options({ dir = "/savers", savers = { bonsai = { command = { "cbonsai" } }, rain = false } })
  check.eq(Registry.names(resolved, exec), { "bonsai", "dvd", "matrix", "pipes", "starfield" })
  check.eq(listed, { "/bin/ls", "-1", "/savers" })
end)

check.test("choose takes the option's saver, one of its list, or any saver at random", function()
  local function exec()
    return { ok = false, stdout = "" }
  end
  local function last(count)
    return count
  end
  check.eq(Registry.choose(options({ saver = "pulse" }), exec, last), "pulse")
  check.eq(Registry.choose(options({ saver = { "a", "b", "c" } }), exec, last), "c")
  check.eq(Registry.choose(options({ saver = "random", savers = { zed = "z.lua" } }), exec, last), "zed")
end)

-- Pane.find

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
  check.eq(Pane.find(view), { { block_id = "block:saver", layer_id = "layer:f", window_id = "window:1" } })
  check.eq(Pane.find({}), {})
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
  play(pipes, screen, state, 400)
  for index = 2, #puts do
    local from, to = puts[index - 1], puts[index]
    local dx, dy = to.x - from.x, to.y - from.y
    -- Farther than one cell is a new pipe, begun somewhere else.
    if math.abs(dx) + math.abs(dy) == 1 then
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

check.test("pipes and stars stay on any screen, and through a new size", function()
  for _, saver in ipairs({ pipes, dofile(root_dir .. "/lua/screensaver/savers/starfield.lua") }) do
    for _, size in ipairs({ { 1, 1 }, { 2, 1 }, { 1, 5 }, { 7, 3 }, { 200, 50 } }) do
      local screen = Screen.new(size[1], size[2])
      local state = saver.start(screen)
      watch_puts(screen)
      play(saver, screen, state, 300)
      screen:resize(30, 10)
      play(saver, screen, state, 300)
      screen:resize(3, 2)
      play(saver, screen, state, 300)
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

check.finish("logic_spec")
