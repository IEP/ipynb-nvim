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
  if is_remote(src) then
    return remote_allowed(src) and src or blocked
  end
  local path = vim.fs.normalize(vim.fn.fnamemodify(src, ":p"))
  if vim.fs.dirname(path) == vim.fs.normalize(M.dir()) then
    return path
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
    checked[key] = name and vim.fs.joinpath(M.dir(), name) or blocked
  end
  return checked[key]
end

local guarding = false -- while snacks resolves an image of a notebook

--- Route every image that snacks finds in a notebook through `M.guard()`.
local function guard_sources()
  local doc = Snacks.image.doc
  local make = doc._img
  doc._img = function(ctx)
    local buf = ctx.buf == 0 and vim.api.nvim_get_current_buf() or ctx.buf
    if not placed[buf] then -- only `M.attach()` decides what is a notebook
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
  if registered then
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
