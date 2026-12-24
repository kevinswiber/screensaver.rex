-- An empty file is a short lease. Renew only for live blocks from our own idle launch.
-- A consumer must stop holding after eight seconds without a renewal.
local Layout = require("screensaver.layout")

local M = {}

local function showing(session)
  local view = rex.call("session.view", { session_id = session })
  local live = {}
  if view then
    for _, pane in ipairs(Layout.find(view)) do
      live[pane.block_id] = true
    end
  end
  return live
end

function M.new(say)
  local held = {}
  return function(session, paths, pause)
    local ok, live
    if pause then
      ok, live = pcall(showing, session)
    end
    for block, path in pairs(paths) do
      if ok and live[block] then
        local file, err = io.open(path, "wb")
        if file then
          file:close()
          if not held[path] then
            say("requesting pause for " .. block)
          end
          held[path] = true
        else
          say("cannot renew pause for " .. block .. " " .. tostring(err))
        end
      elseif held[path] then
        os.remove(path)
        held[path] = nil
        say("releasing pause for " .. block)
      end
    end
  end
end

return M
