-- The Conversation view: the header, the pull request description rendered as markdown, then the discussion in time
-- order the way the page shows it, each item in its own bordered card (pr_review.cards): comments (author, association
-- badges, time, `edited`, the body, reactions), timeline events (labels, review requests, commits, force pushes ...),
-- and each submitted review with its state, its summary and, grouped under it, a pointer for each of its review threads
-- that jumps to the thread in the diff. The merge box ends it. `normalize` and `build` are pure; the page draws what
-- `build` returns.
local cards = require("pr_review.cards")
local header = require("pr_review.header")
local markdown = require("pr_review.markdown")
local merge_box = require("pr_review.merge_box")
local icons = require("pr_review.icons")
local model = require("pr_review.model")
local segments = require("pr_review.segments")
local timeline = require("pr_review.timeline")
local timefmt = require("pr_review.timefmt")

local M = {}

local function login(user)
  return user and user.login or "ghost"
end

local function is_bot(user)
  return user ~= nil and (user.__typename == "Bot" or vim.endswith(user.login or "", "[bot]"))
end

M.ASSOCIATION = {
  OWNER = "Owner",
  MEMBER = "Member",
  COLLABORATOR = "Collaborator",
  CONTRIBUTOR = "Contributor",
  FIRST_TIME_CONTRIBUTOR = "First-time contributor",
  FIRST_TIMER = "First-timer",
}

-- No emoji in a terminal: each reaction is a short word.
M.REACTION = {
  THUMBS_UP = "+1",
  THUMBS_DOWN = "-1",
  LAUGH = "laugh",
  HOORAY = "hooray",
  CONFUSED = "confused",
  HEART = "heart",
  ROCKET = "rocket",
  EYES = "eyes",
}
local REACTION_ORDER =
  { "THUMBS_UP", "THUMBS_DOWN", "LAUGH", "HOORAY", "CONFUSED", "HEART", "ROCKET", "EYES" }

