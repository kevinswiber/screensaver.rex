-- A Rex block for tests/blocks.sh to use as a saver. It draws one line, and any key closes it.
-- tests/config.lua declares it, and Rex runs it in a process of its own.
if not rex.block_type then
  -- tests/blocks.sh looks for this in the server's log.
  error("this Rex has no rex.block_type", 0)
end

local block = rex.block_type({
  name = "test.screensaver.block",
  title = "Test Block",
  options = { type = "object", properties = { word = { type = "string" } }, additionalProperties = false },
})

function block:draw(frame)
  frame:print(1, 1, "block " .. tostring(self.options.word))
end

function block:key()
  self:close()
  return true
end
