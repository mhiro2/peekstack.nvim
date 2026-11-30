local fs = require("peekstack.util.fs")
local str = require("peekstack.util.str")

local M = {}

local REALPATH_CACHE_MAX = 512

---@type table<string, string>
local realpath_cache = {}
---@type table<string, { prev: string?, next: string? }>
local realpath_cache_nodes = {}
---@type string?
local realpath_cache_head = nil
---@type string?
local realpath_cache_tail = nil
local realpath_cache_size = 0

---@param key string
local function cache_detach(key)
  local node = realpath_cache_nodes[key]
  if not node then
    return
  end

  local prev = node.prev
  local next = node.next

  if prev then
    realpath_cache_nodes[prev].next = next
  else
    realpath_cache_head = next
  end

  if next then
    realpath_cache_nodes[next].prev = prev
  else
    realpath_cache_tail = prev
  end

  node.prev = nil
  node.next = nil
end

---@param key string
local function cache_append_tail(key)
  if not realpath_cache_nodes[key] then
    realpath_cache_nodes[key] = {}
  end

  local node = realpath_cache_nodes[key]
  node.prev = realpath_cache_tail
  node.next = nil

  if realpath_cache_tail then
    realpath_cache_nodes[realpath_cache_tail].next = key
  else
    realpath_cache_head = key
  end
  realpath_cache_tail = key
end

---@param key string
---@param is_new boolean
local function cache_touch(key, is_new)
  if not is_new and realpath_cache_tail == key then
    return
  end

  if not is_new then
    cache_detach(key)
  else
    realpath_cache_size = realpath_cache_size + 1
  end
  cache_append_tail(key)
end

local function cache_evict_if_needed()
  while realpath_cache_size > REALPATH_CACHE_MAX do
    local evict_key = realpath_cache_head
    if not evict_key then
      break
    end
    cache_detach(evict_key)
    realpath_cache_nodes[evict_key] = nil
    realpath_cache[evict_key] = nil
    realpath_cache_size = realpath_cache_size - 1
  end
end

local function cache_clear()
  realpath_cache = {}
  realpath_cache_nodes = {}
  realpath_cache_head = nil
  realpath_cache_tail = nil
  realpath_cache_size = 0
end

---@param fname string
---@param cache? table<string, string>
---@return string
local function resolve_realpath(fname, cache)
  if cache then
    if cache[fname] then
      return cache[fname]
    end
    local resolved = vim.uv.fs_realpath(fname) or fname
    cache[fname] = resolved
    return resolved
  end

  if realpath_cache[fname] then
    cache_touch(fname, false)
    return realpath_cache[fname]
  end

  local resolved = vim.uv.fs_realpath(fname) or fname
  realpath_cache[fname] = resolved
  cache_touch(fname, true)
  cache_evict_if_needed()
  return resolved
end

---Normalize a single position, falling back to {0, 0} for corrupt fields.
---@param pos any
---@return { line: integer, character: integer }
local function normalize_position(pos)
  if type(pos) ~= "table" then
    return { line = 0, character = 0 }
  end
  return {
    line = type(pos.line) == "number" and pos.line or 0,
    character = type(pos.character) == "number" and pos.character or 0,
  }
end

---Normalize a range into a well-formed PeekstackRange.
---This is the validation chokepoint for untrusted data (e.g. ranges read from
---disk): a corrupt shape (non-table range/start/end, non-numeric line/character)
---is coerced to a safe default instead of crashing downstream consumers.
---@param range? PeekstackRange
---@return PeekstackRange
local function normalize_range(range)
  if type(range) ~= "table" then
    return { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } }
  end
  local start = normalize_position(range.start)
  -- Default a missing/non-table end to start so it stays a coherent zero-width range.
  local finish = type(range["end"]) == "table" and normalize_position(range["end"])
    or { line = start.line, character = start.character }
  return { start = start, ["end"] = finish }
end

