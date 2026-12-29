# ipynb-nvim

Read Jupyter notebooks in Neovim, with inline images. Read-only: the `.ipynb` file is never modified.

The notebook is shown as markdown, with syntax-highlighted code cells, text outputs, coloured
tracebacks and plots. It is rendered by
[render-markdown.nvim](https://github.com/MeanderingProgrammer/render-markdown.nvim), like any markdown file;
`:Ipynb markup` switches to the plain markup, with table columns lined up.

## Requirements

- Neovim 0.10+ with the `markdown` and `markdown_inline` treesitter parsers
- [snacks.nvim](https://github.com/folke/snacks.nvim) (part of LazyVim) and ImageMagick, for images
- `rsvg-convert` (`brew install librsvg`), for SVG images; they are skipped without it
- Ghostty, Kitty or Rex. Elsewhere images are shown as links; `gx` opens them.

## Install (LazyVim)

`~/.config/nvim/lua/plugins/ipynb.lua`:

```lua
return {
  {
    "IEP/ipynb-nvim",
    main = "ipynb",
    lazy = false, -- only registers autocommands, the rest loads on demand
    opts = {
      max_output_lines = 200, -- longer text outputs are cut off
      remote_images = false, -- set to true to download linked https images
    },
  },
  {
    "MeanderingProgrammer/render-markdown.nvim", -- from the lang.markdown extra
    optional = true,
    ft = { "ipynb" },
  },
}
```

Leave out the second entry to always see the markup.

Image size is controlled by snacks:

```lua
{ "folke/snacks.nvim", opts = { image = { doc = { max_width = 120, max_height = 40 } } } }
```

Separator colours are the highlight groups `IpynbCell` and `IpynbOutput`.

## Usage

Open any `.ipynb` file.

| Key / command     | Action                                              |
| ----------------- | --------------------------------------------------- |
| `]]` / `[[`       | Next / previous cell (accepts a count)              |
| `gx`              | Open the image or link on this line externally      |
| `:Ipynb expand`   | Toggle truncation of long outputs                   |
| `:Ipynb markup`   | Toggle between rendered markdown and visible markup |
| `:Ipynb refresh`  | Re-read the file (automatic when it changes on disk) |
| `:checkhealth ipynb` | Check parsers, ImageMagick and terminal          |

To see the raw JSON: `nvim --cmd 'let g:loaded_ipynb = 1' file.ipynb`.

## Notes

- Interactive outputs (Plotly, widgets) are not drawn. HTML-only outputs are reduced to text.
- Remote images in markdown cells are not downloaded unless `remote_images = true`.
- PNG, JPEG, GIF, WebP and SVG images are drawn, after checking that the content matches the type and that
  SVGs reference nothing external. SVGs are drawn by `rsvg-convert`, never by ImageMagick. Mermaid diagrams also need `remote_images = true`.
- Extracted images are cached in `stdpath("cache")/ipynb`; it is safe to delete.
- Notebooks older than nbformat 4 must be converted with `jupyter nbconvert --to notebook`.

## Tests

```sh
nvim --clean --headless -l tests/run.lua
```

## License

[MIT](LICENSE)
