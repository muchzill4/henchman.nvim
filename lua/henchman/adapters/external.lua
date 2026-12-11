local notify = require "henchman.notify"

local M = {}

-- The adapter's send_payload hook returns true only after the entire prompt is sent.
---@return HenchmanAdapter
function M.new(spec)
  local bookmark = spec.bookmark
  local current = bookmark.load()
  local live = false
  local pending_check

  local function set_live(value)
    pending_check = nil -- Interactive results supersede background checks.
    live = value
  end

  local function refresh()
    if not current or pending_check then
      return
    end

    local cmd, matches = spec.prepare_liveness_check(current)
    local check = {}
    pending_check = check
    local on_exit = vim.schedule_wrap(function(result)
      if pending_check ~= check then
        return
      end
      if result.code ~= 0 then
        set_live(false)
        return
      end
      local ok, matched = pcall(matches, result.stdout)
      set_live(ok and matched)
    end)
    if not pcall(vim.system, cmd, { text = true, timeout = 2000 }, on_exit) then
      set_live(false)
    end
  end

  vim.api.nvim_create_autocmd("FocusGained", { callback = refresh })
  vim.schedule(refresh)

  local function remember(identity)
    current = identity
    set_live(true)
    bookmark.save(identity)
  end

  local function apply_target_result(result)
    if result.kind == "reused" then
      set_live(true)
      return result.identity
    elseif result.kind == "launched" then
      remember(result.identity)
      return result.identity
    end

    if result.kind == "launch_failed" then
      current = nil
    end
    set_live(false)
    notify(result.error, vim.log.levels.ERROR)
  end

  return {
    open = function(opts)
      opts = opts or {}
      local identity = apply_target_result(spec.ensure_target(current, opts))
      if identity and opts.focus ~= false then
        spec.focus_target(identity)
      end
    end,
    send = function(message, opts)
      opts = opts or {}
      -- Keep focus in Neovim until delivery succeeds, even if launch is needed.
      local launch_opts = vim.tbl_extend("force", opts, { focus = false })
      local result = spec.ensure_target(current, launch_opts)
      local identity = apply_target_result(result)
      if not identity then
        return
      end

      local function deliver()
        if current ~= identity then
          return
        end
        if spec.send_payload(identity, message) and opts.focus then
          spec.focus_target(identity)
        end
      end

      if result.kind == "launched" then
        vim.defer_fn(deliver, spec.initial_send_delay_ms)
      else
        deliver()
      end
    end,
    has_target = function() return live end,
    attach = function(id) spec.choose_target(id, remember) end,
    detach = function()
      if bookmark.clear() then
        current = nil
        set_live(false)
      end
    end,
  }
end

return M
