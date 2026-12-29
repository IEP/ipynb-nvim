--- Pure translation of a decoded notebook (nbformat 4) into markdown lines.
local ansi = require("ipynb.ansi")
local image = require("ipynb.image")

local M = {}

---@class ipynb.Mark
---@field row integer 0-indexed
---@field col integer
---@field end_col? integer
---@field hl? string
---@field label? string header drawn over an empty line
---@field cell? boolean the header starts a cell, rather than an output

---@class ipynb.Doc
---@field lines string[]
---@field marks ipynb.Mark[]
---@field cells integer[] 1-indexed first row of each cell

-- Cell magics that switch the language of the whole cell.
local MAGIC = {
  bash = "bash",
  sh = "bash",
  script = "bash",
  html = "html",
  HTML = "html",
  javascript = "javascript",
  js = "javascript",
  latex = "latex",
  markdown = "markdown",
  sql = "sql",
  bigquery = "sql",
  R = "r",
}

--- nbformat stores multiline strings as either a string or a list of strings.
local function text(value)
  if type(value) == "table" then
    return vim.islist(value) and table.concat(value) or vim.json.encode(value)
  end
  return value == nil and "" or tostring(value)
end

local function split(str)
  str = str:gsub("\r\n", "\n"):gsub("\n+$", "")
  return vim.split(str, "\n", { plain = true })
end

--- Progress bars redraw with \r; keep only what a terminal would end up showing.
local function split_output(str)
  return vim.tbl_map(function(line)
    return (line:gsub("\r+$", ""):gsub("^.*\r", ""))
  end, split(str))
end

local ENTITIES = { lt = "<", gt = ">", quot = '"', nbsp = " ", ["#39"] = "'", amp = "&" }

