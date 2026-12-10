local bookmark = require "henchman.bookmark"
local notify = require "henchman.notify"

---@alias HenchmanRexLaunchType 'split'|'window'
---@alias HenchmanRexSplitDirection 'right'|'left'|'above'|'below'

---@class HenchmanRexAdapterOpts
---@field command string[]
---@field launch_type? HenchmanRexLaunchType
---@field split_direction? HenchmanRexSplitDirection
---@field initial_send_delay_ms? integer

---@class HenchmanRexAdapterConfig
---@field command string[]
---@field launch_type HenchmanRexLaunchType
---@field split_direction HenchmanRexSplitDirection
---@field initial_send_delay_ms integer
---@field session_selector string

---@class HenchmanRexBlockIdentity
---@field block_id string
---@field server_instance_id string

local M = {}

local function terminal_payload(message) return "\027[200~" .. message .. "\027[201~\r" end

local function system_ok(cmd, input)
  local output = vim.fn.system(cmd, input)
  return vim.v.shell_error == 0, output
end

local function rex_cmd(session_selector, args)
  local cmd = { "rex", "-s", session_selector }
  vim.list_extend(cmd, args)
  return cmd
end

local function list_blocks(adapter_config)
  local ok, output =
    system_ok(rex_cmd(adapter_config.session_selector, { "block", "list", "--json" }))
  if not ok then
    return nil, output
  end

  local decoded, listing = pcall(vim.json.decode, output)
  if not decoded or type(listing) ~= "table" or not vim.islist(listing.blocks) then
    return nil, "invalid block listing"
  end
  return listing.blocks
end

local function server_instance_id()
  local ok, output = system_ok { "rex", "whoami", "--json" }
  if not ok then
    return nil, output
  end
  local parsed, info = pcall(vim.json.decode, output)
  local instance = parsed and type(info) == "table" and info.instance_id
  if type(instance) == "string" and instance ~= "" then
    return instance
  end
  return nil, "no Rex server instance ID"
end

---@return HenchmanRexBlockIdentity? block Nil without an error means the block is absent.
---@return string? error
local function probe_block(adapter_config, id)
  local blocks, err = list_blocks(adapter_config)
  if not blocks then
    return nil, err
  end
  for _, block in ipairs(blocks) do
    if block.block_id == id then
      local instance, instance_err = server_instance_id()
      if not instance then
        return nil, instance_err
      end
      return { block_id = id, server_instance_id = instance }
    end
  end
end

local function block_label(adapter_config, block)
  local args = { "block", "call", "-b", block.block_id, "process" }
  local ok, output = system_ok(rex_cmd(adapter_config.session_selector, args))
  local parts = {}
  if ok then
    local parsed, info = pcall(vim.json.decode, output)
    local foreground = parsed and type(info) == "table" and info.foreground
    if type(foreground) == "table" then
      if type(foreground.name) == "string" and foreground.name ~= "" then
        table.insert(parts, foreground.name)
      end
      if type(foreground.cwd) == "string" and foreground.cwd ~= "" then
        table.insert(parts, vim.fn.fnamemodify(foreground.cwd, ":~"))
      end
    end
  end
  if type(block.label) == "string" and block.label ~= "" then
    table.insert(parts, block.label)
  end
  table.insert(parts, block.block_id)
  return table.concat(parts, " · ")
end

local function attach(adapter_config, state, target_id)
  local blocks, err = list_blocks(adapter_config)
  if not blocks then
    notify("Could not inspect Rex blocks: " .. err, vim.log.levels.ERROR)
    return
  end
  local instance, instance_err = server_instance_id()
  if not instance then
    notify("Could not identify Rex server: " .. instance_err, vim.log.levels.ERROR)
    return
  end

  local function remember(identity)
    state.record = identity
    bookmark.save(state.path, vim.json.encode(identity))
  end

  local candidates = {}
  for _, block in ipairs(blocks) do
    if
      block.creator_name == "com.superlogical.terminal"
      and block.block_id ~= adapter_config.session_selector
      and (not target_id or block.block_id == target_id)
    then
      local identity = { block_id = block.block_id, server_instance_id = instance }
      if target_id then
        return remember(identity)
      end
      table.insert(candidates, { identity = identity, label = block_label(adapter_config, block) })
    end
  end
  if target_id then
    notify("No attachable Rex terminal with block ID " .. target_id, vim.log.levels.WARN)
    return
  end
  if #candidates == 0 then
    notify("No other Rex terminals to attach to", vim.log.levels.WARN)
    return
  end

  vim.ui.select(candidates, {
    prompt = "Attach Henchman to Rex block",
    format_item = function(candidate) return candidate.label end,
  }, function(candidate)
    if candidate then
      remember(candidate.identity)
    end
  end)
end

local function launch_block(adapter_config, launch_opts)
  local args
  if adapter_config.launch_type == "window" then
    args = { "run" }
  else
    args = { "split", "--split=" .. adapter_config.split_direction }
  end

  vim.list_extend(args, {
    "-c",
    vim.fn.getcwd(),
    "--json",
  })

  if not launch_opts.focus then
    table.insert(args, "--focus=false")
  end

  table.insert(args, "--")
  vim.list_extend(args, adapter_config.command)

  local ok, output = system_ok(rex_cmd(adapter_config.session_selector, args))
  if not ok then
    return nil, output
  end

  local decoded = vim.json.decode(output)
  if decoded and decoded.block_ids and decoded.block_ids[1] then
    return decoded.block_ids[1]
  end

  return nil, "no block_id in response"
