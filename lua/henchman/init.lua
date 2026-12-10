local context = require "henchman.context"
local notify = require "henchman.notify"
local prompt_buffer = require "henchman.prompt_buffer"

---@class HenchmanSendOpts
---@field focus? boolean
---@field compose? boolean

---@class HenchmanAdapterOpts
---@field focus? boolean

---@class HenchmanAdapter
---@field send fun(message: string, opts?: HenchmanAdapterOpts): any
---@field open fun(opts?: HenchmanAdapterOpts): any
---@field attach? fun(target_id?: string)
---@field detach? fun()
---@field has_target fun(): boolean

---@class HenchmanConfig
---@field adapter HenchmanAdapter
---@field prompt_buffer? HenchmanPromptBufferOpts

---@class HenchmanInstance
---@field open fun(opts?: HenchmanAdapterOpts): any
---@field attach fun(target_id?: string)
---@field detach fun()
---@field has_target fun(): boolean
---@field send fun(instruction_or_opts?: string|HenchmanSendOpts, send_opts?: HenchmanSendOpts): any
---@field send_selection fun(instruction_or_opts?: string|HenchmanSendOpts, send_opts?: HenchmanSendOpts): any

---@class HenchmanAdapterConstructors
---@field neovim fun(adapter_opts: HenchmanNeovimAdapterOpts): HenchmanAdapter
---@field kitty fun(adapter_opts: HenchmanKittyAdapterOpts): HenchmanAdapter
---@field tmux fun(adapter_opts: HenchmanTmuxAdapterOpts): HenchmanAdapter
---@field rex fun(adapter_opts: HenchmanRexAdapterOpts): HenchmanAdapter

local M = {}

---@type HenchmanAdapterConstructors
M.adapter = {
  neovim = require("henchman.adapters.neovim").new,
  kitty = require("henchman.adapters.kitty").new,
  tmux = require("henchman.adapters.tmux").new,
  rex = require("henchman.adapters.rex").new,
}

---@param context_text string
---@param instruction? string
---@return string
local function with_instruction(context_text, instruction)
  context_text = context_text:gsub("\n*$", "")

  if not instruction or instruction == "" then
    return context_text .. "\n\n"
  end

  return context_text .. "\n\n" .. instruction
end

---@param instruction_or_opts? string|HenchmanSendOpts
---@param send_opts? HenchmanSendOpts
---@return string? instruction
---@return HenchmanSendOpts? send_opts
local function normalize_send_args(instruction_or_opts, send_opts)
  if type(instruction_or_opts) == "table" then
    return nil, instruction_or_opts
  end

  return instruction_or_opts, send_opts
end

---@param send_opts? HenchmanSendOpts
---@return HenchmanAdapterOpts
local function normalize_send_opts(send_opts)
  local result = vim.tbl_deep_extend("force", {}, send_opts or {})
  result.compose = nil
  return result
end

---@param henchman_config HenchmanConfig
---@return HenchmanInstance
function M.new(henchman_config)
  henchman_config = henchman_config or {}

  local adapter = henchman_config.adapter
  if not adapter then
    error "Missing henchman adapter"
  end

  local function send_payload(payload, send_opts)
    if send_opts and send_opts.compose then
      return prompt_buffer.open {
        message = payload,
        prompt_buffer = henchman_config.prompt_buffer,
        on_submit = function(edited_payload)
          adapter.send(edited_payload, normalize_send_opts(send_opts))
        end,
      }
    end

    return adapter.send(payload, normalize_send_opts(send_opts))
  end

  return {
    open = function(open_opts) return adapter.open(open_opts) end,
    attach = function(target_id)
      if not adapter.attach then
        return notify("This adapter does not support attach", vim.log.levels.ERROR)
      end
      -- Preserve the documented zero-argument user command callback.
      if type(target_id) == "table" and target_id.nargs == "0" and target_id.args == "" then
        target_id = nil
      end
      if target_id == nil then
        return adapter.attach()
      end
      if type(target_id) ~= "string" or target_id == "" then
        return notify("Henchman target ID must be a non-empty string", vim.log.levels.ERROR)
      end
      return adapter.attach(target_id)
    end,
    detach = function()
      if not adapter.detach then
        return notify("This adapter does not support detach", vim.log.levels.ERROR)
      end
      return adapter.detach()
    end,
    has_target = function() return adapter.has_target() end,
    send = function(instruction_or_opts, send_opts)
      local instruction, opts = normalize_send_args(instruction_or_opts, send_opts)
      return send_payload(with_instruction(context.current_file(), instruction), opts)
    end,
    send_selection = function(instruction_or_opts, send_opts)
      local instruction, opts = normalize_send_args(instruction_or_opts, send_opts)
      local context_text = context.selection()
      if context_text == "" then
        notify("No visual selection", vim.log.levels.WARN)
        return
      end

      return send_payload(with_instruction(context_text, instruction), opts)
    end,
  }
end

return M