local function html_to_text(html)
  html = html:gsub("<!%-%-.-%-%->", "")
  for _, tag in ipairs({ "[sS][cC][rR][iI][pP][tT]", "[sS][tT][yY][lL][eE]" }) do
    html = html:gsub("<" .. tag .. "[^>]*>.-</" .. tag .. "%s*>", "")
  end
  html = html
    :gsub("%s+", " ")
    :gsub("</t[dh]>", "  ")
    :gsub("<[bh]r%s*/?>", "\n")
    :gsub("</?[pP]>", "\n")
    :gsub("</div>", "\n")
    :gsub("</tr>", "\n")
    :gsub("</li>", "\n")
    :gsub("</h%d>", "\n")
    :gsub("<[^>]+>", "")
    :gsub("&(#?%w+);", ENTITIES)
  local lines = {}
  for line in vim.gsplit(html, "\n", { plain = true }) do
    line = vim.trim(line)
    if line ~= "" then
      lines[#lines + 1] = line
    end
  end
  return table.concat(lines, "\n")
end

--- Track fenced code blocks line by line.
---@param open? string fence that is open before `line`
---@param line string
---@return string? open fence that is open after `line`
local function next_fence(open, line)
  local fence, rest = line:match("^ ? ? ?(```+)(.*)$")
  if not fence then
    fence, rest = line:match("^ ? ? ?(~~~+)(.*)$")
  end
  if not fence then
    return open
  elseif not open then
    return (fence:sub(1, 1) == "~" or not rest:find("`", 1, true)) and fence or nil
  elseif fence:sub(1, 1) == open:sub(1, 1) and #fence >= #open and not rest:find("%S") then
    return nil
  end
  return open
end

--- An unterminated fence would swallow every following cell.
local function close_fence(lines)
  local open
  for _, line in ipairs(lines) do
    open = next_fence(open, line)
  end
  if open then
    lines[#lines + 1] = open
  end
  return lines
end

--- Split a table row on its unescaped pipes.
---@return string[]? cells nil when the line cannot be a table row
local function table_cells(line)
  if not line:find("|", 1, true) or line:find("^    ") or line:find("^ *\t") then
    return
  end
  line = vim.trim(line):gsub("^|", "")
  local cells, start, pos = {}, 1, 1
  while pos <= #line do
    local char = line:sub(pos, pos)
    if char == "\\" then
      pos = pos + 1
    elseif char == "|" then
      cells[#cells + 1] = vim.trim(line:sub(start, pos - 1))
      start = pos + 1
    end
    pos = pos + 1
  end
  if line:sub(start):find("%S") then
    cells[#cells + 1] = vim.trim(line:sub(start))
  end
  return cells
end

---@param rows string[][] the second row is the delimiter row
---@param indent string
---@param max_width integer
---@return string[]? lines nil when they would be wider than `max_width`
local function align_table(rows, indent, max_width)
  local widths, aligns = {}, {}
  for c, cell in ipairs(rows[2]) do
    aligns[c] = (cell:sub(1, 1) == ":" and "l" or "") .. (cell:sub(-1) == ":" and "r" or "")
  end
  for r, row in ipairs(rows) do
    for c, cell in ipairs(row) do
      widths[c] = math.max(widths[c] or 3, r == 2 and 3 or vim.api.nvim_strwidth(cell))
    end
  end
  local total = #indent + 1
  for _, width in ipairs(widths) do
    total = total + width + 3
  end
  if total > max_width then
    return -- before building rows padded to the longest cell
  end
  local lines = {}
  for r, row in ipairs(rows) do
    local out = {}
    for c, width in ipairs(widths) do
      local align = aligns[c] or ""
      if r == 2 and row[c] then
        local left, right = align:find("l") and ":" or "", align:find("r") and ":" or ""
        out[c] = left .. ("-"):rep(width - #left - #right) .. right
      elseif row[c] or c <= #rows[2] then
        local cell = row[c] or ""
        local pad = width - vim.api.nvim_strwidth(cell)
        local before = align == "r" and pad or align == "lr" and math.floor(pad / 2) or 0
        out[c] = (" "):rep(before) .. cell .. (" "):rep(pad - before)
      end
    end
    lines[r] = indent .. "| " .. table.concat(out, " | ") .. " |"
  end
  return lines
end

--- Pad table columns so they line up while the markup stays readable. Tables
--- that would not fit in `max_width` are left as written.
---@param lines string[]
---@param max_width integer
local function align_tables(lines, max_width)
  local out, open, i = {}, nil, 1
  while i <= #lines do
    local head = not open and table_cells(lines[i])
    local rule = head and lines[i + 1] and table_cells(lines[i + 1])
    local is_table = rule and #rule == #head and #rule > 0
    for _, cell in ipairs(is_table and rule or {}) do
      is_table = is_table and cell:find("^:?%-+:?$") ~= nil
    end
    if is_table then
      local rows, last = { head, rule }, i + 1
      while lines[last + 1] do
        local row = table_cells(lines[last + 1])
        if not row then
          break
        end
        last = last + 1
        rows[#rows + 1] = row
      end
      local aligned = align_table(rows, lines[i]:match("^ *"), max_width)
      vim.list_extend(out, aligned or vim.list_slice(lines, i, last))
      i = last + 1
    else
      open = next_fence(open, lines[i])
      out[#out + 1] = lines[i]
      i = i + 1
    end
  end
  return out
end

---@param nb table
---@param opts {max_output_lines: integer, width?: integer} `width` is the space available for tables
---@return ipynb.Doc
function M.render(nb, opts)
  local doc = { lines = {}, marks = {}, cells = {} } ---@type ipynb.Doc
  local meta = nb.metadata or {}
  local language = ((meta.language_info or {}).name or (meta.kernelspec or {}).language or "python"):lower()
  language = language == "ipython" and "python" or language

  local function add(lines)
    vim.list_extend(doc.lines, lines)
  end

  local function header(label, hl, cell)
    doc.marks[#doc.marks + 1] = { row = #doc.lines, col = 0, label = label, hl = hl, cell = cell }
    add({ "" })
  end

  local function fenced(lines, lang)
    local longest = 2
    for _, line in ipairs(lines) do
      for run in line:gmatch("`+") do
        longest = math.max(longest, #run)
      end
    end
    local fence = ("`"):rep(longest + 1)
    add({ fence .. (lang or "") })
    add(lines)
    add({ fence })
  end

  local function output_text(str)
    local lines = split_output(str)
    local hidden = #lines - opts.max_output_lines
    if hidden > 0 then
      lines = vim.list_slice(lines, 1, opts.max_output_lines)
    end
    local plain, marks = ansi.parse(lines)
    local offset = #doc.lines + 1 -- skip the opening fence
    fenced(plain)
    for _, mark in ipairs(marks) do
      mark.row = mark.row + offset
      doc.marks[#doc.marks + 1] = mark
    end
    if hidden > 0 then
      add({ ("*… %d more lines, `:Ipynb expand` to show*"):format(hidden) })
    end
  end

  --- Images embedded in prose become files that snacks can load.
  local function markdown(str, attachments)
    for name, bundle in pairs(attachments or {}) do
      for _, mime in ipairs(image.mimes) do
        local file = bundle[mime] and image.save(mime, text(bundle[mime]))
        if file then
          for _, ref in ipairs({ name, vim.uri_encode(name) }) do
            str = str:gsub(vim.pesc("attachment:" .. ref), file)
          end
          break
        end
      end
    end
    str = str:gsub("data:(image/[%w+.-]+);base64,([%w+/=]+)", function(mime, data)
      return image.save(mime, data) or "invalid-image"
    end)
    add(close_fence(align_tables(split(str), opts.width or 200)))
  end

  local function bundle(data)
    for _, mime in ipairs(image.mimes) do
      local file = data[mime] and image.save(mime, text(data[mime]))
      if file then
        return add({ ("![%s](%s)"):format(mime, file) })
      end
    end
    if data["text/markdown"] then
      return markdown(text(data["text/markdown"]))
    end
    -- "<IPython.core.display.HTML object>" says less than the other formats.
    local plain = data["text/plain"] and text(data["text/plain"])
    local is_repr = plain and plain:find("^<[%w_.]+ object>$")
    if plain and not is_repr then
      return output_text(plain)
    end
    if data["text/latex"] then
      return markdown(text(data["text/latex"]))
    end
    local html = data["text/html"] and html_to_text(text(data["text/html"])) or ""
    if html ~= "" then
      return output_text(html)
    end
    if data["application/json"] ~= nil then
      return fenced(split(vim.json.encode(data["application/json"])), "json")
    end
    local mimes = vim.tbl_keys(data)
    table.sort(mimes)
    add({ ("*[output not shown: `%s`]*"):format(table.concat(mimes, "`, `")) })
  end

  local function outputs(cell)
    local merged = {}
    for _, out in ipairs(cell.outputs or {}) do
      local last = merged[#merged]
      if out.output_type == "stream" and last and last.output_type == "stream" and last.name == out.name then
        last.text = last.text .. text(out.text)
      elseif out.output_type == "stream" then
        merged[#merged + 1] = { output_type = "stream", name = out.name, text = text(out.text) }
      else
        merged[#merged + 1] = out
      end
    end
    for _, out in ipairs(merged) do
      if out.output_type == "stream" then
        header(out.name or "stdout", out.name == "stderr" and "DiagnosticWarn" or "IpynbOutput")
        output_text(out.text)
      elseif out.output_type == "error" then
        header(("Error: %s"):format(out.ename or "?"), "DiagnosticError")
        local traceback = table.concat(out.traceback or {}, "\n")
        output_text(traceback ~= "" and traceback or ("%s: %s"):format(out.ename or "?", out.evalue or ""))
      else
        local count = out.execution_count
        header(count and ("Out[%d]"):format(count) or "Output", "IpynbOutput")
        bundle(out.data or {})
      end
    end
  end

  for _, cell in ipairs(nb.cells or {}) do
    doc.cells[#doc.cells + 1] = #doc.lines + 1
    local source = text(cell.source)
    if cell.cell_type == "code" then
      header(("In [%s]"):format(cell.execution_count or " "), "IpynbCell", true)
      local magic = source:match("^%s*%%%%(%w+)")
      fenced(split(source), MAGIC[magic] or language)
      outputs(cell)
      add({ "" })
    elseif cell.cell_type == "markdown" then
      header("Markdown", "IpynbCell", true)
      if table_cells(source:match("^[^\n]*")) then
        add({ "" }) -- render-markdown draws the table border on the line above
      end
      markdown(source, cell.attachments)
      add({ "" })
    else
      header("Raw", "IpynbCell", true)
      fenced(split(source))
      add({ "" })
    end
  end
  add({ "" })
  return doc
end

return M
