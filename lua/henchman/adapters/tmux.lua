local bookmark = require "henchman.bookmark"
local notify = require "henchman.notify"

---@alias HenchmanTmuxLaunchType 'window'|'pane'
---@alias HenchmanTmuxPaneDirection 'horizontal'|'vertical'

---@class HenchmanTmuxAdapterOpts
---@field command string[]
---@field launch_type? HenchmanTmuxLaunchType
---@field pane_direction? HenchmanTmuxPaneDirection
---@field initial_send_delay_ms? integer

---@class HenchmanTmuxAdapterConfig
---@field command string[]
---@field launch_type HenchmanTmuxLaunchType
---@field pane_direction HenchmanTmuxPaneDirection
---@field initial_send_delay_ms integer

---@class HenchmanTmuxPaneIdentity
---@field pane_id string
---@field socket_path string
---@field server_pid integer
---@field server_started_at integer
---@field pane_pid integer

---@alias HenchmanTmuxTargetResult
---| { kind: 'reused'|'launched', identity: HenchmanTmuxPaneIdentity }
---| { kind: 'inspect_failed'|'launch_failed', error: string }

local M = {}

local function command_string(command)
  local parts = vim.tbl_map(vim.fn.shellescape, command)
  return table.concat(parts, " ")
end

local function system_ok(cmd, input)
  local output = vim.fn.system(cmd, input)
  return vim.v.shell_error == 0, output
end

local function tmux_cmd(args)
  local cmd = { "tmux" }
  vim.list_extend(cmd, args)
  return cmd
end

local function launch_pane(adapter_config, launch_opts)
  local cwd = vim.fn.getcwd()
  local args
  if adapter_config.launch_type == "window" then
    args = {
      "new-window",
      "-P",
      "-F",
      "#{pane_id}",
      "-c",
      cwd,
    }
  else
    args = {
      "split-window",
      "-P",
      "-F",
      "#{pane_id}",
      adapter_config.pane_direction == "vertical" and "-v" or "-h",
      "-c",
      cwd,
    }
  end

  if not launch_opts.focus then
    table.insert(args, 2, "-d")
  end

  table.insert(args, command_string(adapter_config.command))

  local ok, output = system_ok(tmux_cmd(args))
  if not ok then
    return nil, output
  end

  local id = vim.trim(output)
  if not id:match "^%%%d+$" then
    return nil, "no pane ID in response"
  end
  return id
end

local pane_format = "#{pane_id}\t#{pane_dead}\t#{pid}\t#{start_time}\t#{pane_pid}\t#{socket_path}"
local label_separator = "\031"

local function list_panes(format)
  local ok, output = system_ok(tmux_cmd { "list-panes", "-a", "-F", format })
  if not ok then
    return nil, output
  end
  return output
end

---@return HenchmanTmuxPaneIdentity? pane Nil without an error means the pane is dead.
---@return string? error
local function pane_identity(id, data)
  if data:match "^1\t" then
    return
  end
  local server, started, process, socket = vim.trim(data):match "^0\t(%d+)\t(%d+)\t(%d+)\t(.+)$"
  if not socket then
    return nil, "incomplete identity for pane " .. id
  end
  return {
    pane_id = id,
    socket_path = socket,
    server_pid = tonumber(server),
    server_started_at = tonumber(started),
    pane_pid = tonumber(process),
  }
end

---@return HenchmanTmuxPaneIdentity? pane Nil without an error means the pane is absent or dead.
---@return string? error
local function probe_pane(id)
  local output, err = list_panes(pane_format)
  if not output then
    return nil, err
  end

  for line in output:gmatch "[^\n]+" do
    local pane, data = line:match "^([^\t]+)\t(.*)$"
    if pane == id then
      return pane_identity(pane, data)
    end
  end
end

