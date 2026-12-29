--- Turns ANSI SGR escapes (as found in tracebacks) into highlight ranges.
local M = {}

-- Used when the colorscheme does not define g:terminal_color_N.
-- stylua: ignore
local FALLBACK = {
  [0] = "#3b4261", "#f7768e", "#9ece6a", "#e0af68", "#7aa2f7", "#bb9af7", "#7dcfff", "#a9b1d6",
  "#565f89", "#f7768e", "#9ece6a", "#e0af68", "#7aa2f7", "#bb9af7", "#7dcfff", "#c0caf5",
}

local groups = {} ---@type table<string, {fg?: string|integer, bold?: boolean}>

local function rgb(r, g, b)
  return ("#%02x%02x%02x"):format(math.min(r, 255), math.min(g, 255), math.min(b, 255))
end

---@param n integer xterm-256 palette index
local function palette(n)
  if n < 16 then
    return n
  elseif n < 232 then
    n = n - 16
    local function level(v)
      return v == 0 and 0 or 55 + v * 40
    end
    return rgb(level(math.floor(n / 36)), level(math.floor(n / 6) % 6), level(n % 6))
  end
  local v = 8 + (math.min(n, 255) - 232) * 10
  return rgb(v, v, v)
end

local function define(name)
  local spec = groups[name]
  local fg = spec.fg
  if type(fg) == "number" then
    fg = vim.g["terminal_color_" .. fg] or FALLBACK[fg]
  end
  vim.api.nvim_set_hl(0, name, { fg = fg, bold = spec.bold })
end

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("ipynb.ansi", { clear = true }),
  callback = function()
    vim.tbl_map(define, vim.tbl_keys(groups))
  end,
})

local function group_for(state)
  if not state.fg and not state.bold then
    return
  end
  local name = "IpynbAnsi" .. tostring(state.fg or ""):gsub("#", "X") .. (state.bold and "Bold" or "")
  if not groups[name] then
    groups[name] = { fg = state.fg, bold = state.bold }
    define(name)
  end
  return name
end

local function apply(state, params)
  local codes = {}
  for code in (params == "" and "0" or params):gmatch("%d+") do
    codes[#codes + 1] = tonumber(code)
  end
  local i = 1
  while i <= #codes do
    local c = codes[i]
    if c == 0 then
      state.fg, state.bold = nil, nil
    elseif c == 1 then
      state.bold = true
    elseif c == 22 then
      state.bold = nil
    elseif c >= 30 and c <= 37 then
      state.fg = c - 30
    elseif c >= 90 and c <= 97 then
      state.fg = c - 82
    elseif c == 39 then
      state.fg = nil
    elseif c == 38 or c == 48 then
      local color
      if codes[i + 1] == 5 then
        color = palette(codes[i + 2] or 0)
        i = i + 2
      elseif codes[i + 1] == 2 then
        color = rgb(codes[i + 2] or 0, codes[i + 3] or 0, codes[i + 4] or 0)
        i = i + 4
      end
      if c == 38 then
        state.fg = color
      end
    end
    i = i + 1
  end
end

---@param lines string[]
---@return string[] plain
---@return {row: integer, col: integer, end_col: integer, hl: string}[] marks 0-indexed
function M.parse(lines)
  local plain, marks, state = {}, {}, {}
  for row, line in ipairs(lines) do
    -- OSC sequences (hyperlinks, titles) carry nothing we can show.
    line = line:gsub("\27%][^\7\27]*\7", ""):gsub("\27%][^\7\27]*\27\\", "")
    local out, col, pos = {}, 0, 1
    while pos <= #line do
      local s, e, params, final = line:find("\27%[([%d;:?]*)([@-~])", pos)
      local text = line:sub(pos, (s or 0) - 1)
      if text ~= "" then
        local hl = group_for(state)
        if hl then
          marks[#marks + 1] = { row = row - 1, col = col, end_col = col + #text, hl = hl }
        end
        out[#out + 1] = text
        col = col + #text
      end
      if not s then
        break
      end
      if final == "m" then
        apply(state, (params:gsub(":", ";")))
      end
      pos = e + 1
    end
    plain[row] = table.concat(out)
  end
  return plain, marks
end

return M
