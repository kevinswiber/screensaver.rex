local script_path = debug.getinfo(1, "S").source:gsub("^@", "")
local root_dir = script_path:match("^(.*)/tests/[^/]+$") or "."
package.path = root_dir .. "/?.lua;" .. root_dir .. "/lua/?.lua;" .. root_dir .. "/lua/?/init.lua;" .. package.path
local check = require("tests.helpers.check")
local Options = require("screensaver.options")
local Viewers = require("screensaver.viewers")

local now, timers, events, log, snapshot, active, calls
local function advance(seconds)
  local until_time = now + seconds
  while true do
    local next_timer
    for timer in pairs(timers) do
      if timer.at <= until_time and (not next_timer or timer.at < next_timer.at) then
        next_timer = timer
      end
    end
    if not next_timer then
      break
    end
    timers[next_timer] = nil
    now = next_timer.at
    next_timer.fn()
  end
  now = until_time
end

local function start(signal)
  now, timers, events, log, snapshot, active, calls = 0, {}, {}, {}, { clients = {} }, true, 0
  rex = {
    after = function(delay, fn)
      local timer = {
        at = now + delay,
        fn = fn,
        cancel = function(self)
          timers[self] = nil
        end,
      }
      timers[timer] = true
      return timer
    end,
    on = function(name, fn)
      events[name] = fn
    end,
    call = function(name, args)
      check.eq(name, "client.list")
      check.eq(args, { kinds = { "app" } })
      calls = calls + 1
      return snapshot
    end,
  }
  local observer = Viewers.new(function(line)
    log[#log + 1] = line
  end, function()
    return active
  end, signal)
  observer.add("s", "first", "lease")
  return observer
end

local function update(...)
  snapshot = { clients = { ... } }
  events.client_connection_changed()
  advance(0.3)
end

local mac = { session_ids = { "s" }, connection_state = "connected" }
local windows = { session_ids = { "s", "other" } }
local lost = { session_ids = { "s" }, connection_state = "lost" }

check.test("logging only requires explicit opt-in", function()
  check.eq(Options.resolve().observe_viewers, false)
  check.eq(Options.resolve({ observe_viewers = true }).observe_viewers, true)
  check.raises(function()
    Options.resolve({ observe_viewers = 1 })
  end, "true or false")
end)

check.test("two panes and overlapping old and new app IDs", function()
  local observer = start()
  observer.add("s", "second")
  events.client_connected()
  update(mac, windows)
  check.eq(calls, 1)
  update(windows)
  advance(12)
  update(lost)
  observer.remove("s", "first")
  advance(9)
  check.eq(#log, 3)
  advance(4)
  update(lost, windows)
  update(lost, windows, mac)
  update(windows, mac)
  check.eq(log, {
    "viewers s apps=2",
    "viewers s apps=1",
    "viewers s apps=0",
    "viewers s would pause",
    "viewers s apps=1",
    "viewers s would resume",
    "viewers s apps=2",
  })
end)

check.test("a silent return at the deadline and a failed read cancel grace", function()
  start()
  update(lost)
  advance(9)
  snapshot = { clients = { mac } }
  advance(1)
  update()
  advance(9)
  snapshot = nil
  advance(1)
  update()
  advance(7)
  update({ connection_state = "future", session_ids = { "s" } })
  check.eq(log, {
    "viewers s apps=0",
    "viewers s apps=1",
    "viewers s apps=0",
    "viewers s apps=unknown",
    "viewers s apps=0",
    "viewers s apps=1",
  })
end)

check.test("forget the last block, then stop on watcher replacement", function()
  local observer = start()
  update()
  observer.remove("s", "first")
  advance(12)
  check.eq(calls, 1)
  observer.add("s", "new")
  advance(4)
  active = false
  advance(12)
  check.eq(log, { "viewers s apps=0", "viewers s apps=0" })
end)

check.test("poll for changes in session membership independently", function()
  local observer = start()
  observer.add("other", "second")
  update(windows)
  snapshot = { clients = { mac } }
  advance(14)
  check.eq(log[#log], "viewers other would pause")
  check.eq(#log, 4)
end)
check.test("a closed saver cannot lend its grace period to a replacement", function()
  local observer = start()
  update()
  advance(8)
  observer.remove("s", "first")
  observer.add("s", "replacement")
  advance(3)
  update(mac)
  check.eq(log, { "viewers s apps=0", "viewers s apps=0", "viewers s apps=1" })
end)

check.test("pause defaults on for commands that advertise support", function()
  check.eq(Options.resolve().pause_unseen, true)
  check.eq(Options.resolve({ pause_unseen = false }).pause_unseen, false)
  local registry = require("screensaver.registry")
  local opts = Options.resolve({
    savers = {
      flight = { command = { "flight" }, pause_file = true },
      clock = { command = { "clock" } },
    },
  })
  check.eq(registry.find(opts, "flight").pause_file, true)
  check.eq(registry.find(opts, "clock").pause_file, nil)
  check.eq(Options.resolve({ pause_unseen = true }).pause_unseen, true)
  check.raises(function()
    Options.resolve({ pause_unseen = "yes" })
  end, "true or false")
end)

check.test("renew until membership becomes uncertain, release on reconnect or close", function()
  local changes = {}
  local observer = start(function(id, blocks, paused)
    check.eq(id, "s")
    check.eq(blocks.first, "lease")
    changes[#changes + 1] = paused
  end)
  update(windows)
  update(lost)
  advance(9)
  check.eq(changes, {})
  advance(4)
  check.eq(changes, { true, true })
  snapshot = nil
  advance(3)
  check.eq(changes, { true, true, false })
  update()
  advance(10)
  update(windows)
  check.eq(changes[#changes], false)
  update()
  advance(10)
  check.eq(changes[#changes], true)
  observer.remove("s", "first")
  check.eq(changes[#changes], false)
  local total = #changes
  advance(15)
  check.eq(#changes, total)
end)

check.test("a quick return cancels the deadline even after a second disconnect", function()
  local changes = {}
  start(function(_, _, paused)
    changes[#changes + 1] = paused
  end)
  update(mac)
  update(lost)
  advance(2)
  update(mac)
  advance(2)
  update(lost)
  advance(9.5)
  check.eq(changes, {})
  advance(0.5)
  -- The periodic poll can renew a lease in the same interval.
  check.eq(changes[1], true)
  check.eq(changes[#changes], true)
  update(mac)
  check.eq(changes[#changes], false)
end)

check.finish("viewers_spec")
