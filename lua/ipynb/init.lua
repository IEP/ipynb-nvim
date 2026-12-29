local M = {}

---@class ipynb.Config
local config = {
  -- Longer text outputs are cut off until `:Ipynb expand`.
  max_output_lines = 200,
  -- Download https images linked in markdown cells.
  remote_images = false,
}

local ns = vim.api.nvim_create_namespace("ipynb")

---@param opts? ipynb.Config
function M.setup(opts)
  config = vim.tbl_extend("force", config, opts or {})
  require("ipynb.image").remote_images = config.remote_images
end

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.ERROR, { title = "ipynb" })
end

---@return table? notebook
---@return string? err
local function decode(content)
  if not content:find("%S") then
    return { cells = {} } -- `touch new.ipynb`
  end
  local ok, nb = pcall(vim.json.decode, content, { luanil = { object = true, array = true } })
  if not ok or type(nb) ~= "table" then
    return nil, "not valid JSON"
  elseif (nb.nbformat or 4) < 4 then
    return nil, ("nbformat %s is not supported, convert it with `jupyter nbconvert --to notebook`"):format(nb.nbformat)
  end
  return nb
end

local function mtime(path)
  local stat = vim.uv.fs_stat(path)
  return stat and ("%d.%d"):format(stat.mtime.sec, stat.mtime.nsec)
end

---@param buf integer
---@param doc ipynb.Doc
local function draw(buf, doc)
  -- Before the first change, or a second Neovim showing this notebook would run
  -- into the swap file of the first.
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = true
  vim.bo[buf].undolevels = -1
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, doc.lines)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, mark in ipairs(doc.marks) do
    if mark.label then
      vim.api.nvim_buf_set_extmark(buf, ns, mark.row, 0, {
        virt_text = mark.cell and { { "━━ " .. mark.label .. " " .. ("━"):rep(300), mark.hl } }
          or { { "┄┄ " .. mark.label .. " " .. ("┄"):rep(300), mark.hl } },
        virt_text_pos = "overlay",
      })
    else
      vim.api.nvim_buf_set_extmark(buf, ns, mark.row, mark.col, {
        end_col = mark.end_col,
        hl_group = mark.hl,
        priority = 200, -- above treesitter
      })
    end
  end
  vim.b[buf].ipynb_cells = doc.cells
  vim.bo[buf].buftype = "nowrite" -- `:w` must never replace the notebook with this view
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
end

--- BufReadCmd handler.
---@param buf integer
function M.open(buf)
  local path = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":p")
  vim.b[buf].ipynb_mtime = mtime(path)

  local file, err = io.open(path, "rb")
  local content = file and file:read("*a")
  if file then
    file:close()
  end
  local nb
  if content then
    nb, err = decode(content)
  end

  if nb then
    local max = vim.b[buf].ipynb_expand and math.huge or config.max_output_lines
    local win = vim.fn.getwininfo(vim.fn.bufwinid(buf))[1]
    local width = win and win.width - win.textoff or nil
    draw(buf, require("ipynb.render").render(nb, { max_output_lines = max, width = width }))
  else
    notify(("%s: %s"):format(vim.fn.fnamemodify(path, ":~:."), err or "cannot read file"))
    draw(buf, { lines = vim.split(content or "", "\r?\n"), marks = {}, cells = {} })
    vim.bo[buf].filetype = "json"
    return
  end

  -- BufReadCmd replaces the normal read, so the events that detect the filetype
  -- and lazy-load plugins have to be fired by hand.
  vim.api.nvim_exec_autocmds("BufReadPost", { buffer = buf, modeline = false })
  if vim.bo[buf].filetype ~= "ipynb" then
    vim.bo[buf].filetype = "ipynb"
  end
  require("ipynb.image").attach(buf)
end

--- Re-read the current notebook from disk, keeping the cursor in place.
function M.refresh()
  local view = vim.fn.winsaveview()
  vim.cmd("silent edit")
  vim.fn.winrestview(view)
end

--- Toggle truncation of long outputs.
function M.expand()
  vim.b.ipynb_expand = not vim.b.ipynb_expand
  M.refresh()
end

--- Toggle between rendered markdown and its visible markup.
function M.markup()
  local ok, render_markdown = pcall(require, "render-markdown")
  if not ok then
    return notify("render-markdown.nvim is not installed, markup is always visible", vim.log.levels.WARN)
  end
  local show = not vim.b.ipynb_markup
  vim.b.ipynb_markup = show
  render_markdown.set_buf(not show)
  vim.schedule(function()
    vim.wo.conceallevel = show and 0 or 3
  end)
end

--- Refresh when the file was changed by someone else, such as Jupyter.
---@param buf integer
function M.check_changed(buf)
  local seen = vim.b[buf].ipynb_mtime
  if not seen then
    return
  end
  local now = mtime(vim.api.nvim_buf_get_name(buf))
  if now and now ~= seen then
    vim.b[buf].ipynb_mtime = now
    vim.schedule(function()
      if vim.api.nvim_get_current_buf() == buf then
        M.refresh()
      end
    end)
  end
end

--- Move the cursor by `count` cells.
---@param count integer negative to go backwards
function M.jump(count)
  local cells = vim.b.ipynb_cells or {}
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local index = 0
  for i, start in ipairs(cells) do
    -- The cursor lands one row below the header, on the first line of the cell.
    if start + 1 <= row then
      index = i
    end
  end
  if count < 0 and cells[index] and row > cells[index] + 1 then
    count = count + 1 -- first go to the start of the current cell
  end
  local target = cells[math.max(1, math.min(#cells, index + count))]
  if target then
    vim.cmd("normal! m'")
    vim.api.nvim_win_set_cursor(0, { target + 1, 0 })
  end
end

return M
