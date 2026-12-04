local config = require("peekstack.config")
local lsp_provider = require("peekstack.providers.lsp")

describe("peekstack.providers.lsp", function()
  local original_get_clients
  local original_notify
  local original_new_timer
  local notifications
  local timeout_handle

  local function make_ctx()
    local winid = vim.api.nvim_get_current_win()
    local bufnr = vim.api.nvim_get_current_buf()
    return {
      winid = winid,
      bufnr = bufnr,
      source_bufnr = nil,
      popup_id = nil,
      buffer_mode = nil,
      line_offset = 0,
      position = { line = 0, character = 0 },
      root_winid = winid,
      from_popup = false,
    }
  end

  before_each(function()
    original_get_clients = vim.lsp.get_clients
    original_notify = vim.notify
    original_new_timer = vim.uv.new_timer
    config.setup({})
    lsp_provider._reset()
    notifications = {}
    timeout_handle = nil
    vim.notify = function(msg, level)
      table.insert(notifications, { msg = msg, level = level })
    end
  end)

  after_each(function()
    vim.lsp.get_clients = original_get_clients
    vim.notify = original_notify
    vim.uv.new_timer = original_new_timer
    lsp_provider._reset()
    config.setup({})
  end)

  ---Notifications emitted by peekstack itself. Neovim can deliver unrelated
  ---warnings (e.g. about its log file) through vim.notify at any time.
  ---@return { msg: string, level: integer }[]
  local function peekstack_notifications()
    local own = {}
    for _, item in ipairs(notifications) do
      if type(item.msg) == "string" and vim.startswith(item.msg, "[peekstack] ") then
        table.insert(own, item)
      end
    end
    return own
  end

  it("maps DocumentSymbol results with hierarchy flattening", function()
    vim.lsp.get_clients = function(opts)
      assert.equals("textDocument/documentSymbol", opts.method)
      return {
        {
          request = function(_, method, params, handler, _bufnr)
            assert.equals("textDocument/documentSymbol", method)
            assert.is_nil(params.position)
            assert.is_table(params.textDocument)

            handler(nil, {
              {
                name = "Parent",
                detail = "class",
                kind = 5,
                range = {
                  start = { line = 0, character = 0 },
                  ["end"] = { line = 20, character = 0 },
                },
                selectionRange = {
                  start = { line = 1, character = 2 },
                  ["end"] = { line = 1, character = 8 },
                },
                children = {
                  {
                    name = "Child",
                    kind = 6,
                    range = {
                      start = { line = 3, character = 1 },
                      ["end"] = { line = 3, character = 5 },
                    },
                  },
                },
              },
              { name = "BrokenWithoutRange" },
            })
          end,
        },
      }
    end

    local received
    local ctx = make_ctx()
    lsp_provider.symbols_document(ctx, function(locations)
      received = locations
    end)

    assert.is_table(received)
    assert.equals(2, #received)
    assert.equals(vim.uri_from_bufnr(ctx.bufnr), received[1].uri)
    assert.equals(1, received[1].range.start.line)
    assert.equals(2, received[1].range.start.character)
    assert.equals("Parent", received[1].text)
    assert.equals(5, received[1].kind)
    assert.equals("lsp.symbols_document", received[1].provider)

    assert.equals(3, received[2].range.start.line)
    assert.equals(1, received[2].range.start.character)
    assert.equals("Child", received[2].text)
    assert.equals(6, received[2].kind)
    assert.equals("lsp.symbols_document", received[2].provider)
  end)

  it("maps SymbolInformation results", function()
    vim.lsp.get_clients = function(opts)
      assert.equals("textDocument/documentSymbol", opts.method)
      return {
        {
          request = function(_, _method, _params, handler, _bufnr)
            handler(nil, {
              {
                name = "GlobalFn",
                kind = 12,
                location = {
                  uri = "file:///tmp/symbol.lua",
                  range = {
                    start = { line = 9, character = 4 },
                    ["end"] = { line = 9, character = 12 },
                  },
                },
              },
              {
                name = "Invalid",
                location = {},
              },
            })
          end,
        },
      }
    end

    local received
    lsp_provider.symbols_document(make_ctx(), function(locations)
      received = locations
    end)

    assert.is_table(received)
    assert.equals(1, #received)
    assert.equals("file:///tmp/symbol.lua", received[1].uri)
    assert.equals(9, received[1].range.start.line)
    assert.equals(4, received[1].range.start.character)
    assert.equals("GlobalFn", received[1].text)
    assert.equals(12, received[1].kind)
    assert.equals("lsp.symbols_document", received[1].provider)
  end)

  it("warns and invokes callback with empty list when no lsp clients are attached", function()
    vim.lsp.get_clients = function(_opts)
      return {}
    end

    local received
    lsp_provider.symbols_document(make_ctx(), function(locations)
      received = locations
    end)

    assert.is_table(received)
    assert.equals(0, #received)
    local found = false
    for _, item in ipairs(notifications) do
      if tostring(item.msg):find("No LSP clients attached", 1, true) then
        found = true
        break
      end
    end
    assert.is_true(found)
  end)

  it("invokes callback with empty list when get_clients returns nil", function()
    vim.lsp.get_clients = function(_opts)
      return nil
    end

    local received
    lsp_provider.definition(make_ctx(), function(locations)
      received = locations
    end)

    assert.is_table(received)
    assert.equals(0, #received)
  end)

  it("opens partial results when one client never responds", function()
    local callback_result
    local delayed_handler

    vim.uv.new_timer = function()
      timeout_handle = {
        start = function(_, _, _, cb)
          timeout_handle._cb = cb
        end,
        stop = function() end,
        is_closing = function()
          return false
        end,
        close = function() end,
      }
      return timeout_handle
    end

    vim.lsp.get_clients = function(opts)
      assert.equals("textDocument/definition", opts.method)
      return {
        {
          request = function(_, _method, _params, handler, _bufnr)
            handler(nil, {
              uri = "file:///tmp/one.lua",
              range = {
                start = { line = 1, character = 2 },
                ["end"] = { line = 1, character = 5 },
              },
            })
          end,
        },
        {
          request = function(_, _method, _params, handler, _bufnr)
            delayed_handler = handler
          end,
        },
      }
    end

    config.setup({ providers = { lsp = { timeout_ms = 10, settle_ms = 0 } } })

    local ctx = make_ctx()
    lsp_provider.definition(ctx, function(locations)
      callback_result = locations
    end)

    assert.is_nil(callback_result)
    assert.is_not_nil(timeout_handle)
    timeout_handle._cb()

    vim.wait(100, function()
      return callback_result ~= nil
    end)

    assert.is_table(callback_result)
    assert.equals(1, #callback_result)
    assert.equals("file:///tmp/one.lua", callback_result[1].uri)
    assert.equals(1, callback_result[1].range.start.line)
    assert.equals(2, callback_result[1].range.start.character)
    local timeout_warning = {
      { msg = "[peekstack] LSP request timed out; opening partial results", level = vim.log.levels.WARN },
    }
    assert.same(timeout_warning, peekstack_notifications())

    if delayed_handler then
      delayed_handler(nil, {
        uri = "file:///tmp/two.lua",
        range = {
          start = { line = 3, character = 4 },
          ["end"] = { line = 3, character = 6 },
        },
      })
    end

    -- Result unchanged after timeout; late response ignored
    assert.equals(1, #callback_result)
    assert.equals("file:///tmp/one.lua", callback_result[1].uri)
    assert.same(timeout_warning, peekstack_notifications())
  end)

  describe("settling, caching and joining", function()
    ---@param uri string
    ---@return table
    local function result_at(uri)
      return {
        uri = uri,
        range = { start = { line = 1, character = 2 }, ["end"] = { line = 1, character = 5 } },
      }
    end

    ---A fake timer whose callback the test fires by hand.
    local function fake_timer()
      local handle = { starts = {} }
      function handle.start(_, timeout, _, cb)
        table.insert(handle.starts, timeout)
        handle._cb = cb
      end
      function handle.stop() end
      function handle.is_closing()
        return false
      end
      function handle.close() end
      vim.uv.new_timer = function()
        return handle
      end
      return handle
    end

    ---@param handlers table<integer, fun(...)>
    ---@param responses table<integer, any> responses sent at once; nil keeps the handler
    ---@param calls? { count: integer }
    local function install_clients(handlers, responses, calls)
      vim.lsp.get_clients = function()
        local clients = {}
        for idx = 1, #responses do
          clients[idx] = {
            id = idx,
            request = function(_, _method, _params, handler, _bufnr)
              if calls then
                calls.count = calls.count + 1
              end
              if responses[idx] == false then
                handlers[idx] = handler
              else
                handler(nil, responses[idx])
              end
            end,
          }
        end
        return clients
      end
    end

    it("opens after settle_ms once a client answered instead of waiting for the timeout", function()
      config.setup({ providers = { lsp = { timeout_ms = 1500, settle_ms = 40 } } })
      local handle = fake_timer()
      local handlers = {}
      install_clients(handlers, { result_at("file:///tmp/one.lua"), false })

      local received
      lsp_provider.definition(make_ctx(), function(locations)
        received = locations
      end)

      assert.same({ 1500, 40 }, handle.starts)
      assert.is_nil(received)
      handle._cb()
      vim.wait(100, function()
        return received ~= nil
      end)
      assert.equals(1, #received)
      -- Settling early is expected and not reported as a timeout.
      assert.same({}, peekstack_notifications())
    end)

    it("waits for every client when settle_ms is 0", function()
      config.setup({ providers = { lsp = { settle_ms = 0 } } })
      local handle = fake_timer()
      install_clients({}, { result_at("file:///tmp/one.lua"), false })

      lsp_provider.definition(make_ctx(), function() end)

      assert.same({ config.get().providers.lsp.timeout_ms }, handle.starts)
    end)

    it("serves a repeated request from the cache until the buffer changes", function()
      local calls = { count = 0 }
      install_clients({}, { result_at("file:///tmp/one.lua") }, calls)
      local ctx = make_ctx()

      local first, second
      lsp_provider.definition(ctx, function(locations)
        first = locations
      end)
      lsp_provider.definition(ctx, function(locations)
        second = locations
      end)

      assert.equals(1, calls.count)
      assert.same(first, second)
      -- Each caller gets its own copy to modify.
      assert.is_not.equals(first[1], second[1])

      vim.api.nvim_buf_set_lines(ctx.bufnr, 0, 0, false, { "edit" })
      lsp_provider.definition(ctx, function() end)
      assert.equals(2, calls.count)
      vim.api.nvim_buf_set_lines(ctx.bufnr, 0, 1, false, {})
    end)

    it("does not cache results when cache_ttl_ms is 0", function()
      config.setup({ providers = { lsp = { cache_ttl_ms = 0 } } })
      local calls = { count = 0 }
      install_clients({}, { result_at("file:///tmp/one.lua") }, calls)

      lsp_provider.definition(make_ctx(), function() end)
      lsp_provider.definition(make_ctx(), function() end)

      assert.equals(2, calls.count)
    end)

    it("does not cache a result opened before every client answered", function()
      config.setup({ providers = { lsp = { settle_ms = 40 } } })
      local handle = fake_timer()
      local calls = { count = 0 }
      install_clients({}, { result_at("file:///tmp/one.lua"), false }, calls)

      local received
      lsp_provider.definition(make_ctx(), function(locations)
        received = locations
      end)
      handle._cb()
      vim.wait(100, function()
        return received ~= nil
      end)

      lsp_provider.definition(make_ctx(), function() end)
      assert.equals(4, calls.count)
    end)

    it("never settles past the timeout", function()
      config.setup({ providers = { lsp = { timeout_ms = 30, settle_ms = 1000 } } })
      local handle = fake_timer()
      install_clients({}, { result_at("file:///tmp/one.lua"), false })

      lsp_provider.definition(make_ctx(), function() end)

      assert.equals(30, handle.starts[1])
      assert.is_true(handle.starts[2] <= 30)
    end)

    it("does not cache a result when a client answered with an error", function()
      local calls = { count = 0 }
      vim.lsp.get_clients = function()
        return {
          {
            id = 1,
            request = function(_, _method, _params, handler)
              calls.count = calls.count + 1
              handler({ code = -32801, message = "content modified" }, nil)
            end,
          },
        }
      end

      lsp_provider.definition(make_ctx(), function() end)
      lsp_provider.definition(make_ctx(), function() end)

      assert.equals(2, calls.count)
    end)

    it("does not join a request sent before the cache was cleared", function()
      local handlers = {}
      local calls = { count = 0 }
      install_clients(handlers, { false }, calls)

      lsp_provider.definition(make_ctx(), function() end)
      require("peekstack.providers.lsp.cache").clear()
      lsp_provider.definition(make_ctx(), function() end)

      assert.equals(2, calls.count)
    end)

    it("clears the cache when a buffer is renamed", function()
      local calls = { count = 0 }
      install_clients({}, { result_at("file:///tmp/one.lua") }, calls)

      lsp_provider.definition(make_ctx(), function() end)
      vim.api.nvim_exec_autocmds("BufFilePost", {})
      lsp_provider.definition(make_ctx(), function() end)

      assert.equals(2, calls.count)
    end)

    it("joins a request in flight for the same position", function()
      local handlers = {}
      local calls = { count = 0 }
      install_clients(handlers, { false }, calls)

      local results = {}
      lsp_provider.definition(make_ctx(), function(locations)
        table.insert(results, locations)
      end)
      lsp_provider.definition(make_ctx(), function(locations)
        table.insert(results, locations)
      end)
      assert.equals(1, calls.count)

      handlers[1](nil, result_at("file:///tmp/one.lua"))
      assert.equals(2, #results)
      assert.same(results[1], results[2])
    end)

    it("drops results that arrive after the cache was cleared", function()
      local handlers = {}
      local calls = { count = 0 }
      install_clients(handlers, { false }, calls)

      lsp_provider.definition(make_ctx(), function() end)
      require("peekstack.providers.lsp.cache").clear()
      handlers[1](nil, result_at("file:///tmp/one.lua"))

      install_clients({}, { result_at("file:///tmp/one.lua") }, calls)
      lsp_provider.definition(make_ctx(), function() end)
      assert.equals(2, calls.count)
    end)
  end)

  it("waits for a client that is still initializing", function()
    local client = {
      id = 1,
      initialized = nil,
      request = function(_, _method, _params, handler)
        handler(nil, {
          uri = "file:///tmp/one.lua",
          range = { start = { line = 1, character = 2 }, ["end"] = { line = 1, character = 5 } },
        })
      end,
    }
    vim.lsp.get_clients = function(opts)
      if opts._uninitialized or client.initialized then
        return { client }
      end
      return {}
    end

    local received
    lsp_provider.definition(make_ctx(), function(locations)
      received = locations
    end)
    assert.is_nil(received)

    client.initialized = true
    vim.wait(500, function()
      return received ~= nil
    end)
    assert.equals(1, #received)
    assert.same({}, peekstack_notifications())
  end)

  describe("prefetch", function()
    ---@param calls { count: integer }
    local function install_client(calls)
      vim.lsp.get_clients = function()
        return {
          {
            id = 1,
            request = function(_, _method, _params, handler, _bufnr)
              calls.count = calls.count + 1
              handler(nil, {
                uri = "file:///tmp/one.lua",
                range = { start = { line = 1, character = 2 }, ["end"] = { line = 1, character = 5 } },
              })
            end,
          },
        }
      end
    end

    it("fills the cache so a peek at the same position does not ask again", function()
      config.setup({ providers = { lsp = { prefetch = { "lsp.definition" } } } })
      local calls = { count = 0 }
      install_client(calls)

      lsp_provider.prefetch()
      assert.equals(1, calls.count)

      local received
      lsp_provider.definition(require("peekstack.core.context").current(), function(locations)
        received = locations
      end)
      assert.equals(1, calls.count)
      assert.equals("file:///tmp/one.lua", received[1].uri)
    end)

    it("stays silent in a buffer without clients", function()
      config.setup({ providers = { lsp = { prefetch = { "lsp.definition" } } } })
      vim.lsp.get_clients = function()
        return {}
      end

      lsp_provider.prefetch()

      assert.same({}, peekstack_notifications())
    end)

    it("does nothing when the cache is disabled", function()
      config.setup({ providers = { lsp = { prefetch = { "lsp.definition" }, cache_ttl_ms = 0 } } })
      local calls = { count = 0 }
      install_client(calls)

      lsp_provider.prefetch()

      assert.equals(0, calls.count)
    end)

    it("prefetches on CursorHold only when providers are configured", function()
      local function hooks()
        return vim.api.nvim_get_autocmds({ group = "PeekstackLspPrefetch", event = "CursorHold" })
      end

      config.setup({ providers = { lsp = { prefetch = { "lsp.definition" } } } })
      lsp_provider.setup()
      assert.equals(1, #hooks())

      local calls = { count = 0 }
      install_client(calls)
      vim.api.nvim_exec_autocmds("CursorHold", {})
      assert.equals(1, calls.count)

      config.setup({})
      lsp_provider.setup()
      assert.equals(0, #hooks())
    end)
  end)
end)
