local wo = vim.opt_local
wo.wrap = true
wo.linebreak = true
wo.breakindent = true
wo.conceallevel = 0 -- raised by render-markdown.nvim when it renders the buffer
wo.spell = false

pcall(vim.treesitter.start, 0, "markdown")
-- Before snacks looks for images, also in buffers that we did not open.
require("ipynb.image").setup_snacks()

vim.keymap.set("n", "]]", function()
  require("ipynb").jump(vim.v.count1)
end, { buffer = true, desc = "Next notebook cell" })
vim.keymap.set("n", "[[", function()
  require("ipynb").jump(-vim.v.count1)
end, { buffer = true, desc = "Previous notebook cell" })
vim.keymap.set("n", "gx", function()
  local image = require("ipynb.image").find(vim.api.nvim_get_current_line())
  vim.ui.open(image or vim.fn.expand("<cfile>"))
end, { buffer = true, desc = "Open image or link externally" })
