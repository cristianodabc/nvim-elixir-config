-- The Commits view: the pull request's commits oldest first, grouped by day like GitHub's list, each with the check
-- mark of its status, its short sha, the first line of its message, the author and a relative date. A key shows the
-- full message, `<cr>` opens the commit's diff in the diff window, and the browser key opens it on GitHub. `normalize`
-- and `build` are pure.
local icons = require("pr_review.icons")
local timefmt = require("pr_review.timefmt")

local M = {}

local function first_line(message)
  return (message or ""):match("^[^\n]*") or ""
end

-- The status of a commit's checks as the icon name and group of its mark: green check, red cross, yellow dot.
M.STATUS = {
  SUCCESS = { "ok", "PRReviewOk" },
  FAILURE = { "fail", "PRReviewFail" },
  ERROR = { "fail", "PRReviewFail" },
  PENDING = { "wait", "PRReviewWait" },
  EXPECTED = { "wait", "PRReviewWait" },
}

local MONTHS =
  { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- "Jan 1, 2026" for an ISO date, in UTC, or nil when the text is not a date.
function M.day_label(iso)
  local y, m, d = tostring(iso or ""):match("^(%d+)-(%d+)-(%d+)")
  if not y then
    return nil
  end
  return ("%s %d, %d"):format(MONTHS[tonumber(m)] or "?", tonumber(d), tonumber(y))
end

-- The REST list as the view keeps it: { sha, short, title, message, author, date, url, status }. `statuses` maps a
-- commit's sha to its checks state (SUCCESS, FAILURE, PENDING ...) when it is known.
function M.normalize(raw, statuses)
  local out = {}
  for _, c in ipairs(raw or {}) do
    local commit = c.commit or {}
    local who = commit.author or {}
    out[#out + 1] = {
      sha = c.sha,
      short = (c.sha or ""):sub(1, 7),
      title = first_line(commit.message),
      message = commit.message or "",
      author = c.author and c.author.login or who.name or "ghost",
      date = who.date or (commit.committer and commit.committer.date),
      url = c.html_url,
      status = statuses and statuses[c.sha] or nil,
    }
  end
  return out
end

-- Lays the list out. `opts`: now, `state` "loading" or "error" with `error`. Returns { lines, marks, items } with
-- `items[row] = { kind = "commit", key = "commit:" .. c.sha, commit = c }`.
function M.build(commits, opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local lines, marks, items = {}, {}, {}
  local function add(text, group, item)
    lines[#lines + 1] = text
    items[#lines] = item
    if group then
      marks[#marks + 1] = { #lines, 0, #text, group }
    end
    return #lines
  end
  if not commits then
    if opts.state == "error" then
      add(" Could not load the commits: " .. tostring(opts.error), "PRReviewDeleteSign")
      add(" Press R to try again.", "PRReviewMeta")
    else
      add(" Loading the commits ...", "PRReviewMeta")
    end
    return { lines = lines, marks = marks, items = items }
  end
  add((" Commits  %d"):format(#commits), "PRReviewSection")
  if #commits == 0 then
    add("")
    add("  No commits.", "PRReviewMeta")
  end
  local day, first = nil, true
  for _, c in ipairs(commits) do
    local label = M.day_label(c.date)
    if first or label ~= day then
      first, day = false, label
      add("")
      add(" Commits on " .. (label or "an unknown day"), "PRReviewMeta")
    end
    local mark = M.STATUS[c.status or ""]
    local glyph = mark and icons.get(mark[1]) or " "
    local lead = "  " .. glyph .. " "
    local head = lead .. c.short
    local row =
      add(head .. "  " .. c.title, nil, { kind = "commit", key = "commit:" .. c.sha, commit = c })
    if mark then
      marks[#marks + 1] = { row, 2, 2 + #glyph, mark[2] }
    end
    marks[#marks + 1] = { row, #lead, #head, "PRReviewSha" }
    local meta = ("   %s · %s"):format(c.author, timefmt.relative(c.date, now))
    lines[row] = lines[row] .. meta
    marks[#marks + 1] = { row, #lines[row] - #meta, #lines[row], "PRReviewMeta" }
  end
  return { lines = lines, marks = marks, items = items }
end

-- The lines of the full message window: the sha line, then the message.
function M.message_lines(commit)
  local lines = { ("%s  %s · %s"):format(commit.short, commit.author, commit.date or ""), "" }
  vim.list_extend(lines, vim.split(commit.message, "\n", { plain = true }))
  return lines
end

return M
