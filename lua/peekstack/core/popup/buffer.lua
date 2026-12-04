local config = require("peekstack.config")
local fs = require("peekstack.util.fs")
local notify = require("peekstack.util.notify")

local M = {}

--- Maximum number of lines to copy from the source buffer into a popup.
--- Files smaller than this are copied in full; larger files are windowed
--- around the target line to avoid blocking on huge buffers.
local MAX_VIEWPORT_LINES = 500

--- Files larger than this are loaded as buffers instead of read directly.
local MAX_DIRECT_READ_BYTES = 4 * 1024 * 1024

---Compute the line range to copy from the source.
---@param total integer line count of the source
---@param target_line integer 0-indexed target line
---@return integer start_line 0-indexed inclusive
---@return integer end_line 0-indexed exclusive
---@return integer line_offset lines skipped from the start
function M.compute_viewport(total, target_line)
  if total <= MAX_VIEWPORT_LINES then
    return 0, total, 0
  end

  local half = math.floor(MAX_VIEWPORT_LINES / 2)
  local start_line = math.max(0, target_line - half)
  local end_line = math.min(total, start_line + MAX_VIEWPORT_LINES)
  if end_line - start_line < MAX_VIEWPORT_LINES then
    start_line = math.max(0, end_line - MAX_VIEWPORT_LINES)
  end

  return start_line, end_line, start_line
end

---Whether `text` is well-formed UTF-8. Only the non-ASCII bytes are visited.
---@param text string
---@return boolean
local function is_utf8(text)
  local pos = 1
  while true do
    local idx = text:find("[\128-\255]", pos)
    if not idx then
      return true
    end
    local lead = text:byte(idx)
    local follow
    if lead >= 0xC2 and lead <= 0xDF then
      follow = 1
    elseif lead >= 0xE0 and lead <= 0xEF then
      follow = 2
    elseif lead >= 0xF0 and lead <= 0xF4 then
      follow = 3
    else
      return false
    end
    for offset = 1, follow do
      local byte = text:byte(idx + offset)
      if not byte or byte < 0x80 or byte > 0xBF then
        return false
      end
    end
    pos = idx + follow + 1
  end
end

---Whether a BufReadCmd autocmd takes over reading `fname` into `bufnr`
---(archives, remote files), so its contents on disk are not what the buffer
---would show.
---@param fname string
---@param bufnr integer
---@return boolean
local function has_read_cmd(fname, bufnr)
  local tail = vim.fs.basename(fname)
  for _, autocmd in ipairs(vim.api.nvim_get_autocmds({ event = "BufReadCmd" })) do
    if autocmd.buflocal then
      if autocmd.buffer == bufnr then
        return true
      end
    elseif autocmd.pattern then
      local target = autocmd.pattern:find("/", 1, true) and fname or tail
      if vim.fn.match(target, vim.fn.glob2regpat(autocmd.pattern)) ~= -1 then
        return true
      end
    end
  end
  return false
end

---Whether reading a file as UTF-8 with LF or CRLF line endings matches what
---'fileencodings' and 'fileformats' would make of it.
---@return boolean
local function decodes_like_neovim()
  local fencs = vim.o.fileencodings
  local first = fencs:gsub("^ucs%-bom,", ""):match("^[^,]*")
  return (first == "utf-8" or first == "utf8") and not vim.o.fileformats:find("mac", 1, true)
end