---@param loc table
---@param provider? string
---@return PeekstackLocation?
local function from_lsp_location(loc, provider)
  if not loc then
    return nil
  end
  local uri = loc.uri or loc.targetUri
  -- A LocationLink's targetRange spans the whole symbol (e.g. a function body);
  -- targetSelectionRange is the name to land on and to compare against the cursor.
  local range = loc.range or loc.targetSelectionRange or loc.targetRange
  if not uri or not range then
    return nil
  end
  return {
    uri = uri,
    range = normalize_range(range),
    text = loc.text,
    kind = loc.kind,
    provider = provider,
    encoding = loc.encoding,
  }
end

---@param loc table
---@param provider? string
---@return PeekstackLocation?
function M.normalize(loc, provider)
  if not loc then
    return nil
  end
  if loc.uri or loc.targetUri then
    return from_lsp_location(loc, provider)
  end
  if loc.filename or loc.bufnr then
    local uri = loc.uri or fs.fname_to_uri(loc.filename or vim.api.nvim_buf_get_name(loc.bufnr))
    local line = (loc.lnum or 1) - 1
    local col = (loc.col or 1) - 1
    return {
      uri = uri,
      range = {
        start = { line = line, character = col },
        ["end"] = { line = line, character = col },
      },
      text = loc.text,
      kind = loc.kind,
      provider = provider,
    }
  end
  return nil
end

---@param result table|table[]?
---@param provider? string
---@return PeekstackLocation[]
function M.list_from_lsp(result, provider)
  if not result then
    return {}
  end
  local items = {}
  if vim.islist(result) then
    for _, loc in ipairs(result) do
      local norm = from_lsp_location(loc, provider)
      if norm then
        table.insert(items, norm)
      end
    end
  else
    local norm = from_lsp_location(result, provider)
    if norm then
      table.insert(items, norm)
    end
  end
  return items
end

---Look up loaded buffers by URI, matching equivalent paths (symlinks,
---differently escaped URIs) so unsaved buffer text wins over the file on disk.
---The buffer list is indexed once per lookup function, and real paths are
---only resolved when a URI has no exact match, so a batch of results costs
---one pass over the buffers instead of one per URI.
---@return fun(uri: string): integer?
local function loaded_buf_lookup()
  ---@type table<string, integer|false>
  local by_uri = {}
  ---@type table<string, integer>?
  local by_realpath = nil
  ---@type table<string, string>
  local realpaths = {}
  local loaded = {}
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) then
      loaded[#loaded + 1] = bufnr
      local uri = vim.uri_from_bufnr(bufnr)
      if by_uri[uri] == nil then
        by_uri[uri] = bufnr
      end
    end
  end

  return function(uri)
    local found = by_uri[uri]
    if found ~= nil then
      return found or nil
    end
    if not by_realpath then
      by_realpath = {}
      for _, bufnr in ipairs(loaded) do
        local name = vim.api.nvim_buf_get_name(bufnr)
        if name ~= "" then
          local real = resolve_realpath(name, realpaths)
          if by_realpath[real] == nil then
            by_realpath[real] = bufnr
          end
        end
      end
    end
    local fname = fs.uri_to_fname(uri)
    found = fname and by_realpath[resolve_realpath(fname, realpaths)] or false
    by_uri[uri] = found
    return found or nil
  end
end

---@param bufnr integer
---@return fun(row: integer): string?
local function buffer_line_reader(bufnr)
  return function(row)
    return vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1]
  end
end

