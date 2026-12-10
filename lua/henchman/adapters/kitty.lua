local bookmark = require "henchman.bookmark"
local notify = require "henchman.notify"

---@alias HenchmanKittyLaunchType 'window'|'tab'|'os-window'

---@class HenchmanKittyAdapterOpts
---@field command string[]
---@field launch_type? HenchmanKittyLaunchType
---@field initial_send_delay_ms? integer

---@class HenchmanKittyAdapterConfig
---@field command string[]
---@field launch_type HenchmanKittyLaunchType
---@field initial_send_delay_ms integer

---@class HenchmanKittyWindowIdentity
---@field window_id string
---@field kitty_public_key string
---@field child_pid integer

local M = {}

local function terminal_payload(message)
  -- Bracketed paste keeps multi-line prompts together in the henchman terminal editor.
  return "\027[200~" .. message .. "\027[201~\r"
end

local function system_ok(cmd, input)
  local output = vim.fn.system(cmd, input)
  return vim.v.shell_error == 0, output
end

local function kitty_cmd(args)
  local cmd = { "kitty", "@" }
  vim.list_extend(cmd, args)
  return cmd
end

local function list_windows()
  -- A filtered ls fails when nothing matches. An unfiltered list distinguishes that from a failed request.
  local ok, output = system_ok(kitty_cmd { "ls", "--all-env-vars" })
  if not ok then
    return nil, output
  end

  local decoded, os_windows = pcall(vim.json.decode, output)
  if not decoded or not vim.islist(os_windows) then
    return nil, "invalid window listing"
  end
  local windows = {}
  for _, os_window in ipairs(os_windows) do
    for _, tab in ipairs(os_window.tabs or {}) do
      vim.list_extend(windows, tab.windows or {})
    end
  end
  return windows
end

---@return HenchmanKittyWindowIdentity? window
local function window_identity(window)
  -- Kitty generates this public key once per server instance and adds it to its children.
  local key = (window.env or {}).KITTY_PUBLIC_KEY
  if type(key) == "string" and key ~= "" and type(window.pid) == "number" and window.pid > 0 then
    return { window_id = tostring(window.id), kitty_public_key = key, child_pid = window.pid }
  end
end

---@return HenchmanKittyWindowIdentity? window Nil without an error means the window is absent.
---@return string? error
local function probe_window(id)
  local windows, err = list_windows()
  if not windows then
    return nil, err
  end
  for _, window in ipairs(windows) do
    if tostring(window.id) == id then
      local identity = window_identity(window)
      if not identity then
        return nil, "incomplete identity for window " .. id
      end
      return identity
    end
  end
end

local function attach(state, target_id)
  local windows, err = list_windows()
  if not windows then
    notify("Could not inspect Kitty windows: " .. err, vim.log.levels.ERROR)
    return
  end

  local function remember(identity)
    state.record = identity
    bookmark.save(state.path, vim.json.encode(identity))
  end

  local candidates = {}
  for _, window in ipairs(windows) do
    local identity = window_identity(window)
    if
      identity
      and window.is_self ~= true
      and identity.window_id ~= vim.env.KITTY_WINDOW_ID
      and (not target_id or identity.window_id == target_id)
    then
      if target_id then
        return remember(identity)
      end
      local foreground = (window.foreground_processes or {})[1] or {}
      local cmdline = foreground.cmdline
      if type(cmdline) ~= "table" or #cmdline == 0 then
        cmdline = window.cmdline
      end
      local cwd = type(foreground.cwd) == "string" and foreground.cwd or window.cwd
      local label = table.concat({
        type(cmdline) == "table" and table.concat(cmdline, " ") or "",
        type(cwd) == "string" and vim.fn.fnamemodify(cwd, ":~") or "",
        type(window.title) == "string" and window.title or "",
        identity.window_id,
      }, " · ")
      table.insert(candidates, { identity = identity, label = label })
    end
  end
  if target_id then
    notify("No attachable Kitty window with ID " .. target_id, vim.log.levels.WARN)
    return
  end
  if #candidates == 0 then
    notify("No other Kitty windows to attach to", vim.log.levels.WARN)
    return
  end

  vim.ui.select(candidates, {
    prompt = "Attach Henchman to Kitty window",
    format_item = function(candidate) return candidate.label end,
  }, function(candidate)
    if candidate then
      remember(candidate.identity)
    end
  end)
end

local function launch_window(adapter_config, launch_opts)
  local launch_args = {
    "launch",
    "--type=" .. adapter_config.launch_type,
  }
  if not launch_opts.focus then
    table.insert(launch_args, "--keep-focus")
  end
  vim.list_extend(launch_args, { "--cwd", vim.fn.getcwd() })
  vim.list_extend(launch_args, adapter_config.command)

  local ok, output = system_ok(kitty_cmd(launch_args))
  if not ok then
    return nil, output
  end

  local id = vim.trim(output)
  if not id:match "^%d+$" then
    return nil, "no window ID in response"
  end
  return id
