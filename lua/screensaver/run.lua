-- Runs one saver in a terminal until someone touches it. pane.lua starts it in the saver's
-- floating pane, and it runs by hand in any Rex terminal, to try a saver:
--
--   rex do lua/screensaver/run.lua saver=dvd
--   rex do lua/screensaver/run.lua saver=/path/to/mine.lua wake=key
--
-- The saver draws on a screen (screen.lua). This file owns the terminal around it: the
-- alternate screen, the size, the frame clock, and waking on the input that the wake option names.

-- For a session on another host, bundle.lua sends this file there with the modules and the saver.

local here = debug.getinfo(1, "S").source:gsub("^@", "")
if package.config:sub(1, 1) == "\\" then
  here = here:gsub("\\", "/")
end
local lua_dir = here:match("^(.*)/screensaver/[^/]+$") or "."
package.path = lua_dir .. "/?.lua;" .. lua_dir .. "/?/init.lua;" .. package.path

local Input = require("screensaver.input")
local Kit = require("screensaver.kit")
local Options = require("screensaver.options")
local Platform = require("screensaver.platform")
local Registry = require("screensaver.registry")
local Screen = require("screensaver.screen")
local Tty = require("screensaver.tty")

local DEFAULT_FPS = 15
-- Input in the first moments is the key or the hand that started the saver.
local GRACE_SECONDS = 0.5
-- How far the pointer has to travel from where it was first seen before it counts as a wake.
-- A resting hand that nudges the mouse a cell doesn't.
local WAKE_COLUMNS = 3
local WAKE_ROWS = 2

-- The alternate screen, no cursor, no wrapping at the edge, and mouse reports for any motion.
local ENTER = "\27[?1049h\27[?25l\27[?7l\27[?1003h\27[?1006h"
local LEAVE = "\27[?1006l\27[?1003l\27[?7h\27[0m\27[?25h\27[?1049l"
local ASK_SIZE = "\27[18t"
-- Puts the terminal's own background back to what its theme says.
local THEME_BACKGROUND = "\27]111\27\\"

-- What a bundle calls the saver it carries.
local BUNDLED = "screensaver.bundled_saver"

---@param target string A saver's file, or the name of one.
---@return ScreensaverSaverModule? saver
---@return string? error
local function load_saver(target)
  local path = Platform.slashes(target)
  local chunk, err = package.preload[BUNDLED], nil
  if not chunk and not path:find("/", 1, true) then
    local found
    found, err = Registry.find(Options.resolve(), target)
    if not found then
      return nil, err
    end
    if not found.path then
      return nil, 'The "' .. target .. "\" saver isn't written in Lua, so there is nothing for run.lua to draw"
    end
    path = found.path
  end
  if not chunk then
    chunk, err = loadfile(path)
  end
  if not chunk then
    return nil, err
  end
  local ok, saver = pcall(chunk)
  if not ok then
    return nil, tostring(saver)
  end
  if type(saver) ~= "table" or type(saver.frame) ~= "function" then
    return nil, path .. " must return a table with a frame function"
  end
  return saver
end

---@class ScreensaverSaverModule What a saver's file returns.
---@field frame fun(screen: ScreensaverScreen, state: any) Draws one frame.
---@field start? fun(screen: ScreensaverScreen): any Returns the state that `frame` is given.
---@field fps? number Frames a second, from 1 to 60. Defaults to 15.
---@field retained? boolean True keeps what was drawn from frame to frame.
---@field background? integer The color behind the saver, 0xRRGGBB. Left out, the terminal's own.

local args = rex.args or {}
-- The pane's own ID, when this runs in one.
local block_id = os.getenv("REX_BLOCK") or ""
-- Only looked for in a saver's own pane. A watcher that was running when the plugin was updated reads
-- this file anew, and sends it to other hosts without the modules that came with it.
local Leave = args.place and require("screensaver.leave")

-- Savers that start together, one over each pane, would all play alike from the time alone. Before
-- the saver loads, since it may use a random number then.
math.randomseed(os.time() + (tonumber(block_id:sub(-6), 16) or 0))

if args.leave then
  -- Some other program was the saver, and has ended. Only what comes after is left to do.
  rex.after(0, function()
    pcall(Leave, args.place, block_id)
    rex.stop(0)
  end)
  return
end

local saver, failed ---@type ScreensaverSaverModule?, string?
if type(args.saver) == "string" and args.saver ~= "" then
  saver, failed = load_saver(args.saver)
else
  failed = "No saver was given. Pass saver=NAME or saver=/path/to/saver.lua"
end
saver = saver or { frame = function() end }

-- The kinds of input that close the saver.
local wakes = {}
for _, kind in ipairs(Options.resolve({ wake = args.wake }).wake) do
  wakes[kind] = true
end

local fps = type(saver.fps) == "number" and math.max(1, math.min(60, saver.fps)) or DEFAULT_FPS
local grace_frames = math.ceil(GRACE_SECONDS * fps)

local out = io.stdout
---@param text string
local function write(text)
  if text ~= "" then
    out:write(text)
    out:flush()
  end
end

---@param argv string[]
---@return table?
local function run(argv)
  return (rex.exec(argv, { timeout = 5, stderr = false }))
