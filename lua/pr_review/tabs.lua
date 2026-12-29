-- The tab strip above the diff: the four views of the pull request page in GitHub's order, with the counts GitHub
-- shows and the active one highlighted. `build` is pure; `apply` draws it into the strip's one-line buffer. Everything
-- in the strip is ASCII, so a byte column is a screen column.
local counts_lib = require("pr_review.counts")

local M = {}

M.PAGES = {
  { id = "conversation", label = "Conversation" },
  { id = "commits", label = "Commits" },
  { id = "checks", label = "Checks" },
  { id = "files", label = "Files changed" },
}

M.HELP = "g1-g4 or ]v [v switch view"

-- The page whose tab is lit while `page` is showing: a commit's diff belongs to Commits.
local function tab_of(page)
  return page == "commit" and "commits" or page
end

-- The counts GitHub shows on the tabs, from what is known: the model's counts, and the loaded checks when they are in.
function M.counts(pr, data)
  if not pr then
    return {}
  end
  local checks = data and data.checks and #data.checks.rows or (pr.checks and pr.checks.total)
  return {
    conversation = pr.conversation_count,
    commits = data and data.commits and #data.commits or pr.commit_count,
    checks = checks,
    files = #pr.files,
  }
end

-- Returns { lines, marks, spans, items }: one line; `spans` are { page, first, last } byte columns (0-based, last
-- exclusive) so a click finds its tab. `opts.commit` names the commit being viewed; `opts.width` drops the key help
-- when it does not fit.
function M.build(pr, page, opts)
  opts = opts or {}
  local counts = M.counts(pr, opts.data)
  local active = tab_of(page)
  local text, marks, spans = " ", {}, {}
  for _, tab in ipairs(M.PAGES) do
    local label = " " .. tab.label
    local count = counts[tab.id]
    local first = #text
    local lit = tab.id == active
    text = text .. label
    if count then
      text = text .. " " .. count
    end
    text = text .. " "
    marks[#marks + 1] = { 1, first, #text, lit and "PRReviewTabActive" or "PRReviewTab", 100 }
    if count then
      local from = first + #label + 1
      marks[#marks + 1] =
        { 1, from, from + #tostring(count), lit and "PRReviewTabActive" or "PRReviewTabCount", 101 }
    end
    spans[#spans + 1] = { tab.id, first, #text }
    text = text .. " "
  end
  if pr then
    local stat = counts_lib.stat(counts_lib.total(pr))
    vim.list_extend(marks, counts_lib.marks(1, #text + 1, stat))
    text = text .. " " .. stat.text
  end
  if opts.commit then
    local shown = "commit " .. opts.commit
    marks[#marks + 1] = { 1, #text + 1, #text + 1 + #shown, "PRReviewSha" }
    text = text .. " " .. shown
  end
  if not opts.width or #text + #M.HELP + 3 <= opts.width then
    marks[#marks + 1] = { 1, #text + 3, #text + 3 + #M.HELP, "PRReviewMeta" }
    text = text .. "   " .. M.HELP
  end
  return { lines = { text }, marks = marks, spans = spans, items = {} }
end

-- The page whose tab covers byte column `col` (0-based) of the strip, or nil.
function M.page_at(built, col)
  for _, span in ipairs(built.spans) do
    if col >= span[2] and col < span[3] then
      return span[1]
    end
  end
end

-- The page `delta` tabs from `page`, wrapping around.
function M.step(page, delta)
  local at = 1
  for i, tab in ipairs(M.PAGES) do
    if tab.id == tab_of(page) then
      at = i
    end
  end
  return M.PAGES[(at - 1 + delta) % #M.PAGES + 1].id
end

return M
