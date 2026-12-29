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

--- Reduce an SVG to a self-contained document, or reject it. Converters may
--- otherwise follow references to local files and servers.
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
  local lower = svg:lower()
  for _, value in lower:gmatch("href%s*=%s*([\"'])%s*(.-)%1") do
    if not (value:find("^#") or value:find("^data:image/png[;,]") or value:find("^data:image/jpe?g[;,]")) then
      return
    end
  end
  for char in lower:gmatch("url%s*%(%s*[\"']?%s*(.)") do
    if char ~= "#" then
      return
    end
  end
  -- The last pattern is a CSS escape, which could spell out url().
  if lower:find("@import", 1, true) or lower:find("\\%x") then
    return
  end
  return svg
end

function M.dir()
  return vim.fs.joinpath(vim.fn.stdpath("cache") --[[@as string]], "ipynb")
end

--- Files are named after their content, so reopening a notebook reuses them and
--- a re-run cell can never show a stale image.
---@param mime string
---@param data string base64, or markup for svg
---@return string? name file name inside `M.dir()`, short because it is shown in the buffer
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
  if ext == "svg" then
    local svg = clean_svg(data)
    if not svg then
      return
    end
    data = svg
  elseif not data:find(MAGIC[ext]) then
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

--- Path of the extracted image mentioned in `str`, if any.
---@param str string
---@return string?
function M.find(str)
  local name = str:match("%f[%w]" .. ("%x"):rep(12) .. "%.%l+")
  local path = name and vim.fs.joinpath(M.dir(), name)
  return path and vim.uv.fs_stat(path) and path or nil
end

local registered = false
--- Teach snacks about our extra terminals and short image names.
function M.setup_snacks()
  if registered then
    return
  end
  registered = true
  local resolve = Snacks.image.config.resolve
  Snacks.image.config.resolve = function(file, src)
    if file:find("%.ipynb$") then
      local path = M.find(src)
      if path then
        return path
      elseif src:find("^%s*%a[%w+.-]*:") and not (M.remote_images and src:find("^https://")) then
        return vim.fs.joinpath(M.dir(), "blocked") -- does not exist, so nothing is loaded
      end
    end
    return resolve and resolve(file, src) or nil
  end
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
  vim.b[buf].snacks_image_attached = nil
  Snacks.image.doc.attach(buf)
end

return M
