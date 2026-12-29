# Neovim configuration

An opinionated Neovim setup for Elixir-focused development on macOS. It also includes a GitHub pull request reviewer, a Linear reader, Lua language support, Git and worktree workflows, and Obsidian and Org integration.

This is a personal configuration rather than a general-purpose Neovim distribution. Machine-specific integrations are isolated behind environment variables or documented conventions where practical.

## Highlights

- Native Neovim LSP configuration for Dexter and Lua, with floating previews for definitions and references.
- Tree-sitter syntax highlighting and indentation.
- Completion, diagnostics, formatting, and test navigation.
- Telescope search, nvim-tree file browsing, and project-wide replacement.
- Gitsigns, LazyGit, permalinks, and tab-local worktree switching.
- GitHub pull request review, issues, and notifications in Neovim, through the GitHub CLI.
- Read-only Linear issues in their own tab.
- News feeds grouped by topic, with a tag picker.
- Optional Obsidian notes and an Org agenda kept in the same vault.

## Requirements

- macOS with the Xcode command-line tools.
- Neovim 0.12 or newer. The configured nvim-treesitter branch requires Neovim 0.12.
- Git and the required command-line tools listed in [docs/dependencies.md](docs/dependencies.md).
- A Nerd Font configured in the terminal.

Dexter, the pull request reviewer, the Linear reader, Obsidian, Org, and Herdr are optional. Their plugin specifications can remain installed when the corresponding executable or environment variable is unavailable.

## Installation

1. Install the external tools in [docs/dependencies.md](docs/dependencies.md).
2. Check out this repository at `~/.config/nvim`.
3. Start Neovim. The configuration bootstraps lazy.nvim automatically.
4. Run `:Lazy sync`, restart Neovim, and run `:checkhealth`.

Back up an existing `~/.config/nvim` directory before replacing it.

## Keymaps

The leader key is `Space`; the local leader is `,`. Press `Space` and pause to open which-key and discover the available mappings.

| Prefix | Area |
| --- | --- |
| `<leader>a` | Org agenda |
| `<leader>b` | Buffers |
| `<leader>c` | Code and LSP actions |
| `<leader>f` | File and project discovery |
| `<leader>g` | Git, diffs, links, and worktrees |
| `<leader>gv` | Pull request review and GitHub issues |
| `<leader>h` | Herdr agent |
| `<leader>l` | Linear issues |
| `<leader>n` | News feeds |
| `<leader>o` | Obsidian notes |
| `<leader>s` | Search and replacement |
| `<leader>t` | Tests |
| `<leader>u` | UI and utility toggles |
| `<leader>x` | Diagnostics |

Mappings are defined close to the behavior they invoke and include descriptions consumed by which-key. General mappings live in `lua/config/keymaps.lua`; plugin mappings live with their plugin specifications.

### LSP previews

| Mapping | Action |
| --- | --- |
| `gpd` | Preview definition |
| `gpt` | Preview type definition |
| `gpi` | Preview implementation |
| `gpD` | Preview declaration |
| `gpr` | Preview references |
| `gpc` | Close all preview windows |

## Pull request reviewer

`lua/pr_review` opens a GitHub pull request in its own tab page, with Conversation, Commits, Checks, and Files changed views. It reads and writes GitHub through the GitHub CLI, so run `gh auth login` first. Comments can wait in a pending review until you submit it. Posting at once, submitting, merging, closing, and the other changes to the pull request ask for confirmation first.

| Mapping or command | Action |
| --- | --- |
| `<leader>gvv` | Pick a pull request: waiting for your review, yours, or open in this repository |
| `<leader>gvw` | Only the pull requests waiting for your review |
| `<leader>gvb` | This branch's pull request |
| `<leader>gvn`, `:PRReview owner/name#N` | One pull request, by number or URL |
| `<leader>gvI`, `:Issues` | This repository's issues |
| `<leader>gn` | Unread GitHub notifications |

Inside the tab, `?` lists every key. `o` opens a file from a local clone, searched for in the current directory and in the folders of `clone_dirs`. Set `clone_dirs`, `start_page`, `relative_numbers`, and `icons` in `lua/plugins/pr_review.lua`.

Unread notifications are polled about once a minute from startup and shown as a statusline badge. To turn that off, remove the `require("pr_review.notifications").start()` line in the same file.

## Linear reader

`lua/linear` shows Linear issues in their own tab page. It is read-only: nothing in it creates, edits, or comments on an issue. It needs a [personal API key](https://linear.app/settings/account/security) in an environment variable, exported before Neovim starts:

```shell
export LINEAR_API_KEY="your-key"
```

Set it from a secret manager or an untracked shell file, never in this repository. The key is sent only to Linear.

| Mapping or command | Action |
| --- | --- |
| `<leader>ll`, `:Linear` | Issue list: yours, a team's, a project's, or a search, with filters |
| `<leader>ln`, `:Linear ABC-123` | One issue, by identifier or link |
| `<leader>l/` | Search every issue |
| `<leader>lc`, `:Linear cycle` | Issues of the current cycle, with its dates and progress |
| `<leader>lC`, `:Linear cycles` | A team's cycles: current, upcoming, and past |

Inside the tab, `?` lists every key.

## Organization

```text
.
├── init.lua                 ordered startup entry point
├── lua/
│   ├── config/              editor-wide configuration and custom behavior
│   ├── linear/              read-only Linear issue reader
│   ├── plugins/             lazy.nvim specifications grouped by capability
│   └── pr_review/           GitHub pull request reviewer
├── docs/                    focused setup guides
└── lazy-lock.json           pinned plugin revisions
```

`init.lua` loads compatibility helpers, options, diagnostics, lazy.nvim, LSP configuration, worktree commands, and general keymaps in that order. Every module under `lua/plugins` is imported automatically by lazy.nvim.

Plugin specifications are grouped by user-facing capability rather than one file per plugin. A plugin such as Snacks may therefore appear in several files; lazy.nvim merges those specifications into one configuration.

## Local conventions

- Telescope discovers projects below `~/Projects` and excludes `~/Projects/.worktrees` from its project history.
- `OBSIDIAN_VAULT` must point to an existing vault before the Obsidian integration is used. The vault is also added to the project picker, and the Org agenda lives in its `agenda` folder.
- Obsidian note templates come from the vault's `templates` folder. The `{{phrase}}` placeholder is filled with a random line of `templates/quotes.md`, and `{{skyrim_date}}` with the note's day in the Skyrim calendar.
- The worktree picker also lists the task worktrees of a [Firstmate](https://github.com/kunchenguid/firstmate) home, read from `FM_HOME` or `~/Projects/firstmate`. Without one, it lists only the repository's own worktrees.
- `<leader>ta` follows the conventional Elixir `lib/` and `test/` layout. When no matching test exists, it creates a basic ExUnit test file.

Keep credentials and machine-specific paths out of the repository. Prefer environment variables for local overrides.

## Maintenance

- Run `:Lazy check` to inspect available plugin updates and `:Lazy sync` after changing plugin specifications or the lockfile.
- Run `:TSUpdate` after updating nvim-treesitter.
- Format Lua with `stylua init.lua lua` and verify it with `stylua --check init.lua lua`.
- Run `:checkhealth` after dependency, plugin, or Neovim upgrades.

## Guides

- [System dependencies](docs/dependencies.md)
