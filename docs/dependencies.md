# Neovim dependencies

External tools used by this configuration. Lazy.nvim installs the Neovim plugins themselves.

## 1. Prerequisites

Install [Homebrew](https://brew.sh), then install the Xcode command-line tools:

```shell
xcode-select --install
```

This supplies Git, Make, and a C compiler. Lazy.nvim needs Git to download plugins, while Tree-sitter needs the build tools to compile parsers.

## 2. Required tools

```shell
brew install neovim ripgrep fd tree-sitter-cli lazygit stylua lua-language-server pandoc
brew install --cask font-fira-code-nerd-font
```

| Tool | Why it is needed | Used by |
| --- | --- | --- |
| `neovim` 0.12 or newer | Runs this configuration | The editor and nvim-treesitter |
| `ripgrep` (`rg`) | Fast project text search | Telescope, Grug Far, Obsidian |
| `fd` | Fast file discovery | Telescope |
| `tree-sitter-cli` | Installs and updates syntax parsers | nvim-treesitter |
| `lazygit` | Interactive Git interface | Snacks |
| `stylua` | Formats Lua files | conform.nvim |
| `lua-language-server` | Lua diagnostics, navigation, and completion | Neovim LSP and nvim-cmp |
| `pandoc` | Renders feed entries as Markdown | feed.nvim |
| Nerd Font | Supplies the icons used by the interface | Bufferline, Lualine, nvim-tree, devicons |

Tree-sitter also uses the compiler, `curl`, and `tar` supplied by macOS and the command-line tools. Use Tree-sitter CLI 0.26.1 or newer and ripgrep 14 or newer.

## 3. Dexter

Dexter provides Elixir language-server features when `dexter` is available. Install it only if needed:

```shell
brew install asdf
asdf plugin add dexter https://github.com/remoteoss/dexter.git
asdf install dexter 0.7.1
asdf set --home dexter 0.7.1
dexter version
```

Elixir and Erlang installation is intentionally not covered here.

## 4. Optional integrations

Install only what you use.

| Feature | Installation | Why it is needed |
| --- | --- | --- |
| Pull request reviewer | `brew install gh`, then `gh auth login` | Reads and writes pull requests, issues, and notifications |
| Linear reader | `curl` 7.84 or newer and `LINEAR_API_KEY` | Reads issues from the Linear API |
| Herdr | The [Herdr](https://herdr.dev) app | Sends code annotations to an agent from Neovim |
| Obsidian | Obsidian app, `ripgrep`, and `OBSIDIAN_VAULT` | Opens the vault, searches notes, and launches the desktop app |
| Org agenda | `OBSIDIAN_VAULT` | Keeps the agenda in the vault's `agenda` folder |
| Tests | The current project's test runner | Allows vim-test to execute tests |

Set the Obsidian vault and the Linear key in your shell, without committing either:

```shell
export OBSIDIAN_VAULT="/path/to/vault"
export LINEAR_API_KEY="your-key"
```

Create the key in [Linear's settings](https://linear.app/settings/account/security).

## 5. Inline images and Mermaid diagrams

`snacks.image` draws images and `mermaid` code blocks inline in the buffer. It needs a terminal that
speaks the Kitty graphics protocol: Ghostty, Kitty, or WezTerm.

```shell
brew install imagemagick mermaid-cli
```

| Tool | Why it is needed | Used by |
| --- | --- | --- |
| `imagemagick` (`magick`) | Converts SVG, PDF, and raster sources to PNG and reads their dimensions | snacks.image |
| `mermaid-cli` (`mmdc`) | Renders Mermaid diagrams to PNG | snacks.image |
| `tectonic` | Renders LaTeX math expressions. Only needed when `image.math` stays enabled | snacks.image |

`mmdc` drives a headless Chrome through Puppeteer and does not ship one. Install the build it asks
for, then confirm the whole chain works:

```shell
npx --yes puppeteer@latest browsers install chrome-headless-shell
printf 'graph TD\n  A[Start] --> B[End]\n' > /tmp/t.mmd
mmdc -i /tmp/t.mmd -o /tmp/t.png && magick identify /tmp/t.png
```

If `mmdc` reports a version of `chrome-headless-shell` it cannot find, rerun the install command
with that exact version appended, such as `chrome-headless-shell@152.0.7977.75`.

## 6. Install and verify Neovim plugins

Start Neovim and run:

```vim
:Lazy sync
:checkhealth
```

Useful feature checks:

```vim
:ConformInfo
:checkhealth snacks
:Obsidian check
```

Plugins not represented above are implemented in Lua and need no separate system installation.