end

-- How the terminal was set up, to put back on the way out when this was run by hand.
local save = Tty.save()
local saved = save and run(save)
local tty_mode = saved and saved.ok and saved.stdout:match("[%w:=%-]+") or nil

local screen ---@type ScreensaverScreen?
local state
local started = false
local frames = 0
local reader
local stopping = false
local pane_background ---@type integer?

---The terminal's own background follows the screen's, so that the edge around the cells, which
---no cell covers, is the same color.
---@param background? integer
---@return string
local function pane_color(background)
  if background == pane_background then
    return ""
  end
  pane_background = background
  if not background then
    return THEME_BACKGROUND
  end
  return string.format("\27]11;rgb:%02x/%02x/%02x\27\\", Kit.rgb(background))
end

---@param clicked? boolean Whether a click closes the saver.
local function stop(clicked)
  if stopping then
    return
  end
  stopping = true
  if Leave then
    -- Whatever comes of it, this one has to close.
    pcall(Leave, args.place, block_id, clicked)
  end
  write(pane_color(nil) .. LEAVE)
  if reader then
    reader:kill()
  end
  -- On Windows this takes a moment, and a saver's own pane is about to go anyway.
  local restore = tty_mode and not (Platform.windows and args.name) and Tty.restore(tty_mode)
  if restore then
    run(restore)
  end
  rex.stop(0)
end

local input = Input.new()
local pointer ---@type { x: integer, y: integer }?

---@param events ScreensaverInputEvent[]
local function handle(events)
  for _, event in ipairs(events) do
    if event.type == "size" then
      if not screen then
        screen = Screen.new(event.columns, event.rows)
      elseif screen.columns ~= event.columns or screen.rows ~= event.rows then
        screen:resize(event.columns, event.rows)
      end
    elseif frames >= grace_frames then
      if event.type == "move" then
        pointer = pointer or { x = event.x, y = event.y }
        local far = math.abs(event.x - pointer.x) >= WAKE_COLUMNS or math.abs(event.y - pointer.y) >= WAKE_ROWS
        if far and wakes.move then
          return stop()
        end
      elseif wakes[event.type] or (failed and event.type == "key") then
        -- A saver that failed says to press a key, so a key closes it whatever the option says.
        return stop(event.type == "click")
      end
    end
  end
end

-- Reads the terminal a byte at a time. It prints R once the terminal stops echoing, which is
-- when it is safe to ask for the size: the answer comes back as input.
local ready = false

---@param chunk string
local function on_bytes(chunk)
  if not ready then
    ready = true
    local mode
    chunk, mode = Tty.ready(chunk)
    tty_mode = tty_mode or mode
    write(ASK_SIZE)
  end
  if chunk ~= "" then
    handle(input:feed(chunk))
  end
end

---@param message string
local function draw_failure(message)
  if not screen then
    return
  end
  screen:clear()
  -- The message is in the terminal's own text color, so it goes on the terminal's own background.
  screen.background = nil
  local lines = { "screensaver: " .. (args.name or args.saver or "the saver") .. " failed", "" }
  for line in (message .. "\n"):gmatch("(.-)\n") do
    -- Long lines are cut to the width of the screen, a piece per row.
    local width = math.max(1, screen.columns - 4)
    for start = 1, math.max(1, #line), width do
      lines[#lines + 1] = line:sub(start, start + width - 1)
    end
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "Press any key to close."
  for index, line in ipairs(lines) do
    screen:put(3, index + 1, line)
  end
end

---@param canvas ScreensaverScreen
local function draw(canvas)
  if not started then
    started = true
    if type(saver.background) == "number" then
      canvas.background = saver.background
    end
    state = saver.start and saver.start(canvas)
  end
  saver.frame(canvas, state)
end

local held = 0
-- The frame in which a saver that can't be woken gives up.
local gives_up ---@type integer?

local function tick()
  frames = frames + 1

  -- Bytes that never became a report are a key after all, such as Escape pressed alone.
  if input:pending() then
    held = held + 1
    if held >= 2 then
      held = 0
      handle(input:flush())
    end
  else
    held = 0
  end

  if not ready and not gives_up and not reader:running() then
    -- Nothing typed here can close the saver, so it must not stay.
    failed = "The keyboard can't be read here, so this closes by itself."
    gives_up = frames + 5 * fps
  elseif gives_up and frames >= gives_up then
    return stop()
  end

  if not screen then
    -- Wait up to a second for the terminal to say how big it is.
    if frames < fps then
      return
    end
    screen = Screen.new(80, 24)
  end
  if ready and frames % fps == 0 then
    write(ASK_SIZE)
  end

  screen.tick = screen.tick + 1
  screen.seconds = screen.tick / fps
  if failed then
    draw_failure(failed)
  else
    if not saver.retained then
      screen:clear()
    end
    local ok, err = pcall(draw, screen)
    if not ok then
      failed = tostring(err)
      draw_failure(failed)
    end
  end
  screen.resized = false
  write(pane_color(screen.background) .. screen:flush())
end

write(ENTER)
reader = assert(rex.exec.start(Tty.reader(), { stdout = on_bytes, stderr = false }))
rex.every(1 / fps, tick)
