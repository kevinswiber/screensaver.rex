-- Leaves a window as it was when a saver in it is touched. The saver runs this on its way out, or
-- the watcher does for one that is a block of a Rex plugin's, once it has gone.
local Layout = require("screensaver.layout")

---@class ScreensaverPlace
---@field session string
---@field window string
---@field focused? string The block to give the focus: the one that had it, or for a saver that wakes
---  apart, the one under it.
---@field apart? boolean Whether the savers in the window each wake on their own.

---Give the focus back, and close the other savers in the window unless they wake apart.
---@param place ScreensaverPlace
---@param block_id string The saver's own block.
---@param clicked? boolean Whether a click closed it, which gives the focus to where it landed.
return function(place, block_id, clicked)
  -- The session is named, since Rex fills it in for a script's timers but not when it reads input.
  local view = rex.call("session.view", { session_id = place.session })
  if not view then
    return
  end
  local savers = {}
  for _, pane in ipairs(Layout.find(view)) do
    if pane.window_id == place.window then
      savers[pane.block_id] = true
    end
  end
  -- Rex forgets where the focus was once whatever opened the saver has gone, as `rex do` has.
  for _, window in ipairs(view.windows or {}) do
    local here_still = window.window_id == place.window and window.window_id == view.active_window_id
    local had_focus = savers[window.focused_block_id]
    if place.apart then
      -- The pointer can close a saver while the person types elsewhere, and leaves them there.
      had_focus = clicked or window.focused_block_id == block_id
    end
    -- That pane may have moved to another window since, and giving it the focus would show that one.
    if here_still and had_focus and place.focused and Layout.has(window, place.focused) then
      rex.call("session.focus_block", { session_id = place.session, block_id = place.focused })
    end
  end
  if place.apart then
    return
  end
  -- With a saver over each pane, whoever touches one is back for them all. The watcher closes the
  -- rest too, but it may be off, and it doesn't hear about savers on another host.
  for other in pairs(savers) do
    if other ~= block_id then
      rex.call("block.close", { session_id = place.session, block_id = other })
    end
  end
end
