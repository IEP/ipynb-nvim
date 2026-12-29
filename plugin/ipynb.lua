if vim.g.loaded_ipynb then
  return
end
vim.g.loaded_ipynb = 1

vim.filetype.add({ extension = { ipynb = "ipynb" } })
vim.treesitter.language.register("markdown", "ipynb")

local function highlights()
  vim.api.nvim_set_hl(0, "IpynbCell", { default = true, link = "Function" })
  vim.api.nvim_set_hl(0, "IpynbOutput", { default = true, link = "Comment" })
end
highlights()

local group = vim.api.nvim_create_augroup("ipynb", { clear = true })

vim.api.nvim_create_autocmd("BufReadCmd", {
  group = group,
  pattern = "*.ipynb",
  callback = function(ev)
    -- Leave fugitive://, gitsigns:// and friends to their own handlers.
    if not ev.match:find("^%a[%w+.-]+://") then
      require("ipynb").open(ev.buf)
    end
  end,
})

vim.api.nvim_create_autocmd({ "BufEnter", "FocusGained" }, {
  group = group,
  pattern = "*.ipynb",
  callback = function(ev)
    require("ipynb").check_changed(ev.buf)
  end,
})

vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = highlights })

local actions = { "refresh", "expand", "markup" }
vim.api.nvim_create_user_command("Ipynb", function(cmd)
  if vim.bo.filetype ~= "ipynb" then
    vim.notify("Not a notebook buffer", vim.log.levels.WARN, { title = "ipynb" })
  elseif vim.tbl_contains(actions, cmd.args) then
    require("ipynb")[cmd.args]()
  else
    vim.notify("Usage: :Ipynb " .. table.concat(actions, "|"), vim.log.levels.ERROR, { title = "ipynb" })
  end
end, {
  nargs = 1,
  desc = "Notebook viewer actions",
  complete = function(lead)
    return vim.tbl_filter(function(a)
      return vim.startswith(a, lead)
    end, actions)
  end,
})
