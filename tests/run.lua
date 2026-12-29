-- Run with: nvim --clean --headless -l tests/run.lua
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, "S").source:sub(2))))
vim.opt.rtp:prepend(root)
vim.env.XDG_CACHE_HOME = vim.fn.tempname()
vim.cmd("filetype plugin on")
vim.cmd.source(root .. "/plugin/ipynb.lua")

local failed = 0
local function test(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  failed = failed + (ok and 0 or 1)
  print((ok and "ok   " or "FAIL ") .. name .. (ok and "" or "\n" .. err))
end
local function eq(expected, actual)
  assert(vim.deep_equal(expected, actual), ("expected %s\ngot %s"):format(vim.inspect(expected), vim.inspect(actual)))
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local function write(name, content)
  local path = dir .. "/" .. name
  local file = assert(io.open(path, "wb"))
  file:write(content)
  file:close()
  return path
end
local function read(path)
  local file = assert(io.open(path, "rb"))
  local content = file:read("*a")
  file:close()
  return content
end
local function lines()
  return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end
local function has(needle)
  assert(vim.tbl_contains(lines(), needle), "missing line: " .. needle)
end
local function lacks(needle)
  assert(not table.concat(lines(), "\n"):find(needle, 1, true), "unexpected: " .. needle)
end

local original = read(root .. "/tests/sample.ipynb")
local sample = write("sample.ipynb", original)
vim.cmd.edit(sample)

test("buffer is a read-only markdown view", function()
  eq("ipynb", vim.bo.filetype)
  eq("nowrite", vim.bo.buftype)
  eq(false, vim.bo.modifiable)
  eq(false, vim.bo.modified)
  eq(0, vim.wo.conceallevel) -- markup stays visible
  has("# Sample notebook")
  has("```python")
  has("0  1")
end)

test(":w and :w! leave the notebook untouched", function()
  eq(false, (pcall(vim.cmd, "write")))
  eq(false, (pcall(vim.cmd, "write!")))
  eq(original, read(sample))
end)

test("images are extracted and linked", function()
  local found = {}
  for _, line in ipairs(lines()) do
    local alt = line:match("^!%[(.-)%]%(%x+%.%l+%)$")
    if alt then
      local path = require("ipynb.image").find(line)
      found[#found + 1] = alt
      assert(path, "missing file for " .. line)
      if path:find("%.png$") then
        eq("\137PNG", read(path):sub(1, 4))
      end
    end
  end
  eq({ "image/png", "image/svg+xml", "checker" }, found)
end)

test("streams are merged and carriage returns collapsed", function()
  has("100%")
  lacks(" 50%")
end)

test("ansi colours become highlights", function()
  has("ZeroDivisionError: division by zero")
  lacks("\27")
  local ns = vim.api.nvim_get_namespaces().ipynb
  local hl = vim.tbl_filter(function(m)
    return (m[4].hl_group or ""):find("^IpynbAnsi")
  end, vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true }))
  eq(5, #hl)
end)

test("fences survive backticks and unclosed cells", function()
  has("````python")
  local tree = vim.treesitter.get_parser(0, "markdown"):parse()[1]
  local query = vim.treesitter.query.parse("markdown", "(fenced_code_block (fenced_code_block_delimiter) @d)")
  local count = 0
  for _ in query:iter_captures(tree:root(), 0) do
    count = count + 1
  end
  eq(0, count % 2)
  has("never_run()")
end)

test("html and unsupported outputs degrade to text", function()
  has("Hello & bye")
  lacks("x()")
  has("*[output not shown: `application/vnd.plotly.v1+json`]*")
end)

test("long outputs are truncated until expanded", function()
  has("```bash")
  has("200")
  lacks("\n201\n")
  vim.cmd("Ipynb expand")
  has("300")
  vim.cmd("Ipynb expand")
  lacks("\n300\n")
end)

test("cell motions", function()
  vim.cmd("normal! gg")
  local seen = {}
  for _ = 1, 3 do
    vim.cmd("normal ]]")
    seen[#seen + 1] = vim.api.nvim_get_current_line()
  end
  eq({ "# Sample notebook", "```python", "```python" }, seen)
  local row = vim.fn.line(".")
  vim.cmd("normal! j")
  vim.cmd("normal [[")
  eq(row, vim.fn.line("."))
  vim.cmd("normal 2[[")
  eq("# Sample notebook", vim.api.nvim_get_current_line())
end)

test("external changes are picked up", function()
  write("sample.ipynb", (original:gsub("Sample notebook", "Changed notebook")))
  vim.uv.fs_utime(sample, 1, 1)
  vim.api.nvim_exec_autocmds("FocusGained", { pattern = sample })
  vim.wait(200, function()
    return vim.tbl_contains(lines(), "# Changed notebook")
  end)
  has("# Changed notebook")
end)

test("empty, broken and old notebooks", function()
  local messages = {}
  vim.notify = function(msg)
    messages[#messages + 1] = msg
  end
  vim.cmd.edit(write("empty.ipynb", ""))
  eq({ "" }, lines())
  eq(0, #messages)
  vim.cmd.edit(write("broken.ipynb", "{ nope"))
  eq({ "{ nope" }, lines())
  vim.cmd.edit(write("old.ipynb", '{"nbformat": 3, "worksheets": []}'))
  vim.cmd.edit(dir .. "/missing.ipynb")
  eq(3, #messages)
  assert(messages[2]:find("nbformat 3"))
end)

vim.cmd("cquit " .. (failed > 0 and 1 or 0))
