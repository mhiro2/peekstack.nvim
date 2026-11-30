local location = require("peekstack.core.location")

describe("location", function()
  describe("normalize", function()
    it("returns nil for nil input", function()
      assert.is_nil(location.normalize(nil))
    end)

    it("normalizes an LSP location with uri and range", function()
      local loc = {
        uri = "file:///tmp/foo.lua",
        range = {
          start = { line = 10, character = 5 },
          ["end"] = { line = 10, character = 15 },
        },
      }
      local result = location.normalize(loc, "lsp.definition")
      assert.is_not_nil(result)
      assert.equals("file:///tmp/foo.lua", result.uri)
      assert.equals(10, result.range.start.line)
      assert.equals(5, result.range.start.character)
      assert.equals("lsp.definition", result.provider)
    end)

    it("normalizes a targetUri/targetRange location", function()
      local loc = {
        targetUri = "file:///tmp/bar.lua",
        targetRange = {
          start = { line = 3, character = 0 },
          ["end"] = { line = 3, character = 10 },
        },
      }
      local result = location.normalize(loc, "lsp.definition")
      assert.is_not_nil(result)
      assert.equals("file:///tmp/bar.lua", result.uri)
      assert.equals(3, result.range.start.line)
    end)

    it("prefers targetSelectionRange over targetRange for a LocationLink", function()
      local loc = {
        targetUri = "file:///tmp/bar.lua",
        targetRange = {
          start = { line = 3, character = 0 },
          ["end"] = { line = 9, character = 3 },
        },
        targetSelectionRange = {
          start = { line = 3, character = 9 },
          ["end"] = { line = 3, character = 14 },
        },
      }
      local result = location.normalize(loc, "lsp.definition")
      assert.is_not_nil(result)
      assert.same({ line = 3, character = 9 }, result.range.start)
      assert.same({ line = 3, character = 14 }, result.range["end"])
    end)

    it("normalizes a filename-based location", function()
      local loc = {
        filename = "/tmp/test.lua",
        lnum = 5,
        col = 3,
        text = "hello",
      }
      local result = location.normalize(loc, "grep.search")
      assert.is_not_nil(result)
      assert.is_true(result.uri:find("test.lua") ~= nil)
      assert.equals(4, result.range.start.line) -- lnum 5 -> line 4 (0-indexed)
      assert.equals(2, result.range.start.character) -- col 3 -> character 2 (0-indexed)
      assert.equals("hello", result.text)
      assert.equals("grep.search", result.provider)
    end)

    it("returns nil for unknown location format", function()
      local loc = { unknown = "data" }
      assert.is_nil(location.normalize(loc, "test"))
    end)

    it("returns nil for a location with uri but no range", function()
      local loc = { uri = "file:///tmp/foo.lua" }
      local result = location.normalize(loc, "test")
      -- from_lsp_location requires both uri and range
      assert.is_nil(result)
    end)

    it("preserves text and kind fields", function()
      local loc = {
        uri = "file:///tmp/foo.lua",
        range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } },
        text = "error message",
        kind = 1,
      }
      local result = location.normalize(loc, "diagnostics")
      assert.equals("error message", result.text)
      assert.equals(1, result.kind)
    end)

    it("defaults lnum and col for filename-based location", function()
      local loc = { filename = "/tmp/test.lua" }
      local result = location.normalize(loc, "test")
      assert.is_not_nil(result)
      assert.equals(0, result.range.start.line)
      assert.equals(0, result.range.start.character)
    end)
  end)

  describe("normalize range hardening", function()
    it("falls back to a zero range when range is not a table", function()
      local result = location.normalize({ uri = "file:///tmp/foo.lua", range = "corrupt" }, "persist")
      assert.is_not_nil(result)
      assert.same({ line = 0, character = 0 }, result.range.start)
      assert.same({ line = 0, character = 0 }, result.range["end"])
    end)

    it("fills in defaults for an empty range table", function()
      local result = location.normalize({ uri = "file:///tmp/foo.lua", range = {} }, "persist")
      assert.is_not_nil(result)
      assert.same({ line = 0, character = 0 }, result.range.start)
      assert.same({ line = 0, character = 0 }, result.range["end"])
    end)

    it("coerces non-numeric line and character fields to zero", function()
      local result = location.normalize({
        uri = "file:///tmp/foo.lua",
        range = { start = { line = "x", character = {} }, ["end"] = "bad" },
      }, "persist")
      assert.is_not_nil(result)
      assert.same({ line = 0, character = 0 }, result.range.start)
      -- A non-table end mirrors start (a zero-width range), not crashes.
      assert.same({ line = 0, character = 0 }, result.range["end"])
    end)

    it("defaults a missing end to the start position", function()
      local result = location.normalize({
        uri = "file:///tmp/foo.lua",
        range = { start = { line = 7, character = 3 } },
      }, "persist")
      assert.is_not_nil(result)
      assert.same({ line = 7, character = 3 }, result.range.start)
      assert.same({ line = 7, character = 3 }, result.range["end"])
    end)

    it("preserves a well-formed range unchanged", function()
      local result = location.normalize({
        uri = "file:///tmp/foo.lua",
        range = { start = { line = 2, character = 1 }, ["end"] = { line = 4, character = 9 } },
      }, "persist")
      assert.is_not_nil(result)
      assert.same({ line = 2, character = 1 }, result.range.start)
      assert.same({ line = 4, character = 9 }, result.range["end"])
    end)
  end)

  describe("list_from_lsp", function()
    it("returns empty table for nil result", function()
      local items = location.list_from_lsp(nil, "lsp.definition")
      assert.same({}, items)
    end)

    it("handles a single LSP location (not a list)", function()
      local result = {
        uri = "file:///tmp/single.lua",
        range = { start = { line = 1, character = 0 }, ["end"] = { line = 1, character = 5 } },
      }
      local items = location.list_from_lsp(result, "lsp.definition")
      assert.equals(1, #items)
      assert.equals("file:///tmp/single.lua", items[1].uri)
    end)

    it("handles a list of LSP locations", function()
      local result = {
        {
          uri = "file:///tmp/a.lua",
          range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } },
        },
        {
          uri = "file:///tmp/b.lua",
          range = { start = { line = 5, character = 2 }, ["end"] = { line = 5, character = 10 } },
        },
      }
      local items = location.list_from_lsp(result, "lsp.refs")
      assert.equals(2, #items)
      assert.equals("file:///tmp/a.lua", items[1].uri)
      assert.equals("file:///tmp/b.lua", items[2].uri)
      assert.equals("lsp.refs", items[1].provider)
    end)

    it("skips invalid entries in a list", function()
      local result = {
        {
          uri = "file:///tmp/valid.lua",
          range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } },
        },
        { invalid = true },
        nil,
      }
      local items = location.list_from_lsp(result, "test")
      assert.equals(1, #items)
    end)
  end)

  describe("display_text", function()
    it("formats location as path:line:col", function()
      local cwd = vim.fn.getcwd()
      local loc = {
        uri = vim.uri_from_fname(cwd .. "/lua/init.lua"),
        range = { start = { line = 9, character = 4 }, ["end"] = { line = 9, character = 10 } },
      }
      local text = location.display_text(loc, 0)
      assert.is_true(text:find("10:5") ~= nil)
    end)

    it("includes text when preview_lines > 0", function()
      local loc = {
        uri = "file:///tmp/test.lua",
        range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } },
        text = "some preview text",
      }
      local text = location.display_text(loc, 1)
      assert.is_true(text:find("some preview text") ~= nil)
    end)

    it("excludes text when preview_lines is 0", function()
      local loc = {
        uri = "file:///tmp/test.lua",
        range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } },
        text = "some preview text",
      }
      local text = location.display_text(loc, 0)
      assert.is_nil(text:find("some preview text"))
    end)

    it("supports path options and truncation", function()
      local tmpdir = string.format("%s/peekstack-%d", vim.uv.os_tmpdir(), vim.uv.hrtime())
      local repo = tmpdir .. "/repo"
      local subdir = repo .. "/subdir"

      assert(vim.uv.fs_mkdir(tmpdir, 448))
      assert(vim.uv.fs_mkdir(repo, 448))
      assert(vim.uv.fs_mkdir(repo .. "/.git", 448))
      assert(vim.uv.fs_mkdir(subdir, 448))

      local path = subdir .. "/very_long_filename.lua"
      local loc = {
        uri = vim.uri_from_fname(path),
        range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } },
      }

      local text = location.display_text(loc, 0, { path_base = "repo", max_width = 12 })
      assert.is_true(vim.endswith(text, ":1:1"), text)
      assert.is_true(text:find("...", 1, true) ~= nil)
      assert.is_nil(text:find(tmpdir, 1, true))
      assert.is_true(vim.fn.strdisplaywidth(text) <= 12, text)
      -- The head of the repo-relative path survives the truncation.
      assert.is_true(vim.startswith(text, "sub"), text)

      -- Narrower than the position suffix itself.
      local narrow = location.display_text(loc, 0, { path_base = "repo", max_width = 3 })
      assert.is_true(vim.fn.strdisplaywidth(narrow) <= 3, narrow)

      -- Wide characters are budgeted by display cells.
      local wide_loc = vim.deepcopy(loc)
      wide_loc.uri = vim.uri_from_fname(repo .. "/日本語のとても長いファイル名")
      -- 8 cells for the path: "日" on the left leaves 3 cells for "名" on the right.
      assert.equals("日...名:1:1", location.display_text(wide_loc, 0, { path_base = "repo", max_width = 12 }))

      assert(vim.uv.fs_rmdir(subdir))
      assert(vim.uv.fs_rmdir(repo .. "/.git"))
      assert(vim.uv.fs_rmdir(repo))
      assert(vim.uv.fs_rmdir(tmpdir))
    end)
  end)

  describe("is_same_position cache", function()
    ---@param path string
    ---@return PeekstackLocation
    local function location_for(path)
      return {
        uri = vim.uri_from_fname(path),
        range = { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } },
      }
    end

    after_each(function()
      location._reset()
    end)

    it("clears cached realpath entries via _reset", function()
      local original_fs_realpath = vim.uv.fs_realpath
      local calls = 0

      local ok, err = pcall(function()
        vim.uv.fs_realpath = function(path)
          calls = calls + 1
          return path
        end

        local path = "/tmp/peekstack-location-reset.lua"
        local loc = location_for(path)

        assert.is_true(location.is_same_position(loc, loc.uri, 0, 0))
        assert.is_true(location.is_same_position(loc, loc.uri, 0, 0))
        assert.equals(1, calls)

        location._reset()

        assert.is_true(location.is_same_position(loc, loc.uri, 0, 0))
        assert.equals(2, calls)
      end)

      vim.uv.fs_realpath = original_fs_realpath
      if not ok then
        error(err)
      end
    end)

    it("evicts least recently used realpath entries when cache exceeds the limit", function()
      local original_fs_realpath = vim.uv.fs_realpath
      local calls = 0

      local ok, err = pcall(function()
        vim.uv.fs_realpath = function(path)
          calls = calls + 1
          return path
        end

        local limit = location._realpath_cache_limit()
        ---@param idx integer
        ---@return PeekstackLocation
        local function nth(idx)
          return location_for(string.format("/tmp/peekstack-location-lru-%d.lua", idx))
        end
        local oldest = nth(0)
        local second_oldest = nth(1)

        assert.is_true(location.is_same_position(oldest, oldest.uri, 0, 0))
        assert.equals(1, calls)

        -- Fill the cache up to its limit.
        for idx = 1, limit - 1 do
          local loc = nth(idx)
          assert.is_true(location.is_same_position(loc, loc.uri, 0, 0))
        end
        assert.equals(limit, calls)

        -- Using the oldest entry again makes it the most recently used one.
        assert.is_true(location.is_same_position(oldest, oldest.uri, 0, 0))
        assert.equals(limit, calls)

        -- One more entry overflows the cache and evicts the least recently used.
        local newest = nth(limit)
        assert.is_true(location.is_same_position(newest, newest.uri, 0, 0))
        assert.equals(limit + 1, calls)

        assert.is_true(location.is_same_position(oldest, oldest.uri, 0, 0))
        assert.equals(limit + 1, calls)
        assert.is_true(location.is_same_position(second_oldest, second_oldest.uri, 0, 0))
        assert.equals(limit + 2, calls)
      end)

      vim.uv.fs_realpath = original_fs_realpath
      if not ok then
        error(err)
      end
    end)
  end)

  describe("ranges_to_byte", function()
    local tmpdir

    before_each(function()
      tmpdir = vim.fn.tempname()
      vim.fn.mkdir(tmpdir, "p")
    end)

    after_each(function()
      vim.cmd("silent! %bwipeout!")
      vim.fn.delete(tmpdir, "rf")
    end)

    ---@param path string
    ---@param character integer
    ---@return PeekstackLocation
    local function at(path, character)
      return {
        uri = vim.uri_from_fname(path),
        range = { start = { line = 0, character = character }, ["end"] = { line = 0, character = character } },
        provider = "lsp.references",
      }
    end

    it("lists the buffers once per batch and skips real paths for exact URI matches", function()
      local uris = {}
      for i = 1, 5 do
        local path = tmpdir .. "/f" .. i .. ".txt"
        vim.fn.writefile({ "é target" }, path)
        local bufnr = vim.fn.bufadd(path)
        vim.fn.bufload(bufnr)
        -- The buffer's own URI: the temp directory may be behind a symlink.
        uris[i] = vim.uri_from_bufnr(bufnr)
      end
      local locations = {}
      for i = 1, 20 do
        local loc = at(tmpdir .. "/unused", 2)
        loc.uri = uris[(i % 5) + 1]
        locations[i] = loc
      end

      local original_list_bufs = vim.api.nvim_list_bufs
      local original_realpath = vim.uv.fs_realpath
      local list_calls, realpath_calls = 0, 0
      vim.api.nvim_list_bufs = function()
        list_calls = list_calls + 1
        return original_list_bufs()
      end
      vim.uv.fs_realpath = function(path)
        realpath_calls = realpath_calls + 1
        return original_realpath(path)
      end
      local ok, err = pcall(location.ranges_to_byte, locations, "utf-16")
      vim.api.nvim_list_bufs = original_list_bufs
      vim.uv.fs_realpath = original_realpath
      assert(ok, err)

      assert.equals(1, list_calls)
      assert.equals(0, realpath_calls)
      for _, loc in ipairs(locations) do
        assert.equals(3, loc.range.start.character)
        assert.is_nil(loc.encoding)
      end
    end)

    it("leaves locations in unloaded files unread until they are resolved", function()
      local path = tmpdir .. "/unloaded.txt"
      vim.fn.writefile({ "é target" }, path)
      local loc = at(path, 2)

      location.ranges_to_byte({ loc }, "utf-16")

      assert.equals(2, loc.range.start.character)
      assert.equals("utf-16", loc.encoding)
      assert.equals("utf-16", location.normalize(loc, loc.provider).encoding)

      location.resolve(loc)
      assert.equals(3, loc.range.start.character)
      assert.is_nil(loc.encoding)
    end)

    it("resolves a batch reading each unloaded file once", function()
      local path = tmpdir .. "/batch.txt"
      vim.fn.writefile({ "é a", "é b", "plain" }, path)
      local locations = { at(path, 2), at(path, 2), at(path, 2) }
      locations[2].range = { start = { line = 1, character = 2 }, ["end"] = { line = 1, character = 2 } }
      location.ranges_to_byte(locations, "utf-16")

      location.resolve_all(locations)

      assert.equals(3, locations[1].range.start.character)
      assert.same({ line = 1, character = 3 }, locations[2].range.start)
      for _, loc in ipairs(locations) do
        assert.is_nil(loc.encoding)
      end
    end)

    it("returns locations already in bytes unchanged from resolve", function()
      local loc = at(tmpdir .. "/missing.txt", 2)
      assert.equals(loc, location.resolve(loc))
      assert.equals(2, loc.range.start.character)
    end)
  end)
end)
