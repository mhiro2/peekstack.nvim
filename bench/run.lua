-- Micro benchmarks for the hot paths of peekstack.
--
-- Run with `make bench`. Set BENCH_FILTER to a Lua pattern to run only the
-- matching scenarios, and BENCH_RUNS to change the number of samples.

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)
vim.opt.shadafile = "NONE"
vim.opt.swapfile = false
vim.cmd("filetype plugin indent on")
vim.cmd("syntax on")
vim.o.columns = 200
vim.o.lines = 60

local filter = os.getenv("BENCH_FILTER")
local runs = tonumber(os.getenv("BENCH_RUNS")) or 5

local fixture_dir = vim.fn.tempname()
vim.fn.mkdir(fixture_dir, "p")
-- Use the real path, as in a typical project: the temp directory may be
-- behind a symlink (/var on macOS), which buffer names resolve.
fixture_dir = assert(vim.uv.fs_realpath(fixture_dir))
vim.fn.chdir(fixture_dir)
-- Paths are reported relative to the repository root, as in a real project.
vim.fn.mkdir(fixture_dir .. "/.git", "p")

---@param path string
---@param lines string[]
local function write_file(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile(lines, path)
end

---A Lua file of `count` small functions (five lines each).
---@param count integer
---@return string[]
local function lua_source(count)
  local lines = {}
  for i = 1, count do
    vim.list_extend(lines, {
      string.format("local function fn_%d(a, b)", i),
      string.format('  local x = a + b -- comment %d "é"', i),
      '  if x > 10 then return "str" .. x end',
      "  return x",
      "end",
    })
  end
  return lines
end

---@type string[]
local large_files = {}
for i = 1, 40 do
  local path = string.format("%s/large/f%02d.lua", fixture_dir, i)
  write_file(path, lua_source(400))
  large_files[i] = path
end

---@type string[]
local small_files = {}
for i = 1, 800 do
  local path = string.format("%s/small/m%03d.lua", fixture_dir, i)
  write_file(path, lua_source(1))
  small_files[i] = path
end

require("peekstack").setup({})

local stack = require("peekstack.core.stack")

---@param path string
---@param line integer
---@param character? integer
---@return PeekstackLocation
local function make_location(path, line, character)
  local pos = { line = line, character = character or 6 }
  return {
    uri = vim.uri_from_fname(path),
    range = { start = pos, ["end"] = { line = pos.line, character = pos.character + 1 } },
    provider = "lsp.references",
  }
end

---Wipe every buffer except the current one so each sample starts cold.
local function wipe_buffers()
  stack.close_all()
  local current = vim.api.nvim_get_current_buf()
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if bufnr ~= current then
      pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    end
  end
  stack._reset()
end

---@param paths string[]
local function load_buffers(paths)
  for _, path in ipairs(paths) do
    vim.fn.bufload(vim.fn.bufadd(path))
  end
end

---@class PeekstackBenchScenario
---@field name string
---@field setup? fun(): any
---@field run fun(ctx: any)
---@field teardown? fun(ctx: any)

---@type PeekstackBenchScenario[]
local scenarios = {
  {
    name = "push: 10 popups of unloaded files",
    setup = wipe_buffers,
    run = function()
      for i = 1, 10 do
        stack.push(make_location(large_files[i], 1000))
      end
      vim.cmd("redraw")
    end,
  },
  {
    name = "push: 10 popups of loaded files",
    setup = function()
      wipe_buffers()
      load_buffers(vim.list_slice(large_files, 1, 10))
    end,
    run = function()
      for i = 1, 10 do
        stack.push(make_location(large_files[i], 1000))
      end
      vim.cmd("redraw")
    end,
  },
  {
    name = "toggle: hide and show 30 popups",
    setup = function()
      wipe_buffers()
      for i = 1, 30 do
        stack.push(make_location(large_files[(i % #large_files) + 1], 1000))
      end
      vim.cmd("redraw")
    end,
    run = function()
      stack.toggle()
      vim.cmd("redraw")
      stack.toggle()
      vim.cmd("redraw")
    end,
  },
  {
    name = "lsp: convert 3000 utf-16 ranges (800 files, 300 loaded)",
    setup = function()
      wipe_buffers()
      load_buffers(vim.list_slice(small_files, 1, 300))
      local locations = {}
      for i = 1, 3000 do
        locations[i] = make_location(small_files[(i % #small_files) + 1], 1, 30)
      end
      return locations
    end,
    run = function(locations)
      require("peekstack.core.location").ranges_to_byte(locations, "utf-16")
    end,
  },
  {
    name = "lsp: same-position filter over 3000 results",
    setup = function()
      local locations = {}
      for i = 1, 3000 do
        locations[i] = make_location(small_files[(i % #small_files) + 1], 1, 30)
      end
      return locations
    end,
    run = function(locations)
      local location = require("peekstack.core.location")
      local uri = vim.uri_from_fname(small_files[1])
      local cache = {}
      for _, loc in ipairs(locations) do
        location.is_same_position(loc, uri, 0, 0, { realpath_cache = cache })
      end
    end,
  },
  {
    name = "picker: build 3000 labels",
    setup = function()
      local locations = {}
      for i = 1, 3000 do
        local loc = make_location(small_files[(i % #small_files) + 1], 1, 30)
        loc.text = "local x = a + b"
        locations[i] = loc
      end
      return locations
    end,
    run = function(locations)
      require("peekstack.util.picker").build_items(locations, 1)
    end,
  },
  {
    name = "grep: parse 1000 rg lines",
    setup = function()
      local lines = {}
      for i = 1, 1000 do
        lines[i] = string.format("small/m%03d.lua:2:9:  local x = a + b", (i % #small_files) + 1)
      end
      return table.concat(lines, "\n")
    end,
    run = function(output)
      require("peekstack.providers.grep")._parse_output(output, fixture_dir)
    end,
  },
  {
    name = "stack view: render 20 entries",
    setup = function()
      wipe_buffers()
      for i = 1, 20 do
        stack.push(make_location(large_files[i], 1000))
      end
      require("peekstack.ui.stack_view").open()
    end,
    run = function()
      local sv_state = require("peekstack.ui.stack_view.state")
      for _, s in pairs(sv_state.all()) do
        s.render_keys = {}
        s.preview_ts_cache = {}
      end
      require("peekstack.ui.stack_view").refresh_all()
    end,
    teardown = function()
      require("peekstack.ui.stack_view").toggle()
    end,
  },
}

---@param samples number[]
---@return number
local function median(samples)
  table.sort(samples)
  local mid = math.floor(#samples / 2) + 1
  if #samples % 2 == 0 then
    return (samples[mid - 1] + samples[mid]) / 2
  end
  return samples[mid]
end

local results = {}
for _, scenario in ipairs(scenarios) do
  if not filter or scenario.name:find(filter) then
    local samples = {}
    for _ = 1, runs do
      local ctx = scenario.setup and scenario.setup() or nil
      local start = vim.uv.hrtime()
      scenario.run(ctx)
      samples[#samples + 1] = (vim.uv.hrtime() - start) / 1e6
      if scenario.teardown then
        scenario.teardown(ctx)
      end
    end
    table.sort(samples)
    results[#results + 1] =
      string.format("%-58s median %9.2f ms   min %9.2f ms", scenario.name, median(samples), samples[1])
  end
end

print(table.concat(results, "\n") .. "\n")
vim.fn.delete(fixture_dir, "rf")
vim.cmd("qa!")
