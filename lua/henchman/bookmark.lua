local notify = require "henchman.notify"
local uv = vim.uv

local M = {}

---@param backend string
---@param command string[]
---@return string path
function M.path(backend, command)
  local cwd = vim.fn.getcwd()
  local key = vim.fn.sha256(vim.json.encode { backend, uv.fs_realpath(cwd) or cwd, command })
  return vim.fs.joinpath(vim.fn.stdpath "state", "henchman", key .. ".json")
end

---@param path string
---@return string? data The opaque contents, or nil if no bookmark could be read.
function M.load(path)
  local fd, err, code = uv.fs_open(path, "r", 0)
  if not fd then
    if code ~= "ENOENT" then
      notify("Could not read Henchman bookmark: " .. err, vim.log.levels.WARN)
    end
    return
  end

  local stat, stat_err = uv.fs_fstat(fd)
  local data, read_err
  if stat then
    if stat.size == 0 then
      data = ""
    else
      data, read_err = uv.fs_read(fd, stat.size, 0)
    end
  end
  uv.fs_close(fd)
  if not data then
    notify("Could not read Henchman bookmark: " .. (stat_err or read_err), vim.log.levels.WARN)
  end
  return data
end

---@param path string
---@param data string
---@return true? saved
---@return string? error
local function write(path, data)
  local ok, err = pcall(vim.fn.mkdir, vim.fs.dirname(path), "p", 448) -- 0700
  if not ok then
    return nil, err
  end

  local fd, tmp = uv.fs_mkstemp(path .. ".XXXXXX")
  if not fd then
    return nil, tmp
  end
  local written, write_err = uv.fs_write(fd, data, 0)
  local closed, close_err = uv.fs_close(fd)
  if written == #data and closed then
    local renamed, rename_err = uv.fs_rename(tmp, path)
    if renamed then
      return true
    end
    err = rename_err
  else
    err = write_err or close_err or "incomplete write"
  end
  uv.fs_unlink(tmp)
  return nil, err
end

---@param path string
---@param data string
function M.save(path, data)
  local saved, err = write(path, data)
  if not saved then
    notify("Could not save Henchman bookmark: " .. err, vim.log.levels.WARN)
  end
end

---@param path string
---@return boolean cleared
function M.clear(path)
  local removed, err, code = uv.fs_unlink(path)
  if not removed and code ~= "ENOENT" then
    notify("Could not remove Henchman bookmark: " .. err, vim.log.levels.ERROR)
    return false
  end
  return true
end

return M
