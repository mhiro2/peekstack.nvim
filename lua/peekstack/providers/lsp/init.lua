local cache = require("peekstack.providers.lsp.cache")
local config = require("peekstack.config")
local location = require("peekstack.core.location")
local notify = require("peekstack.util.notify")
local timer = require("peekstack.util.timer")

local M = {}

---@alias PeekstackLspResultMapper fun(result: any, provider: string, ctx: PeekstackProviderContext): PeekstackLocation[]

---@class PeekstackLspRequestSpec
---@field method string
---@field provider string
---@field positional boolean whether the result depends on the cursor position
---@field params_modifier? fun(params: table)
---@field result_mapper? PeekstackLspResultMapper

---@class PeekstackLspWaiter
---@field cb fun(locations: PeekstackLocation[])
---@field silent boolean

---@class PeekstackLspFlight
---@field waiters PeekstackLspWaiter[]
---@field generation integer

---Requests in progress by cache key. A request for the same key joins the
---one in flight instead of asking the servers again.
---@type table<string, PeekstackLspFlight>
local inflight = {}

---@param symbol table
---@param uri string
---@param provider string
---@param out PeekstackLocation[]
local function append_document_symbol(symbol, uri, provider, out)
  if type(symbol) ~= "table" then
    return
  end

  local range = symbol.selectionRange or symbol.range
  local start_pos = range and range.start
  local end_pos = range and range["end"]
  if start_pos and end_pos then
    local text
    if type(symbol.name) == "string" and symbol.name ~= "" then
      text = symbol.name
    elseif type(symbol.detail) == "string" and symbol.detail ~= "" then
      text = symbol.detail
    end

    table.insert(out, {
      uri = uri,
      range = range,
      text = text,
      kind = symbol.kind,
      provider = provider,
    })
  end

  if vim.islist(symbol.children) then
    for _, child in ipairs(symbol.children) do
      append_document_symbol(child, uri, provider, out)
    end
  end
end

---@param result any
---@param provider string
---@param _ctx PeekstackProviderContext
---@return PeekstackLocation[]
local function default_result_mapper(result, provider, _ctx)
  return location.list_from_lsp(result, provider)
end

---@param result any
---@param provider string
---@param ctx PeekstackProviderContext
---@return PeekstackLocation[]
local function document_symbol_result_mapper(result, provider, ctx)
  local items = {}
  if not result then
    return items
  end

  local results = vim.islist(result) and result or { result }

  local uri
  if ctx.bufnr and vim.api.nvim_buf_is_valid(ctx.bufnr) then
    uri = vim.uri_from_bufnr(ctx.bufnr)
  end

  for _, symbol in ipairs(results) do
    if type(symbol) == "table" and symbol.location then
      local loc = location.normalize(symbol.location, provider)
      if loc then
        if type(symbol.name) == "string" and symbol.name ~= "" then
          loc.text = symbol.name
        end
        if type(symbol.kind) == "number" then
          loc.kind = symbol.kind
        end
        table.insert(items, loc)
      end
    elseif uri then
      append_document_symbol(symbol, uri, provider, items)
    end
  end

  return items
end

---@param flight PeekstackLspFlight
---@param locations PeekstackLocation[]
---@param timed_out boolean
local function deliver(flight, locations, timed_out)
  if timed_out then
    for _, waiter in ipairs(flight.waiters) do
      if not waiter.silent then
        notify.warn("LSP request timed out; opening partial results")
        break
      end
    end
  end
  local count = #flight.waiters
  for idx, waiter in ipairs(flight.waiters) do
    waiter.cb(idx == count and locations or vim.deepcopy(locations))
  end
end

---Whether a client attached to `bufnr` is still initializing, as when the
---buffer has just been loaded and its servers started. `_uninitialized` is
---the filter Neovim uses for this itself; without it the check finds none.
---@param bufnr integer
---@return boolean
local function has_initializing_clients(bufnr)
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr, _uninitialized = true }) or {}) do
    if not client.initialized then
      return true
    end
  end
  return false
end