end

local function ensure_block(adapter_config, state, launch_opts)
  local saved_block = state.record
  if saved_block then
    local current_block, err = probe_block(adapter_config, saved_block.block_id)
    if err then
      notify("Could not inspect Henchman Rex target: " .. err, vim.log.levels.ERROR)
      return
    end
    if vim.deep_equal(current_block, saved_block) then
      return saved_block.block_id, false
    end
    state.record = nil
  end

  local block_id, launch_err = launch_block(adapter_config, launch_opts)
  if not block_id then
    notify("Could not launch Henchman in Rex: " .. launch_err, vim.log.levels.ERROR)
    return
  end
  local new_block, err = probe_block(adapter_config, block_id)
  if not new_block then
    notify("Could not verify new Rex target: " .. (err or block_id), vim.log.levels.ERROR)
    return
  end

  state.record = new_block
  bookmark.save(state.path, vim.json.encode(new_block))
  return block_id, true
end

local function focus_block(adapter_config, block_id)
  return system_ok(rex_cmd(adapter_config.session_selector, { "block", "focus", block_id }))
end

local function open(adapter_config, state, open_opts)
  open_opts = open_opts or {}
  local block_id = ensure_block(adapter_config, state, open_opts)
  if not block_id then
    return
  end

  if open_opts.focus ~= false then
    local focused, output = focus_block(adapter_config, block_id)
    if not focused then
      notify("Could not focus rex henchman block: " .. output, vim.log.levels.ERROR)
    end
  end
end

local function send(adapter_config, state, message, send_opts)
  send_opts = send_opts or {}
  local launch_opts = vim.tbl_extend("force", send_opts, { focus = false })
  local block_id, opened = ensure_block(adapter_config, state, launch_opts)
  if not block_id then
    return
  end

  local record = state.record
  local function send_payload()
    if state.record ~= record then
      return
    end
    local sent, output = system_ok(
      rex_cmd(adapter_config.session_selector, { "send", "-b", block_id }),
      terminal_payload(message)
    )
    if not sent then
      notify("Could not send to rex henchman block: " .. output, vim.log.levels.ERROR)
      return
    end

    if send_opts.focus then
      local focused, focus_output = focus_block(adapter_config, block_id)
      if not focused then
        notify("Could not focus rex henchman block: " .. focus_output, vim.log.levels.ERROR)
      end
    end
  end

  if opened then
    vim.defer_fn(send_payload, adapter_config.initial_send_delay_ms)
  else
    send_payload()
  end
end

---@param adapter_opts? HenchmanRexAdapterOpts
---@return HenchmanRexAdapterConfig
local function normalize_adapter_config(adapter_opts)
  adapter_opts = adapter_opts or {}
  if not adapter_opts.command then
    error "Missing rex adapter command"
  end

  -- Rex can resolve the current session from its pane ID, even after a tab moves.
  local session_selector = vim.env.REX_BLOCK
  if not session_selector or session_selector == "" then
    error "REX_BLOCK is not set"
  end

  local adapter_config = {
    command = adapter_opts.command,
    launch_type = adapter_opts.launch_type or "split",
    split_direction = adapter_opts.split_direction or "right",
    initial_send_delay_ms = adapter_opts.initial_send_delay_ms or 500,
    session_selector = session_selector,
  }

  if adapter_config.launch_type ~= "split" and adapter_config.launch_type ~= "window" then
    error("Invalid rex launch type: " .. tostring(adapter_opts.launch_type))
  end

  if adapter_opts.split_direction and adapter_config.launch_type ~= "split" then
    error "rex split_direction is only valid when launch_type is 'split'"
  end

  local valid_directions = { right = true, left = true, above = true, below = true }
  if not valid_directions[adapter_config.split_direction] then
    error("Invalid rex split direction: " .. tostring(adapter_opts.split_direction))
  end

  return adapter_config
end

---@param path string
---@return HenchmanRexBlockIdentity? block
local function load_bookmark(path)
  local data = bookmark.load(path)
  if not data then
    return
  end

  local ok, record = pcall(vim.json.decode, data)
  if
    ok
    and type(record) == "table"
    and type(record.block_id) == "string"
    and type(record.server_instance_id) == "string"
  then
    return record
  end
  notify("Ignoring invalid Rex bookmark: " .. path, vim.log.levels.WARN)
end

---@param adapter_opts HenchmanRexAdapterOpts
---@return HenchmanAdapter
function M.new(adapter_opts)
  local adapter_config = normalize_adapter_config(adapter_opts)
  local path = bookmark.path("Rex", adapter_config.command)
  local state = { path = path, record = load_bookmark(path) }

  return {
    open = function(open_opts) return open(adapter_config, state, open_opts) end,
    send = function(message, send_opts) return send(adapter_config, state, message, send_opts) end,
    has_target = function() return state.record ~= nil end,
    attach = function(target_id) attach(adapter_config, state, target_id) end,
    detach = function()
      if bookmark.clear(state.path) then
        state.record = nil
      end
    end,
  }
end

return M
