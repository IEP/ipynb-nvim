local M = {}

function M.check()
  local health = vim.health
  health.start("ipynb")
  for _, lang in ipairs({ "markdown", "markdown_inline" }) do
    if pcall(vim.treesitter.language.inspect, lang) then
      health.ok(("treesitter parser `%s` found"):format(lang))
    else
      health.error(("treesitter parser `%s` missing"):format(lang), { ":TSInstall " .. lang })
    end
  end
  if not (_G.Snacks and Snacks.image) then
    return health.warn("snacks.nvim not found, images are shown as links only")
  end
  if vim.fn.executable("magick") == 1 or vim.fn.executable("convert") == 1 then
    health.ok("ImageMagick found")
  else
    health.error("ImageMagick missing, images will not render", { "brew install imagemagick" })
  end
  if vim.fn.executable("rsvg-convert") == 1 then
    health.ok("rsvg-convert found")
  else
    health.warn("rsvg-convert missing, SVG images will not render", { "brew install librsvg" })
  end
  require("ipynb.image").setup_snacks()
  local env = Snacks.image.terminal.env()
  if env.placeholders then
    health.ok(("terminal `%s` can draw inline images"):format(env.name))
  else
    health.warn("terminal has no known support for inline images, use Ghostty or Kitty")
  end
end

return M
