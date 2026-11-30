---Short-lived cache of LSP provider results.
---Entries are keyed by provider, requesting buffer and its changedtick,
---cursor position and the clients asked. Any text change, write, reload,
---rename or LSP attach/detach anywhere drops every entry, since a result may point into
---any file; the time limit bounds staleness from changes Neovim cannot see.
local M = {}

local MAX_ENTRIES = 64

---@class PeekstackLspCacheEntry
---@field locations PeekstackLocation[]
---@field expires_at integer

---@type table<string, PeekstackLspCacheEntry>
local entries = {}
---@type string[]
local order = {}
local generation = 0

---Drop every entry and bump the generation, so results of requests sent
---before the change are not stored when they arrive.
function M.clear()
  entries = {}
  order = {}
  generation = generation + 1
end

---@return integer
function M.generation()
  return generation
end

---@param provider string
---@param bufnr integer
---@param position? { line: integer, character: integer } nil for position-independent requests
---@param clients vim.lsp.Client[]
---@return string
function M.key(provider, bufnr, position, clients)
  local ids = {}
  for _, client in ipairs(clients) do
    ids[#ids + 1] = tostring(client.id)
  end
  table.sort(ids)
  return table.concat({
    provider,
    bufnr,
    vim.api.nvim_buf_get_changedtick(bufnr),
    position and position.line or "",
    position and position.character or "",
    table.concat(ids, ","),
  }, ":")
end

---@param key string
---@return PeekstackLocation[]? locations a copy the caller may modify
function M.get(key)
  local entry = entries[key]
  if not entry then
    return nil
  end
  if vim.uv.now() >= entry.expires_at then
    return nil
  end
  return vim.deepcopy(entry.locations)
end

---@param key string
---@param locations PeekstackLocation[]
---@param ttl_ms integer entries are not stored when 0
function M.put(key, locations, ttl_ms)
  if ttl_ms <= 0 then
    return
  end
  if not entries[key] then
    order[#order + 1] = key
  end
  entries[key] = { locations = vim.deepcopy(locations), expires_at = vim.uv.now() + ttl_ms }
  while #order > MAX_ENTRIES do
    entries[table.remove(order, 1)] = nil
  end
end

vim.api.nvim_create_autocmd({
  "TextChanged",
  "TextChangedI",
  "BufWritePost",
  "BufReadPost",
  "BufFilePost",
  "FileChangedShellPost",
  "FocusGained",
  "LspAttach",
  "LspDetach",
}, {
  group = vim.api.nvim_create_augroup("PeekstackLspCache", { clear = true }),
  callback = M.clear,
})

return M
