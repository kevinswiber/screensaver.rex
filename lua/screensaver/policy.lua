-- Decides when savers start and when they wake, from how long the person has been idle.
-- It only sees a number of seconds, so it doesn't matter where that number comes from: a
-- command today, an event from Rex itself one day. Never calls Rex.
local M = {}

-- Input this soon before a saver appeared is the hand that started it, not a wake.
M.WAKE_MARGIN = 2
-- How much later than the last look input can seem to have come, from clocks that only count
-- whole seconds and commands that take a moment to answer.
M.LOOK_MARGIN = 2
-- How often to look while a saver shows, and the longest to wait while none does.
M.SHOWING_DELAY = 1
M.MAX_DELAY = 30

---@class ScreensaverPolicy
---@field threshold number Idle seconds before savers start. Zero never starts them.
---@field armed boolean False from an idle start until the person is active again.
---@field showing table<string, number> When each saver block appeared, by block ID.
---@field count integer How many savers are showing.
---@field looked? number When `waking` last answered.
---@field apart boolean Whether each saver wakes on its own, when it is touched.

---@param threshold number
---@param apart? boolean
---@return ScreensaverPolicy
function M.new(threshold, apart)
  return { threshold = threshold, armed = true, showing = {}, count = 0, apart = apart or false }
end

---A saver appeared.
---@param state ScreensaverPolicy
---@param block_id string
---@param now number Seconds, from any clock that `tick` shares.
function M.shown(state, block_id, now)
  if state.showing[block_id] == nil then
    state.count = state.count + 1
  end
  state.showing[block_id] = now
end

---A block closed.
---@param state ScreensaverPolicy
---@param block_id string
---@param reason? string As `block_closed` gives it.
---@return boolean wake True when the saver ended itself because someone touched it, so the
---  savers still showing should close too.
function M.closed(state, block_id, reason)
  if state.showing[block_id] == nil then
    return false
  end
  state.showing[block_id] = nil
  state.count = state.count - 1
  return reason == "exit" and state.count > 0 and not state.apart
end

---Whether there has been input since a saver appeared.
---@param state ScreensaverPolicy
---@param idle number
---@param now number
---@return boolean
local function touched(state, idle, now)
  for _, shown_at in pairs(state.showing) do
    if idle < now - shown_at - M.WAKE_MARGIN then
      return true
    end
  end
  return false
end

---Look at the idle time, and say what to do.
---@param state ScreensaverPolicy
---@param idle? number Seconds since the person's last input, or nil when nothing can tell.
---@param now number
---@param waking? fun(): number? For when only some input wakes a saver: the idle time that
---  counts only that input, or nil when nothing can tell. Asked only after new input, so that
---  it costs nothing while the person is away.
---@return "show"|"wake"|nil action
---@return number delay Seconds until the next look.
function M.tick(state, idle, now, waking)
  -- Savers that wake apart see to that themselves, and don't keep more from starting: the panes that
  -- the person has been using since are bare.
  if state.count > 0 and not state.apart then
    if idle and waking and touched(state, idle, now) then
      local new = not state.looked or idle <= now - state.looked + M.LOOK_MARGIN
      idle = new and waking() or nil
      if idle then
        state.looked = now
      end
    end
    if idle and touched(state, idle, now) then
      return "wake", M.SHOWING_DELAY
    end
    return nil, M.SHOWING_DELAY
  end
  if not idle or state.threshold <= 0 then
    return nil, M.MAX_DELAY
  end
  if idle < state.threshold then
    state.armed = true
    -- Idle time grows a second each second, so the threshold can't be reached sooner.
    return nil, math.max(1, math.min(M.MAX_DELAY, state.threshold - idle))
  end
  if state.armed then
    -- One start for each stretch of idleness. A saver that is closed, or fails, while the
    -- person is still away doesn't come back until they have.
    state.armed = false
    return "show", M.SHOWING_DELAY
  end
  return nil, 5
end

return M
