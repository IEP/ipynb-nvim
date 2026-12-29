--- Extracts embedded images to disk and hands the buffer to snacks.image.
local M = {}

--- Image mimetypes in order of preference.
M.mimes = { "image/png", "image/jpeg", "image/gif", "image/webp", "image/svg+xml" }

local EXT = {
  ["image/png"] = "png",
  ["image/jpeg"] = "jpg",
  ["image/jpg"] = "jpg",
  ["image/gif"] = "gif",
  ["image/webp"] = "webp",
  ["image/svg+xml"] = "svg",
}

--- Terminals with Kitty graphics and unicode placeholders that snacks does
--- not recognise by name.
local EXTRA_TERMINALS = { "rex" }

--- Set by `setup()`. Off by default: opening a notebook should not contact
--- servers picked by whoever wrote it.
M.remote_images = false

local MAGIC = {
  png = "^\137PNG\r\n\26\n",
  jpg = "^\255\216\255",
  gif = "^GIF8[79]a",
  webp = "^RIFF....WEBP",
}

local MAX_BYTES = 50 * 1024 * 1024

--- Whether `text` mentions anything outside of the document.
local function has_external_reference(text)
  local lower = text:lower()
  -- Namespaces are the only place where a URL is expected.
  if lower:gsub("xmlns[%w:]*%s*=%s*[\"'][^\"']*[\"']", ""):find("%a[%w+.-]*://") then
    return true
  end
  -- Some renderers also accept file names and URLs as a colour.
  for _, name in ipairs({ "fill", "stroke" }) do
    for value in lower:gmatch(name .. "%s*[=:]%s*[\"']?([^\"';}<>]*)") do
      if value:find("[^%w#(),.%s%%_-]") then
        return true
      end
    end
  end
  if lower:find("@import", 1, true) or lower:find("xml:base", 1, true) then
    return true
  end
  -- Look at every occurrence on its own, so that none can hide inside another.
  for pos in lower:gmatch("href%s*=%s*()") do
    local value = lower:match("^[\"']%s*([^\"']*)", pos)
    if not (value and (value:find("^#") or value:find("^data:image/png[;,]") or value:find("^data:image/jpe?g[;,]"))) then
      return true
    end
  end
  for char in lower:gmatch("url%s*%(%s*[\"']?%s*(.)") do
    if char ~= "#" then
      return true
    end
  end
  return false
end

--- Reduce an SVG to a self-contained document, or reject it. Converters may
--- otherwise follow references to local files and servers. What is checked here
--- is exactly what gets saved, and anything ambiguous is rejected.
---@param svg string
---@return string?
local function clean_svg(svg)
  -- matplotlib writes a plain DOCTYPE, so drop that rather than reject it.
  svg = svg:gsub("^\239\187\191", ""):gsub("<%?.-%?>", ""):gsub("<!%-%-.-%-%->", "")
  svg = vim.trim((svg:gsub("<![dD][oO][cC][tT][yY][pP][eE][^>%[]*>", "", 1)))
  svg = svg:gsub("<metadata[%s>].-</metadata%s*>", "") -- not drawn, and full of URLs
  if not svg:find("^<[%w:]*svg[%s>]") or svg:find("%z") or svg:find("<?", 1, true) then
    return
  end
  for pos in svg:gmatch("()<!") do
    if svg:sub(pos, pos + 8) ~= "<![CDATA[" then
      return -- entities, or markup hidden from the stripping above
    end
  end
  -- Character references and CSS escapes could spell out the names below.
  if svg:find("&#", 1, true) or svg:find("\\", 1, true) then
    return
  end
  -- Parsers join CDATA with the text around it, so also check it joined.
  local joined = svg:gsub("<!%[CDATA%[", ""):gsub("%]%]>", "")
  if has_external_reference(svg) or has_external_reference(joined) then
    return
  end
  return svg
end

function M.dir()
  return vim.fs.joinpath(vim.fn.stdpath("cache") --[[@as string]], "ipynb")
end

--- Check image bytes and store them. Files are named after their content, so
--- reopening a notebook reuses them and a re-run cell can never show a stale
--- image.
---@param ext string
---@param data string
---@return string? name file name inside `M.dir()`, short because it is shown in the buffer
local function store(ext, data)
  if ext == "svg" then
    local svg = clean_svg(data)
    if not svg then
      return
    end
    data = svg
  elseif not (MAGIC[ext] and data:find(MAGIC[ext])) then
    return -- never hand a converter something other than what it claims to be
  end
  local name = vim.fn.sha256(data):sub(1, 12) .. "." .. ext
  local path = vim.fs.joinpath(M.dir(), name)
  local stat = vim.uv.fs_stat(path)
  if stat and stat.size == #data then
    return name
  end
  vim.fn.mkdir(M.dir(), "p")
  local file = io.open(path, "wb")
  if not file then
    return
  end
  file:write(data)
  file:close()
  return name
end

