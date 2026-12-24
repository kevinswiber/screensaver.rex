-- Tests for the scripts that run beside a server and in its panes, watch.lua, host.lua, and run.lua,
-- against a stand-in for Rex's Lua API. tests/integration.sh and tests/panes.sh run them for real.
-- This is for what takes luck to hit there: an update or a config reload while savers are up.
--
--   luajit tests/scripts_spec.lua
--   lua tests/scripts_spec.lua
--   rex config check tests/scripts_spec.lua

local script_path = debug.getinfo(1, "S").source:gsub("^@", "")
local root_dir = script_path:match("^(.*)/tests/[^/]+$") or "."
package.path = root_dir .. "/?.lua;" .. root_dir .. "/lua/?.lua;" .. root_dir .. "/lua/?/init.lua;" .. package.path

local check = require("tests.helpers.check")
local Bundle = require("screensaver.bundle")
local Leave = require("screensaver.leave")
local Token = require("screensaver.token")

local lua_path = package.path
local files = {}

-- A file's name, for a test to write to. They are all removed at the end.
local remove = os.remove
local function scratch(text)
  local path = os.tmpname()
  files[#files + 1] = path
  if text then
    assert(Token.write(path, text))
  else
    remove(path)
  end
  return path
end

-- A server with one session, which has a window with two panes side by side.
local world

---@param args table What the script is given.
local function reset(args)
  world = { handlers = {}, timers = {}, calls = {}, stopped = false, idle = 0, printed = {}, apps = {} }
  world.window = {
    window_id = "window:1",
    focused_block_id = "block:left",
    layers = {
      {
        kind = "tiled",
        bounds = { 0, 0, 1, 1 },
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
  world.view = { active_window_id = "window:1", windows = { world.window } }
  local function handle()
    return {
      running = function()
        return true
      end,
      kill = function() end,
    }
  end
  -- luacheck: globals rex
  rex = {
    args = args,
    json = {
      encode = function()
        return "<json>"
      end,
    },
    layout = {
      block = function(spec)
        return { block = spec }
      end,
    },
    on = function(event, handler)
      world.handlers[event] = handler
    end,
    after = function(_, fn)
      local timer = { fn = fn }
      function timer:cancel()
        self.fn = nil
      end
      world.timers[#world.timers + 1] = timer
      return timer
    end,
    every = function(_, fn)
      world.every = fn
    end,
    stop = function()
      world.stopped = true
    end,
    exec = setmetatable({
      start = function(_, opts)
        world.input = opts.stdout
        return handle()
      end,
    }, {
      __call = function()
        return { ok = true, stdout = tostring(world.idle) }
      end,
    }),
    call = function(method, given)
      world.calls[#world.calls + 1] = { method = method, args = given }
      if method == "session.list" then
        return { sessions = { { session_id = "session:1" } } }
      elseif method == "session.resize_layer" then
        if world.stuck then
          return nil, "conflict"
        end
        for _, layer in ipairs(world.window.layers) do
          if layer.layer_id == given.layer_id then
            layer.bounds = given.bounds
          end
        end
      elseif method == "client.list" then
        return { clients = world.apps }
      elseif method == "session.view" then
        if world.unseen then
          return nil, "unavailable"
        end
        return world.view
      elseif method == "session.new_layer" then
        local id = "block:saver" .. #world.window.layers
        world.window.layers[#world.window.layers + 1] = {
          kind = "floating",
          layer_id = "layer:" .. id,
          bounds = given.bounds,
          blocks = { { block_id = id, label = given.layout.block.label } },
          layout = { rect = given.bounds, block_id = id },
        }
        return { layer_id = "layer:" .. id, block_ids = { id } }
      end
      return {}
    end,
  }
end

---What a script asked for with one method, by one argument.
---@param method string
---@param key string
---@return any[]
local function asked(method, key)
  local found = {}
  for _, call in ipairs(world.calls) do
    if call.method == method then
      found[#found + 1] = call.args[key]
    end
  end
  return found
end

---@param name string
local function start(name)
  assert(loadfile(root_dir .. "/lua/screensaver/" .. name .. ".lua"))()
  package.path = lua_path
end

---Let the timers that are set now go off.
local function timers()
  local due = world.timers
  world.timers = {}
  for _, timer in ipairs(due) do
    if timer.fn then
      timer.fn()
    end
  end
end

---Run something with parts of the standard library replaced.
---@param library table
---@param replacements table
---@param fn fun()
local function with(library, replacements, fn)
  local kept = {}
  for name, value in pairs(replacements) do
    kept[name] = library[name]
    library[name] = value
  end
  local ok, err = pcall(fn)
  for name in pairs(replacements) do
    library[name] = kept[name]
  end
  if not ok then
    error(err, 0)
  end
end

-- The watcher

---Start a watcher that has two savers to look after, one over each pane.
---@param options table
---@param token? string What the token file says, when another watcher has taken over.
---@return string token_file
local function watch(options, token)
  local token_file = scratch(token or "mine")
  options.idle, options.idle_command = "command", { "idle" }
  options.sessions, options.dir, options.state_dir = "all", false, "/nonexistent/screensaver-test"
  reset({ token = "mine", token_file = token_file, log = scratch(), options = options })
  rex.call("session.new_layer", { bounds = { 0, 0, 0.5, 1 }, layout = { block = { label = "Screensaver" } } })
  rex.call("session.new_layer", { bounds = { 0.5, 0, 0.5, 1 }, layout = { block = { label = "Screensaver" } } })
  world.calls = {}
  start("watch")
  timers()
  world.handled, world.calls = world.calls, {}
  return token_file
end

local TOUCHED = { block_id = "block:saver1", session_id = "session:1", reason = "exit" }

check.test("a saver that was touched takes the others with it", function()
  watch({ cover = "panes" })
  world.handlers.block_closed({}, TOUCHED)
  check.eq(asked("block.close", "block_id"), { "block:saver2" })
end)

check.test("unless they wake apart", function()
  watch({ cover = "panes", wake_all = false })
  world.handlers.block_closed({}, TOUCHED)
  check.eq(asked("block.close", "block_id"), {})
end)

check.test("a watcher that was replaced leaves the savers alone, even before it looks", function()
  local token_file = watch({ cover = "panes" })
  Token.write(token_file, "newer")
  world.handlers.block_closed({}, TOUCHED)
  check.eq({ asked("block.close", "block_id"), world.stopped }, { {}, true })
  token_file = watch({ cover = "panes", wake_all = false })
  Token.write(token_file, "newer")
  world.window.layers[1].layout.split.before.rect = { 0, 0, 0.3, 1 }
  world.handlers.session_view_changed({}, { session_id = "session:1" })
  check.eq({ asked("session.resize_layer", "bounds"), world.stopped }, { {}, true })
end)

check.test("a watcher that was replaced before it got going touches nothing", function()
  local removed = {}
  with(os, {
    remove = function(path)
      removed[#removed + 1] = path
    end,
  }, function()
    watch({ cover = "panes" })
    check.eq(removed, { "/nonexistent/screensaver-test/hosts.token" })
    removed = {}
    watch({ cover = "panes" }, "newer")
  end)
  check.eq({ removed, world.handled, world.stopped }, { {}, {}, true })
end)

check.test("savers that wake apart are kept over their panes", function()
  watch({ cover = "panes", wake_all = false })
  world.window.layers[1].layout.split.before.rect = { 0, 0, 0.3, 1 }
  world.handlers.session_view_changed({}, { session_id = "session:1" })
  check.eq(asked("session.resize_layer", "bounds"), { { 0, 0, 0.3, 1 } })
  world.handlers.session_view_changed({}, { session_id = "session:other" })
  check.eq(#asked("session.resize_layer", "bounds"), 1)
end)

check.test("a dragged saver takes its pane along, and is put back over it once that is over", function()
  watch({ cover = "panes", wake_all = false })
  local tiled, dragged = world.window.layers[1].layout, world.window.layers[2]
  local function viewed()
    world.handlers.session_view_changed({}, { session_id = "session:1" })
  end
  local function drag(bounds)
    dragged.bounds = bounds
    viewed()
  end
  -- By its header, which a tile can't follow, and then by an edge.
  drag({ 0.1, 0, 0.5, 1 })
  drag({ 0, 0, 0.5, 1 })
  drag({ 0, 0, 0.6, 1 })
  check.eq(asked("session.resize_pane", "ratio"), { 0.6 })
  tiled.split.before.rect, tiled.split.after.rect = { 0, 0, 0.58, 1 }, { 0.58, 0, 0.42, 1 }
  viewed()
  -- Its neighbor goes along at once.
  check.eq(asked("session.resize_layer", "layer_id"), { "layer:block:saver2" })
  world.calls = {}
  timers()
  check.eq({ asked("session.resize_layer", "layer_id"), asked("session.resize_layer", "bounds") }, {
    { "layer:block:saver1" },
    { { 0, 0, 0.58, 1 } },
  })
  -- Neither that nor the neighbor's move was a person's.
  viewed()
  timers()
  check.eq(asked("session.resize_pane", "ratio"), {})
end)

check.test("a dragged saver is put back even when the session couldn't be looked at just then", function()
  local function dragged_by_header()
    watch({ cover = "panes", wake_all = false })
    world.window.layers[2].bounds = { 0.1, 0, 0.5, 1 }
    world.handlers.session_view_changed({}, { session_id = "session:1" })
    world.unseen = true
    timers()
  end
  dragged_by_header()
  world.unseen = false
  timers()
  check.eq(asked("session.resize_layer", "bounds"), { { 0, 0, 0.5, 1 } })
  -- It doesn't look forever for a session that may be gone, but the next change there sets it right.
  dragged_by_header()
  for _ = 1, 10 do
    timers()
  end
  world.unseen = false
  timers()
  check.eq(asked("session.resize_layer", "bounds"), {})
  world.handlers.session_view_changed({}, { session_id = "session:1" })
  check.eq(asked("session.resize_layer", "bounds"), { { 0, 0, 0.5, 1 } })
end)

check.test("a saver that couldn't be moved leaves its pane as it is", function()
  watch({ cover = "panes", wake_all = false })
  local split = world.window.layers[1].layout.split
  split.before.rect, split.after.rect = { 0, 0, 0.65, 1 }, { 0.65, 0, 0.35, 1 }
  world.stuck = true
  world.handlers.session_view_changed({}, { session_id = "session:1" })
  world.stuck, world.calls = false, {}
  world.handlers.session_view_changed({}, { session_id = "session:1" })
  check.eq(
    { asked("session.resize_pane", "ratio"), asked("session.resize_layer", "bounds")[1] },
    { {}, { 0, 0, 0.65, 1 } }
  )
end)

check.test("each program that can pause is asked to on its own, until it closes or the watcher is replaced", function()
  local token_file = scratch("mine")
  reset({
    token = "mine",
    token_file = token_file,
    log = scratch(),
    options = {
      idle = "command",
      idle_command = { "idle" },
      sessions = "attached",
      dir = false,
      state_dir = token_file:match("^(.*)[/\\]"),
      cover = "panes",
      wake_all = false,
      saver = "flight",
      savers = { flight = { command = { "flight" }, pause_file = true } },
    },
  })
  world.apps = { { kind = "app", session_ids = { "session:1" } } }
  start("watch")
  timers()
  timers()
  world.idle = 100000
  timers()
  local paths = {}
  for index, layout in ipairs(asked("session.new_layer", "layout")) do
    paths[index] = layout.block.options.env.SCREENSAVER_PAUSE_FILE
  end
  local function asking()
    local found = {}
    for index, path in ipairs(paths) do
      local file = io.open(path, "r")
      found[index] = file ~= nil
      if file then
        file:close()
      end
    end
    return found
  end
  check.eq({ #paths, paths[1] ~= paths[2], asking() }, { 2, true, { false, false } })
  -- The last app leaves, and isn't back by the time the grace period is over.
  world.apps = {}
  world.handlers.client_disconnected()
  timers()
  timers()
  check.eq(asking(), { true, true })
  world.handlers.block_closed({}, TOUCHED)
  check.eq(asking(), { false, true })
  -- The new watcher doesn't know of the file, and an event can reach the old one before it looks.
  Token.write(token_file, "newer")
  world.handlers.block_closed({}, { block_id = "block:saver2", session_id = "session:1", reason = "exit" })
  check.eq({ asking(), world.stopped }, { { false, false }, true })
end)

-- Another host

---@param args table
local function host(args)
  args.options = args.options or {}
  args.options.sessions, args.options.dir = "all", false
  reset(args)
  with(_G, {
    print = function(text)
      world.printed[#world.printed + 1] = text
    end,
  }, function()
    start("host")
    timers()
  end)
end

check.test("a watcher from before an update can still start a saver on another host", function()
  -- It names one saver, and its options have none of the newer ones.
  host({
    saver = "fire",
    file = scratch("mine"),
    token = "mine",
    options = { wake = { "key" }, bounds = { 0, 0, 1, 1 } },
  })
  check.eq({ #asked("session.new_layer", "bounds"), world.printed, world.stopped }, { 1, { "showing" }, false })
end)

check.test("savers that wake apart don't need the script on another host to stay", function()
  local options = { cover = "panes", wake_all = false }
  host({ savers = { "fire" }, file = scratch("mine"), token = "mine", options = options })
  check.eq({ #asked("session.new_layer", "bounds"), world.stopped }, { 2, true })
  -- The person was back before it could connect, or has gone idle again since.
  for _, file in ipairs({ scratch(), scratch("newer") }) do
    host({ savers = { "fire" }, file = file, token = "mine", options = options })
    check.eq({ #asked("session.new_layer", "bounds"), world.stopped }, { 0, true })
  end
end)

-- In a saver's pane

---Run a saver's script in a pane, and return what it seeded the random numbers with.
---@param args table
---@param block_id string
---@param script fun()
---@return integer seed
local function play(args, block_id, script)
  reset(args)
  local seed
  local quiet = {}
  function quiet.write()
    return quiet
  end
  function quiet.flush() end
  with(io, { stdout = quiet }, function()
    with(os, {
      time = function()
        return 1000
      end,
      getenv = function(name)
        return name == "REX_BLOCK" and block_id or nil
      end,
    }, function()
      with(math, {
        randomseed = function(value)
          seed = value
        end,
      }, function()
        script()
        world.input("R\27[8;24;80t")
        for _ = 1, 40 do
          world.every()
        end
        world.input("x")
      end)
    end)
  end)
  return seed
end

check.test("a pane plays a saver that an older watcher packed for another host", function()
  local modules = Bundle.modules
  Bundle.modules = { "input", "kit", "options", "platform", "registry", "screen", "tty" }
  local code = assert(Bundle.build(root_dir .. "/lua/screensaver/savers/fire.lua"))
  Bundle.modules = modules
  local kept, preload = {}, {}
  for name, module in pairs(package.loaded) do
    if name:find("^screensaver") then
      kept[name], package.loaded[name] = module, nil
    end
  end
  for name, module in pairs(package.preload) do
    preload[name] = module
  end
  -- Nothing of the plugin is there but what the script brings.
  package.path = "/nonexistent/?.lua"
  local ok, err = pcall(play, { saver = "fire", name = "fire", wake = { "key" } }, "block:1", function()
    assert((loadstring or load)(code, "=screensaver"))()
  end)
  package.path = lua_path
  for name in pairs(package.preload) do
    package.preload[name] = preload[name]
  end
  for name, module in pairs(kept) do
    package.loaded[name] = module
  end
  if not ok then
    error(err, 0)
  end
  check.eq({ world.stopped, #world.calls }, { true, 0 })
end)

check.test("savers that start together, one over each pane, are seeded apart", function()
  local function seed(block_id)
    return play({ saver = "fire", name = "fire" }, block_id, function()
      start("run")
    end)
  end
  local first = seed("block:01a2a539-e738-7e20-8996-91948e5d962c")
  check.eq(first == seed("block:01a2a539-e738-7e20-8996-91948e5d962d"), false)
  check.eq(first, seed("block:01a2a539-e738-7e20-8996-91948e5d962c"))
end)

check.test("a saver is seeded before it loads, since it may roll then", function()
  local rolled
  local saver = scratch("on_load() return { frame = function() end }")
  play({ saver = saver }, "block:1", function()
    local seeded = false
    with(math, {
      randomseed = function()
        seeded = true
      end,
    }, function()
      with(_G, {
        on_load = function()
          rolled = seeded
        end,
      }, function()
        start("run")
      end)
    end)
  end)
  check.eq(rolled, true)
end)

-- Leaving

check.test("the focus goes back to the pane it was in, unless that has moved to another window", function()
  reset({})
  rex.call("session.new_layer", { bounds = { 0, 0, 1, 1 }, layout = { block = { label = "Screensaver" } } })
  world.window.focused_block_id = "block:saver1"
  local place = { session = "session:1", window = "window:1", focused = "block:right" }
  Leave(place, "block:saver1")
  check.eq(asked("session.focus_block", "block_id"), { "block:right" })
  local tiled = world.window.layers[1]
  world.view.windows[2] = { window_id = "window:2", layers = { { kind = "tiled", blocks = { tiled.blocks[2] } } } }
  tiled.blocks[2] = nil
  Leave(place, "block:saver1")
  check.eq(#asked("session.focus_block", "block_id"), 1)
end)

check.test("a saver that wakes apart leaves the focus where the person is typing", function()
  reset({})
  rex.call("session.new_layer", { bounds = { 0, 0, 0.5, 1 }, layout = { block = { label = "Screensaver" } } })
  rex.call("session.new_layer", { bounds = { 0.5, 0, 0.5, 1 }, layout = { block = { label = "Screensaver" } } })
  local place = { session = "session:1", window = "window:1", focused = "block:left", apart = true }
  world.window.focused_block_id = "block:right"
  Leave(place, "block:saver1")
  check.eq(asked("session.focus_block", "block_id"), {})
  Leave(place, "block:saver1", true)
  world.window.focused_block_id = "block:saver1"
  Leave(place, "block:saver1")
  check.eq(asked("session.focus_block", "block_id"), { "block:left", "block:left" })
  check.eq(asked("block.close", "block_id"), {})
end)

for _, path in ipairs(files) do
  os.remove(path)
end

check.finish("scripts_spec")
