local stack = require("peekstack.core.stack")
local config = require("peekstack.config")
local events = require("peekstack.core.events")
local helpers = require("tests.helpers")

describe("stack.toggle", function()
  before_each(function()
    stack._reset()
    config.setup({})
    events.setup()
  end)

  after_each(function()
    local s = stack.current_stack()
    -- Restore visibility so windows can be closed normally
    if s.hidden then
      stack.toggle()
    end
    for i = #s.popups, 1, -1 do
      stack.close(s.popups[i].id)
    end
    stack._reset()
  end)

  it("returns false on empty stack", function()
    assert.is_false(stack.toggle())
    assert.is_false(stack.is_hidden())
  end)

  it("hides all popup windows", function()
    local loc = helpers.make_location()
    local m1 = stack.push(loc)
    local m2 = stack.push(loc)
    assert.is_not_nil(m1)
    assert.is_not_nil(m2)

    assert.is_true(stack.toggle())
    assert.is_true(stack.is_hidden())

    -- Windows stay alive but hidden, and popups remain in the stack
    local s = stack.current_stack()
    assert.equals(2, #s.popups)
    for _, item in ipairs(s.popups) do
      assert.is_true(vim.api.nvim_win_is_valid(item.winid))
      assert.is_true(vim.api.nvim_win_get_config(item.winid).hide)
    end
    assert.is_nil(stack.find_by_winid(vim.api.nvim_get_current_win()))
  end)

  it("restores popup windows on second toggle", function()
    local loc = helpers.make_location()
    local m1 = stack.push(loc)
    local m2 = stack.push(loc)
    assert.is_not_nil(m1)
    assert.is_not_nil(m2)

    -- Hide
    stack.toggle()
    assert.is_true(stack.is_hidden())

    -- Show
    assert.is_true(stack.toggle())
    assert.is_false(stack.is_hidden())

    local s = stack.current_stack()
    assert.equals(2, #s.popups)
    for _, item in ipairs(s.popups) do
      assert.is_not_nil(item.winid)
      assert.is_true(vim.api.nvim_win_is_valid(item.winid))
      assert.is_false(vim.api.nvim_win_get_config(item.winid).hide)
    end
  end)

  it("reuses the popup windows and buffers across a hide/show cycle", function()
    local loc = helpers.make_location()
    local m1 = stack.push(loc)
    local m2 = stack.push(loc)
    local before = { { m1.winid, m1.bufnr }, { m2.winid, m2.bufnr } }

    stack.toggle()
    stack.toggle()

    local s = stack.current_stack()
    assert.same(before, { { s.popups[1].winid, s.popups[1].bufnr }, { s.popups[2].winid, s.popups[2].bufnr } })
    assert.equals(m1, s.popups[1])
    assert.equals(m2, s.popups[2])
  end)

  it("reopens a popup whose window was closed while hidden", function()
    local loc = helpers.make_location()
    stack.push(loc)
    local m2 = stack.push(loc)
    stack.toggle()

    -- Closing the hidden window drops the popup like any closed popup.
    vim.api.nvim_win_close(m2.winid, true)
    assert.is_nil(stack.find_by_id(m2.id))

    stack.toggle()
    local s = stack.current_stack()
    assert.equals(1, #s.popups)
    assert.is_false(vim.api.nvim_win_get_config(s.popups[1].winid).hide)
  end)

  it("keeps popups hidden when the layout is recomputed", function()
    local loc = helpers.make_location()
    local m1 = stack.push(loc)
    stack.toggle()

    stack.reflow_all()

    assert.is_true(vim.api.nvim_win_get_config(m1.winid).hide)
  end)

  it("preserves popup ids across hide/show cycle", function()
    local loc = helpers.make_location()
    local m1 = stack.push(loc)
    local m2 = stack.push(loc)

    local id1 = m1.id
    local id2 = m2.id

    stack.toggle()
    stack.toggle()

    local s = stack.current_stack()
    assert.equals(id1, s.popups[1].id)
    assert.equals(id2, s.popups[2].id)
  end)

  it("returns to the popup entered outside peekstack after a hide/show cycle", function()
    local loc = helpers.make_location()
    local m1 = stack.push(loc)
    local m2 = stack.push(loc)
    assert.is_not_nil(m1)
    assert.is_not_nil(m2)
    assert.equals(m2.id, stack.focused_id())

    -- A plain window switch, as a mouse click or <C-w> motion would make.
    vim.api.nvim_set_current_win(m1.winid)
    assert.equals(m1.id, stack.focused_id())

    stack.toggle()
    stack.toggle()
    assert.equals(m1.winid, vim.api.nvim_get_current_win())
  end)

  it("keeps the focused popup when a quick peek is entered", function()
    config.setup({ ui = { quick_peek = { close_events = { "InsertEnter" } } } })
    events.setup()
    local root = vim.api.nvim_get_current_win()
    local loc = helpers.make_location()
    local m1 = stack.push(loc)
    assert.is_not_nil(m1)

    vim.api.nvim_set_current_win(root)
    local quick = stack.push(loc, { stack = false })
    assert.is_not_nil(quick)
    vim.api.nvim_set_current_win(root)
    vim.api.nvim_set_current_win(quick.winid)
    assert.equals(m1.id, stack.focused_id(root))

    vim.api.nvim_set_current_win(root)
    stack.close_ephemerals(root)
    stack.toggle()
    stack.toggle()
    assert.equals(m1.winid, vim.api.nvim_get_current_win())
  end)

  it("auto-shows when push is called while hidden", function()
    local loc = helpers.make_location()
    stack.push(loc)

    stack.toggle()
    assert.is_true(stack.is_hidden())

    -- Pushing should auto-show
    local m2 = stack.push(loc)
    assert.is_not_nil(m2)
    assert.is_false(stack.is_hidden())

    local s = stack.current_stack()
    assert.equals(2, #s.popups)
    for _, item in ipairs(s.popups) do
      assert.is_not_nil(item.winid)
      assert.is_true(vim.api.nvim_win_is_valid(item.winid))
    end
  end)

  it("close_all works while hidden", function()
    local loc = helpers.make_location()
    stack.push(loc)
    stack.push(loc)

    stack.toggle()
    assert.is_true(stack.is_hidden())

    stack.close_all()
    assert.is_false(stack.is_hidden())

    local s = stack.current_stack()
    assert.equals(0, #s.popups)
  end)

  it("reflow_all skips hidden stack without error", function()
    local loc = helpers.make_location()
    stack.push(loc)
    stack.push(loc)

    stack.toggle()
    assert.is_true(stack.is_hidden())

    assert.has_no.errors(function()
      stack.reflow_all()
    end)

    -- Popups should still be in the stack, still hidden
    local s = stack.current_stack()
    assert.equals(2, #s.popups)
    for _, item in ipairs(s.popups) do
      assert.is_true(vim.api.nvim_win_get_config(item.winid).hide)
    end
  end)

  it("close by id works after hide/show cycle", function()
    local loc = helpers.make_location()
    local m1 = stack.push(loc)
    local m2 = stack.push(loc)

    -- Hide then show
    stack.toggle()
    stack.toggle()

    -- close should find the popup by its original id
    assert.is_true(stack.close(m2.id))
    assert.is_true(stack.close(m1.id))

    local s = stack.current_stack()
    assert.equals(0, #s.popups)
  end)

  it("keymaps reference correct popup id after hide/show cycle", function()
    local loc = helpers.make_location()
    local m1 = stack.push(loc)
    local m2 = stack.push(loc)
    local first_id, second_id = m1.id, m2.id

    stack.toggle()
    stack.toggle()

    local s = stack.current_stack()
    assert.equals(2, #s.popups)
    local first, second = s.popups[1], s.popups[2]
    assert.equals(first_id, first.id)
    assert.equals(second_id, second.id)
    assert.equals(first_id, vim.b[first.bufnr].peekstack_popup_id)

    -- Press the configured close key in the first (non-top) popup.
    vim.api.nvim_set_current_win(first.winid)
    local close_key = vim.api.nvim_replace_termcodes(config.get().ui.keys.close, true, false, true)
    vim.api.nvim_feedkeys(close_key, "x", false)

    assert.is_false(vim.api.nvim_win_is_valid(first.winid))
    assert.is_nil(stack.find_by_id(first_id))
    assert.is_true(vim.api.nvim_win_is_valid(second.winid))
    assert.equals(second, stack.find_by_id(second_id))
    assert.same({ second }, stack.list())
  end)

  it("does not leak popups to history when hiding", function()
    local loc = helpers.make_location()
    stack.push(loc)
    stack.push(loc)

    local history_before = #stack.history_list()
    stack.toggle()
    local history_after = #stack.history_list()

    assert.equals(history_before, history_after)
  end)

  it("removes a source popup's diagnostic decorations while hidden", function()
    local path = vim.fn.tempname() .. ".txt"
    vim.fn.writefile({ "alpha", "beta" }, path)
    local model = stack.push({
      uri = vim.uri_from_fname(path),
      range = { start = { line = 1, character = 0 }, ["end"] = { line = 1, character = 4 } },
      provider = "diagnostics.under_cursor",
      text = "broken",
      kind = vim.diagnostic.severity.ERROR,
    }, { buffer_mode = "source" })
    local ns = vim.api.nvim_create_namespace("peekstack_diagnostics")
    local function marks()
      return #vim.api.nvim_buf_get_extmarks(model.bufnr, ns, 0, -1, {})
    end
    assert.is_true(marks() > 0)

    stack.toggle()
    assert.equals(0, marks())

    stack.toggle()
    assert.is_true(marks() > 0)
    vim.fn.delete(path)
  end)
end)
