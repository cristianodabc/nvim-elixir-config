-- Highlight groups, linked to standard groups so any color scheme gives sensible colors. `default = true` lets a
-- color scheme or the user override any of them.
local M = {}

local LINKS = {
  PRReviewAdd = "DiffAdd",
  PRReviewDelete = "DiffDelete",
  PRReviewAddSign = "Added",
  PRReviewDeleteSign = "Removed",
  PRReviewModified = "Changed",
  PRReviewGutter = "LineNr",
  PRReviewHeader = "Title",
  PRReviewHeaderLine = "CursorLine",
  PRReviewHunk = "Comment",
  PRReviewHunkLine = "Folded",
  PRReviewNote = "WarningMsg",
  PRReviewThreadBar = "DiagnosticInfo",
  PRReviewThreadAuthor = "Identifier",
  PRReviewThreadBody = "Normal",
  PRReviewThreadDim = "Comment",
  PRReviewPending = "DiagnosticWarn",
  PRReviewViewed = "DiagnosticOk",
  PRReviewTitle = "Title",
  PRReviewMeta = "Comment",
  PRReviewSection = "Statement",
  PRReviewFolder = "Directory",
  PRReviewPanelCurrent = "Visual",
  PRReviewPendingMark = "DiagnosticVirtualTextWarn",
  -- The inline compose box under a line: its editable rows, its title row and its footer
  PRReviewCompose = "NormalFloat",
  PRReviewComposeTitle = "Title",
  PRReviewComposeHint = "Comment",
  PRReviewHintKey = "Special",
  PRReviewHint = "Comment",
  PRReviewStatus = "Statement",
  -- The tab strip above the diff, and the page views
  PRReviewTab = "TabLine",
  PRReviewTabActive = "TabLineSel",
  PRReviewTabFill = "TabLineFill",
  PRReviewTabCount = "Comment",
  PRReviewOk = "DiagnosticOk",
  PRReviewFail = "DiagnosticError",
  PRReviewWait = "DiagnosticWarn",
  PRReviewSkip = "Comment",
  PRReviewSha = "Number",
  PRReviewBranch = "Directory",
  PRReviewAssoc = "Comment",
  -- The borders of the Conversation cards: a plain one, a bot's, and a review that approved or requested changes
  PRReviewCard = "NonText",
  PRReviewCardBot = "DiagnosticInfo",
  PRReviewCardApproved = "DiagnosticOk",
  PRReviewCardChanges = "DiagnosticError",
  -- Markdown in the description and the comments
  PRReviewMdH1 = "@markup.heading.1",
  PRReviewMdH2 = "@markup.heading.2",
  PRReviewMdH3 = "@markup.heading.3",
  PRReviewMdBold = "@markup.strong",
  PRReviewMdItalic = "@markup.italic",
  PRReviewMdStrike = "@markup.strikethrough",
  PRReviewMdCode = "@markup.raw",
  PRReviewMdCodeBlock = "ColorColumn",
  PRReviewMdLink = "@markup.link.label",
  PRReviewMdUrl = "@markup.link.url",
  PRReviewMdImage = "Comment",
  PRReviewMdQuote = "@markup.quote",
  PRReviewMdRule = "Comment",
  PRReviewMdBullet = "@markup.list",
  PRReviewMdTodo = "DiagnosticWarn",
  PRReviewMdDone = "DiagnosticOk",
  PRReviewMdDoneText = "Comment",
}

-- Groups that take the color of another group and add weight (a link cannot): the state of a pull request. Only the
-- foreground is ever set, so no background changes.
local DERIVED = {
  PRReviewStateOpen = "DiagnosticOk",
  PRReviewStateMerged = "Statement",
  PRReviewStateClosed = "DiagnosticError",
  PRReviewStateDraft = "NonText",
}

local function fg_of(group)
  local ok, spec = pcall(vim.api.nvim_get_hl, 0, { name = group, link = false })
  return ok and spec and spec.fg or nil
end

-- The editor's background and text colors, or black and white by `background` when the scheme sets none.
local function normal_colors()
  local ok, spec = pcall(vim.api.nvim_get_hl, 0, { name = "Normal", link = false })
  spec = ok and spec or {}
  local dark = vim.o.background ~= "light"
  return spec.bg or (dark and 0x000000 or 0xffffff), spec.fg or (dark and 0xffffff or 0x000000)
end

local function channels(color)
  return math.floor(color / 65536) % 256, math.floor(color / 256) % 256, color % 256
end

local function luminance(color)
  local function lin(v)
    v = v / 255
    return v <= 0.03928 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4
  end
  local r, g, b = channels(color)
  return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
end

-- WCAG contrast ratio of two 0xRRGGBB colors.
function M.contrast(a, b)
  local la, lb = luminance(a), luminance(b)
  if la < lb then
    la, lb = lb, la
  end
  return (la + 0.05) / (lb + 0.05)
end

local function mix(a, b, t)
  local ar, ag, ab = channels(a)
  local br, bg, bb = channels(b)
  local function one(x, y)
    return math.floor(x + (y - x) * t + 0.5)
  end
  return one(ar, br) * 65536 + one(ag, bg) * 256 + one(ab, bb)
end

-- `color` moved toward `fg` until it reads on `bg` (contrast 4.5), so a dark label color shows in a dark editor.
function M.readable(color, bg, fg)
  local out = color
  for _ = 1, 8 do
    if M.contrast(out, bg) >= 4.5 then
      break
    end
    out = mix(out, fg, 0.2)
  end
  return out
end

M.labels = {}

-- The group for a label's color ("d73a4a"): text in that color, never a background. Made on first use and made again
-- when the color scheme changes.
function M.label_group(hex)
  local name = "PRReviewLabel_" .. hex:lower()
  local color = tonumber(hex, 16)
  if not color then
    return "PRReviewMeta"
  end
  M.labels[name] = color
  local bg, fg = normal_colors()
  vim.api.nvim_set_hl(0, name, { fg = M.readable(color, bg, fg) })
  return name
end

function M.setup()
  for group, link in pairs(LINKS) do
    vim.api.nvim_set_hl(0, group, { link = link, default = true })
  end
  for group, from in pairs(DERIVED) do
    local fg = fg_of(from)
    if fg then
      vim.api.nvim_set_hl(0, group, { fg = fg, bold = true })
    else
      vim.api.nvim_set_hl(0, group, { link = from })
    end
  end
  for _, color in pairs(M.labels) do
    M.label_group(("%06x"):format(color))
  end
end

return M
