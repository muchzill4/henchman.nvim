local notify = require "henchman.notify"

---@class HenchmanNeovimAdapterOpts
---@field command string[]
---@field initial_send_delay_ms? integer

---@class HenchmanNeovimAdapterConfig
---@field command string[]
---@field initial_send_delay_ms integer

local M = {}

local function terminal_payload(message)
  -- Bracketed paste keeps multi-line prompts together in the henchman terminal editor.
  return "\027[200~" .. message .. "\027[201~\r"
end

local function command_string(command)
  local parts = vim.tbl_map(vim.fn.shellescape, command)
  return table.concat(parts, " ")
end

local function terminal_job(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].buftype ~= "terminal" then
    return
  end

  local job = vim.bo[bufnr].channel
  if job > 0 and vim.fn.jobwait({ job }, 0)[1] == -1 then
    return job
  end
end

local function ensure_terminal(adapter_config, state)
  local target = state.target
  if target and terminal_job(target) then
    return target, false
  end

  vim.cmd "botright vertical split"
  vim.cmd.terminal(command_string(adapter_config.command))
  local bufnr = vim.api.nvim_get_current_buf()
  if not terminal_job(bufnr) then
    notify("Could not open Neovim henchman terminal", vim.log.levels.ERROR)
    return
  end
  state.target = bufnr
  return bufnr, true
end

local function focus_terminal(bufnr)
  for _, tabpage in ipairs(vim.api.nvim_list_tabpages()) do
    for _, winid in ipairs(vim.api.nvim_tabpage_list_wins(tabpage)) do
      if vim.api.nvim_win_get_buf(winid) == bufnr then
        vim.api.nvim_set_current_tabpage(tabpage)
        vim.api.nvim_set_current_win(winid)
        vim.cmd "startinsert"
        return
      end
    end
  end

  vim.cmd "botright vertical split"
  vim.api.nvim_win_set_buf(0, bufnr)
  vim.cmd "startinsert"
end

local function open(adapter_config, state, open_opts)
  open_opts = open_opts or {}
  local previous_win = vim.api.nvim_get_current_win()
  local bufnr, opened = ensure_terminal(adapter_config, state)
  if not bufnr then
    return
  end

  if open_opts.focus == false and opened and vim.api.nvim_win_is_valid(previous_win) then
    vim.api.nvim_set_current_win(previous_win)
    return
  end

  if open_opts.focus ~= false then
    focus_terminal(bufnr)
  end
end

local function send(adapter_config, state, message, send_opts)
  send_opts = send_opts or {}
  local previous_win = vim.api.nvim_get_current_win()
  local bufnr, opened = ensure_terminal(adapter_config, state)
  if not bufnr then
    return
  end

  if not send_opts.focus and opened and vim.api.nvim_win_is_valid(previous_win) then
    vim.api.nvim_set_current_win(previous_win)
  end

  local function send_payload()
    if state.target ~= bufnr then
      return
    end
    local job = terminal_job(bufnr)
    if job then
      vim.api.nvim_chan_send(job, terminal_payload(message))
      if send_opts.focus then
        focus_terminal(bufnr)
      end
    end
  end

  if opened then
    vim.defer_fn(send_payload, adapter_config.initial_send_delay_ms)
  else
    send_payload()
  end
end

---@param adapter_opts HenchmanNeovimAdapterOpts
---@return HenchmanAdapter
function M.new(adapter_opts)
  adapter_opts = adapter_opts or {}
  if not adapter_opts.command then
    error "Missing Neovim adapter command"
  end

  local adapter_config = {
    command = adapter_opts.command,
    initial_send_delay_ms = adapter_opts.initial_send_delay_ms or 100,
  }
  local state = {}
  return {
    open = function(open_opts) return open(adapter_config, state, open_opts) end,
    send = function(message, send_opts) return send(adapter_config, state, message, send_opts) end,
    has_target = function() return state.target ~= nil end,
  }
end

return M