local function choose_target(target_id, on_choice)
  local output, err = list_panes(
    pane_format
      .. label_separator
      .. "#{pane_current_command} · #{pane_current_path} · #{pane_title}"
  )
  if not output then
    notify("Could not inspect tmux panes: " .. err, vim.log.levels.ERROR)
    return
  end

  local candidates = {}
  for line in output:gmatch "[^\n]+" do
    local id, data, label = line:match("^(%%%d+)\t(.-)" .. label_separator .. "(.*)$")
    if id and id ~= vim.env.TMUX_PANE and (not target_id or id == target_id) then
      local identity = pane_identity(id, data)
      if identity then
        if target_id then
          return on_choice(identity)
        end
        table.insert(candidates, { identity = identity, label = label .. " · " .. id })
      end
    end
  end
  if target_id then
    notify("No attachable tmux pane with ID " .. target_id, vim.log.levels.WARN)
    return
  end
  if #candidates == 0 then
    notify("No other live tmux panes to attach to", vim.log.levels.WARN)
    return
  end

  vim.ui.select(candidates, {
    prompt = "Attach Henchman to tmux pane",
    format_item = function(candidate) return candidate.label end,
  }, function(candidate)
    if candidate then
      on_choice(candidate.identity)
    end
  end)
end

---@param adapter_config HenchmanTmuxAdapterConfig
---@param saved_pane HenchmanTmuxPaneIdentity?
---@param launch_opts HenchmanAdapterOpts
---@return HenchmanTmuxTargetResult
local function ensure_pane(adapter_config, saved_pane, launch_opts)
  if saved_pane then
    local current_pane, err = probe_pane(saved_pane.pane_id)
    if err then
      return { kind = "inspect_failed", error = "Could not inspect Henchman tmux target: " .. err }
    end
    if vim.deep_equal(current_pane, saved_pane) then
      return { kind = "reused", identity = saved_pane }
    end
  end

  local pane_id, launch_err = launch_pane(adapter_config, launch_opts)
  if not pane_id then
    return { kind = "launch_failed", error = "Could not launch Henchman in tmux: " .. launch_err }
  end
  local new_pane, err = probe_pane(pane_id)
  if not new_pane then
    return {
      kind = "launch_failed",
      error = "Could not verify new tmux target: " .. (err or pane_id),
    }
  end

  return { kind = "launched", identity = new_pane }
end

local function focus_pane(pane_id)
  local switched, switch_output = system_ok(tmux_cmd { "switch-client", "-t", pane_id })
  if not switched then
    return false, switch_output
  end

  return system_ok(tmux_cmd { "select-pane", "-t", pane_id })
end

local function send_payload(pane_id, message, send_opts)
  local buffer_name = "henchman_" .. pane_id:sub(2)
  local loaded, load_output = system_ok(tmux_cmd { "load-buffer", "-b", buffer_name, "-" }, message)
  if not loaded then
    notify("Could not load tmux paste buffer: " .. load_output, vim.log.levels.ERROR)
    return
  end

  local pasted, paste_output = system_ok(tmux_cmd {
    "paste-buffer",
    "-d", -- Delete the buffer after pasting
    "-p", -- Add paste markers when the target enables bracketed paste
    "-r", -- Preserve line feeds instead of replacing them with carriage returns
    "-b",
    buffer_name,
    "-t",
    pane_id,
  })
  if not pasted then
    notify("Could not send to tmux henchman pane: " .. paste_output, vim.log.levels.ERROR)
    return
  end

  -- Let tmux add bracketed-paste markers, then submit after the paste.
  -- Supplying markers in the buffer does not work on tmux 3.7+, where
  -- paste-buffer sanitizes control characters by default.
  local submitted, submit_output = system_ok(tmux_cmd {
    "send-keys",
    "-t",
    pane_id,
    "Enter",
  })
  if not submitted then
    notify("Could not submit to tmux henchman pane: " .. submit_output, vim.log.levels.ERROR)
    return
  end

  if send_opts.focus then
    local focused, focus_output = focus_pane(pane_id)
    if not focused then
      notify("Could not focus tmux henchman pane: " .. focus_output, vim.log.levels.ERROR)
    end
  end