---Read the 0-based lines up to `last_row` of a file on disk, as Neovim would
---show them: without the CR of CRLF line endings and without a UTF-8 BOM.
---@param uri string
---@param last_row integer
---@return fun(row: integer): string?
local function file_line_reader(uri, last_row)
  local lines = {}
  local fname = fs.uri_to_fname(uri)
  local file = fname and io.open(fname, "rb")
  if file then
    for line in file:lines() do
      line = line:gsub("\r$", "")
      if #lines == 0 then
        line = line:gsub("^\239\187\191", "")
      end
      lines[#lines + 1] = line
      if #lines > last_row then
        break
      end
    end
    file:close()
  end
  return function(row)
    return lines[row + 1]
  end
end

---Byte and LSP columns only differ on lines containing non-ASCII bytes.
---@param line string?
---@return boolean
local function is_multibyte(line)
  return line ~= nil and line:find("[\128-\255]") ~= nil
end

---@param read_line fun(row: integer): string?
---@param pos { line: integer, character: integer }
---@param encoding string
---@return { line: integer, character: integer }
local function position_to_byte(read_line, pos, encoding)
  local line = read_line(pos.line)
  if not is_multibyte(line) then
    return { line = pos.line, character = pos.character }
  end
  return { line = pos.line, character = vim.str_byteindex(line, encoding, pos.character, false) }
end

---Convert a byte-column position in a loaded buffer into the column unit of
---an LSP client's offset encoding.
---@param bufnr integer
---@param pos { line: integer, character: integer } 0-based line, byte column
---@param encoding? string client offset encoding (defaults to "utf-16")
---@return { line: integer, character: integer }
function M.position_to_lsp(bufnr, pos, encoding)
  encoding = encoding or "utf-16"
  if encoding == "utf-8" then
    return { line = pos.line, character = pos.character }
  end
  local line = vim.api.nvim_buf_get_lines(bufnr, pos.line, pos.line + 1, false)[1]
  if not is_multibyte(line) then
    return { line = pos.line, character = pos.character }
  end
  return { line = pos.line, character = vim.str_utfindex(line, encoding, pos.character, false) }
end

---@param loc PeekstackLocation
---@param read_line fun(row: integer): string?
---@param encoding string
local function convert_range(loc, read_line, encoding)
  local range = normalize_range(loc.range)
  loc.range = {
    start = position_to_byte(read_line, range.start, encoding),
    ["end"] = position_to_byte(read_line, range["end"], encoding),
  }
end

---Convert location ranges reported in an LSP client's offset encoding into
---byte columns, the unit used for every internal location.
---Locations in loaded buffers are converted right away. Converting the
---others means reading their files, which for a large result set costs far
---more than the request itself, so they keep their LSP columns and record
---the encoding in `loc.encoding` until `resolve()` converts the one that is
---opened. Until then their columns only differ on lines with non-ASCII text.
---@param locations PeekstackLocation[]
---@param encoding? string client offset encoding (defaults to "utf-16")
function M.ranges_to_byte(locations, encoding)
  encoding = encoding or "utf-16"
  if encoding == "utf-8" then
    return
  end
  local lookup = loaded_buf_lookup()
  ---@type table<integer, fun(row: integer): string?>
  local readers = {}
  for _, loc in ipairs(locations) do
    local bufnr = lookup(loc.uri)
    if bufnr then
      local reader = readers[bufnr]
      if not reader then
        reader = buffer_line_reader(bufnr)
        readers[bufnr] = reader
      end
      convert_range(loc, reader, encoding)
      loc.encoding = nil
    else
      loc.range = normalize_range(loc.range)
      loc.encoding = encoding
    end
  end
end

---Convert locations left in LSP columns by `ranges_to_byte()` into byte
---columns, reading each unloaded file once and only as far as needed.
---Locations already in bytes are left unchanged.
---@param locations PeekstackLocation[]
---@return PeekstackLocation[]
function M.resolve_all(locations)
  ---@type table<string, { locs: PeekstackLocation[], last_row: integer }>
  local pending = {}
  ---@type string[]
  local uris = {}
  for _, loc in ipairs(locations) do
    if loc.encoding then
      local entry = pending[loc.uri]
      if not entry then
        entry = { locs = {}, last_row = 0 }
        pending[loc.uri] = entry
        uris[#uris + 1] = loc.uri
      end
      local range = normalize_range(loc.range)
      loc.range = range
      entry.locs[#entry.locs + 1] = loc
      entry.last_row = math.max(entry.last_row, range.start.line, range["end"].line)
    end
  end
  if #uris == 0 then
    return locations
  end

  local lookup = loaded_buf_lookup()
  for _, uri in ipairs(uris) do
    local entry = pending[uri]
    local bufnr = lookup(uri)
    local reader = bufnr and buffer_line_reader(bufnr) or file_line_reader(uri, entry.last_row)
    for _, loc in ipairs(entry.locs) do
      convert_range(loc, reader, loc.encoding)
      loc.encoding = nil
    end
  end
  return locations
end

---Convert a single location; see `resolve_all()`.
---@param loc PeekstackLocation
---@return PeekstackLocation
function M.resolve(loc)
  M.resolve_all({ loc })
  return loc
end

---@param diags table[]?
---@param provider? string
---@return PeekstackLocation[]
function M.from_diagnostics(diags, provider)
  local items = {}
  for _, diag in ipairs(diags or {}) do
    local uri = fs.fname_to_uri(vim.api.nvim_buf_get_name(diag.bufnr or 0))
    table.insert(items, {
      uri = uri,
      range = {
        start = { line = diag.lnum, character = diag.col or 0 },
        ["end"] = { line = diag.end_lnum or diag.lnum, character = diag.end_col or diag.col or 0 },
      },
      text = diag.message,
      kind = diag.severity,
      provider = provider,
    })
  end
  return items
end

---@param location PeekstackLocation
---@param preview_lines? integer
---@param opts? PeekstackDisplayTextOpts
---@return string
function M.display_text(location, preview_lines, opts)
  opts = opts or {}
  local raw_path = fs.uri_to_fname(location.uri) or ""
  local path = raw_path
  if opts.path_base then
    path = str.relative_path(raw_path, opts.path_base, opts)
  else
    path = str.shorten_path(raw_path)
  end
  local line = (location.range.start.line or 0) + 1
  local col = (location.range.start.character or 0) + 1
  local text = location.text or ""
  if preview_lines and preview_lines > 0 and text ~= "" then
    text = text:gsub("\n", " ")
  else
    text = ""
  end
  local suffix = text ~= "" and (" " .. text) or ""
  local suffix_text = string.format(":%d:%d%s", line, col, suffix)
  if opts.max_width and opts.max_width > 0 then
    local suffix_width = vim.fn.strdisplaywidth(suffix_text)
    local available = math.max(opts.max_width - suffix_width, 0)
    path = str.truncate_middle(path, available)
  end
  local label = path .. suffix_text
  if opts.max_width and opts.max_width > 0 and vim.fn.strdisplaywidth(label) > opts.max_width then
    label = str.truncate_middle(label, opts.max_width)
  end
  return label
end

---@param location PeekstackLocation
---@param uri string
---@param line integer
---@param character integer
---@param opts? { realpath_cache?: table<string, string> }
---@return boolean
function M.is_same_position(location, uri, line, character, opts)
  if not location or not location.uri or not location.range or not location.range.start then
    return false
  end
  opts = opts or {}
  local path_cache = opts.realpath_cache
  local loc_uri = location.uri
  local loc_fname = fs.uri_to_fname(loc_uri)
  local cur_fname = fs.uri_to_fname(uri)
  if loc_fname then
    loc_fname = resolve_realpath(loc_fname, path_cache)
  end
  if cur_fname then
    cur_fname = resolve_realpath(cur_fname, path_cache)
  end
  if loc_fname and cur_fname then
    if loc_fname ~= cur_fname then
      return false
    end
  elseif loc_uri ~= uri then
    return false
  end

  local range = location.range
  local start = range.start or { line = 0, character = 0 }
  local finish = range["end"] or start
  local pos = { line = line or 0, character = character or 0 }

  if pos.line < (start.line or 0) then
    return false
  end
  if pos.line == (start.line or 0) and pos.character < (start.character or 0) then
    return false
  end
  if pos.line > (finish.line or 0) then
    return false
  end
  if pos.line == (finish.line or 0) and pos.character > (finish.character or 0) then
    return false
  end
  return true
end

---Reset internal caches (for testing).
function M._reset()
  cache_clear()
end

---@return integer
function M._realpath_cache_limit()
  return REALPATH_CACHE_MAX
end

return M
