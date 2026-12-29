-- Cycles in Linear's words: a cycle's name, dates, progress and whether it is current, upcoming or past, and the page
-- that lists a team's cycles. Pure, like linear.list_view; linear.screen draws the page.
local conversation = require("pr_review.conversation")
local timefmt = require("pr_review.timefmt")

local M = {}

local META = "PRReviewMeta"
local SECTIONS = { { "current", "Current" }, { "upcoming", "Upcoming" }, { "past", "Past" } }

-- "Cycle 12".
function M.number(cycle)
  return ("Cycle %d"):format(cycle.number)
end

-- "Cycle 12", or "Cycle 12 · Hardening" when the cycle has a name.
function M.label(cycle)
  return cycle.name and (M.number(cycle) .. " · " .. cycle.name) or M.number(cycle)
end

function M.status(cycle)
  return cycle.isActive and "current" or cycle.isFuture and "upcoming" or "past"
end

-- "Jan 5 – Jan 19" in the local time zone, with the year when the cycle does not end in the year of `now`.
function M.dates(cycle, now)
  local from, to = timefmt.parse(cycle.startsAt), timefmt.parse(cycle.endsAt)
  if not from or not to then
    return "no dates"
  end
  local function day(at)
    return (os.date("%b %d", at):gsub(" 0", " "))
  end
  local year = os.date("%Y", to)
  return day(from) .. " – " .. day(to) .. (year == os.date("%Y", now) and "" or ", " .. year)
end

-- The issues done and in the cycle: counted from its issues (linear.api), else the last of the daily counts Linear
-- keeps; nil without either.
function M.counts(cycle)
  if cycle.counts then
    return cycle.counts[1], cycle.counts[2]
  end
  local all, done = cycle.issueCountHistory or {}, cycle.completedIssueCountHistory or {}
  if all[#all] then
    return done[#done] or 0, all[#all]
  end
end

-- "5/10 done", with the share when `percent`.
function M.progress(cycle, percent)
  local done, all = M.counts(cycle)
  if not done then
    return "no progress yet"
  elseif all == 0 then
    return "no issues yet"
  end
  local text = ("%d/%d done"):format(done, all)
  if percent then
    text = text .. (" (%d%%)"):format(math.floor(done * 100 / all + 0.5))
  end
  return text
end

-- The line under a cycle's title: its dates, whether it is current, and its progress.
function M.summary(cycle, now)
  local status = M.status(cycle)
  return ("%s · %s · %s"):format(
    M.dates(cycle, now),
    status:sub(1, 1):upper() .. status:sub(2),
    M.progress(cycle, true)
  )
end

-- The cycles by section: current, upcoming with the next one first, past with the last one first.
function M.sections(cycles)
  local out = { current = {}, upcoming = {}, past = {} }
  for _, cycle in ipairs(cycles) do
    table.insert(out[M.status(cycle)], cycle)
  end
  for name, list in pairs(out) do
    table.sort(list, function(a, b)
      if name == "upcoming" then
        return a.number < b.number
      end
      return a.number > b.number
    end)
  end
  return out
end

local function padded(text, width)
  return text .. (" "):rep(width - vim.fn.strdisplaywidth(text))
end

-- Lays out a team's cycles. `page` is { team, data = { cycles, more }|nil, state, error }; `opts` is { now, width }.
-- Returns { lines, marks, items, first } like the list: `items[row]` is { kind = "cycle", key, cycle } on a cycle.
function M.build(page, opts)
  opts = opts or {}
  local now, width = opts.now or os.time(), opts.width or 100
  local cut = require("linear.list_view").cut
  local w = conversation.writer(width)
  w.segments({
    { " Linear", "PRReviewSection" },
    { "  " .. page.team.name .. " · Cycles", "PRReviewTitle" },
  })
  w.add("")
  if not page.data then
    if page.state == "error" then
      w.add(" " .. tostring(page.error), "PRReviewFail")
      w.add(" Press r to try again.", META)
    else
      w.add(" Loading the cycles ...", META)
    end
    return { lines = w.lines, marks = w.marks, items = w.items }
  end
  if page.state == "error" then
    w.add(" Could not refresh: " .. tostring(page.error), "PRReviewFail")
    w.add("")
  end
  local cycles, first = page.data.cycles, nil
  if #cycles == 0 then
    w.add("  " .. page.team.name .. " has no cycles yet.", META)
    return { lines = w.lines, marks = w.marks, items = w.items }
  end
  local number_width, name_width, dates_width = 0, 0, 0
  for _, cycle in ipairs(cycles) do
    number_width = math.max(number_width, #M.number(cycle))
    name_width = math.max(name_width, vim.fn.strdisplaywidth(cycle.name or ""))
    dates_width = math.max(dates_width, vim.fn.strdisplaywidth(M.dates(cycle, now)))
  end
  name_width = math.min(name_width, math.max(width - number_width - dates_width - 24, 10))
  local sections = M.sections(cycles)
  for _, section in ipairs(SECTIONS) do
    local list = sections[section[1]]
    if #list > 0 or section[1] == "current" then
      if w.lines[#w.lines] ~= "" then
        w.add("")
      end
      w.add(" " .. section[2], "PRReviewSection")
      if #list == 0 then
        w.add("  No current cycle.", META)
      end
      for _, cycle in ipairs(list) do
        local row = w.segments({
          { "  " .. padded(M.number(cycle), number_width), "PRReviewSha" },
          { "  " .. padded(cut(cycle.name or "", name_width), name_width) },
          { "  " .. padded(M.dates(cycle, now), dates_width), META },
          { "  " .. M.progress(cycle), META },
        }, { kind = "cycle", key = "cycle:" .. cycle.id, cycle = cycle })
        first = first or row
      end
    end
  end
  if page.data.more then
    w.add("")
    w.add("  Linear has older cycles; these are the newest.", META)
  end
  return { lines = w.lines, marks = w.marks, items = w.items, first = first }
end

return M
