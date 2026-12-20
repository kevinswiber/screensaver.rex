-- Stands in for a Rex app in tests/integration.sh: like one, it gets in line to own each new saver
-- pane, and asks for a size of its own.
--
--   rex do tests/helpers/app.lua --all columns=100 rows=30
local columns, rows = rex.args.columns, rex.args.rows

rex.on("block_created", function(ctx, event)
  local session_id = event.session_id or ctx.session_id
  if event.label == "Screensaver" then
    local block_id = event.block_id
    rex.call("session.attach", { session_id = session_id })
    rex.call("session.own_block", { session_id = session_id, block_ids = { block_id }, mode = "request" })
    rex.block.call("com.superlogical.terminal", "resize", {
      session_id = session_id,
      block_id = block_id,
      columns = columns,
      rows = rows,
    })
  end
end)
