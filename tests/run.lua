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

test("no swap file is used, even while loading", function()
  local set_lines, seen = vim.api.nvim_buf_set_lines, {}
  vim.api.nvim_buf_set_lines = function(buf, ...)
    seen[#seen + 1] = vim.bo[buf].swapfile
    return set_lines(buf, ...)
  end
  vim.o.swapfile = true -- off by default in `nvim -l`
  vim.cmd.edit(write("swap.ipynb", original))
  vim.api.nvim_buf_set_lines = set_lines
  eq({ false }, seen)
  vim.cmd.edit(sample)
end)

test("cell motions", function()
  vim.cmd("normal! gg")
  local seen = {}
  for _, keys in ipairs({ "]]", "2]]", "]]" }) do
    vim.cmd("normal " .. keys)
    seen[#seen + 1] = vim.api.nvim_get_current_line()
  end
  eq({ "# Sample notebook", "```python", "```python" }, seen)
  local row = vim.fn.line(".")
  vim.cmd("normal! j")
  vim.cmd("normal [[")
  eq(row, vim.fn.line("."))
  vim.cmd("normal 3[[")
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

test("tables are aligned with their markup intact", function()
  vim.cmd.edit(sample)
  has("| Model        | Accuracy |  Notes   |")
  local above = vim.fn.search("^| Model", "nw") - 1
  eq("", vim.fn.getline(above))
  local ns = vim.api.nvim_get_namespaces().ipynb
  eq({}, vim.api.nvim_buf_get_extmarks(0, ns, { above - 1, 0 }, { above - 1, -1 }, {})) -- free for the border
  has("| :----------- | -------: | :------: |")
  has("| **baseline** |      0.8 | `a \\| b` |")
  has("| 日本語       |   0.9125 |    ok    |")
  has("| short        |          |          |")
  local function render(source, width)
    local nb = { cells = { { cell_type = "markdown", source = source } } }
    local doc = require("ipynb.render").render(nb, { max_output_lines = 9, width = width })
    return table.concat(doc.lines, "\n")
  end
  local source = "a|b\n-|-\nlong cell|c"
  assert(render(source, 40):find("| a         | b   |", 1, true))
  for _, untouched in ipairs({ "```\n" .. source .. "\n```", "a | b\nplain text", "a | b\n---" }) do
    assert(render(untouched, 40):find(untouched, 1, true), untouched)
  end
  assert(render(source, 10):find(source, 1, true), "too wide")
end)

test("huge table cells do not blow up", function()
  local rows = { "a|b", "-|-", ("x"):rep(1e6) .. "|b" }
  for _ = 1, 20000 do
    rows[#rows + 1] = "1|2"
  end
  local nb = { cells = { { cell_type = "markdown", source = table.concat(rows, "\n") } } }
  local doc = require("ipynb.render").render(nb, { max_output_lines = 9 })
  assert(vim.tbl_contains(doc.lines, "1|2"))
end)

test("unsafe image data is rejected", function()
  local image = require("ipynb.image")
  local function svg(body)
    return image.save("image/svg+xml", '<svg xmlns="http://www.w3.org/2000/svg">' .. body .. "</svg>")
  end
  eq(nil, image.save("image/png", vim.base64.encode("push graphic-context")))
  eq(nil, image.save("image/svg+xml", "<!DOCTYPE svg [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><svg>&x;</svg>"))
  eq(nil, image.save("image/svg+xml", vim.base64.encode("push graphic-context")))
  eq(nil, svg('<image xlink:href="file:///etc/passwd"/>'))
  eq(nil, svg('<image href="https://example.com/a.png"/>'))
  eq(nil, svg('<rect fill="url(https://example.com/#a)"/>'))
  eq(nil, svg("<style>@import 'x.css';</style>"))
  -- attempts to hide a reference from the checks
  eq(nil, svg([[<image title="href='#a" href="https://example.com/a.png"/>]]))
  eq(nil, svg("<image href=https://example.com/a.png />"))
  eq(nil, svg('<rect style="fill:u&#114;l(https://example.com/a)"/>'))
  eq(nil, svg([[<rect style="fill:u\\r l(https://example.com/a)"/>]]))
  eq(nil, svg('<g xml:base="https://example.com/"><use href="#a"/></g>'))
  eq(nil, svg("<style>rect{fill:u<![CDATA[rl(https://example.com/a)]]>}</style>"))
  eq(nil, svg("<style>@im<![CDATA[port 'https://example.com/a';]]></style>"))
  for _, value in ipairs({ "https://example.com/a", "file:/etc/passwd", "msl:a", "@a", "/etc/passwd" }) do
    eq(nil, svg(('<rect fill="%s"/>'):format(value)))
    eq(nil, svg(('<rect style="stroke: %s"/>'):format(value)))
  end
  assert(svg('<g fill="rgb(10%, 2%, 3%)" style="fill: #1f77b4; stroke: none; stroke-width: 0.8" stroke="url(#a_1)"/>'))
  assert(svg("<style><![CDATA[*{fill:url(#g)}]]></style>"))
  assert(svg('<use xlink:href="#a"/><rect fill="url(#g)"/><image href="data:image/png;base64,AA"/>'))
  -- the preamble matplotlib writes
  assert(image.save("image/svg+xml", [[<?xml version="1.0" encoding="utf-8" standalone="no"?>
<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN"
  "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">
<svg xmlns:xlink="http://www.w3.org/1999/xlink" xmlns="http://www.w3.org/2000/svg">
<metadata><rdf:RDF><dc:type rdf:resource="http://purl.org/dc/dcmitype/StillImage"/></rdf:RDF></metadata><!-- $\\mathdefault{0}$ --></svg>]]))
end)

test("local images are checked before use", function()
  vim.cmd.edit(sample)
  local image = require("ipynb.image")
  local blocked = image.dir() .. "/blocked"
  local png = read(image.dir() .. "/" .. assert(table.concat(lines(), "\n"):match("%x+%.png")))
  local good = image.guard(write("good.png", png))
  assert(good ~= blocked and read(good) == png)
  eq(good, image.guard(good))
  eq(blocked, image.guard(write("fake.png", "push graphic-context")))
  eq(blocked, image.guard(write("evil.svg", '<svg ><image href="https://example.com/a"/></svg>')))
  eq(blocked, image.guard(write("a.mvg", "x")))
  eq(blocked, image.guard(dir))
  local svg = image.dir() .. "/" .. image.save("image/svg+xml", "<svg width='5' height='5'></svg>")
  for _, suffix in ipairs({ "#page=1", "#page=1.png", "/", ".SVG", "x" }) do
    local got = image.guard(svg .. suffix)
    assert(got == blocked or got:find("%.svg%.png$"), suffix .. got)
  end
  eq(blocked, image.guard((svg:gsub("svg$", "SVG"))))
end)

test("svg images are drawn by rsvg-convert", function()
  local image = require("ipynb.image")
  local blocked = image.dir() .. "/blocked"
  local function draw(attrs)
    local svg = "<svg xmlns='http://www.w3.org/2000/svg' " .. attrs .. "><circle r='20'/></svg>"
    return image.dir() .. "/" .. assert(image.save("image/svg+xml", svg))
  end
  local executable = vim.fn.executable
  vim.fn.executable = function()
    return 0
  end
  eq(blocked, image.guard(draw("width='41' height='41'")))
  vim.fn.executable = executable
  if executable("rsvg-convert") == 0 then
    return print("     (rsvg-convert not installed, skipped)")
  end
  local function size(attrs)
    local png = read(image.guard(draw(attrs)))
    eq("pHYs", png:sub(38, 41))
    local w1, w2, h1, h2 = png:byte(19), png:byte(20), png:byte(23), png:byte(24)
    return { w1 * 256 + w2, h1 * 256 + h2 }
  end
  eq({ 100, 80 }, size("width='50' height='40'"))
  local function bounded(attrs)
    local s = size(attrs)
    assert(s[1] <= 4000 and s[2] <= 4000, attrs .. vim.inspect(s))
  end
  bounded("width='30000' height='15000'")
  bounded("width='1000cm' height='500cm'")
  bounded("viewBox='0 0 30000 15000'")
  bounded("width='90%' height='9e4'")
  -- a decoy that is easily mistaken for the real size
  bounded([[data-a=" width='5' height='5'" width="30000" height="30000"]])
  bounded([[data-a=">" width="30000" height="30000"]])
end)

test("remote images need an opt-in", function()
  local image = require("ipynb.image")
  local config = {}
  local doc = { attach = function() end }
  -- like snacks: resolve the source, falling back to the source itself
  doc._img = function(ctx)
    return { src = config.resolve(vim.api.nvim_buf_get_name(ctx.buf), ctx.raw) or ctx.raw }
  end
  local placement = { clean = function() end }
  local terminal = { envs = function() return {} end }
  _G.Snacks = { image = { config = config, placement = placement, doc = doc, terminal = terminal } }

  local function source(buf, raw)
    return doc._img({ buf = buf, raw = raw, meta = {} }).src
  end
  local blocked = image.dir() .. "/blocked"
  local url = "https://example.com/a.png"
  local other = vim.api.nvim_create_buf(false, true)
  for _, name in ipairs({ "a.ipynb", "B.IPYNB" }) do
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, dir .. "/" .. name)
    image.attach(buf)
    for _, raw in ipairs({ url, "file:///etc/passwd", "//host/a.png", [[\\host\a.png]], "missing.png" }) do
      eq(blocked, source(buf, raw))
    end
    vim.api.nvim_buf_call(buf, function()
      eq(blocked, source(0, url))
    end)
    require("ipynb").setup({ remote_images = true })
    eq(url, source(buf, url))
    eq(blocked, source(buf, "http://example.com/a.png"))
    require("ipynb").setup({ remote_images = false })
  end
  -- opened by someone else, so never passed to attach()
  local foreign = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(foreign, "fugitive:///repo/.git//0/a.ipynb")
  eq(blocked, source(foreign, url))
  local unnamed = vim.api.nvim_create_buf(false, true)
  vim.bo[unnamed].filetype = "ipynb"
  eq(blocked, source(unnamed, url))
  eq(url, source(other, url)) -- other buffers are left alone
  _G.Snacks = nil
end)

vim.cmd("cquit " .. (failed > 0 and 1 or 0))