---Ask every attached client and collect their locations.
---The request finishes when all clients answered, `settle_ms` after the
---first non-empty answer, or after `timeout_ms`, whichever comes first.
---Only complete answers are cached.
---@param ctx PeekstackProviderContext
---@param spec PeekstackLspRequestSpec
---@param cb fun(locations: PeekstackLocation[])
---@param opts? { silent?: boolean, waited?: boolean }
local function request(ctx, spec, cb, opts)
  local silent = opts and opts.silent or false
  local bufnr = ctx.bufnr
  local clients = vim.lsp.get_clients({ bufnr = bufnr, method = spec.method })
  if not clients or vim.tbl_isempty(clients) then
    -- Servers that are still starting do not answer yet; wait for them (up
    -- to the timeout) rather than report that no client is attached.
    if not silent and not (opts and opts.waited) and has_initializing_clients(bufnr) then
      local deadline = vim.uv.now() + config.get().providers.lsp.timeout_ms
      local function poll()
        if has_initializing_clients(bufnr) and vim.uv.now() < deadline then
          vim.defer_fn(poll, 20)
          return
        end
        request(ctx, spec, cb, { waited = true })
      end
      vim.defer_fn(poll, 20)
      return
    end
    if not silent then
      notify.warn("No LSP clients attached")
    end
    cb({})
    return
  end

  local lsp_cfg = config.get().providers.lsp
  local key = cache.key(spec.provider, bufnr, spec.positional and ctx.position or nil, clients)
  local cached = cache.get(key)
  if cached then
    cb(cached)
    return
  end

  local waiter = { cb = cb, silent = silent }
  local joined = inflight[key]
  -- A request sent before the cache was cleared may answer for old text.
  if joined and joined.generation == cache.generation() then
    table.insert(joined.waiters, waiter)
    return
  end
  ---@type PeekstackLspFlight
  local flight = { waiters = { waiter }, generation = cache.generation() }
  inflight[key] = flight

  local all_locations = {}
  local remaining = #clients
  local mapper = spec.result_mapper or default_result_mapper
  local finished = false
  local settling = false
  local failed = false
  local deadline = vim.uv.now() + lsp_cfg.timeout_ms
  local deadline_handle = vim.uv.new_timer()

  ---@param reason "complete"|"settled"|"timeout"
  local function finish(reason)
    if finished then
      return
    end
    finished = true
    timer.close(deadline_handle)
    if inflight[key] == flight then
      inflight[key] = nil
    end
    if reason == "complete" and not failed and flight.generation == cache.generation() then
      cache.put(key, all_locations, lsp_cfg.cache_ttl_ms)
    end
    deliver(flight, all_locations, reason == "timeout")
  end

  ---@param delay_ms integer
  local function arm(delay_ms)
    if not deadline_handle then
      return
    end
    deadline_handle:stop()
    deadline_handle:start(delay_ms, 0, function()
      vim.schedule(function()
        finish(settling and "settled" or "timeout")
      end)
    end)
  end

  arm(lsp_cfg.timeout_ms)

  for _, client in ipairs(clients) do
    local params = {
      textDocument = vim.lsp.util.make_text_document_params(bufnr),
      position = location.position_to_lsp(bufnr, ctx.position, client.offset_encoding),
    }
    if spec.params_modifier then
      spec.params_modifier(params)
    end
    client:request(spec.method, params, function(err, result)
      if finished then
        return
      end
      if err then
        -- An error (e.g. ContentModified) may be transient: do not cache it.
        failed = true
      elseif result then
        local ok, locs = pcall(function()
          local mapped = mapper(result, spec.provider, ctx)
          if type(mapped) == "table" then
            location.ranges_to_byte(mapped, client.offset_encoding)
          end
          return mapped
        end)
        if ok and type(locs) == "table" then
          vim.list_extend(all_locations, locs)
        end
      end
      remaining = remaining - 1
      if remaining == 0 then
        finish("complete")
      elseif not settling and #all_locations > 0 and lsp_cfg.settle_ms > 0 then
        -- Slower clients get a short grace period instead of the full timeout.
        settling = true
        arm(math.max(math.min(lsp_cfg.settle_ms, deadline - vim.uv.now()), 0))
      end
    end, bufnr)
  end
end

---@param spec PeekstackLspRequestSpec
---@return fun(ctx: PeekstackProviderContext, cb: fun(locations: PeekstackLocation[]))
local function create_provider(spec)
  return function(ctx, cb)
    request(ctx, spec, cb)
  end
end

---@param method string
---@param provider string
---@param params_modifier? fun(params: table)
---@return PeekstackLspRequestSpec
local function positional(method, provider, params_modifier)
  return { method = method, provider = provider, positional = true, params_modifier = params_modifier }
end

---@type table<string, PeekstackLspRequestSpec>
local SPECS = {
  definition = positional("textDocument/definition", "lsp.definition"),
  implementation = positional("textDocument/implementation", "lsp.implementation"),
  type_definition = positional("textDocument/typeDefinition", "lsp.type_definition"),
  declaration = positional("textDocument/declaration", "lsp.declaration"),
  references = positional("textDocument/references", "lsp.references", function(params)
    params.context = { includeDeclaration = false }
  end),
  symbols_document = {
    method = "textDocument/documentSymbol",
    provider = "lsp.symbols_document",
    positional = false,
    params_modifier = function(params)
      params.position = nil
    end,
    result_mapper = document_symbol_result_mapper,
  },
}

---@type table<string, PeekstackLspRequestSpec>
local specs_by_provider = {}
for name, spec in pairs(SPECS) do
  M[name] = create_provider(spec)
  specs_by_provider[spec.provider] = spec
end

---Request the configured providers' results for the cursor position in the
---background, so a peek at that position opens from the cache. Silent: a
---buffer without clients is skipped without a warning.
function M.prefetch()
  local lsp_cfg = config.get().providers.lsp
  if lsp_cfg.cache_ttl_ms <= 0 then
    return
  end
  local ctx = require("peekstack.core.context").current()
  if not ctx.bufnr or not vim.api.nvim_buf_is_loaded(ctx.bufnr) then
    return
  end
  for _, provider in ipairs(lsp_cfg.prefetch) do
    local spec = specs_by_provider[provider]
    if spec then
      request(ctx, spec, function() end, { silent = true })
    end
  end
end

---Install or remove the CursorHold hook that prefetches results, following
---`providers.lsp.prefetch`.
function M.setup()
  local group = vim.api.nvim_create_augroup("PeekstackLspPrefetch", { clear = true })
  local lsp_cfg = config.get().providers.lsp
  if not lsp_cfg.enable or #lsp_cfg.prefetch == 0 then
    return
  end
  vim.api.nvim_create_autocmd("CursorHold", {
    group = group,
    callback = function()
      M.prefetch()
    end,
  })
end

---Drop cached results and forget requests in flight (for testing).
function M._reset()
  cache.clear()
  inflight = {}
end

return M