end

local function ensure_window(adapter_config, state, launch_opts)
  local saved_window = state.record
  if saved_window then
    local current_window, err = probe_window(saved_window.window_id)
    if err then
      notify("Could not inspect Henchman Kitty target: " .. err, vim.log.levels.ERROR)
      return
    end
    if vim.deep_equal(current_window, saved_window) then
      return saved_window.window_id, false
    end
    state.record = nil
  end

  local window_id, launch_err = launch_window(adapter_config, launch_opts)
  if not window_id then
    notify("Could not launch Henchman in Kitty: " .. launch_err, vim.log.levels.ERROR)
    return
  end
  local new_window, err = probe_window(window_id)
  if not new_window then
    notify("Could not verify new Kitty target: " .. (err or window_id), vim.log.levels.ERROR)
    return
  end

  state.record = new_window
  bookmark.save(state.path, vim.json.encode(new_window))
  return window_id, true
end

local function focus_window(id)
  return system_ok(kitty_cmd { "focus-window", "--match", "id:" .. id })
end

local function open(adapter_config, state, open_opts)
  open_opts = open_opts or {}
  local id = ensure_window(adapter_config, state, open_opts)
  if not id then
    return
  end

  if open_opts.focus ~= false then
    local focused, focus_output = focus_window(id)
    if not focused then
      notify("Could not focus kitty henchman window: " .. focus_output, vim.log.levels.ERROR)
    end
  end
end

local function send(adapter_config, state, message, send_opts)
  send_opts = send_opts or {}
  -- When sending to a newly launched kitty window, keep Neovim focused until
  -- after send-text runs. Otherwise kitty can steal focus before the deferred
  -- paste, which is especially noticeable from visual-mode mappings.
  local launch_opts = vim.tbl_extend("force", send_opts, { focus = false })
  local id, opened = ensure_window(adapter_config, state, launch_opts)
  if not id then
    return
  end

  local record = state.record
  local function send_payload()
    if state.record ~= record then
      return
    end
    local sent, output = system_ok(
      kitty_cmd { "send-text", "--match", "id:" .. id, "--stdin" },
      terminal_payload(message)
    )
    if not sent then
      notify("Could not send to kitty henchman window: " .. output, vim.log.levels.ERROR)
      return
    end

    if send_opts.focus then
      local focused, focus_output = focus_window(id)
      if not focused then
        notify("Could not focus kitty henchman window: " .. focus_output, vim.log.levels.ERROR)
      end
    end
  end

  if opened then
    vim.defer_fn(send_payload, adapter_config.initial_send_delay_ms)
  else
    send_payload()
  end
end

---@param adapter_opts? HenchmanKittyAdapterOpts
---@return HenchmanKittyAdapterConfig
local function normalize_adapter_config(adapter_opts)
  adapter_opts = adapter_opts or {}
  if not adapter_opts.command then
    error "Missing kitty adapter command"
  end

  local adapter_config = {
    command = adapter_opts.command,
    launch_type = adapter_opts.launch_type or "window",
    initial_send_delay_ms = adapter_opts.initial_send_delay_ms or 500,
  }
  if
    adapter_config.launch_type ~= "window"
    and adapter_config.launch_type ~= "tab"
    and adapter_config.launch_type ~= "os-window"
  then
    error("Invalid kitty launch type: " .. tostring(adapter_opts.launch_type))
  end

  return adapter_config
end

---@param path string
---@return HenchmanKittyWindowIdentity? window
local function load_bookmark(path)
  local data = bookmark.load(path)
  if not data then
    return
  end

  local ok, record = pcall(vim.json.decode, data)
  if
    ok
    and type(record) == "table"
    and type(record.window_id) == "string"
    and type(record.kitty_public_key) == "string"
    and type(record.child_pid) == "number"
  then
    return record
  end
  notify("Ignoring invalid Kitty bookmark: " .. path, vim.log.levels.WARN)
end

---@param adapter_opts HenchmanKittyAdapterOpts
---@return HenchmanAdapter
function M.new(adapter_opts)
  local adapter_config = normalize_adapter_config(adapter_opts)
  local path = bookmark.path("Kitty", adapter_config.command)
  local state = { path = path, record = load_bookmark(path) }

  return {
    open = function(open_opts) return open(adapter_config, state, open_opts) end,
    send = function(message, send_opts) return send(adapter_config, state, message, send_opts) end,
    has_target = function() return state.record ~= nil end,
    attach = function(target_id) attach(state, target_id) end,
    detach = function()
      if bookmark.clear(state.path) then
        state.record = nil
      end
    end,
  }
end

return M
