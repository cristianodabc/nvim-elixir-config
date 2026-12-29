-- The icons of the review views, in one of two sets: Nerd Font glyphs (Octicons, as on GitHub), or plain Unicode
-- marks that every font has. The `icons` option of `setup` picks: "nerd", "plain", or "auto" (the default), which
-- takes Nerd Font glyphs when `vim.g.have_nerd_font` is set or nvim-web-devicons is loaded. Every icon is one column
-- wide and is always followed by a space in the views, so the columns line up in both sets.
local config = require("pr_review.config")

local M = {}

local NERD = {
  open = 0xf407, -- git-pull-request
  draft = 0xf4dd, -- git-pull-request-draft
  merged = 0xf419, -- git-merge
  closed = 0xf4dc, -- git-pull-request-closed
  ok = 0xf00c, -- check
  fail = 0xf00d, -- x
  wait = 0xf444, -- dot-fill
  skipped = 0xf05e, -- circle-slash
  approved = 0xf00c,
  changes = 0xf00d,
  commented = 0xf444,
  pending = 0xf111, -- circle
  bell = 0xf0f3, -- bell
  commit = 0xf417, -- git-commit
  file_A = 0xf457, -- diff-added
  file_M = 0xf459, -- diff-modified
  file_D = 0xf458, -- diff-removed
  file_R = 0xf45a, -- diff-renamed
  issue_open = 0xf41b, -- issue-opened
  issue_closed = 0xf41d, -- issue-closed
  issue_skipped = 0xf05e, -- circle-slash: closed as not planned
}

local PLAIN = {
  open = "●",
  draft = "○",
  merged = "◆",
  closed = "✗",
  ok = "✓",
  fail = "✗",
  wait = "●",
  skipped = "○",
  approved = "✓",
  changes = "✗",
  commented = "●",
  pending = "○",
  bell = "●",
  commit = "●",
  file_A = "A",
  file_M = "M",
  file_D = "D",
  file_R = "R",
  issue_open = "●",
  issue_closed = "✓",
  issue_skipped = "○",
}

-- "nerd" or "plain": what the option says, or for "auto" what the editor has.
function M.mode()
  local want = config.options.icons
  if want == "nerd" or want == "plain" then
    return want
  end
  if vim.g.have_nerd_font == true or package.loaded["nvim-web-devicons"] ~= nil then
    return "nerd"
  end
  return "plain"
end

-- The icon named `name` in the set in use, as one character.
function M.get(name)
  local glyph = (M.mode() == "nerd" and NERD or PLAIN)[name]
  if type(glyph) == "number" then
    return vim.fn.nr2char(glyph)
  end
  return glyph or ""
end

return M