---@param mime string
---@param data string base64, or markup for svg
---@return string? name
function M.save(mime, data)
  local ext = EXT[mime]
  if not ext then
    return
  end
  if not (ext == "svg" and data:find("<", 1, true)) then
    local ok, decoded = pcall(vim.base64.decode, (data:gsub("%s+", "")))
    if not ok then
      return
    end
    data = decoded
  end
  return store(ext, data)
end

--- Path of the extracted image mentioned in `str`, if any.
---@param str string
---@return string?
function M.find(str)
  local name = str:match("%f[%w]" .. ("%x"):rep(12) .. "%.%l+")
  local path = name and vim.fs.joinpath(M.dir(), name)
  return path and vim.uv.fs_stat(path) and path or nil
end

local placed = {} ---@type table<integer, table<string, snacks.image.Placement>>

--- snacks finds existing images by their extmarks, which a placement of an
--- already converted image only gets a moment later. A scan in between adds the
--- image again, so close the earlier placement when that happens.
local function prevent_duplicates()
  local placement = Snacks.image.placement
  local new = placement.new
  placement.new = function(buf, src, opts)
    local ret = new(buf, src, opts)
    if placed[buf] and opts and opts.inline and opts.pos then
      local key = ("%d:%d:%s"):format(opts.pos[1], opts.pos[2], src)
      local old = placed[buf][key]
      if old and old ~= ret then
        old:close()
      end
      placed[buf][key] = ret
    end
    return ret
  end
end

--- Record the resolution of a PNG, which snacks uses to work out its size.
---@param png string
---@param dpi integer
local function set_dpi(png, dpi)
  local bit = require("bit")
  local function u32(n)
    return string.char(
      bit.band(bit.rshift(n, 24), 255),
      bit.band(bit.rshift(n, 16), 255),
      bit.band(bit.rshift(n, 8), 255),
      bit.band(n, 255)
    )
  end
  local chunk = "pHYs" .. u32(dpi) .. u32(dpi) .. "\0"
  local crc = -1
  for i = 1, #chunk do
    crc = bit.bxor(crc, chunk:byte(i))
    for _ = 1, 8 do
      crc = bit.bxor(bit.rshift(crc, 1), bit.band(crc, 1) == 1 and 0xEDB88320 or 0)
    end
  end
  -- Goes after the signature (8 bytes) and the header chunk (25 bytes).
  return png:sub(1, 33) .. u32(9) .. chunk .. u32(bit.bnot(crc)) .. png:sub(34)
end

local UNITS = { [""] = 1, px = 1, pt = 4 / 3, pc = 16, ["in"] = 96, cm = 37.8, mm = 3.78 }
local MAX_SIDE = 4000

--- The box to draw an SVG in: twice its declared size, to stay sharp on high
--- density screens. The declaration is only a hint, the box is what limits the
--- result, so misreading it costs sharpness and nothing else.
---@return integer width
---@return integer height
local function drawing_box(svg)
  local root = svg:match("^<[^>]*>") or ""
  local _, _, box_width, box_height = root:match("viewBox%s*=%s*[\"']%s*(%S+)[%s,]+(%S+)[%s,]+([%d.]+)[%s,]+([%d.]+)")
  local function side(name, fallback)
    local number, unit = root:match("%s" .. name .. "%s*=%s*[\"']%s*([%d.]+)%s*([%a%%]*)")
    local size = number and UNITS[unit] and tonumber(number) and tonumber(number) * UNITS[unit] or tonumber(fallback)
    return size and math.max(1, math.min(MAX_SIDE, math.ceil(size * 2))) or MAX_SIDE / 2
  end
  return side("width", box_width), side("height", box_height)
end

-- Converting blocks the editor, so a notebook only gets this much time for it.
local BUDGET_MS = 5000
local budget = BUDGET_MS

--- Draw a checked SVG with rsvg-convert. ImageMagick may use its own renderer,
--- which is far more willing to open files and URLs.
---@param path string
---@return string? png
local function rasterize(path)
  local out = path .. ".png"
  if vim.uv.fs_stat(out) then
    return out
  end
  local file = vim.fn.executable("rsvg-convert") == 1 and io.open(path, "rb")
  if not file then
    return
  end
  local svg = file:read("*a")
  file:close()
  local width, height = drawing_box(svg)
  local cmd = { "rsvg-convert", "--format", "png", "--keep-aspect-ratio" }
  vim.list_extend(cmd, { "--width", tostring(width), "--height", tostring(height) })
  if budget <= 0 then
    return
  end
  local start = vim.uv.hrtime()
  -- Through stdin the SVG has no location, so it cannot refer to files near it.
  local result = vim.system(cmd, { stdin = svg }):wait(math.min(budget, 2000))
  budget = budget - math.ceil((vim.uv.hrtime() - start) / 1e6)
  if result.code ~= 0 or not (result.stdout or ""):find(MAGIC.png) then
    return
  end
  file = io.open(out, "wb")
  if not file then
    return
  end
  file:write(set_dpi(result.stdout, 192))
  file:close()
  return out
