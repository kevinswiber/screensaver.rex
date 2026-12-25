-- Tests for setup() and the actions in screensaver/init.lua, against a stand-in for Rex's Lua
-- API. The real API is covered by tests/integration.sh, which runs them in a scratch Rex server.
--
--   luajit tests/setup_spec.lua
--   lua tests/setup_spec.lua
--   rex config check tests/setup_spec.lua

local script_path = debug.getinfo(1, "S").source:gsub("^@", "")
local root_dir = script_path:match("^(.*)/tests/[^/]+$") or "."
package.path = root_dir .. "/?.lua;" .. root_dir .. "/lua/?.lua;" .. root_dir .. "/lua/?/init.lua;" .. package.path

local check = require("tests.helpers.check")

-- The stand-in. Each test sets `world` to describe the server, and reads what happened from `calls`.

local world, calls

local function saver_layer(block_id)
  return {
    kind = "floating",
    layer_id = "layer:" .. block_id,
    bounds = { 0, 0, 1, 1 },
    blocks = { { block_id = block_id, label = "Screensaver" } },
  }
end

local function view_of(session_id)
  return world.views[session_id]
end

local function reset()
  calls = { actions = {}, binds = {}, started = {}, rpc = {}, picks = {} }
  world = {
    sessions = { "session:a", "session:b" },
    views = {
      ["session:a"] = {
        active_window_id = "window:a1",
        windows = {
          {
            window_id = "window:a1",
            focused_block_id = "block:shell",
            layers = { { kind = "tiled", blocks = { { block_id = "block:shell" } } } },
          },
        },
      },
      ["session:b"] = {
        active_window_id = "window:b1",
        windows = { { window_id = "window:b1", layers = { { kind = "tiled" }, saver_layer("block:saver-b") } } },
      },
    },
    pick = nil,
  }
  -- luacheck: globals rex
  rex = {
    action = function(action)
      calls.actions[action.name] = action
    end,
    bind = function(key, action)
      calls.binds[key] = action
    end,
    json = {
      encode = function(value)
        calls.encoded = value
        return "<json>"
      end,
    },
    layout = {
      block = function(spec)
        return { block = spec }
      end,
    },
    exec = setmetatable({
      start = function(argv, opts)
        calls.started[#calls.started + 1] = { argv = argv, opts = opts }
        return { pid = 1 }
      end,
    }, {
      __call = function()
        return { ok = false, stdout = "" }
      end,
    }),
    ui = {
      pick = function(spec)
        calls.picks[#calls.picks + 1] = spec
        if world.pick then
          return world.pick
        end
        return nil, "cancelled"
      end,
    },
    call = function(method, args)
      calls.rpc[#calls.rpc + 1] = { method = method, args = args }
      if method == "session.list" then
        local sessions = {}
        for index, id in ipairs(world.sessions) do
          sessions[index] = { session_id = id }
        end
        return { sessions = sessions }
      elseif method == "session.view" then
        local view = view_of(args.session_id)
        if not view then
          return nil, "session_not_found"
        end
        return view
      elseif method == "session.focus_block" then
        world.focused = args.block_id
        if world.unfocusable then
          return nil, "not_found"
        end
        return {}
      elseif method == "session.new_layer" then
        if world.full then
          world.full()
          return nil, "no room"
        end
        world.opened = (world.opened or 0) + 1
        if world.fails == world.opened then
          return nil, "no room"
        end
        if world.on_open then
          world.on_open()
        end
        local number = world.opened == 1 and "" or tostring(world.opened)
        return { layer_id = "layer:new" .. number, block_ids = { "block:new" .. number } }
      elseif method == "session.zoom_block" then
        if world.unzoomable then
          return nil, "conflict"
        end
        local view = world.views[args.session_id]
        view.windows[1].zoomed_block_id = args.zoom and args.block_id or nil
        view.revision = view.revision + 1
        return { block_id = args.block_id, zoomed = args.zoom, revision = view.revision }
      elseif method == "session.lower_layer" or method == "session.raise_layer" then
        if world.unordered then
          return nil, "conflict"
        end
        return {}
      elseif method == "block.close" or method == "session.disown_block" then
        return {}
      elseif method == "block_creator.list" and world.types then
        local flavors = {}
        for index, name in ipairs(world.types) do
          flavors[index] = { flavor = name }
        end
        return { creators = { { name = "com.superlogical.fs" }, { name = "test", flavors = flavors } } }
      end
      return nil, "unexpected call: " .. method
    end,
  }
end

---@param method string
---@return table[] args The arguments of each call to `method`, in order.
local function called(method)
  local found = {}
  for _, call in ipairs(calls.rpc) do
    if call.method == method then
      found[#found + 1] = call.args
    end
  end
  return found
end

local OPTS = { dir = false, state_dir = "/nonexistent/screensaver-test" }

---Load the plugin fresh and set it up.
---@param opts? table
---@return table screensaver
local function setup(opts)
  for name in pairs(package.loaded) do
    if name == "screensaver" or name:find("^screensaver%.") then
      package.loaded[name] = nil
    end
  end
  local all = {}
  for key, value in pairs(OPTS) do
    all[key] = value
  end
  for key, value in pairs(opts or {}) do
    all[key] = value
  end
  local screensaver = require("screensaver")
  screensaver.setup(all)
  return screensaver
end

---@param name string
---@param ctx? table
---@param args? table
local function run(name, ctx, args)
  return calls.actions[name].run(ctx or { session_id = "session:a", origin = "palette" }, args or {})
end

-- setup

check.test("setup defines the actions, and binds no key unless asked", function()
  reset()
  setup()
  local names = {}
  for name in pairs(calls.actions) do
    names[#names + 1] = name
  end
  table.sort(names)
  check.eq(
    names,
    { "screensaver_choose", "screensaver_list", "screensaver_start", "screensaver_status", "screensaver_stop" }
  )
  check.eq(calls.binds, {})
  reset()
  setup({ key = "ctrl+cmd+l" })
  check.eq(calls.binds, { ["ctrl+cmd+l"] = "screensaver_start" })
end)

check.test("setup never calls the server", function()
  reset()
  setup()
  check.eq(calls.rpc, {})
end)

check.test("a config load starts the watcher, detached, with the options and a token", function()
  reset()
  local screensaver = setup({ idle_minutes = 3 })
  check.eq(#calls.started, 1)
  local argv, opts = calls.started[1].argv, calls.started[1].opts
  check.eq({ argv[1], argv[2], argv[4] }, { "/bin/sh", "-c", "screensaver" })
  check.eq(argv[5], "/nonexistent/screensaver-test")
  check.eq(argv[7], root_dir .. "/lua/screensaver/watch.lua")
  check.eq({ argv[8], argv[9] }, { "<json>", "" })
  check.eq(opts, { detach = true, stdout = false, stderr = false })
  check.eq(calls.encoded.token, argv[6])
  check.eq(calls.encoded.token_file, "/nonexistent/screensaver-test/watcher.token")
  check.eq(calls.encoded.options.idle_minutes, 3)
  check.eq(screensaver.watcher.started, true)
end)

check.test("each load has its own token, so the newest watcher wins", function()
  reset()
  setup()
  setup()
  if calls.started[1].argv[6] == calls.started[2].argv[6] then
    error("two loads shared the token " .. calls.started[1].argv[6])
  end
end)

check.test("no watcher with watch = false, or when a script loads the config", function()
  reset()
  check.eq(setup({ watch = false }).watcher.started, false)
  check.eq(#calls.started, 0)
  reset()
  rex.args = {}
  setup()
  check.eq(#calls.started, 0)
end)

check.test("a config load that has rex.sleep, as in Rex 1.1, still starts the watcher", function()
  reset()
  ---@diagnostic disable-next-line: duplicate-set-field
  rex.sleep = function() end
  check.eq(setup().watcher.started, true)
  check.eq(#calls.started, 1)
end)

check.test("a wrong option stops the load with its name", function()
  reset()
  check.raises(function()
    setup({ saver = 5 })
  end, "screensaver: the saver option must be")
end)

-- Start

check.test("start opens the saver in a focused floating pane over the active window", function()
  reset()
  setup({ bounds = { 0.1, 0.1, 0.8, 0.8 }, wake = "key" })
  check.eq(run("screensaver_start"), { saver = "dvd", block_id = "block:new" })
  local layers = called("session.new_layer")
  check.eq(#layers, 1)
  local layer = layers[1]
  check.eq({ layer.session_id, layer.window_id, layer.focus }, { "session:a", "window:a1", true })
  check.eq(layer.bounds, { 0.1, 0.1, 0.8, 0.8 })
  local block = layer.layout.block
  check.eq({ block.flavor, block.label }, { "com.superlogical.terminal.shell", "Screensaver" })
  check.eq({ block.options.shell, block.options.login }, { "none", false })
  local command = block.options.command
  check.eq({ command[1], command[2], command[5] }, { "/bin/sh", "-c", "<json>" })
  check.eq(command[4], root_dir .. "/lua/screensaver/run.lua")
  check.eq(calls.encoded, {
    saver = root_dir .. "/lua/screensaver/savers/dvd.lua",
    name = "dvd",
    wake = { "key" },
    place = { session = "session:a", window = "window:a1", focused = "block:shell" },
  })
end)

check.test("start gives the pane up, so that the app can size it", function()
  reset()
  setup()
  run("screensaver_start")
  check.eq(called("session.disown_block"), { { session_id = "session:a", block_ids = { "block:new" } } })
end)

check.test("start takes a saver by name, and runs a command saver through the shell", function()
  reset()
  setup({ savers = { clock = { command = { "tty-clock", "-c" } } } })
  check.eq(run("screensaver_start", nil, { name = "clock" }).saver, "clock")
  check.eq(called("session.new_layer")[1].layout.block.options, { command = { "tty-clock", "-c" } })
end)

check.test("a window that already shows a saver keeps it", function()
  reset()
  setup()
  local result = run("screensaver_start", { session_id = "session:b" })
  check.eq(result, { saver = "dvd", block_id = "block:saver-b", already = true })
  check.eq(#called("session.new_layer"), 0)
end)

-- Two panes side by side in session:a, with the focus on the right.
local function split()
  world.views["session:a"].windows[1] = {
    window_id = "window:a1",
    focused_block_id = "block:right",
    layers = {
      {
        kind = "tiled",
        blocks = { { block_id = "block:left" }, { block_id = "block:right" } },
        layout = {
          rect = { 0, 0, 1, 1 },
          split = {
            before = { rect = { 0, 0, 0.5, 1 }, block_id = "block:left" },
            after = { rect = { 0.5, 0, 0.5, 1 }, block_id = "block:right" },
          },
        },
      },
    },
  }
end

check.test("with cover = panes, start opens a saver over each pane, and focuses one", function()
  reset()
  setup({ cover = "panes", saver = { "dvd", "fire" } })
  split()
  local result = run("screensaver_start")
  local layers = called("session.new_layer")
  check.eq({ #layers, layers[1].bounds, layers[2].bounds }, { 2, { 0, 0, 0.5, 1 }, { 0.5, 0, 0.5, 1 } })
  check.eq({ layers[1].focus, layers[2].focus }, { false, true })
  check.eq(#called("session.disown_block"), 2)
  -- Each knows its window, to take the other with it when it wakes, and where the focus was.
  check.eq(calls.encoded.place, { session = "session:a", window = "window:a1", focused = "block:right" })
  check.eq({ result.block_id, result.saver }, { "block:new2", result.panes[2].saver })
  local names = { result.panes[1].saver, result.panes[2].saver }
  table.sort(names)
  check.eq(names, { "dvd", "fire" })
end)

-- And a floating pane over those two, which is zoomed.
local function zoom()
  split()
  world.views["session:a"].revision = 7
  local window = world.views["session:a"].windows[1]
  window.layers[2] = {
    kind = "floating",
    layer_id = "layer:notes",
    layout = { rect = { 0.2, 0.2, 0.5, 0.5 }, block_id = "block:notes" },
  }
  window.focused_block_id, window.zoomed_block_id = "block:notes", "block:notes"
  return window
end

check.test("a floating pane's zoom ends before savers open, since they are for the window without it", function()
  reset()
  setup({ cover = "panes", saver = "fire" })
  local window = zoom()
  local zoomed
  world.on_open = function()
    zoomed = zoomed or window.zoomed_block_id
  end
  run("screensaver_start")
  check.eq({ #called("session.new_layer"), zoomed, #called("session.zoom_block") }, { 3, nil, 1 })
  -- When it can't be ended, they would be in the wrong places. One that is already up doesn't hide
  -- that, or take the focus, which would end the zoom after all.
  for _, up in ipairs({ false, true }) do
    reset()
    setup({ cover = "panes", wake_all = false, saver = "fire" })
    window = zoom()
    if up then
      window.layers[3] = saver_layer("block:saver")
      window.layers[3].bounds = { 0, 0, 0.5, 1 }
    end
    world.unzoomable = true
    check.raises(function()
      run("screensaver_start")
    end, "can't end the zoom: conflict")
    check.eq({ #called("session.new_layer"), #called("session.focus_block") }, { 0, 0 })
    check.eq(window.zoomed_block_id, "block:notes")
  end
end)

check.test("each saver goes right in front of its pane, and behind what was in front of that", function()
  reset()
  setup({ cover = "panes", saver = "fire" })
  zoom()
  run("screensaver_start")
  -- The last goes first, and the next one behind it.
  check.eq(called("session.lower_layer"), {
    { session_id = "session:a", layer_id = "layer:new2" },
    { session_id = "session:a", layer_id = "layer:new" },
  })
  check.eq(called("session.raise_layer"), {
    { session_id = "session:a", layer_id = "layer:new3", relative_layer_id = "layer:notes" },
  })
  -- Savers that can't be put there are up all the same, and whoever started them hears of it.
  reset()
  setup({ cover = "panes", saver = "fire" })
  zoom()
  world.unordered = true
  local started = run("screensaver_start")
  check.eq({ #started.panes, started.warning }, { 3, "can't put it behind what is in front of its pane: conflict" })
  -- One over the whole window stays in front of it all.
  reset()
  setup({ saver = "fire" })
  run("screensaver_start")
  check.eq({ called("session.lower_layer"), called("session.raise_layer") }, { {}, {} })
end)

check.test("a floating pane is zoomed again when no saver could open", function()
  local function fail(meanwhile)
    reset()
    setup({ cover = "panes", saver = "fire" })
    local window = zoom()
    function world.full()
      meanwhile(window)
    end
    check.raises(function()
      run("screensaver_start")
    end, "no room")
    return window.zoomed_block_id
  end
  check.eq(fail(function() end), "block:notes")
  -- But not over what the person did since.
  local since = fail(function()
    local view = world.views["session:a"]
    view.revision = view.revision + 1
  end)
  check.eq(since, nil)
end)

check.test("with wake_all = false, each saver goes back to the pane under it", function()
  reset()
  setup({ cover = "panes", wake_all = false })
  split()
  world.views["session:a"].windows[1].focused_block_id = "block:left"
  run("screensaver_start")
  -- The last one, over the right pane, whoever has the focus.
  check.eq(calls.encoded.place, { session = "session:a", window = "window:a1", focused = "block:right", apart = true })
end)

check.test("when the saver that was to have the focus can't open, another gets it", function()
  reset()
  setup({ cover = "panes" })
  split()
  world.fails = 2
  local result = run("screensaver_start")
  check.eq({ result.block_id, #result.panes, world.focused }, { "block:new", 1, "block:new" })
  reset()
  setup({ cover = "panes" })
  split()
  world.fails = 1
  check.eq({ run("screensaver_start").block_id, world.focused }, { "block:new2", nil })
end)

check.test("or one that was up before, and it is said when none can have it", function()
  -- The right pane is bare and has the focus, and nothing opens over it.
  local function refill()
    reset()
    setup({ cover = "panes", wake_all = false })
    split()
    local over_left = saver_layer("block:saver-l")
    over_left.bounds = { 0, 0, 0.5, 1 }
    world.views["session:a"].windows[1].layers[2] = over_left
  end
  refill()
  world.fails = 1
  local result = run("screensaver_start")
  check.eq({ result.block_id, result.already, world.focused }, { "block:saver-l", true, "block:saver-l" })
  -- The same when no saver could be made ready.
  refill()
  local function named(name, path)
    return { { name = name, title = name, source = "option", path = path } }
  end
  local Pane, options = require("screensaver.pane"), require("screensaver").options
  local panes, err = Pane.show("session:a", named("gone", "/nonexistent/gone.lua"), options, true)
  panes = assert(panes)
  check.eq({ #panes, panes[1].focus, world.focused, err ~= nil }, { 1, true, "block:saver-l", true })
  refill()
  world.fails, world.unfocusable = 1, true
  check.raises(function()
    run("screensaver_start")
  end, "The screensaver is up, but no saver has the focus: not_found")
end)

check.test("a start says which savers were up already, and which has the focus", function()
  reset()
  setup({ cover = "panes", wake_all = false })
  split()
  local window = world.views["session:a"].windows[1]
  local over_right = saver_layer("block:saver-r")
  over_right.bounds = { 0.5, 0, 0.5, 1 }
  window.layers[2] = over_right
  window.focused_block_id = "block:saver-r"
  local result = run("screensaver_start")
  check.eq({ #called("session.new_layer"), called("session.new_layer")[1].focus }, { 1, false })
  check.eq({ result.block_id, result.already, result.saver }, { "block:saver-r", true, nil })
  check.eq(result.panes, {
    { block_id = "block:saver-r", already = true },
    { block_id = "block:new", saver = "dvd" },
  })
  -- With both up, a second start opens none, and points at the one with the focus.
  local over_left = saver_layer("block:saver-l")
  over_left.bounds = { 0, 0, 0.5, 1 }
  table.insert(window.layers, 2, over_left)
  check.eq(run("screensaver_start").block_id, "block:saver-r")
  check.eq(#called("session.new_layer"), 1)
end)

check.test("a saver for another host is read once, before any opens", function()
  reset()
  local path = os.tmpname()
  local file = assert(io.open(path, "w"))
  file:write("return { frame = function() end }")
  file:close()
  setup({ cover = "panes", savers = { mine = path }, saver = "mine" })
  split()
  world.on_open = function()
    os.remove(path)
  end
  local result = run("screensaver_start", { session_id = "session:a", server = "build" })
  check.eq({ #result.panes, #called("session.new_layer") }, { 2, 2 })
end)

check.test("over panes, a program is followed by what a saver does on its way out", function()
  reset()
  setup({ cover = "panes", savers = { clock = { command = { "tty-clock", "-c" } } } })
  split()
  run("screensaver_start", nil, { name = "clock" })
  local options = called("session.new_layer")[1].layout.block.options
  local command = options.command
  check.eq({ options.shell, command[1], command[2], command[4] }, { nil, "/bin/sh", "-c", "screensaver" })
  check.eq({ command[5], command[6] }, { root_dir .. "/lua/screensaver/run.lua", "<json>" })
  check.eq({ command[7], command[8], #command }, { "tty-clock", "-c", 8 })
  check.eq({ calls.encoded.leave, calls.encoded.place.focused }, { true, "block:right" })
end)

check.test("over panes, only a program that can pause is told how it will be asked to", function()
  reset()
  setup({ cover = "panes" })
  split()
  local Pane, options = require("screensaver.pane"), require("screensaver").options
  local savers = {
    { name = "flight", title = "Flight", source = "option", command = { "flight" }, pause_file = true },
    { name = "clock", title = "Clock", source = "option", command = { "clock" } },
  }
  local asked = 0
  local function pause_path()
    asked = asked + 1
    return "/pause-" .. asked
  end
  local panes = assert(Pane.show("session:a", savers, options, false, nil, pause_path))
  local layers = called("session.new_layer")
  check.eq(layers[1].layout.block.options.env, { SCREENSAVER_PAUSE_FILE = "/pause-1" })
  check.eq(
    { panes[1].pause_file, layers[2].layout.block.options.env, panes[2].pause_file, asked },
    { "/pause-1", nil, nil, 1 }
  )
  -- Nor one on another host, or one that a person starts.
  Pane.show("session:a", { savers[1] }, options, true, nil, pause_path)
  Pane.show("session:a", { savers[1] }, options)
  check.eq({ called("session.new_layer")[3].layout.block.options.env, asked }, { nil, 1 })
end)

-- A block of a Rex plugin's

local FIELD = "dev.swiber.hubble.field"

---The blocks that were opened, as they were given to Rex.
---@return table[]
local function blocks()
  local found = {}
  for index, layer in ipairs(called("session.new_layer")) do
    found[index] = layer.layout.block
  end
  return found
end

check.test("a block saver opens like any other, as a block of its type with its options", function()
  reset()
  world.types = { FIELD }
  setup({ savers = { hubble = { block = FIELD, options = { seed = 101 } } }, saver = "hubble" })
  check.eq(run("screensaver_start"), { saver = "hubble", block_id = "block:new" })
  check.eq(blocks(), { { flavor = FIELD, label = "Screensaver", options = { seed = 101 } } })
  local layer = called("session.new_layer")[1]
  check.eq({ layer.window_id, layer.bounds, layer.focus }, { "window:a1", { 0, 0, 1, 1 }, true })
  check.eq(called("session.disown_block"), { { session_id = "session:a", block_ids = { "block:new" } } })
end)

check.test("a block saver with no options gives Rex none, since an empty table may pass for a list", function()
  for _, options in ipairs({ { given = nil }, { given = {} } }) do
    reset()
    world.types = { FIELD }
    setup({ savers = { hubble = { block = FIELD, options = options.given } }, saver = "hubble" })
    run("screensaver_start")
    check.eq(blocks(), { { flavor = FIELD, label = "Screensaver" } })
  end
end)

check.test("over panes, a block goes beside other savers, and is never asked to pause", function()
  reset()
  world.types = { FIELD }
  setup({ cover = "panes" })
  split()
  local Pane, options = require("screensaver.pane"), require("screensaver").options
  local given = { seed = 101 }
  local hubble = { name = "hubble", title = "Hubble", source = "option", block = FIELD, options = given }
  local fire = require("screensaver.registry").find(options, "fire")
  local flight = { name = "flight", title = "Flight", source = "option", command = { "flight" }, pause_file = true }
  local asked = 0
  local function pause_path()
    asked = asked + 1
    return "/pause-" .. asked
  end
  local panes = assert(Pane.show("session:a", { hubble, fire }, options, false, nil, pause_path))
  local opened = blocks()
  check.eq(opened[1], { flavor = FIELD, label = "Screensaver", options = { seed = 101 } })
  check.eq({ opened[2].flavor, opened[2].options.command[1] }, { Pane.FLAVOR, "/bin/sh" })
  check.eq({ panes[1].saver, panes[1].pause_file, panes[2].saver, asked }, { "hubble", nil, "fire", 0 })
  -- Whoever opened them sees to what a block leaves behind. The others do that themselves.
  check.eq({ panes[1].place, panes[2].place }, {
    { session = "session:a", window = "window:a1", focused = "block:right" },
  })
  Pane.show("session:a", { flight, hubble }, options, false, nil, pause_path)
  opened = blocks()
  check.eq(opened[3].options.env, { SCREENSAVER_PAUSE_FILE = "/pause-1" })
  check.eq({ opened[4], asked, given }, { opened[1], 1, { seed = 101 } })
end)

check.test("a block of a type that the server doesn't have is an error, and leaves no pane without a saver", function()
  reset()
  world.types = { "test.other.block" }
  setup({ cover = "panes", savers = { hubble = { block = FIELD } } })
  split()
  check.raises(function()
    run("screensaver_start", nil, { name = "hubble" })
  end, 'the "hubble" saver is a ' .. FIELD .. " block, and this server has no such block type")
  check.eq(#blocks(), 0)
  setup({ cover = "panes", savers = { hubble = { block = FIELD } }, saver = { "hubble", "fire" } })
  local result = run("screensaver_start")
  check.eq({ #blocks(), result.panes[1].saver, result.panes[2].saver }, { 2, "fire", "fire" })
end)

check.test("a block that couldn't open is an error that names the saver", function()
  reset()
  -- A server that won't list its types says it when the block opens.
  setup({ savers = { hubble = { block = FIELD, options = { seed = "x" } } } })
  world.fails = 1
  check.raises(function()
    run("screensaver_start", nil, { name = "hubble" })
  end, 'Could not start the screensaver: the "hubble" saver: no room')
end)

check.test("a block saver stays on this server", function()
  reset()
  world.types = { FIELD }
  setup({ savers = { hubble = { block = FIELD } }, saver = "hubble" })
  local there = { session_id = "session:a", origin = "palette", server = "ubuntu" }
  check.eq(run("screensaver_start", there).saver, "dvd")
  check.eq({ #blocks(), blocks()[1].flavor }, { 1, "com.superlogical.terminal.shell" })
  check.raises(function()
    run("screensaver_start", there, { name = "hubble" })
  end, 'the "hubble" saver is a ' .. FIELD .. " block, which can't open on another host")
  check.eq(#blocks(), 1)
end)

check.test("a saver asked for by name goes over every pane", function()
  reset()
  setup({ cover = "panes", saver = "random" })
  split()
  check.eq(run("screensaver_start", nil, { name = "life" }).panes, {
    { saver = "life", block_id = "block:new" },
    { saver = "life", block_id = "block:new2" },
  })
end)

check.test("a saver that can't be sent to another host leaves no pane without one", function()
  reset()
  setup({ cover = "panes", saver = { "dvd", "gone" }, savers = { gone = "/nonexistent/gone.lua" } })
  split()
  local there = { session_id = "session:a", origin = "palette", server = "ubuntu" }
  check.eq(run("screensaver_start", there).panes, {
    { saver = "dvd", block_id = "block:new" },
    { saver = "dvd", block_id = "block:new2" },
  })
end)

check.test("start says why it can't", function()
  reset()
  setup()
  check.raises(function()
    run("screensaver_start", nil, { name = "nope" })
  end, 'There is no saver named "nope"')
  check.raises(function()
    run("screensaver_start", {})
  end, "needs a session")
  world.views["session:a"] = { windows = {} }
  check.raises(function()
    run("screensaver_start")
  end, "The session has no window")
end)

check.test("a session on another host gets the saver sent along", function()
  reset()
  setup({ savers = { clock = { command = { "tty-clock" } } }, saver = "clock" })
  local there = { session_id = "session:a", origin = "palette", server = "ubuntu" }
  -- A command saver may not be installed there, so it stands aside, unless it is asked for.
  check.eq(run("screensaver_start", there).saver, "dvd")
  local block = called("session.new_layer")[1].layout.block.options
  check.eq({ block.command[1], block.command[3], block.command[4], block.command[6] }, { "rex", "do", "-e", "--args" })
  check.eq({ block.shell, block.env.SCREENSAVER_CODE_1 ~= nil }, { "none", true })
  check.eq(run("screensaver_start", there, { name = "clock" }).saver, "clock")
  check.eq(called("session.new_layer")[2].layout.block.options, { command = { "tty-clock" } })
end)

-- Windows

---Run `fn` as if on Windows.
---@param fn fun()
local function on_windows(fn)
  local Platform = require("screensaver.platform")
  Platform.windows = true
  local ok, err = pcall(fn)
  Platform.windows = false
  if not ok then
    error(err, 0)
  end
end

check.test("on Windows, PowerShell starts the watcher, and takes its arguments from the environment", function()
  reset()
  local screensaver = setup({ watch = false })
  on_windows(function()
    reset()
    screensaver.setup({ dir = false, state_dir = "C:\\state", idle_minutes = 3 })
    check.eq(#calls.started, 1)
    local argv, opts = calls.started[1].argv, calls.started[1].opts
    check.eq(argv[1]:match("[^/]+$"), "powershell.exe")
    check.eq(argv[#argv - 1], "-Command")
    check.eq({ opts.detach, opts.stdout, opts.stderr }, { true, false, false })
    check.eq(opts.env.SCREENSAVER_WATCH, root_dir .. "/lua/screensaver/watch.lua")
    check.eq(calls.encoded.token, opts.env.SCREENSAVER_TOKEN)
    check.eq(calls.encoded.args_file, opts.env.SCREENSAVER_ARGS_FILE)
    check.eq(screensaver.watcher.started, true)
  end)
end)

check.test("on Windows, the pane runs rex itself, with no shell", function()
  reset()
  setup()
  on_windows(function()
    run("screensaver_start")
  end)
  local block = called("session.new_layer")[1].layout.block.options
  check.eq(
    block.command,
    { "rex.exe", "--autostart=false", "do", root_dir .. "/lua/screensaver/run.lua", "--args", "<json>" }
  )
  check.eq({ block.shell, block.login }, { "none", false })
end)

-- Stop, list, choose

check.test("stop closes every saver, in every session", function()
  reset()
  setup()
  world.views["session:a"].windows[1].layers[2] = saver_layer("block:saver-a")
  check.eq(run("screensaver_stop"), { closed = 2 })
  check.eq(called("block.close"), {
    { session_id = "session:a", block_id = "block:saver-a" },
    { session_id = "session:b", block_id = "block:saver-b" },
  })
end)

check.test("list gives a script every saver and where it comes from", function()
  reset()
  setup({ savers = { clock = { command = { "tty-clock" } } } })
  local names = {}
  for index, saver in ipairs(run("screensaver_list", { origin = "cli" }).savers) do
    names[index] = saver.name .. ":" .. saver.source
  end
  check.eq(names, {
    "clock:option",
    "dvd:builtin",
    "fire:builtin",
    "life:builtin",
    "matrix:builtin",
    "pipes:builtin",
    "starfield:builtin",
  })
end)

check.test("choose starts the saver picked from the list", function()
  reset()
  setup({ savers = { clock = { command = { "tty-clock" } } } })
  world.pick = "clock"
  check.eq(run("screensaver_choose").saver, "clock")
  local ids = {}
  for index, item in ipairs(calls.picks[1].items) do
    ids[index] = item.id
  end
  check.eq(ids, { "clock", "dvd", "fire", "life", "matrix", "pipes", "starfield" })
end)

check.test("a block saver is in the list, by its type, and can be chosen", function()
  reset()
  world.types = { FIELD }
  setup({ savers = { hubble = { block = FIELD, options = { seed = 101 }, title = "Hubble" } } })
  world.pick = "hubble"
  check.eq(run("screensaver_choose").saver, "hubble")
  check.eq(calls.picks[1].items[3], { id = "hubble", title = "Hubble", subtitle = FIELD, detail = "option" })
  check.eq(run("screensaver_list", { origin = "cli" }).savers[3], {
    name = "hubble",
    title = "Hubble",
    source = "option",
    block = FIELD,
    options = { seed = 101 },
  })
end)

check.test("list shows the savers to a person, and starts the one they choose", function()
  for _, origin in ipairs({ "palette", "key" }) do
    reset()
    setup()
    world.pick = "pipes"
    check.eq(run("screensaver_list", { session_id = "session:a", origin = origin }).saver, "pipes")
    check.eq(#calls.picks[1].items, 6)
  end
end)

-- The rows that the status shows a person, as title = subtitle.
local function status_shown(opts)
  reset()
  setup(opts)
  check.eq(run("screensaver_status"), nil)
  local rows = {}
  for _, item in ipairs(calls.picks[1].items) do
    rows[item.title] = item.subtitle
  end
  return rows
end

check.test("status shows a person what is set up", function()
  check.eq(status_shown({ idle_minutes = 1, saver = { "dvd", "fire" }, wake = { "key", "click" } }), {
    Starts = "After 1 minute idle",
    Saver = "At random from dvd, fire",
    Covers = "The window",
    ["Wakes on"] = "key, click",
    ["Other hosts"] = "Only from the actions",
    Watcher = "Started, with its log in /nonexistent/screensaver-test/watcher.log",
    ["Showing now"] = "1",
  })
  local rows = status_shown({ watch = false, saver = "random" })
  check.eq({ rows.Starts, rows.Saver, rows.Watcher }, { "Only from the actions", "At random from every saver", "Off" })
  check.eq(status_shown({ idle_minutes = 2.5 }).Starts, "After 2.5 minutes idle")
  check.eq(status_shown({ cover = "panes" }).Covers, "Each pane")
  check.eq(status_shown({ wake = "click", wake_all = false })["Wakes on"], "click, each saver on its own")
  check.eq(status_shown({ hosts = { "build", "lab" } })["Other hosts"], "build, lab")
end)

check.test("status gives a script the options, and opens no list", function()
  reset()
  setup({ idle_minutes = 3 })
  local status = run("screensaver_status", { origin = "cli" })
  check.eq({ status.options.idle_minutes, status.watcher.started, #status.showing }, { 3, true, 1 })
  check.eq(#calls.picks, 0)
end)

check.test("a list that can't be shown says why", function()
  reset()
  setup()
  rex.ui.pick = function()
    return nil, "no_client"
  end
  check.raises(function()
    run("screensaver_status")
  end, "No Rex app is connected")
end)

check.test("choose does nothing when the list is dismissed", function()
  reset()
  setup()
  check.eq(run("screensaver_choose"), nil)
  check.eq(#called("session.new_layer"), 0)
end)

check.finish("setup_spec")
