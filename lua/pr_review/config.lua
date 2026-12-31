-- The plugin's options, as given to `require("pr_review").setup(opts)`.
--   start_page: the view a new review tab opens on: "conversation" (the default: header, description and timeline,
--   with `g4` to the diff) or "files" (Files changed, the diff). Any other value means "conversation".
--   relative_numbers: show hybrid line numbers (the cursor line absolute, the others by distance) in both review
--   windows, so a counted motion such as 5j lands where it looks. A session can flip it with the toggle key.
--   clone_dirs: the folders searched for a local clone of a pull request's repository when `o` opens a file (each folder
--   holds the clones, named like the repository). `~` is expanded; the current directory's repository is checked first.
--   card_width: the widest a card of the Conversation view gets, in columns; a narrower window makes it narrower.
--   icons: "auto" (the default), "nerd" or "plain". Nerd Font glyphs for the state of a pull request, a check or a
--   review, or plain Unicode marks that need no special font; "auto" takes Nerd Font glyphs when `vim.g.have_nerd_font`
--   is set or nvim-web-devicons is loaded.
local M = {}

M.defaults = {
  start_page = "conversation",
  relative_numbers = true,
  clone_dirs = { "~/Projects" },
  card_width = 100,
  icons = "auto",
}

M.options = vim.deepcopy(M.defaults)

-- Replaces the options with the defaults plus `opts`.
function M.set(opts)
  M.options = vim.tbl_extend("force", M.defaults, opts or {})
  return M.options
end

return M
