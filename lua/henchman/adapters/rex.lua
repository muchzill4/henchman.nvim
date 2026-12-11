local external = require "henchman.adapters.external"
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

---@class HenchmanRexBlockIdentity
---@field block_id string

---@alias HenchmanRexTargetResult
---| { kind: 'reused'|'launched', identity: HenchmanRexBlockIdentity }
---| { kind: 'inspect_failed'|'launch_failed', error: string }

local M = {}

local function terminal_payload(message) return "\027[200~" .. message .. "\027[201~\r" end

local function system_ok(cmd, input)
  local output = vim.fn.system(cmd, input)
  return vim.v.shell_error == 0, output
end

local block_list_cmd = { "rex", "block", "list", "--json" }

local function parse_blocks(output)
  local decoded, listing = pcall(vim.json.decode, output)
  if not decoded or type(listing) ~= "table" or not vim.islist(listing.blocks) then
    return nil, "invalid block listing"
  end
  return listing.blocks
end

local function list_blocks()
  local ok, output = system_ok(block_list_cmd)
  if not ok then
    return nil, output
  end
  return parse_blocks(output)
end

local function contains_block(blocks, id)
  for _, block in ipairs(blocks) do
    if type(block) == "table" and block.block_id == id then
      return true
    end
  end
  return false
end

---@return HenchmanRexBlockIdentity? block Nil without an error means the block is absent.
---@return string? error
local function probe_block(id)
  local blocks, err = list_blocks()
  if not blocks then
    return nil, err
  end
  if contains_block(blocks, id) then
    return { block_id = id }
  end
end

local function prepare_liveness_check(identity)
  return block_list_cmd,
    function(stdout)
      local blocks = parse_blocks(stdout)
      return blocks ~= nil and contains_block(blocks, identity.block_id)
    end
end

local function block_label(block)
  local ok, output = system_ok { "rex", "block", "call", "-b", block.block_id, "process" }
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

local function choose_target(target_id, on_choice)
  local nvim_block_id = vim.env.REX_BLOCK
  local blocks, err = list_blocks()
  if not blocks then
    notify("Could not inspect Rex blocks: " .. err, vim.log.levels.ERROR)
    return
  end

  local candidates = {}
  for _, block in ipairs(blocks) do
    if
      block.creator_name == "com.superlogical.terminal"
      and block.block_id ~= nvim_block_id
      and (not target_id or block.block_id == target_id)
    then
      local identity = { block_id = block.block_id }
      if target_id then
        return on_choice(identity)
      end
      table.insert(candidates, { identity = identity, label = block_label(block) })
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
      on_choice(candidate.identity)
    end
  end)
end

local function launch_block(adapter_config, launch_opts)
  local args
  if adapter_config.launch_type == "window" then
    args = { "rex", "run" }
  else
    args = { "rex", "split", "--split=" .. adapter_config.split_direction }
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

  local ok, output = system_ok(args)
  if not ok then
    return nil, output
  end

  local decoded = vim.json.decode(output)
  if decoded and decoded.block_ids and decoded.block_ids[1] then
    return decoded.block_ids[1]
  end

  return nil, "no block_id in response"
end

---@param adapter_config HenchmanRexAdapterConfig
---@param saved_block HenchmanRexBlockIdentity?
---@param launch_opts HenchmanAdapterOpts
---@return HenchmanRexTargetResult
local function ensure_block(adapter_config, saved_block, launch_opts)
  if saved_block then
    local current_block, err = probe_block(saved_block.block_id)
    if err then
      return { kind = "inspect_failed", error = "Could not inspect Henchman Rex target: " .. err }
    end
    if current_block then
      return { kind = "reused", identity = saved_block }
    end
  end

  local block_id, launch_err = launch_block(adapter_config, launch_opts)
  if not block_id then
    return { kind = "launch_failed", error = "Could not launch Henchman in Rex: " .. launch_err }
  end
  local new_block, err = probe_block(block_id)
  if not new_block then
    return {
      kind = "launch_failed",
      error = "Could not verify new Rex target: " .. (err or block_id),
    }
  end

  return { kind = "launched", identity = new_block }
end

local function focus_block(block_id)
  local focused, output = system_ok { "rex", "block", "focus", block_id }
  if not focused then
    notify("Could not focus rex henchman block: " .. output, vim.log.levels.ERROR)
  end
end

---@return boolean
local function send_payload(block_id, message)
  local sent, output = system_ok({ "rex", "send", "-b", block_id }, terminal_payload(message))
  if not sent then
    notify("Could not send to rex henchman block: " .. output, vim.log.levels.ERROR)
    return false
  end
  return true
end

---@param adapter_opts? HenchmanRexAdapterOpts
---@return HenchmanRexAdapterConfig
local function normalize_adapter_config(adapter_opts)
  adapter_opts = adapter_opts or {}
  if not adapter_opts.command then
    error "Missing rex adapter command"
  end

  local adapter_config = {
    command = adapter_opts.command,
    launch_type = adapter_opts.launch_type or "split",
    split_direction = adapter_opts.split_direction or "right",
    initial_send_delay_ms = adapter_opts.initial_send_delay_ms or 500,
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
  if ok and type(record) == "table" and type(record.block_id) == "string" then
    return { block_id = record.block_id }
  end
  notify("Ignoring invalid Rex bookmark: " .. path, vim.log.levels.WARN)
end

---@param adapter_opts HenchmanRexAdapterOpts
---@return HenchmanAdapter
function M.new(adapter_opts)
  local adapter_config = normalize_adapter_config(adapter_opts)
  local path = bookmark.path("Rex", adapter_config.command)
  return external.new {
    bookmark = {
      load = function() return load_bookmark(path) end,
      save = function(identity) bookmark.save(path, vim.json.encode(identity)) end,
      clear = function() return bookmark.clear(path) end,
    },
    initial_send_delay_ms = adapter_config.initial_send_delay_ms,
    ensure_target = function(identity, launch_opts)
      return ensure_block(adapter_config, identity, launch_opts)
    end,
    choose_target = choose_target,
    prepare_liveness_check = prepare_liveness_check,
    focus_target = function(identity) focus_block(identity.block_id) end,
    send_payload = function(identity, message) return send_payload(identity.block_id, message) end,
  }
end

return M
