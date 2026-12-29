# ipynb-nvim

Read Jupyter notebooks in Neovim, with inline images. Read-only: the `.ipynb` file is never modified.

The notebook is shown as markdown, with syntax-highlighted code cells, text outputs, coloured
tracebacks and plots. Markdown markup always stays visible.

## Requirements

- Neovim 0.10+ with the `markdown` and `markdown_inline` treesitter parsers
- [snacks.nvim](https://github.com/folke/snacks.nvim) (part of LazyVim) and ImageMagick, for images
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
    },
  },
}
```

Image size is controlled by snacks:

```lua
{ "folke/snacks.nvim", opts = { image = { doc = { max_width = 120, max_height = 40 } } } }
```

## Usage

Open any `.ipynb` file.

| Key / command     | Action                                              |
| ----------------- | --------------------------------------------------- |
| `]]` / `[[`       | Next / previous cell (accepts a count)              |
| `gx`              | Open the image or link on this line externally      |
| `:Ipynb expand`   | Toggle truncation of long outputs                   |
| `:Ipynb refresh`  | Re-read the file (automatic when it changes on disk) |
| `:checkhealth ipynb` | Check parsers, ImageMagick and terminal          |

To see the raw JSON: `nvim --cmd 'let g:loaded_ipynb = 1' file.ipynb`.

## Notes

- Interactive outputs (Plotly, widgets) are not drawn. HTML-only outputs are reduced to text.
- Remote images in markdown cells are downloaded by snacks when they scroll into view.
- Extracted images are cached in `stdpath("cache")/ipynb`; it is safe to delete.
- Notebooks older than nbformat 4 must be converted with `jupyter nbconvert --to notebook`.

## Tests

```sh
nvim --clean --headless -l tests/run.lua
```

## License

[MIT](LICENSE)