---Read the lines of a file that is not loaded, as Neovim would show them,
---without loading it: loading runs BufRead/FileType autocmds and attaches
---language servers for a file that is only being looked at. Returns nil when
---only loading can show the file faithfully (another encoding, binary data,
---a reader autocmd, an unknown filetype, decoding options it cannot follow).
---@param fname string
---@param bufnr integer the unloaded buffer of the file
---@return { lines: string[], filetype: string }?
local function read_unloaded(fname, bufnr)
  if not decodes_like_neovim() or has_read_cmd(fname, bufnr) then
    return nil
  end
  local fd = vim.uv.fs_open(fname, "r", 438)
  if not fd then
    return nil
  end
  local stat = vim.uv.fs_fstat(fd)
  local data = nil
  if stat and stat.type == "file" and stat.size <= MAX_DIRECT_READ_BYTES then
    data = vim.uv.fs_read(fd, stat.size, 0)
  end
  vim.uv.fs_close(fd)
  if not data or #data ~= stat.size or data:find("\0", 1, true) or not is_utf8(data) then
    return nil
  end

  data = data:gsub("^\239\187\191", "")
  -- 'fileformats' picks dos when every line ends in CRLF.
  local dos = vim.o.fileformats:find("dos", 1, true) ~= nil
    and data:find("\r\n", 1, true) ~= nil
    and not data:find("[^\r]\n")
    and not data:find("^\n")
  local lines = vim.split(data, dos and "\r\n" or "\n", { plain = true })
  if #lines > 1 and lines[#lines] == "" then
    lines[#lines] = nil
  end

  local filetype = vim.filetype.match({ filename = fname, contents = lines })
  if not filetype then
    return nil
  end
  return { lines = lines, filetype = filetype }
end

---@param bufnr integer
---@param filetype string
---@param opts? table
local function configure_popup_buffer(bufnr, filetype, opts)
  fs.configure_buffer(bufnr)
  vim.bo[bufnr].filetype = filetype

  local editable = config.get().ui.popup.editable
  if opts and opts.editable ~= nil then
    editable = opts.editable
  end

  vim.bo[bufnr].modifiable = editable
  vim.bo[bufnr].readonly = not editable
end

---Resolve buffer_mode from opts or config.
---@param opts table
---@return "copy"|"source"
function M.resolve_buffer_mode(opts)
  if opts.buffer_mode then
    return opts.buffer_mode
  end
  return config.get().ui.popup.buffer_mode or "copy"
end

---@param location PeekstackLocation
---@param opts? table
---@return { bufnr: integer, source_bufnr: integer, buffer_mode: "copy"|"source", line_offset: integer, viewport?: PeekstackPopupViewport }?
function M.prepare(location, opts)
  local buffer_mode = M.resolve_buffer_mode(opts or {})

  local ok_buf, fname = pcall(fs.uri_to_fname, location.uri)
  if not ok_buf or not fname then
    notify.warn("Failed to resolve file: " .. tostring(location.uri))
    return nil
  end

  local source_bufnr = vim.fn.bufadd(fname)
  if source_bufnr == 0 then
    notify.warn("Failed to add buffer: " .. fname)
    return nil
  end

  -- A copy of a file nobody has open is read from disk; the source buffer
  -- stays unloaded until something needs it (see `M.ensure_loaded`).
  local unloaded = nil
  if buffer_mode == "copy" and not vim.api.nvim_buf_is_loaded(source_bufnr) then
    unloaded = read_unloaded(fname, source_bufnr)
  end

  if not unloaded then
    local ok_load = pcall(vim.fn.bufload, source_bufnr)
    if not ok_load then
      notify.warn("Failed to load buffer: " .. fname)
      return nil
    end
  end

  if buffer_mode == "source" then
    return {
      bufnr = source_bufnr,
      source_bufnr = source_bufnr,
      buffer_mode = buffer_mode,
      line_offset = 0,
    }
  end

  local total = unloaded and #unloaded.lines or vim.api.nvim_buf_line_count(source_bufnr)
  local target_line = location.range.start.line or 0
  local vp_start, vp_end, line_offset = M.compute_viewport(total, target_line)
  local lines
  if unloaded then
    lines = vim.list_slice(unloaded.lines, vp_start + 1, vp_end)
  else
    local ok_lines, buf_lines = pcall(vim.api.nvim_buf_get_lines, source_bufnr, vp_start, vp_end, false)
    if not ok_lines then
      notify.warn("Failed to read buffer contents: " .. fname)
      return nil
    end
    lines = buf_lines
  end

  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.bo[bufnr].modifiable = true
  vim.bo[bufnr].readonly = false
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  configure_popup_buffer(bufnr, unloaded and unloaded.filetype or vim.bo[source_bufnr].filetype, opts)

  ---@type PeekstackPopupViewport?
  local viewport = nil
  local skipped_before = vp_start
  local skipped_after = math.max(0, total - vp_end)
  if skipped_before > 0 or skipped_after > 0 then
    viewport = {
      total = total,
      skipped_before = skipped_before,
      skipped_after = skipped_after,
    }
  end

  return {
    bufnr = bufnr,
    source_bufnr = source_bufnr,
    buffer_mode = buffer_mode,
    line_offset = line_offset,
    viewport = viewport,
  }
end

---Load the source buffer of a popup that was copied from disk, before it is
---used for requests (language servers attach when it loads).
---@param source_bufnr integer?
function M.ensure_loaded(source_bufnr)
  if source_bufnr and vim.api.nvim_buf_is_valid(source_bufnr) and not vim.api.nvim_buf_is_loaded(source_bufnr) then
    pcall(vim.fn.bufload, source_bufnr)
  end
end

return M