end

---@param adapter_opts? HenchmanTmuxAdapterOpts
---@return HenchmanTmuxAdapterConfig
local function normalize_adapter_config(adapter_opts)
  adapter_opts = adapter_opts or {}
  if not adapter_opts.command then
    error "Missing tmux adapter command"
  end

  local adapter_config = {
    command = adapter_opts.command,
    launch_type = adapter_opts.launch_type or "window",
    pane_direction = adapter_opts.pane_direction or "horizontal",
    initial_send_delay_ms = adapter_opts.initial_send_delay_ms or 500,
  }

  if adapter_config.launch_type ~= "window" and adapter_config.launch_type ~= "pane" then
    error("Invalid tmux launch type: " .. tostring(adapter_opts.launch_type))
  end

  if adapter_opts.pane_direction and adapter_config.launch_type ~= "pane" then
    error "tmux pane_direction is only valid when launch_type is 'pane'"
  end

  if
    adapter_config.pane_direction ~= "horizontal"
    and adapter_config.pane_direction ~= "vertical"
  then
    error("Invalid tmux pane direction: " .. tostring(adapter_opts.pane_direction))
  end

  return adapter_config
end

---@param path string
---@return HenchmanTmuxPaneIdentity? pane
local function load_bookmark(path)
  local data = bookmark.load(path)
  if not data then
    return
  end

  local ok, record = pcall(vim.json.decode, data)
  if
    ok
    and type(record) == "table"
    and type(record.pane_id) == "string"
    and type(record.socket_path) == "string"
    and type(record.server_pid) == "number"
    and type(record.server_started_at) == "number"
    and type(record.pane_pid) == "number"
  then
    return record
  end
  notify("Ignoring invalid tmux bookmark: " .. path, vim.log.levels.WARN)
end

---@param adapter_opts HenchmanTmuxAdapterOpts
---@return HenchmanAdapter
function M.new(adapter_opts)
  local adapter_config = normalize_adapter_config(adapter_opts)
  local path = bookmark.path("tmux", adapter_config.command)
  local state = { path = path, record = load_bookmark(path) }

  local function remember(identity)
    state.record = identity
    bookmark.save(state.path, vim.json.encode(identity))
  end

  ---@param result HenchmanTmuxTargetResult
  ---@return HenchmanTmuxPaneIdentity?
  local function apply_target_result(result)
    if result.kind == "reused" then
      return result.identity
    end
    if result.kind == "launched" then
      remember(result.identity)
      return result.identity
    end
    if result.kind == "launch_failed" then
      state.record = nil
    end
    notify(result.error, vim.log.levels.ERROR)
  end

  return {
    open = function(open_opts)
      open_opts = open_opts or {}
      local identity = apply_target_result(ensure_pane(adapter_config, state.record, open_opts))
      if not identity then
        return
      end

      if open_opts.focus ~= false then
        local focused, output = focus_pane(identity.pane_id)
        if not focused then
          notify("Could not focus tmux henchman pane: " .. output, vim.log.levels.ERROR)
        end
      end
    end,
    send = function(message, send_opts)
      send_opts = send_opts or {}
      -- Keep the current tmux pane focused until the deferred paste completes.
      local launch_opts = vim.tbl_extend("force", send_opts, { focus = false })
      local result = ensure_pane(adapter_config, state.record, launch_opts)
      local identity = apply_target_result(result)
      if not identity then
        return
      end

      local function deliver()
        if state.record == identity then
          send_payload(identity.pane_id, message, send_opts)
        end
      end

      if result.kind == "launched" then
        vim.defer_fn(deliver, adapter_config.initial_send_delay_ms)
      else
        deliver()
      end
    end,
    has_target = function() return state.record ~= nil end,
    attach = function(target_id) choose_target(target_id, remember) end,
    detach = function()
      if bookmark.clear(state.path) then
        state.record = nil
      end
    end,
  }
end

return M
