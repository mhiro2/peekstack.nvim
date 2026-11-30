describe("peekstack.core.popup.buffer", function()
  local buffer = require("peekstack.core.popup.buffer")
  local config = require("peekstack.config")

  local temp_paths = {}
  local temp_bufnrs = {}

  local function cleanup_temp_buffers()
    for _, bufnr in ipairs(temp_bufnrs) do
      if vim.api.nvim_buf_is_valid(bufnr) then
        pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
      end
    end
    temp_bufnrs = {}
  end

  local function cleanup_temp_files()
    for _, path in ipairs(temp_paths) do
      pcall(vim.fn.delete, path)
    end
    temp_paths = {}
  end

  ---@param lines string[]
  ---@return string
  local function make_file(lines)
    local path = vim.fn.tempname() .. ".lua"
    vim.fn.writefile(lines, path)
    temp_paths[#temp_paths + 1] = path
    return path
  end

  ---@param path string
  ---@param line integer
  ---@return PeekstackLocation
  local function make_location(path, line)
    return {
      uri = vim.uri_from_fname(path),
      range = {
        start = { line = line, character = 0 },
        ["end"] = { line = line, character = 1 },
      },
      provider = "test",
    }
  end

  before_each(function()
    config.setup({})
  end)

  after_each(function()
    cleanup_temp_buffers()
    cleanup_temp_files()
  end)

  it("prepares a scratch buffer in copy mode", function()
    local path = make_file({ "alpha", "beta", "gamma" })
    local prepared = buffer.prepare(make_location(path, 1), { buffer_mode = "copy" })

    assert.is_not_nil(prepared)
    temp_bufnrs[#temp_bufnrs + 1] = prepared.bufnr
    temp_bufnrs[#temp_bufnrs + 1] = prepared.source_bufnr

    assert.equals("copy", prepared.buffer_mode)
    assert.is_not.equals(prepared.source_bufnr, prepared.bufnr)
    assert.equals("nofile", vim.bo[prepared.bufnr].buftype)
    assert.equals("lua", vim.bo[prepared.bufnr].filetype)
    assert.same({ "alpha", "beta", "gamma" }, vim.api.nvim_buf_get_lines(prepared.bufnr, 0, -1, false))
  end)

  it("windows large buffers around the target line in copy mode", function()
    local lines = {}
    for i = 1, 600 do
      lines[i] = "line" .. i
    end

    local path = make_file(lines)
    local prepared = buffer.prepare(make_location(path, 350), { buffer_mode = "copy" })

    assert.is_not_nil(prepared)
    temp_bufnrs[#temp_bufnrs + 1] = prepared.bufnr
    temp_bufnrs[#temp_bufnrs + 1] = prepared.source_bufnr

    assert.equals(100, prepared.line_offset)
    assert.equals(500, vim.api.nvim_buf_line_count(prepared.bufnr))
    assert.equals("line101", vim.api.nvim_buf_get_lines(prepared.bufnr, 0, 1, false)[1])
    assert.equals("line600", vim.api.nvim_buf_get_lines(prepared.bufnr, 499, 500, false)[1])
    assert.is_not_nil(prepared.viewport)
    assert.equals(600, prepared.viewport.total)
    assert.equals(100, prepared.viewport.skipped_before)
    assert.equals(0, prepared.viewport.skipped_after)
  end)

  it("reports trailing skipped lines when the target sits near the start", function()
    local lines = {}
    for i = 1, 600 do
      lines[i] = "line" .. i
    end

    local path = make_file(lines)
    local prepared = buffer.prepare(make_location(path, 10), { buffer_mode = "copy" })

    assert.is_not_nil(prepared)
    temp_bufnrs[#temp_bufnrs + 1] = prepared.bufnr
    temp_bufnrs[#temp_bufnrs + 1] = prepared.source_bufnr

    assert.equals(0, prepared.line_offset)
    assert.is_not_nil(prepared.viewport)
    assert.equals(600, prepared.viewport.total)
    assert.equals(0, prepared.viewport.skipped_before)
    assert.equals(100, prepared.viewport.skipped_after)
  end)

  it("does not report a viewport when the source fits in copy mode", function()
    local path = make_file({ "alpha", "beta", "gamma" })
    local prepared = buffer.prepare(make_location(path, 1), { buffer_mode = "copy" })

    assert.is_not_nil(prepared)
    temp_bufnrs[#temp_bufnrs + 1] = prepared.bufnr
    temp_bufnrs[#temp_bufnrs + 1] = prepared.source_bufnr

    assert.is_nil(prepared.viewport)
  end)

  it("reuses the source buffer in source mode", function()
    local path = make_file({ "source buffer" })
    local prepared = buffer.prepare(make_location(path, 0), { buffer_mode = "source" })

    assert.is_not_nil(prepared)
    temp_bufnrs[#temp_bufnrs + 1] = prepared.bufnr

    assert.equals("source", prepared.buffer_mode)
    assert.equals(prepared.source_bufnr, prepared.bufnr)
    assert.equals(0, prepared.line_offset)
    assert.is_not.equals("nofile", vim.bo[prepared.bufnr].buftype)
    assert.is_nil(prepared.viewport)
  end)

  describe("copying files that are not loaded", function()
    ---@param bytes string
    ---@param ext? string
    ---@return string
    local function make_raw_file(bytes, ext)
      local path = vim.fn.tempname() .. (ext or ".lua")
      local file = assert(io.open(path, "wb"))
      file:write(bytes)
      file:close()
      temp_paths[#temp_paths + 1] = path
      return path
    end

    ---@param path string
    ---@param line? integer
    ---@return table
    local function prepare_copy(path, line)
      local prepared = assert(buffer.prepare(make_location(path, line or 0), { buffer_mode = "copy" }))
      temp_bufnrs[#temp_bufnrs + 1] = prepared.bufnr
      temp_bufnrs[#temp_bufnrs + 1] = prepared.source_bufnr
      return prepared
    end

    it("reads the file without loading the source buffer", function()
      local autocmd_fired = false
      local group = vim.api.nvim_create_augroup("PeekstackTestBufRead", { clear = true })
      vim.api.nvim_create_autocmd("BufReadPost", {
        group = group,
        callback = function()
          autocmd_fired = true
        end,
      })

      local path = make_file({ "local a = 1", "return a" })
      local prepared = prepare_copy(path)
      vim.api.nvim_del_augroup_by_id(group)

      assert.is_false(vim.api.nvim_buf_is_loaded(prepared.source_bufnr))
      assert.is_false(autocmd_fired)
      assert.equals("lua", vim.bo[prepared.bufnr].filetype)
      assert.same({ "local a = 1", "return a" }, vim.api.nvim_buf_get_lines(prepared.bufnr, 0, -1, false))
    end)

    it("windows a large unloaded file like a loaded one", function()
      local lines = {}
      for i = 1, 600 do
        lines[i] = "line" .. i
      end
      local prepared = prepare_copy(make_file(lines), 350)

      assert.is_false(vim.api.nvim_buf_is_loaded(prepared.source_bufnr))
      assert.equals(100, prepared.line_offset)
      assert.equals("line101", vim.api.nvim_buf_get_lines(prepared.bufnr, 0, 1, false)[1])
      assert.same({ total = 600, skipped_before = 100, skipped_after = 0 }, prepared.viewport)
    end)

    it("drops a UTF-8 BOM and CRLF line endings", function()
      local prepared = prepare_copy(make_raw_file("\239\187\191local a = 1\r\nreturn a\r\n"))

      assert.is_false(vim.api.nvim_buf_is_loaded(prepared.source_bufnr))
      assert.same({ "local a = 1", "return a" }, vim.api.nvim_buf_get_lines(prepared.bufnr, 0, -1, false))
    end)

    it("keeps a lone CR when not every line ends in CRLF", function()
      local prepared = prepare_copy(make_raw_file("a\r\nb\n"))

      assert.same({ "a\r", "b" }, vim.api.nvim_buf_get_lines(prepared.bufnr, 0, -1, false))
    end)

    it("loads files that are not UTF-8 text so Neovim decodes them", function()
      local prepared = prepare_copy(make_raw_file("latin1 \233\n"))

      assert.is_true(vim.api.nvim_buf_is_loaded(prepared.source_bufnr))
    end)

    it("loads files whose filetype only a buffer can detect", function()
      local prepared = prepare_copy(make_raw_file("plain\n", ".peekstack-unknown"))

      assert.is_true(vim.api.nvim_buf_is_loaded(prepared.source_bufnr))
    end)

    it("loads files read by a BufReadCmd autocmd", function()
      local group = vim.api.nvim_create_augroup("PeekstackTestReadCmd", { clear = true })
      vim.api.nvim_create_autocmd("BufReadCmd", {
        group = group,
        pattern = "*.peekstack-cmd",
        callback = function(args)
          vim.api.nvim_buf_set_lines(args.buf, 0, -1, false, { "from autocmd" })
        end,
      })

      local prepared = prepare_copy(make_raw_file("on disk\n", ".peekstack-cmd"))
      vim.api.nvim_del_augroup_by_id(group)

      assert.same({ "from autocmd" }, vim.api.nvim_buf_get_lines(prepared.bufnr, 0, -1, false))
    end)

    it("loads files read by a BufReadCmd autocmd local to their buffer", function()
      local path = make_raw_file("on disk\n")
      local source = vim.fn.bufadd(path)
      temp_bufnrs[#temp_bufnrs + 1] = source
      vim.api.nvim_create_autocmd("BufReadCmd", {
        buffer = source,
        callback = function(args)
          vim.api.nvim_buf_set_lines(args.buf, 0, -1, false, { "from autocmd" })
        end,
      })

      local prepared = prepare_copy(path)

      assert.same({ "from autocmd" }, vim.api.nvim_buf_get_lines(prepared.bufnr, 0, -1, false))
    end)

    it("loads files when 'fileencodings' or 'fileformats' decode differently", function()
      local original_fencs, original_ffs = vim.o.fileencodings, vim.o.fileformats
      local ok, err = pcall(function()
        vim.o.fileencodings = "latin1"
        assert.is_true(vim.api.nvim_buf_is_loaded(prepare_copy(make_file({ "a" })).source_bufnr))
        vim.o.fileencodings = original_fencs
        vim.o.fileformats = "unix,dos,mac"
        assert.is_true(vim.api.nvim_buf_is_loaded(prepare_copy(make_file({ "a" })).source_bufnr))
      end)
      vim.o.fileencodings, vim.o.fileformats = original_fencs, original_ffs
      assert(ok, err)
    end)

    it("keeps CRs when 'fileformats' has no dos", function()
      local original_ffs = vim.o.fileformats
      vim.o.fileformats = "unix"
      local ok, prepared = pcall(prepare_copy, make_raw_file("a\r\nb\r\n"))
      vim.o.fileformats = original_ffs
      assert(ok, prepared)

      assert.is_false(vim.api.nvim_buf_is_loaded(prepared.source_bufnr))
      assert.same({ "a\r", "b\r" }, vim.api.nvim_buf_get_lines(prepared.bufnr, 0, -1, false))
    end)

    it("copies unsaved text from a loaded source buffer", function()
      local path = make_file({ "on disk" })
      local source = vim.fn.bufadd(path)
      vim.fn.bufload(source)
      temp_bufnrs[#temp_bufnrs + 1] = source
      vim.api.nvim_buf_set_lines(source, 0, -1, false, { "unsaved" })

      local prepared = prepare_copy(path)

      assert.same({ "unsaved" }, vim.api.nvim_buf_get_lines(prepared.bufnr, 0, -1, false))
    end)

    it("loads the source once the cursor rests in the popup", function()
      require("peekstack.core.events").setup()
      local stack = require("peekstack.core.stack")
      local model = stack.push(make_location(make_file({ "local a = 1" }), 0), { buffer_mode = "copy" })
      assert.is_false(vim.api.nvim_buf_is_loaded(model.source_bufnr))

      vim.api.nvim_set_current_win(model.winid)
      vim.api.nvim_exec_autocmds("CursorHold", {})

      assert.is_true(vim.api.nvim_buf_is_loaded(model.source_bufnr))
      temp_bufnrs[#temp_bufnrs + 1] = model.source_bufnr
      stack.close(model.id)
    end)

    it("loads the source buffer on demand", function()
      local prepared = prepare_copy(make_file({ "local a = 1" }))
      assert.is_false(vim.api.nvim_buf_is_loaded(prepared.source_bufnr))

      buffer.ensure_loaded(prepared.source_bufnr)

      assert.is_true(vim.api.nvim_buf_is_loaded(prepared.source_bufnr))
      assert.same({ "local a = 1" }, vim.api.nvim_buf_get_lines(prepared.source_bufnr, 0, -1, false))
    end)
  end)
end)