end

--- Whether loading `src` would go through a URI scheme or a network share.
local function is_remote(src)
  return src:find("^%s*%a[%w+.-]+:") ~= nil or src:find("^%s*[/\\][/\\]") ~= nil
end

local function remote_allowed(src)
  return M.remote_images and src:find("^https://") ~= nil
end

local checked = {} ---@type table<string, string>

--- The only way for an image to reach the converters: returns a file whose
--- content was checked, or one that does not exist.
---@param src string
---@return string
function M.guard(src)
  local blocked = vim.fs.joinpath(M.dir(), "blocked")
  local function ready(path)
    -- Only names that we hand out ourselves. Anything else, like a "#page="
    -- suffix, could be read differently further on.
    local ext = vim.fs.basename(path):match("^" .. ("%x"):rep(12) .. "%.([%l.]+)$")
    if MAGIC[ext] or ext == "svg.png" then
      return path
    elseif ext ~= "svg" then
      return blocked
    end
    if not checked[path] then
      checked[path] = rasterize(path) or blocked
    end
    return checked[path]
  end
  if is_remote(src) then
    return remote_allowed(src) and src or blocked
  end
  local path = vim.fs.normalize(vim.fn.fnamemodify(src, ":p"))
  if vim.fs.dirname(path) == vim.fs.normalize(M.dir()) then
    return ready(path)
  end
  local stat = vim.uv.fs_stat(path)
  if not stat or stat.type ~= "file" or stat.size > MAX_BYTES then
    return blocked
  end
  local key = ("%s:%d:%d.%d"):format(path, stat.size, stat.mtime.sec, stat.mtime.nsec)
  if not checked[key] then
    local ext = vim.fn.fnamemodify(path, ":e"):lower()
    local file = io.open(path, "rb")
    local name = file and store(ext == "jpeg" and "jpg" or ext, file:read("*a") or "")
    if file then
      file:close()
    end
    checked[key] = name and ready(vim.fs.joinpath(M.dir(), name)) or blocked
  end
  return checked[key]
end

--- Any sign of a notebook will do. Other plugins open them as well, for example
--- as fugitive://...ipynb.
local function is_notebook(buf)
  return placed[buf] ~= nil
    or vim.bo[buf].filetype == "ipynb"
    or vim.api.nvim_buf_get_name(buf):lower():find("%.ipynb$") ~= nil
end

local guarding = false -- while snacks resolves an image of a notebook

--- Route every image that snacks finds in a notebook through `M.guard()`.
local function guard_sources()
  local doc = Snacks.image.doc
  local make = doc._img
  doc._img = function(ctx)
    local buf = ctx.buf == 0 and vim.api.nvim_get_current_buf() or ctx.buf
    if not is_notebook(buf) then
      return make(ctx)
    end
    if ctx.src then
      local src = vim.treesitter.get_node_text(ctx.src.node, ctx.buf, { metadata = ctx.src.meta })
      if src:lower():find("^%s*data:") then
        return -- the ones we accept were turned into files while rendering
      end
    end
    local ext = ctx.meta["image.ext"]
    if ext == "chart.mmd" and not M.remote_images then
      return -- diagrams can load remote images
    end
    guarding = true
    local ok, img = pcall(make, ctx)
    guarding = false
    if not ok then
      return
    end
    if img and img.src and not (ctx.content and (ext == "math.tex" or ext == "chart.mmd")) then
      img.src = M.guard(img.src)
    end
    return img
  end
end

local registered = false
--- Teach snacks about our extra terminals, short image names and safe sources.
function M.setup_snacks()
  if registered or not (_G.Snacks and Snacks.image) then
    return
  end
  registered = true
  local resolve = Snacks.image.config.resolve
  Snacks.image.config.resolve = function(file, src)
    if guarding then
      local path = M.find(src)
      if path then
        return path
      elseif is_remote(src) and not remote_allowed(src) then
        return M.guard(src) -- before snacks probes the path
      end
    end
    return resolve and resolve(file, src) or nil
  end
  guard_sources()
  prevent_duplicates()
  local terminal = Snacks.image.terminal
  for _, name in ipairs(EXTRA_TERMINALS) do
    -- First, so that the later tmux/zellij/ssh entries can still override it.
    table.insert(terminal.envs(), 1, { name = name, terminal = name, supported = true, placeholders = true })
  end
  terminal._env = nil -- drop a result computed before we registered
end

--- Draw the markdown images of `buf` inline.
---@param buf integer
function M.attach(buf)
  if not (_G.Snacks and Snacks.image) then
    return
  end
  M.setup_snacks()
  Snacks.image.placement.clean(buf)
  placed[buf] = {}
  budget = BUDGET_MS
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = vim.api.nvim_create_augroup("ipynb.image." .. buf, { clear = true }),
    buffer = buf,
    callback = function()
      placed[buf] = nil
    end,
  })
  vim.b[buf].snacks_image_attached = nil
  Snacks.image.doc.attach(buf)
end

return M
