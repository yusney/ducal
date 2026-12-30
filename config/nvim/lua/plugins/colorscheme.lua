-- Colorscheme follows the desktop theme chosen with `ducal theme`
-- (~/.config/ducal/current). Falls back to Tokyo Night.
local function current_colorscheme()
  local schemes = {
    ["tokyo-night"] = "tokyonight-night",
    ["gruvbox"] = "gruvbox",
    ["catppuccin"] = "catppuccin-mocha",
    ["nord"] = "nord",
    ["everforest"] = "everforest",
    ["rose-pine"] = "rose-pine-main",
    ["kanagawa"] = "kanagawa-wave",
  }
  local file = io.open(vim.fn.expand("~/.config/ducal/current"), "r")
  if not file then
    return "tokyonight-night"
  end
  local name = vim.trim(file:read("*l") or "")
  file:close()
  return schemes[name] or "tokyonight-night"
end

return {
  {
    "folke/tokyonight.nvim",
    lazy = false,
    priority = 1000,
    opts = {
      style = "night",
      transparent = true, -- let the kitty background show through
      styles = {
        sidebars = "transparent",
        floats = "transparent",
      },
    },
  },
  {
    "ellisonleao/gruvbox.nvim",
    lazy = false,
    priority = 1000,
    opts = { transparent_mode = true },
  },
  -- lazy: only the plugin of the current theme loads
  {
    "catppuccin/nvim",
    name = "catppuccin",
    lazy = true,
    opts = { transparent_background = true },
  },
  { "gbprod/nord.nvim", lazy = true, opts = { transparent = true } },
  {
    "neanias/everforest-nvim",
    main = "everforest",
    lazy = true,
    opts = { transparent_background_level = 1 },
  },
  {
    "rose-pine/neovim",
    name = "rose-pine",
    lazy = true,
    opts = { styles = { transparency = true } },
  },
  { "rebelot/kanagawa.nvim", lazy = true, opts = { transparent = true } },
  {
    "LazyVim/LazyVim",
    opts = { colorscheme = current_colorscheme() },
  },
}
