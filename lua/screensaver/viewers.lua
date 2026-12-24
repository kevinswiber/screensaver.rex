-- Observe only idle launches made by this watcher. A session can have several saver blocks.
-- Only the watcher owns the pause files. No terminal input is injected.
local M = {}

local function counts()
  local result = rex.call("client.list", { kinds = { "app" } })
  if not result or type(result.clients) ~= "table" then
    return nil
  end
  local totals = {}
  for _, app in ipairs(result.clients) do
    -- Rex treats a missing or new connection state as connected.
    if app.connection_state ~= "lost" then
      for _, id in ipairs(app.session_ids or {}) do
        totals[id] = (totals[id] or 0) + 1
      end
    end
  end
  return totals
end

local function cancel(group)
  if group.grace then
    group.grace:cancel()
    group.grace = nil
  end
end

function M.new(say, current, signal)
  local groups = {}
  local poll, pending
  local refresh

  local function observe(id, group, count, expired)
    local function log(message)
      say("viewers " .. id .. " " .. message)
    end
    if count ~= group.count then
      log("apps=" .. tostring(count or "unknown"))
      group.count = count
    end
    local was_paused = group.paused
    if count ~= 0 then
      cancel(group)
      if group.paused then
        group.paused = false
        if not signal then
          log("would resume")
        end
      end
    elseif not group.paused then
      if expired then
        group.paused = true
        if not signal then
          log("would pause")
        end
      elseif not group.grace then
        group.grace = rex.after(10, function()
          group.grace = nil
          if groups[id] == group then
            refresh(group)
          end
        end)
      end
    end
    if signal and (group.paused or was_paused) then
      signal(id, group.blocks, group.paused)
    end
  end

  function refresh(expired)
    if not next(groups) or not current() then
      return
    end
    local ok, totals = pcall(counts)
    for id, group in pairs(groups) do
      local count
      if ok and totals then
        count = totals[id] or 0
      end
      observe(id, group, count, group == expired)
    end
    -- Session attachments can change without a new connection.
    if not poll then
      poll = rex.after(3, function()
        poll = nil
        refresh()
      end)
    end
  end

  local function changed()
    if next(groups) and not pending then
      pending = rex.after(0.2, function()
        pending = nil
        refresh()
      end)
    end
  end

  rex.on("client_connected", changed)
  rex.on("client_disconnected", changed)
  rex.on("client_connection_changed", changed)

  local observer = {}
  function observer.add(id, block, path)
    local group = groups[id] or { blocks = {} }
    groups[id] = group
    group.blocks[block] = path or true
    changed()
  end

  function observer.remove(id, block)
    local group = groups[id]
    if group then
      if signal and group.blocks[block] then
        signal(id, { [block] = group.blocks[block] }, false)
      end
      group.blocks[block] = nil
      if not next(group.blocks) then
        cancel(group)
        groups[id] = nil
      end
    end
  end
  return observer
end

return M
