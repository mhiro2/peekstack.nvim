local config = require("peekstack.config")

describe("config", function()
  local original_notify = nil
  local notifications = {}

  -- Reset config before each test
  before_each(function()
    notifications = {}
    original_notify = vim.notify
    vim.notify = function(msg, level)
      table.insert(notifications, { msg = msg, level = level })
    end
    config.setup({})
  end)

  after_each(function()
    vim.notify = original_notify
  end)

  describe("setup", function()
    it("returns defaults when called with no arguments", function()
      local cfg = config.setup()
      assert.equals("builtin", cfg.picker.backend)
      assert.equals("stack", cfg.ui.layout.style)
      assert.equals(true, cfg.ui.feedback.highlight_origin_on_close)
      assert.equals(false, cfg.persist.enabled)
    end)

    it("returns defaults when called with empty table", function()
      local cfg = config.setup({})
      assert.equals("builtin", cfg.picker.backend)
    end)

    it("merges user options with defaults", function()
      local cfg = config.setup({
        picker = { backend = "telescope" },
        persist = { enabled = true },
      })
      assert.equals("telescope", cfg.picker.backend)
      assert.equals(true, cfg.persist.enabled)
      assert.equals(1, cfg.picker.builtin.preview_lines) -- default preserved
    end)

    it("deeply merges nested tables", function()
      local cfg = config.setup({
        ui = {
          keys = { close = "x" },
        },
      })
      assert.equals("x", cfg.ui.keys.close)
      assert.equals("<C-j>", cfg.ui.keys.focus_next) -- default preserved
    end)

    it("config.get() returns the same config after setup", function()
      config.setup({ picker = { backend = "telescope" } })
      assert.equals("telescope", config.get().picker.backend)
    end)

    it("does not mutate defaults on subsequent setup calls", function()
      config.setup({ picker = { backend = "telescope" } })
      config.setup({})
      assert.equals("builtin", config.get().picker.backend)
    end)

    it("falls back to defaults when opts is not a table", function()
      local function has_message(pattern)
        for _, item in ipairs(notifications) do
          if tostring(item.msg):find(pattern, 1, true) then
            return true
          end
        end
        return false
      end

      for _, value in ipairs({ true, false, "string", 42 }) do
        notifications = {}
        local ok, cfg = pcall(config.setup, value)
        assert.is_true(ok, "setup(" .. type(value) .. ") should not error")
        assert.is_true(has_message("setup(opts) expects a table"))
        assert.equals("builtin", cfg.picker.backend)
        assert.equals(false, cfg.persist.enabled)
      end
    end)
  end)

  describe("defaults", function()
    it("has expected default key bindings", function()
      local keys = config.defaults.ui.keys
      assert.equals("q", keys.close)
      assert.equals("<C-j>", keys.focus_next)
      assert.equals("<C-k>", keys.focus_prev)
      assert.equals("<C-x>", keys.promote_split)
      assert.equals("<C-v>", keys.promote_vsplit)
      assert.equals("<C-t>", keys.promote_tab)
    end)

    it("has expected provider defaults", function()
      local providers = config.defaults.providers
      assert.is_true(providers.lsp.enable)
      assert.is_true(providers.diagnostics.enable)
      assert.is_true(providers.file.enable)
      assert.is_false(providers.marks.enable)
      assert.equals("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ", providers.marks.include)
      assert.is_false(providers.marks.include_special)
    end)

    it("has promote close_popup default", function()
      assert.is_true(config.defaults.ui.promote.close_popup)
    end)

    it("has popup editable default", function()
      assert.is_false(config.defaults.ui.popup.editable)
    end)

    it("has popup buffer_mode default", function()
      assert.equals("copy", config.defaults.ui.popup.buffer_mode)
    end)

    it("has popup source defaults", function()
      local source = config.defaults.ui.popup.source
      assert.is_true(source.prevent_auto_close_if_modified)
      assert.is_true(source.confirm_on_close)
    end)

    it("has popup history defaults", function()
      local history = config.defaults.ui.popup.history
      assert.equals(50, history.max_items)
      assert.equals("top", history.restore_position)
    end)

    it("has path display defaults", function()
      local path = config.defaults.ui.path
      assert.equals("repo", path.base)
      assert.equals(80, path.max_width)
    end)

    it("has stack view defaults", function()
      local stack_view = config.defaults.ui.stack_view
      assert.equals("right", stack_view.position)
    end)

    it("has persist auto defaults", function()
      local auto = config.defaults.persist.auto
      assert.is_false(auto.enabled)
      assert.equals("auto", auto.session_name)
      assert.is_true(auto.restore)
      assert.is_true(auto.save)
      assert.is_true(auto.restore_if_empty)
      assert.equals(1000, auto.debounce_ms)
      assert.is_true(auto.save_on_leave)
    end)
  end)

  describe("validation", function()
    local function has_message(pattern)
      for _, item in ipairs(notifications) do
        if item.msg:find(pattern, 1, true) then
          return true
        end
      end
      return false
    end

    it("falls back on invalid keymap types", function()
      local cfg = config.setup({
        ui = {
          keys = {
            close = 123,
            focus_next = false,
          },
        },
      })
      assert.is_true(has_message("ui.keys.close"))
      assert.is_true(has_message("ui.keys.focus_next"))
      assert.equals("q", cfg.ui.keys.close)
      assert.equals("<C-j>", cfg.ui.keys.focus_next)
    end)

    it("falls back on invalid layout values", function()
      local defaults = config.defaults.ui.layout
      local cfg = config.setup({
        ui = {
          layout = {
            max_ratio = 2,
            min_size = { w = -1, h = 0 },
            shrink = { w = -2, h = "x" },
            offset = { row = -1, col = "x" },
          },
        },
      })
      assert.is_true(has_message("ui.layout.max_ratio"))
      assert.is_true(has_message("ui.layout.min_size.w"))
      assert.is_true(has_message("ui.layout.min_size.h"))
      assert.is_true(has_message("ui.layout.shrink.w"))
      assert.is_true(has_message("ui.layout.shrink.h"))
      assert.is_true(has_message("ui.layout.offset.row"))
      assert.is_true(has_message("ui.layout.offset.col"))
      assert.equals(defaults.max_ratio, cfg.ui.layout.max_ratio)
      assert.equals(defaults.min_size.w, cfg.ui.layout.min_size.w)
      assert.equals(defaults.min_size.h, cfg.ui.layout.min_size.h)
      assert.equals(defaults.shrink.w, cfg.ui.layout.shrink.w)
      assert.equals(defaults.shrink.h, cfg.ui.layout.shrink.h)
      assert.equals(defaults.offset.row, cfg.ui.layout.offset.row)
      assert.equals(defaults.offset.col, cfg.ui.layout.offset.col)
    end)

    it("falls back on invalid inline preview config", function()
      local cfg = config.setup({
        ui = {
          inline_preview = {
            enabled = "yes",
            max_lines = "10",
            hl_group = 123,
            close_events = "CursorMoved",
          },
        },
      })
      assert.is_true(has_message("ui.inline_preview.enabled"))
      assert.is_true(has_message("ui.inline_preview.max_lines"))
      assert.is_true(has_message("ui.inline_preview.hl_group"))
      assert.is_true(has_message("ui.inline_preview.close_events"))
      assert.equals(config.defaults.ui.inline_preview.enabled, cfg.ui.inline_preview.enabled)
      assert.equals(config.defaults.ui.inline_preview.max_lines, cfg.ui.inline_preview.max_lines)
      assert.equals(config.defaults.ui.inline_preview.hl_group, cfg.ui.inline_preview.hl_group)
      assert.same(config.defaults.ui.inline_preview.close_events, cfg.ui.inline_preview.close_events)
    end)

    it("warns on invalid quick peek config", function()
      local cfg = config.setup({
        ui = {
          quick_peek = {
            close_events = { 1, 2 },
          },
        },
      })
      assert.is_true(has_message("ui.quick_peek.close_events"))
      assert.same(config.defaults.ui.quick_peek.close_events, cfg.ui.quick_peek.close_events)
    end)

    it("sanitizes mixed quick peek close_events values", function()
      local cfg = config.setup({
        ui = {
          quick_peek = {
            close_events = { "CursorMoved", 1, "", "InsertEnter" },
          },
        },
      })

      assert.is_true(has_message("ui.quick_peek.close_events"))
      assert.same({ "CursorMoved", "InsertEnter" }, cfg.ui.quick_peek.close_events)
    end)

    it("drops unknown autocmd event names from close_events", function()
      local cfg = config.setup({
        ui = {
          quick_peek = {
            close_events = { "CursorMoveed", "InsertEnter" },
          },
        },
      })

      assert.is_true(has_message("ui.quick_peek.close_events contains unknown autocmd events: CursorMoveed"))
      assert.same({ "InsertEnter" }, cfg.ui.quick_peek.close_events)
    end)

    it("falls back to defaults when every close_events entry is unknown", function()
      local cfg = config.setup({
        ui = {
          inline_preview = {
            close_events = { "NoSuchEvent" },
          },
        },
      })

      assert.same(config.defaults.ui.inline_preview.close_events, cfg.ui.inline_preview.close_events)
    end)

    it("restores top-level sections replaced with non-table values", function()
      local cfg = config.setup({
        ui = false,
        picker = "telescope",
        providers = 1,
        persist = true,
      })

      assert.is_true(has_message("ui must be a table, got boolean"))
      assert.is_true(has_message("picker must be a table, got string"))
      assert.is_true(has_message("providers must be a table, got number"))
      assert.is_true(has_message("persist must be a table, got boolean"))
      assert.same(config.defaults.ui, cfg.ui)
      assert.same(config.defaults.picker, cfg.picker)
      assert.same(config.defaults.providers, cfg.providers)
      assert.same(config.defaults.persist, cfg.persist)
    end)

    it("falls back when quick peek close_events is empty", function()
      local cfg = config.setup({
        ui = {
          quick_peek = {
            close_events = {},
          },
        },
      })

      assert.is_true(has_message("ui.quick_peek.close_events"))
      assert.same(config.defaults.ui.quick_peek.close_events, cfg.ui.quick_peek.close_events)
    end)

    it("warns on invalid path config", function()
      local cfg = config.setup({
        ui = {
          path = {
            base = "unknown",
            max_width = -1,
          },
        },
      })
      assert.is_true(has_message("ui.path.base"))
      assert.is_true(has_message("ui.path.max_width"))
      assert.equals("repo", cfg.ui.path.base)
      assert.equals(80, cfg.ui.path.max_width)
    end)

    it("falls back when ui.path.max_width has invalid type", function()
      local cfg = config.setup({
        ui = {
          path = {
            max_width = "wide",
          },
        },
      })
      assert.is_true(has_message("ui.path.max_width must be an integer, got string"))
      assert.equals(config.defaults.ui.path.max_width, cfg.ui.path.max_width)
    end)

    it("falls back on invalid stack view position", function()
      local cfg = config.setup({
        ui = {
          stack_view = {
            position = "center",
          },
        },
      })
      assert.is_true(has_message("ui.stack_view.position"))
      assert.equals("right", cfg.ui.stack_view.position)
    end)

    it("warns on invalid persist session config", function()
      local cfg = config.setup({
        persist = {
          session = {
            default_name = 1,
            prompt_if_missing = "yes",
          },
        },
      })
      assert.is_true(has_message("persist.session.default_name"))
      assert.is_true(has_message("persist.session.prompt_if_missing"))
      assert.equals(config.defaults.persist.session.default_name, cfg.persist.session.default_name)
      assert.equals(config.defaults.persist.session.prompt_if_missing, cfg.persist.session.prompt_if_missing)
    end)

    it("warns on invalid persist auto config", function()
      local cfg = config.setup({
        persist = {
          auto = {
            enabled = "yes",
            session_name = 1,
            restore = "true",
            save = 1,
            restore_if_empty = "no",
            debounce_ms = "fast",
            save_on_leave = "maybe",
          },
        },
      })
      assert.is_true(has_message("persist.auto.enabled"))
      assert.is_true(has_message("persist.auto.session_name"))
      assert.is_true(has_message("persist.auto.restore"))
      assert.is_true(has_message("persist.auto.save"))
      assert.is_true(has_message("persist.auto.restore_if_empty"))
      assert.is_true(has_message("persist.auto.debounce_ms"))
      assert.is_true(has_message("persist.auto.save_on_leave"))
      assert.equals(config.defaults.persist.auto.enabled, cfg.persist.auto.enabled)
      assert.equals(config.defaults.persist.auto.session_name, cfg.persist.auto.session_name)
      assert.equals(config.defaults.persist.auto.restore, cfg.persist.auto.restore)
      assert.equals(config.defaults.persist.auto.save, cfg.persist.auto.save)
      assert.equals(config.defaults.persist.auto.restore_if_empty, cfg.persist.auto.restore_if_empty)
      assert.equals(config.defaults.persist.auto.debounce_ms, cfg.persist.auto.debounce_ms)
      assert.equals(config.defaults.persist.auto.save_on_leave, cfg.persist.auto.save_on_leave)
    end)

    it("falls back on invalid buffer_mode", function()
      local cfg = config.setup({
        ui = { popup = { buffer_mode = "invalid" } },
      })
      assert.is_true(has_message("ui.popup.buffer_mode"))
      assert.equals("copy", cfg.ui.popup.buffer_mode)
    end)

    it("accepts valid buffer_mode values", function()
      local cfg = config.setup({
        ui = { popup = { buffer_mode = "source" } },
      })
      assert.equals("source", cfg.ui.popup.buffer_mode)
    end)

    it("warns on invalid source config types", function()
      local cfg = config.setup({
        ui = {
          popup = {
            source = {
              prevent_auto_close_if_modified = "yes",
              confirm_on_close = 1,
            },
          },
        },
      })
      assert.is_true(has_message("ui.popup.source.prevent_auto_close_if_modified"))
      assert.is_true(has_message("ui.popup.source.confirm_on_close"))
      assert.equals(
        config.defaults.ui.popup.source.prevent_auto_close_if_modified,
        cfg.ui.popup.source.prevent_auto_close_if_modified
      )
      assert.equals(config.defaults.ui.popup.source.confirm_on_close, cfg.ui.popup.source.confirm_on_close)
    end)

    it("falls back on invalid validate_type targets", function()
      local cfg = config.setup({
        ui = {
          popup = {
            editable = "yes",
          },
          title = {
            icons = {
              enabled = "yes",
            },
          },
        },
        providers = {
          marks = {
            include = 1,
            include_special = "no",
          },
        },
      })
      assert.equals(config.defaults.ui.popup.editable, cfg.ui.popup.editable)
      assert.equals(config.defaults.ui.title.icons.enabled, cfg.ui.title.icons.enabled)
      assert.equals(config.defaults.providers.marks.include, cfg.providers.marks.include)
      assert.equals(config.defaults.providers.marks.include_special, cfg.providers.marks.include_special)
    end)

    it("falls back on invalid history config types", function()
      local cfg = config.setup({
        ui = {
          popup = {
            history = {
              max_items = "fifty",
            },
          },
        },
      })
      assert.is_true(has_message("ui.popup.history.max_items"))
      assert.equals(config.defaults.ui.popup.history.max_items, cfg.ui.popup.history.max_items)
    end)

    it("falls back on invalid persist max_items", function()
      local cfg = config.setup({
        persist = {
          max_items = "many",
        },
      })
      assert.is_true(has_message("persist.max_items"))
      assert.equals(config.defaults.persist.max_items, cfg.persist.max_items)
    end)

    it("falls back when persist max_items is less than 1", function()
      local cfg = config.setup({
        persist = {
          max_items = 0,
        },
      })
      assert.is_true(has_message("persist.max_items"))
      assert.equals(config.defaults.persist.max_items, cfg.persist.max_items)
    end)

    it("rejects non-integer counts, sizes and durations", function()
      for _, value in ipairs({ 1.5, 0 / 0, math.huge, -math.huge }) do
        notifications = {}
        local cfg = config.setup({
          ui = {
            path = { max_width = value },
            popup = { history = { max_items = value }, auto_close = { idle_ms = value } },
            layout = { zindex_base = value, offset = { row = value } },
          },
          picker = { builtin = { preview_lines = value } },
          persist = { max_items = value, auto = { debounce_ms = value } },
        })
        local label = tostring(value)
        assert.is_true(has_message("persist.max_items must be an integer, got " .. label), label)
        assert.is_true(has_message("Falling back to " .. config.defaults.persist.max_items), label)
        assert.equals(config.defaults.persist.max_items, cfg.persist.max_items)
        assert.equals(config.defaults.persist.auto.debounce_ms, cfg.persist.auto.debounce_ms)
        assert.equals(config.defaults.ui.path.max_width, cfg.ui.path.max_width)
        assert.equals(config.defaults.ui.popup.history.max_items, cfg.ui.popup.history.max_items)
        assert.equals(config.defaults.ui.popup.auto_close.idle_ms, cfg.ui.popup.auto_close.idle_ms)
        assert.equals(config.defaults.ui.layout.zindex_base, cfg.ui.layout.zindex_base)
        assert.equals(config.defaults.ui.layout.offset.row, cfg.ui.layout.offset.row)
        assert.equals(config.defaults.picker.builtin.preview_lines, cfg.picker.builtin.preview_lines)
      end
    end)

    it("accepts integer bounds and integral floats", function()
      local cfg = config.setup({
        ui = { path = { max_width = 0 } },
        persist = { max_items = 1, auto = { debounce_ms = 600000 } },
      })
      assert.equals(0, cfg.ui.path.max_width)
      assert.equals(1, cfg.persist.max_items)
      assert.equals(600000, cfg.persist.auto.debounce_ms)

      cfg = config.setup({ persist = { max_items = 3.0, auto = { debounce_ms = 600001 } } })
      assert.equals(3, cfg.persist.max_items)
      assert.is_true(has_message("persist.auto.debounce_ms must be <= 600000, got 600001. Falling back to 1000"))
    end)

    it("rejects NaN and out-of-range ratios", function()
      for _, value in ipairs({ 0 / 0, 0, 1.5, math.huge }) do
        local cfg = config.setup({ ui = { layout = { max_ratio = value } } })
        assert.equals(config.defaults.ui.layout.max_ratio, cfg.ui.layout.max_ratio, tostring(value))
      end
      assert.equals(1, config.setup({ ui = { layout = { max_ratio = 1 } } }).ui.layout.max_ratio)
    end)

    it("falls back on invalid restore_position", function()
      local cfg = config.setup({
        ui = { popup = { history = { restore_position = "invalid" } } },
      })
      assert.is_true(has_message("ui.popup.history.restore_position"))
      assert.equals("top", cfg.ui.popup.history.restore_position)
    end)

    it("merges popup source and history with defaults", function()
      local cfg = config.setup({
        ui = {
          popup = {
            source = { confirm_on_close = false },
            history = { max_items = 100 },
          },
        },
      })
      assert.is_false(cfg.ui.popup.source.confirm_on_close)
      assert.is_true(cfg.ui.popup.source.prevent_auto_close_if_modified) -- default preserved
      assert.equals(100, cfg.ui.popup.history.max_items)
      assert.equals("top", cfg.ui.popup.history.restore_position) -- default preserved
    end)

    it("falls back when ui.title.icons is not a table", function()
      local cfg = config.setup({
        ui = { title = { icons = true } },
      })
      assert.is_true(has_message("ui.title.icons must be a table"))
      assert.equals("table", type(cfg.ui.title.icons))
      assert.is_true(cfg.ui.title.icons.enabled)
    end)

    it("keeps validating ui.title.context after falling back on ui.title.icons", function()
      local cfg = config.setup({
        ui = { title = { icons = false, context = true } },
      })
      assert.is_true(has_message("ui.title.icons must be a table"))
      assert.is_true(has_message("ui.title.context"))
      assert.equals("table", type(cfg.ui.title.icons))
      assert.equals("table", type(cfg.ui.title.context))
      assert.same(config.defaults.ui.title.context, cfg.ui.title.context)
    end)

    it("falls back when ui.title.icons.map is not a table", function()
      local cfg = config.setup({
        ui = { title = { icons = { enabled = true, map = "invalid" } } },
      })
      assert.is_true(has_message("ui.title.icons.map must be a table"))
      assert.equals("table", type(cfg.ui.title.icons.map))
    end)

    it("drops invalid entries from ui.title.icons.map", function()
      local cfg = config.setup({
        ui = {
          title = {
            icons = {
              map = {
                lsp = " ",
                diagnostics = 42,
                grep = false,
              },
            },
          },
        },
      })
      assert.is_true(has_message("ui.title.icons.map[diagnostics]"))
      assert.is_true(has_message("ui.title.icons.map[grep]"))
      assert.equals(" ", cfg.ui.title.icons.map.lsp)
      assert.is_nil(cfg.ui.title.icons.map.diagnostics)
      assert.is_nil(cfg.ui.title.icons.map.grep)
    end)

    it("falls back when ui.title.context.node_types is not a table", function()
      local cfg = config.setup({
        ui = { title = { context = { node_types = "invalid" } } },
      })
      assert.is_true(has_message("ui.title.context.node_types must be a table"))
      assert.same(config.defaults.ui.title.context.node_types, cfg.ui.title.context.node_types)
    end)

    it("sanitizes invalid entries inside ui.title.context.node_types", function()
      local cfg = config.setup({
        ui = {
          title = {
            context = {
              node_types = {
                lua = { "function_declaration", "", 42, "method_declaration" },
                python = "function_definition",
              },
            },
          },
        },
      })
      assert.same({ "function_declaration", "method_declaration" }, cfg.ui.title.context.node_types.lua)
      assert.is_nil(cfg.ui.title.context.node_types.python)
      assert.is_true(has_message('ui.title.context.node_types["lua"]'))
      assert.is_true(has_message('ui.title.context.node_types["python"]'))
    end)

    it("drops ui.title.context.node_types entries that become empty after sanitize", function()
      local cfg = config.setup({
        ui = {
          title = {
            context = {
              node_types = {
                lua = { 1, "" },
              },
            },
          },
        },
      })
      assert.is_nil(cfg.ui.title.context.node_types.lua)
    end)

    it("warns and drops non-string keys inside ui.title.context.node_types", function()
      local cfg = config.setup({
        ui = {
          title = {
            context = {
              node_types = {
                [true] = { "function_declaration" },
                lua = { "function_declaration" },
              },
            },
          },
        },
      })
      assert.is_true(has_message("ui.title.context.node_types has non-string key"))
      assert.is_nil(cfg.ui.title.context.node_types[true])
      assert.same({ "function_declaration" }, cfg.ui.title.context.node_types.lua)
    end)

    it("falls back on invalid ui.layout.zindex_base", function()
      local cfg = config.setup({
        ui = { layout = { zindex_base = 0 } },
      })
      assert.is_true(has_message("ui.layout.zindex_base"))
      assert.equals(config.defaults.ui.layout.zindex_base, cfg.ui.layout.zindex_base)

      cfg = config.setup({
        ui = { layout = { zindex_base = "high" } },
      })
      assert.is_true(has_message("ui.layout.zindex_base"))
      assert.equals(config.defaults.ui.layout.zindex_base, cfg.ui.layout.zindex_base)
    end)

    it("falls back on invalid picker.builtin.preview_lines", function()
      local cfg = config.setup({
        picker = { builtin = { preview_lines = -1 } },
      })
      assert.is_true(has_message("picker.builtin.preview_lines"))
      assert.equals(config.defaults.picker.builtin.preview_lines, cfg.picker.builtin.preview_lines)

      cfg = config.setup({
        picker = { builtin = { preview_lines = "many" } },
      })
      assert.is_true(has_message("picker.builtin.preview_lines"))
      assert.equals(config.defaults.picker.builtin.preview_lines, cfg.picker.builtin.preview_lines)
    end)

    it("falls back when persist.auto.debounce_ms is out of range", function()
      local cfg = config.setup({
        persist = { auto = { debounce_ms = -1 } },
      })
      assert.is_true(has_message("persist.auto.debounce_ms"))
      assert.equals(config.defaults.persist.auto.debounce_ms, cfg.persist.auto.debounce_ms)

      cfg = config.setup({
        persist = { auto = { debounce_ms = 999999999 } },
      })
      assert.is_true(has_message("persist.auto.debounce_ms"))
      assert.equals(config.defaults.persist.auto.debounce_ms, cfg.persist.auto.debounce_ms)
    end)

    it("falls back on invalid auto_close config", function()
      local cfg = config.setup({
        ui = {
          popup = {
            auto_close = {
              enabled = "yes",
              idle_ms = "slow",
              check_interval_ms = false,
              ignore_pinned = 0,
            },
          },
        },
      })
      assert.is_true(has_message("ui.popup.auto_close.enabled"))
      assert.is_true(has_message("ui.popup.auto_close.idle_ms"))
      assert.is_true(has_message("ui.popup.auto_close.check_interval_ms"))
      assert.is_true(has_message("ui.popup.auto_close.ignore_pinned"))
      assert.equals(config.defaults.ui.popup.auto_close.enabled, cfg.ui.popup.auto_close.enabled)
      assert.equals(config.defaults.ui.popup.auto_close.idle_ms, cfg.ui.popup.auto_close.idle_ms)
      assert.equals(config.defaults.ui.popup.auto_close.check_interval_ms, cfg.ui.popup.auto_close.check_interval_ms)
      assert.equals(config.defaults.ui.popup.auto_close.ignore_pinned, cfg.ui.popup.auto_close.ignore_pinned)
    end)

    it("falls back on invalid feedback config", function()
      local cfg = config.setup({
        ui = {
          feedback = {
            highlight_origin_on_close = "yes",
          },
        },
      })
      assert.is_true(has_message("ui.feedback.highlight_origin_on_close"))
      assert.equals(config.defaults.ui.feedback.highlight_origin_on_close, cfg.ui.feedback.highlight_origin_on_close)
    end)

    it("falls back on invalid promote config", function()
      local cfg = config.setup({
        ui = {
          promote = {
            close_popup = "yes",
          },
        },
      })
      assert.is_true(has_message("ui.promote.close_popup"))
      assert.equals(config.defaults.ui.promote.close_popup, cfg.ui.promote.close_popup)
    end)

    it("falls back on invalid provider enable config", function()
      local cfg = config.setup({
        providers = {
          lsp = { enable = "yes" },
          diagnostics = { enable = 1 },
          file = { enable = "true" },
          marks = { enable = "no" },
        },
      })
      assert.is_true(has_message("providers.lsp.enable"))
      assert.is_true(has_message("providers.diagnostics.enable"))
      assert.is_true(has_message("providers.file.enable"))
      assert.is_true(has_message("providers.marks.enable"))
      assert.equals(config.defaults.providers.lsp.enable, cfg.providers.lsp.enable)
      assert.equals(config.defaults.providers.diagnostics.enable, cfg.providers.diagnostics.enable)
      assert.equals(config.defaults.providers.file.enable, cfg.providers.file.enable)
      assert.equals(config.defaults.providers.marks.enable, cfg.providers.marks.enable)
    end)

    it("falls back on invalid lsp request timings", function()
      local cfg = config.setup({
        providers = {
          lsp = { timeout_ms = 0, settle_ms = -1, cache_ttl_ms = 1.5 },
        },
      })
      assert.is_true(has_message("providers.lsp.timeout_ms"))
      assert.is_true(has_message("providers.lsp.settle_ms"))
      assert.is_true(has_message("providers.lsp.cache_ttl_ms"))
      assert.equals(config.defaults.providers.lsp.timeout_ms, cfg.providers.lsp.timeout_ms)
      assert.equals(config.defaults.providers.lsp.settle_ms, cfg.providers.lsp.settle_ms)
      assert.equals(config.defaults.providers.lsp.cache_ttl_ms, cfg.providers.lsp.cache_ttl_ms)
    end)

    it("keeps only known providers in lsp.prefetch", function()
      local cfg = config.setup({
        providers = { lsp = { prefetch = { "lsp.definition", "grep.search" } } },
      })
      assert.is_true(has_message("providers.lsp.prefetch contains unknown providers: grep.search"))
      assert.same({ "lsp.definition" }, cfg.providers.lsp.prefetch)

      cfg = config.setup({ providers = { lsp = { prefetch = "lsp.definition" } } })
      assert.is_true(has_message("providers.lsp.prefetch must be a list"))
      assert.same({}, cfg.providers.lsp.prefetch)
    end)

    it("falls back on invalid persist.enabled", function()
      local cfg = config.setup({
        persist = {
          enabled = "yes",
        },
      })
      assert.is_true(has_message("persist.enabled"))
      assert.equals(config.defaults.persist.enabled, cfg.persist.enabled)
    end)

    it("falls back on invalid title top-level fields", function()
      local cfg = config.setup({
        ui = {
          title = {
            enabled = "yes",
            format = 123,
          },
        },
      })
      assert.is_true(has_message("ui.title.enabled"))
      assert.is_true(has_message("ui.title.format"))
      assert.equals(config.defaults.ui.title.enabled, cfg.ui.title.enabled)
      assert.equals(config.defaults.ui.title.format, cfg.ui.title.format)
    end)

    it("falls back on invalid title context config", function()
      local cfg = config.setup({
        ui = {
          title = {
            context = {
              enabled = "yes",
              max_depth = "deep",
              separator = 123,
            },
          },
        },
      })
      assert.is_true(has_message("ui.title.context.enabled"))
      assert.is_true(has_message("ui.title.context.max_depth"))
      assert.is_true(has_message("ui.title.context.separator"))
      assert.equals(config.defaults.ui.title.context.enabled, cfg.ui.title.context.enabled)
      assert.equals(config.defaults.ui.title.context.max_depth, cfg.ui.title.context.max_depth)
      assert.equals(config.defaults.ui.title.context.separator, cfg.ui.title.context.separator)
    end)

    it("has icons enabled by default", function()
      local cfg = config.setup({})
      assert.is_true(cfg.ui.title.icons.enabled)
      assert.equals("table", type(cfg.ui.title.icons.map))
      assert.is_not_nil(cfg.ui.title.icons.map.lsp)
    end)

    it("falls back when subsection is a scalar instead of a table", function()
      local cfg = config.setup({
        ui = {
          feedback = false,
          promote = "no",
          popup = {
            auto_close = true,
            source = 1,
            history = false,
          },
          title = {
            context = false,
          },
        },
        providers = {
          lsp = false,
          marks = true,
        },
        persist = {
          session = "default",
          auto = 1,
        },
      })

      assert.is_true(has_message("ui.feedback must be a table"))
      assert.equals("table", type(cfg.ui.feedback))
      assert.equals(config.defaults.ui.feedback.highlight_origin_on_close, cfg.ui.feedback.highlight_origin_on_close)

      assert.is_true(has_message("ui.promote must be a table"))
      assert.equals("table", type(cfg.ui.promote))
      assert.equals(config.defaults.ui.promote.close_popup, cfg.ui.promote.close_popup)

      assert.is_true(has_message("ui.popup.auto_close must be a table"))
      assert.equals("table", type(cfg.ui.popup.auto_close))
      assert.equals(config.defaults.ui.popup.auto_close.enabled, cfg.ui.popup.auto_close.enabled)

      assert.is_true(has_message("ui.popup.source must be a table"))
      assert.equals("table", type(cfg.ui.popup.source))

      assert.is_true(has_message("ui.popup.history must be a table"))
      assert.equals("table", type(cfg.ui.popup.history))

      assert.is_true(has_message("ui.title.context must be a table"))
      assert.equals("table", type(cfg.ui.title.context))

      assert.is_true(has_message("providers.lsp must be a table"))
      assert.equals("table", type(cfg.providers.lsp))
      assert.equals(config.defaults.providers.lsp.enable, cfg.providers.lsp.enable)

      assert.is_true(has_message("providers.marks must be a table"))
      assert.equals("table", type(cfg.providers.marks))
      assert.equals(config.defaults.providers.marks.enable, cfg.providers.marks.enable)

      assert.is_true(has_message("persist.session must be a table"))
      assert.equals("table", type(cfg.persist.session))

      assert.is_true(has_message("persist.auto must be a table, got number. Falling back to defaults"))
      assert.same(config.defaults.persist.auto, cfg.persist.auto)
    end)

    describe("unknown keys", function()
      it("warns on an unknown top-level key", function()
        config.setup({ unknown_top = true })
        assert.is_true(has_message("Unknown config key"))
        assert.is_true(has_message("unknown_top"))
      end)

      it("warns on a mistyped nested section key", function()
        config.setup({ ui = { popups = { editable = true } } })
        assert.is_true(has_message("ui.popups"))
      end)

      it("warns on a mistyped keymap action name", function()
        config.setup({ ui = { keys = { focus_nxt = "<C-n>" } } })
        assert.is_true(has_message("ui.keys.focus_nxt"))
      end)

      it("does not warn for valid config", function()
        config.setup({
          ui = { popup = { editable = true }, keys = { close = "x" } },
          picker = { backend = "telescope", builtin = { preview_lines = 3 } },
          providers = { marks = { enable = true } },
          persist = { enabled = true, auto = { enabled = true } },
        })
        assert.is_false(has_message("Unknown config key"))
      end)

      it("allows custom provider icons in ui.title.icons.map", function()
        config.setup({
          ui = { title = { icons = { map = { custom_provider = "" } } } },
        })
        assert.is_false(has_message("Unknown config key"))
      end)

      it("allows custom filetypes in ui.title.context.node_types", function()
        config.setup({
          ui = { title = { context = { node_types = { mylang = { "func" } } } } },
        })
        assert.is_false(has_message("Unknown config key"))
      end)

      it("does not flag extended close_events list entries", function()
        config.setup({
          ui = {
            inline_preview = {
              close_events = { "CursorMoved", "InsertEnter", "BufLeave", "WinLeave", "FocusLost" },
            },
          },
        })
        assert.is_false(has_message("Unknown config key"))
      end)
    end)
  end)
end)
