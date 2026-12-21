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
          { window_id = "window:a1", layers = { { kind = "tiled", blocks = { { block_id = "block:shell" } } } } },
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
      elseif method == "session.new_layer" then
        return { layer_id = "layer:new", block_ids = { "block:new" } }
      elseif method == "block.close" or method == "session.disown_block" then
        return {}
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
  check.eq(calls.encoded, { saver = root_dir .. "/lua/screensaver/savers/dvd.lua", name = "dvd", wake = { "key" } })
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
    ["Wakes on"] = "key, click",
    ["Other hosts"] = "Only from the actions",
    Watcher = "Started, with its log in /nonexistent/screensaver-test/watcher.log",
    ["Showing now"] = "1",
  })
  local rows = status_shown({ watch = false, saver = "random" })
  check.eq({ rows.Starts, rows.Saver, rows.Watcher }, { "Only from the actions", "At random from every saver", "Off" })
  check.eq(status_shown({ idle_minutes = 2.5 }).Starts, "After 2.5 minutes idle")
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
