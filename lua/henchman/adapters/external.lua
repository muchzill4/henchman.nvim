local notify = require "henchman.notify"

local M = {}

-- The adapter's send_payload hook returns true only after the entire prompt is sent.
---@return HenchmanAdapter
function M.new(spec)
  local bookmark = spec.bookmark
  local current = bookmark.load()

  local function remember(identity)
    current = identity
    bookmark.save(identity)
  end

  local function apply_target_result(result)
    if result.kind == "reused" then
      return result.identity
    elseif result.kind == "launched" then
      remember(result.identity)
      return result.identity
    end

    if result.kind == "launch_failed" then
      current = nil
    end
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
    has_target = function() return current ~= nil end,
    attach = function(id) spec.choose_target(id, remember) end,
    detach = function()
      if bookmark.clear() then
        current = nil
      end
    end,
  }
end

return M
