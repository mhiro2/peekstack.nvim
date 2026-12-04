local notify = require("peekstack.util.notify")
local shared = require("peekstack.config.validate.shared")

local M = {}

---LSP providers whose results can be fetched ahead of a peek.
---@type string[]
local PREFETCH_PROVIDERS = {
  "lsp.definition",
  "lsp.implementation",
  "lsp.references",
  "lsp.type_definition",
  "lsp.declaration",
  "lsp.symbols_document",
}

---@param path string
---@param value any
---@param default string[]
---@return string[]
local function validate_prefetch(path, value, default)
  if type(value) ~= "table" or not vim.islist(value) then
    notify.warn(string.format("%s must be a list of LSP provider names. Falling back to defaults", path))
    return vim.deepcopy(default)
  end
  ---@type string[]
  local valid = {}
  ---@type string[]
  local unknown = {}
  for _, name in ipairs(value) do
    if vim.list_contains(PREFETCH_PROVIDERS, name) then
      valid[#valid + 1] = name
    else
      unknown[#unknown + 1] = tostring(name)
    end
  end
  if #unknown > 0 then
    notify.warn(
      string.format(
        "%s contains unknown providers: %s (known: %s). Ignoring them",
        path,
        table.concat(unknown, ", "),
        table.concat(PREFETCH_PROVIDERS, ", ")
      )
    )
  end
  return valid
end

---@type PeekstackConfigFieldRule[]
local PROVIDER_ENABLE_RULES = {
  { key = "enable", validate = shared.field_type("boolean") },
}

---@type PeekstackConfigFieldRule[]
local LSP_RULES = {
  { key = "enable", validate = shared.field_type("boolean") },
  { key = "timeout_ms", validate = shared.field_integer_range({ min = 1, max = 600000 }) },
  { key = "settle_ms", validate = shared.field_integer_range({ min = 0, max = 600000 }) },
  { key = "cache_ttl_ms", validate = shared.field_integer_range({ min = 0, max = 3600000 }) },
  { key = "prefetch", validate = validate_prefetch },
}

---@type PeekstackConfigFieldRule[]
local MARKS_RULES = {
  { key = "enable", validate = shared.field_type("boolean") },
  { key = "include", validate = shared.field_type("string") },
  { key = "include_special", validate = shared.field_type("boolean") },
}

---@param cfg table
---@param defaults PeekstackConfig
function M.validate(cfg, defaults)
  local providers = shared.as_table(cfg.providers)
  if not providers then
    return
  end

  ---@type table<string, PeekstackConfigFieldRule[]>
  local rules_by_name = { lsp = LSP_RULES, diagnostics = PROVIDER_ENABLE_RULES, file = PROVIDER_ENABLE_RULES }
  for _, name in ipairs({ "lsp", "diagnostics", "file" }) do
    if providers[name] ~= nil then
      local provider = shared.ensure_table_field(providers, name, "providers." .. name, defaults.providers[name])
      if provider then
        shared.apply_rules(provider, "providers." .. name, defaults.providers[name], rules_by_name[name])
      end
    end
  end

  if providers.marks ~= nil then
    local marks = shared.ensure_table_field(providers, "marks", "providers.marks", defaults.providers.marks)
    if marks then
      shared.apply_rules(marks, "providers.marks", defaults.providers.marks, MARKS_RULES)
    end
  end
end

return M
