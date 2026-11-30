local state = require("peekstack.core.stack.state")
local common = require("peekstack.core.stack.common")

local M = {}

local layout
local function deps()
  if not layout then
    layout = require("peekstack.core.layout")
  end
end

---@param winid? integer
function M.reflow(winid)
  deps()
  layout.reflow(state.ensure_stack(winid))
end

function M.reflow_all()
  deps()
  for _, stack in pairs(state.stacks) do
    layout.reflow(stack)
  end
end

---Hide or reveal a popup window in place. Returns false when the popup has
---no live window.
---@param item PeekstackPopupModel
---@param hidden boolean
---@return boolean
local function set_window_hidden(item, hidden)
  if not (item.winid and vim.api.nvim_win_is_valid(item.winid)) then
    return false
  end
  pcall(vim.api.nvim_win_set_config, item.winid, { hide = hidden })
  return true
end

---Hide a stack by hiding its popup windows. The windows, buffers and
---decorations stay alive, so showing the stack again costs one window
---update per popup instead of rebuilding every popup.
---@param stack PeekstackStackModel
local function hide(stack)
  stack.zoomed_id = nil
  if vim.api.nvim_win_is_valid(stack.root_winid) then
    vim.api.nvim_set_current_win(stack.root_winid)
  end
  local diagnostics_ui = require("peekstack.ui.diagnostics")
  for _, item in ipairs(stack.popups) do
    set_window_hidden(item, true)
    -- A source popup decorates the shared buffer, which other windows may
    -- show; drop the decorations while the popup is out of sight.
    if item.buffer_mode == "source" then
      diagnostics_ui.clear(item.diagnostics)
      item.diagnostics = nil
    end
  end
  stack.hidden = true
end

---Show a hidden stack without moving focus. Popups keep their windows; one
---whose window is gone is reopened, so no window is ever opened twice for
---one popup. Every operation that opens or focuses a popup calls this first.
---@param stack PeekstackStackModel
function M.show(stack)
  deps()
  if not stack.hidden then
    return
  end
  stack.hidden = false
  local diagnostics_ui = require("peekstack.ui.diagnostics")
  for idx, item in ipairs(stack.popups) do
    if set_window_hidden(item, false) then
      if item.buffer_mode == "source" and not item.diagnostics then
        item.diagnostics = diagnostics_ui.decorate(item)
      end
    else
      local model = common.reopen_popup(item, stack)
      if model then
        stack.popups[idx] = model
        state.index_popup(model, stack.root_winid)
      end
    end
  end
  layout.reflow(stack)
end

---@param winid? integer
---@return boolean
function M.toggle(winid)
  deps()
  local stack = state.ensure_stack(winid)
  if #stack.popups == 0 then
    return false
  end

  if not stack.hidden then
    hide(stack)
  else
    M.show(stack)
    if stack.focused_id then
      require("peekstack.core.stack.operations.focus").focus_by_id(stack.focused_id, stack.root_winid)
    end
  end
  return true
end

---@param winid? integer
---@return boolean
function M.is_hidden(winid)
  local stack = state.ensure_stack(winid)
  return stack.hidden == true
end

---@param winid? integer
---@return boolean
function M.toggle_zoom(winid)
  deps()
  local stack = state.ensure_stack(winid)
  if #stack.popups == 0 or stack.hidden then
    return false
  end

  local top = stack.popups[#stack.popups]
  if stack.zoomed_id == top.id then
    stack.zoomed_id = nil
  else
    stack.zoomed_id = top.id
  end
  layout.reflow(stack)
  return true
end

---@param winid? integer
---@return boolean
function M.is_zoomed(winid)
  local stack = state.ensure_stack(winid)
  return stack.zoomed_id ~= nil
end

return M
