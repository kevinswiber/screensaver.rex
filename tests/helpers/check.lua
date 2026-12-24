-- A small test harness that runs the same under LuaJIT, Lua 5.4, and Rex's GopherLua.
--
--   local check = require("tests.helpers.check")
--   check.test("adds", function() check.eq(1 + 1, 2) end)
--   check.finish("my_spec")
local M = { failed = {}, count = 0 }

---A value as text, with table keys in order, so that two equal values print the same.
---@param value any
---@return string
function M.show(value)
  if type(value) == "string" then
    return string.format("%q", value)
  end
  if type(value) == "number" and value % 1 == 0 and math.abs(value) < 2 ^ 53 then
    -- Newer Luas write a whole number that came from a division as 2.0.
    return string.format("%d", value)
  end
  if type(value) ~= "table" then
    return tostring(value)
  end
  local keys = {}
  for key in pairs(value) do
    keys[#keys + 1] = key
  end
  table.sort(keys, function(a, b)
    if type(a) == type(b) and (type(a) == "number" or type(a) == "string") then
      return a < b
    end
    return type(a) == "number" and type(b) ~= "number"
  end)
  local parts = {}
  for _, key in ipairs(keys) do
    parts[#parts + 1] = (type(key) == "number" and "" or tostring(key) .. "=") .. M.show(value[key])
  end
  return "{" .. table.concat(parts, ", ") .. "}"
end

---Fail unless the two values are equal, comparing tables by their contents.
---@param actual any
---@param expected any
---@param what? string
function M.eq(actual, expected, what)
  local a, e = M.show(actual), M.show(expected)
  if a ~= e then
    error((what and what .. ": " or "") .. "expected " .. e .. ", got " .. a, 2)
  end
end

---Fail unless `fn` raises an error whose message contains `text`.
---@param fn fun()
---@param text string
function M.raises(fn, text)
  local ok, err = pcall(fn)
  if ok then
    error('expected an error containing "' .. text .. '", but the call succeeded', 2)
  end
  if not tostring(err):find(text, 1, true) then
    error('expected an error containing "' .. text .. '", got: ' .. tostring(err), 2)
  end
end

---@param name string
---@param fn fun()
function M.test(name, fn)
  M.count = M.count + 1
  local ok, err = pcall(fn)
  if not ok then
    M.failed[#M.failed + 1] = name
    io.stderr:write("FAIL " .. name .. "\n     " .. tostring(err) .. "\n")
  end
end

---Report the result, and raise an error if a test failed so that the runtime exits nonzero.
---@param spec string
function M.finish(spec)
  if #M.failed > 0 then
    error(spec .. ": " .. #M.failed .. " of " .. M.count .. " tests failed (" .. _VERSION .. ")", 0)
  end
  io.stderr:write("PASS " .. spec .. ": " .. M.count .. " tests (" .. _VERSION .. ")\n")
end

return M