-- The reaction groups as { { word, count } } in GitHub's order, with the groups nobody used left out.
local function reactions_of(groups)
  local count = {}
  for _, group in ipairs(groups or {}) do
    count[group.content] = group.reactors and group.reactors.totalCount or 0
  end
  local out = {}
  for _, content in ipairs(REACTION_ORDER) do
    if (count[content] or 0) > 0 then
      out[#out + 1] = { M.REACTION[content], count[content] }
    end
  end
  return out
end

M.reactions_of = reactions_of

-- The lazy GraphQL node as the view keeps it: the description, the comments on the pull request, the submitted
-- reviews (a pending one is the viewer's own and is not part of the discussion) and the timeline events.
function M.normalize(node)
  local comments, reviews = {}, {}
  for _, c in ipairs(node.comments and node.comments.nodes or {}) do
    comments[#comments + 1] = {
      id = c.id,
      author = login(c.author),
      bot = is_bot(c.author),
      body = c.body or "",
      text = model.display_text(c.body),
      mine = c.viewerDidAuthor == true,
      created_at = c.createdAt,
      edited = c.lastEditedAt ~= nil,
      association = c.authorAssociation,
      reactions = reactions_of(c.reactionGroups),
      url = c.url,
      issue = true,
    }
  end
  for _, r in ipairs(node.reviews and node.reviews.nodes or {}) do
    if r.state ~= "PENDING" then
      reviews[#reviews + 1] = {
        id = r.id,
        author = login(r.author),
        bot = is_bot(r.author),
        state = r.state,
        text = model.display_text(r.body),
        created_at = r.submittedAt,
        edited = r.lastEditedAt ~= nil,
        association = r.authorAssociation,
        reactions = reactions_of(r.reactionGroups),
        url = r.url,
      }
    end
  end
  local function more(connection)
    return connection and connection.pageInfo and connection.pageInfo.hasNextPage or false
  end
  return {
    body = model.display_text(node.body),
    author = login(node.author),
    bot = is_bot(node.author),
    created_at = node.createdAt,
    comments = comments,
    reviews = reviews,
    events = timeline.normalize(node.timelineItems),
    truncated = more(node.comments) or more(node.reviews) or more(node.timelineItems),
  }
end

local KIND_ORDER = { event = 0, comment = 1, review = 2, thread = 3 }

-- The discussion in time order: { kind, at, comment | review | event | thread } where `thread` is the index in
-- `pr.threads`. A review carries its threads as `threads` (the ones whose first comment belongs to it), so they show
-- under it; a thread whose review is not in the discussion stands on its own. A thread entirely made of the viewer's
-- pending comments is not part of it yet.
function M.items(pr, data)
  local list = {}
  local function add(kind, at, fields)
    fields.kind, fields.at, fields.seq = kind, at or "", #list + 1
    list[#list + 1] = fields
  end
  local reviews = {}
  for _, r in ipairs(data and data.reviews or {}) do
    reviews[r.id] = true
  end
  local under = {}
  for t, thread in ipairs(pr.threads) do
    local first = thread.comments[1]
    if first and not thread.pending then
      if first.review_id and reviews[first.review_id] then
        under[first.review_id] = under[first.review_id] or {}
        table.insert(under[first.review_id], t)
      else
        add("thread", first.created_at, { thread = t })
      end
    end
  end
  for _, e in ipairs(data and data.events or {}) do
    add("event", e.at, { event = e })
  end
  for _, c in ipairs(data and data.comments or {}) do
    add("comment", c.created_at, { comment = c })
  end
  for _, r in ipairs(data and data.reviews or {}) do
    add("review", r.created_at, { review = r, threads = under[r.id] or {} })
  end
  table.sort(list, function(a, b)
    if a.at ~= b.at then
      return a.at < b.at
    end
    if a.kind ~= b.kind then
      return KIND_ORDER[a.kind] < KIND_ORDER[b.kind]
    end
    return a.seq < b.seq
  end)
  return list
end

-- What each review state says and how it looks: the icon name (pr_review.icons), the words, the group, and the border
-- of its card when it is not the plain one.
M.REVIEW = {
  APPROVED = { "approved", "approved these changes", "PRReviewOk", "PRReviewCardApproved" },
  CHANGES_REQUESTED = { "changes", "requested changes", "PRReviewFail", "PRReviewCardChanges" },
  COMMENTED = { "commented", "reviewed", "PRReviewMeta" },
  DISMISSED = { "skipped", "had a review dismissed", "PRReviewSkip" },
}

local function excerpt(text, max)
  local line = vim.trim((text or ""):match("^[^\n]*") or "")
  if vim.fn.strdisplaywidth(line) > max then
    line = vim.fn.strcharpart(line, 0, max - 1) .. "…"
  end
  return line
end

-- The pointer to a review thread, and the byte column where the path ends so the path can be colored.
function M.thread_line(thread)
  local first = thread.comments[1]
  local where = ("%s:%s"):format(thread.path, thread.line or thread.original_line or "-")
  local lead = "⤷ "
  local text = ("%s%s  %s: %s"):format(
    lead,
    where,
    first.author,
    excerpt(first.text or first.body, 60)
  )
  local status = {}
  if #thread.comments > 1 then
    status[#status + 1] = ("%d comments"):format(#thread.comments)
  end
  if thread.resolved then
    status[#status + 1] = "resolved"
  end
  if thread.outdated then
    status[#status + 1] = "outdated"
  end
  if #status > 0 then
    text = text .. " · " .. table.concat(status, ", ")
  end
  return text, #(lead .. where)
end

-- The badges after a comment's time, as GitHub shows them: Author when it is the pull request's author (`author`), then
-- the association (Owner, Member, Contributor ...) and `edited`; as one colored piece, or nil when there are none.
local function badges(author, entry, extra)
  local out = { extra }
  if entry.author == author then
    out[#out + 1] = "Author"
  end
  out[#out + 1] = M.ASSOCIATION[entry.association or ""]
  if entry.edited then
    out[#out + 1] = "edited"
  end
  return #out > 0 and { " · " .. table.concat(out, " · "), "PRReviewAssoc" } or nil
end

-- A page under construction: its rows, their marks and the item each row belongs to (`items[row]`). The issue page
-- (pr_review.issue_view) is written with the same writer, and with `add_comment` and `add_event`.
--   add(text, group, item): one row, colored whole by `group`; returns the row.
--   segments(pieces, item): one row of colored pieces { text, group }; returns the row.
--   markdown(text, indent, item): the rendered markdown, `indent` columns in.
--   block(built, item): the rows and marks of another build, each row with `item`, or its own `built.items[r]`.
function M.writer(width)
  local w = { lines = {}, marks = {}, items = {}, width = width }
  function w.add(text, group, item)
    w.lines[#w.lines + 1] = text
    w.items[#w.lines] = item
    if group then
      w.marks[#w.marks + 1] = { #w.lines, 0, #text, group }
    end
    return #w.lines
  end
  function w.segments(pieces, item)
    local row = segments.push(w.lines, w.marks, pieces)
    w.items[row] = item
    return row
  end
  function w.block(built, item)
    local base = #w.lines
    for r, line in ipairs(built.lines) do
      w.lines[#w.lines + 1] = line
      w.items[#w.lines] = item or (built.items and built.items[r])
    end
    for _, mark in ipairs(built.marks) do
      w.marks[#w.marks + 1] = { mark[1] + base, mark[2], mark[3], mark[4], mark[5], mark[6] }
    end
  end
  function w.markdown(text, indent, item)
    w.block(markdown.build(text, { indent = indent, width = w.width }), item)
  end
  return w
end

-- The commits of an event, `indent` columns in.
local function add_commits(w, event, indent, item)
  local pad = string.rep(" ", indent)
  for c, commit in ipairs(event.commits or {}) do
    if c > timeline.COMMIT_LIST then
      w.add(("%s… %d more"):format(pad, #event.commits - timeline.COMMIT_LIST), "PRReviewMeta")
      break
    end
    w.segments({ { pad }, { commit.sha, "PRReviewSha" }, { "  " .. commit.headline } }, item)
  end
end

-- A timeline event as one quiet row, and the commits it lists under it. `ctx` is { head, base } for branch names.
function M.add_event(w, entry, now, ctx)
  local event = entry.event
  local item = { kind = "event", key = "event:" .. entry.seq, event = event }
  local pieces = { { "  · ", "PRReviewMeta" } }
  vim.list_extend(pieces, timeline.segments(event, now, ctx))
  w.segments(pieces, item)
  add_commits(w, event, 4, item)
end

-- A comment of the issue page: the author, `commented` and when, the badges (`Author` when `author` wrote it, the
-- association, `edited`), the body as markdown and the reactions.
function M.add_comment(w, c, now, author)
  local item = { kind = "comment", key = "comment:" .. c.id, comment = c }
  local pieces = {
    { "  " .. icons.get("commented") .. " ", "PRReviewMeta" },
    { c.author, "PRReviewThreadAuthor" },
    { " commented " .. timefmt.relative(c.created_at, now), "PRReviewMeta" },
  }
  pieces[#pieces + 1] = badges(author, c)
  w.segments(pieces, item)
  if c.text ~= "" then
    w.markdown(c.text, 4, item)
  end
  M.add_reactions(w.segments, c, item)
end

-- Lays the view out. `opts`: now (the clock), width (for rules), `state` "loading" or "error" with `error`.
-- Returns { lines, marks, items, entries }: `items[row]` is { kind = "body" | "comment" | "review" | "thread" | "event" |
-- "merge_action", ... } for every row of an entry, `entries` the discussion in order. A Linked row of the header also
-- carries `issue`, the number of the issue it names. `width` is the window width it was laid out for, and `sources` the
-- line behind each row that is wrapped inside a card (cards.unwrap).
function M.build(pr, data, opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local w = M.writer(opts.width)
  w.sources = {}
  local add = w.add
  local function section(title)
    add(title, "PRReviewSection")
  end
  local BODY = { kind = "body", key = "body" }
  local text_width = cards.text_width(opts.width)

  local top = header.build(pr, { now = now, width = opts.width })
  local top_items = {}
  for r = 1, #top.lines do
    top_items[r] = top.issues[r] and { kind = "body", key = "body", issue = top.issues[r] } or BODY
  end
  w.block({ lines = top.lines, marks = top.marks, items = top_items })
  add("")
  if not data then
    if opts.state == "error" then
      add(" Could not load the conversation: " .. tostring(opts.error), "PRReviewFail")
      add(" Press R to try again.", "PRReviewMeta")
    else
      add(" Loading the description and the comments ...", "PRReviewMeta")
    end
    return { lines = w.lines, marks = w.marks, items = w.items, entries = {}, width = opts.width }
  end

  -- One card and the blank row after it. `c` is { icon, icon_group, said, at, badges, item, group, fill }: the header is
  -- the icon, who and what they did (`said`, colored pieces), when (`at`) and the badges; `group` colors the border when
  -- it is not the plain one, and `fill(body)` writes what goes under the header.
  local function card(c)
    local icon = (c.icon or icons.get("commented")) .. " "
    local head = { { icon, c.icon_group or "PRReviewMeta" } }
    vim.list_extend(head, c.said)
    local when = c.at and timefmt.relative(c.at, now) or ""
    if when ~= "" then
      head[#head + 1] = { " " .. when, "PRReviewMeta" }
    end
    head[#head + 1] = c.badges
    local body = M.writer(text_width)
    c.fill(body)
    cards.add(w, {
      head = head,
      head_hang = #icon,
      body = body,
      item = c.item,
      group = c.group or "PRReviewCard",
    })
    add("")
  end
  local function said_by(entry, words, words_group)
    return {
      { entry.author, "PRReviewThreadAuthor" },
      { " " .. words, words_group or "PRReviewMeta" },
    }
  end
  local function tags_of(entry)
    return badges(pr.author, entry, entry.bot and "Bot" or nil)
  end

  section(" Description")
  card({
    said = said_by(data, "opened this pull request"),
    at = data.created_at,
    badges = data.bot and { " · Bot", "PRReviewAssoc" } or nil,
    item = { kind = "body", key = "description" },
    group = data.bot and "PRReviewCardBot" or nil,
    fill = function(body)
      if data.body ~= "" then
        body.markdown(data.body, 0)
      else
        body.add("No description provided.", "PRReviewMeta")
      end
    end,
  })
  local entries = M.items(pr, data)
  local discussed = #data.comments + #data.reviews
  section((" Conversation  %d"):format(discussed) .. (data.truncated and " (first 100)" or ""))
  if #entries == 0 then
    add("  Nothing here yet.", "PRReviewMeta")
  end
  local function pointer(body, t)
    local thread = pr.threads[t]
    local text, path_end = M.thread_line(thread)
    local row = body.add(
      text,
      thread.resolved and "PRReviewThreadDim" or nil,
      { kind = "thread", key = "thread:" .. thread.id, thread = t }
    )
    body.marks[#body.marks + 1] = { row, #"⤷ ", path_end, "PRReviewFolder" }
  end
  for _, entry in ipairs(entries) do
    if entry.kind == "event" then
      local event = entry.event
      card({
        icon = "·",
        said = timeline.segments(event, now, { head = pr.head_ref, base = pr.base_ref }), -- with when
        item = { kind = "event", key = "event:" .. entry.seq, event = event },
        fill = function(body)
          add_commits(body, event, 0)
        end,
      })
    elseif entry.kind == "comment" then
      local c = entry.comment
      card({
        said = said_by(c, "commented"),
        at = c.created_at,
        badges = tags_of(c),
        item = { kind = "comment", key = "comment:" .. c.id, comment = c },
        group = c.bot and "PRReviewCardBot" or nil,
        fill = function(body)
          body.markdown(c.text, 0)
          M.add_reactions(body.segments, c, nil, 0)
        end,
      })
    elseif entry.kind == "review" then
      local r = entry.review
      local style = M.REVIEW[r.state] or M.REVIEW.COMMENTED
      card({
        icon = icons.get(style[1]),
        icon_group = style[3],
        said = said_by(r, style[2], style[3]),
        at = r.created_at,
        badges = tags_of(r),
        item = { kind = "review", key = "review:" .. r.id, review = r },
        group = style[4] or r.bot and "PRReviewCardBot" or nil,
        fill = function(body)
          body.markdown(r.text, 0)
          M.add_reactions(body.segments, r, nil, 0)
          for _, t in ipairs(entry.threads) do
            pointer(body, t)
          end
        end,
      })
    else
      local thread = pr.threads[entry.thread]
      local first = thread.comments[1]
      card({
        said = said_by(first, "commented on the diff"),
        at = first.created_at,
        item = { kind = "thread", key = "thread:" .. thread.id, thread = entry.thread },
        fill = function(body)
          pointer(body, entry.thread)
        end,
      })
    end
  end
  if w.lines[#w.lines] ~= "" then
    add("")
  end
  w.block(merge_box.build(pr, { width = opts.width }))
  return {
    lines = w.lines,
    marks = w.marks,
    items = w.items,
    entries = entries,
    sources = w.sources,
    width = opts.width,
  }
end

-- The reactions of a comment as one quiet row under its body, `indent` columns in (4 by default): `+1 3  heart 1`,
-- nothing when there are none.
function M.add_reactions(add_segments, entry, item, indent)
  if #(entry.reactions or {}) == 0 then
    return
  end
  local parts = {}
  for _, reaction in ipairs(entry.reactions) do
    parts[#parts + 1] = ("%s %d"):format(reaction[1], reaction[2])
  end
  local pad = string.rep(" ", indent or 4)
  add_segments({ { pad .. table.concat(parts, "  "), "PRReviewMeta" } }, item)
end

return M
