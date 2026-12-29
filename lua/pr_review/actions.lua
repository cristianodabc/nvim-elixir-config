-- Review actions behind the keys and the action menu: comment on a line or range, reply (into your pending review, or
-- now as a normal reply), quote-reply to a comment or write a new comment on the pull request, edit or delete one of your
-- own comments (a line comment, pending or already submitted, or a comment on the pull request itself), resolve or
-- unresolve a thread, copy a permalink, and submit, which always ends in an explicit confirmation. Every action says in
-- a notification what it did or why it could not.
local context = require("pr_review.context")
local input = require("pr_review.input")
local render = require("pr_review.render")
local review = require("pr_review.review")
local view = require("pr_review.view")

local M = {}

local function notify(text, level)
  vim.notify("PR review: " .. text, level or vim.log.levels.INFO)
end

-- A request callback: on success say `done` and reload the PR so the change shows; on failure say what failed.
local function after(S, done, failed)
  return function(err)
    if err then
      return notify(failed .. ": " .. err, vim.log.levels.ERROR)
    end
    notify(done)
    view.load(S)
  end
end

local function describe(target)
  local where = target.start_line and ("%s-%s"):format(target.start_line, target.line)
    or tostring(target.line)
  local side = target.side == "LEFT" and " (old)" or ""
  return ("%s:%s%s"):format(target.path, where, side)
end

local function first_line(text)
  return (text:match("^[^\n]*") or "")
end

local function here(S, ctx)
  return ctx or context.current(S) or { threads = {}, open = {}, pending = {} }
end

-- Where a compose box opens: under `row` of the main window, lined up with the code of the diff, or nil when the window
-- is not there (the box is then the floating window). `origin` is the window focus returns to.
local function under(S, row, origin)
  if not row or not view.valid_win(S.main_win) then
    return nil
  end
  local indent = S.page == "files" and S.layout and render.gutter_width(S.layout) or 0
  return { win = S.main_win, row = row, indent = indent, origin = origin }
end

-- The last row of the item of a view that `row` is in, so a box goes under the whole comment or thread.
local function item_end(S, row)
  local built = S.page_built and S.page_built[S.page]
  local item = built and built.items[row]
  local last = row
  while item and item.key and built.items[last + 1] and built.items[last + 1].key == item.key do
    last = last + 1
  end
  return last
end

-- Where the box for a thread or a comment goes: under it in the diff or in Conversation, whichever window the key was
-- pressed in; from the file panel, under the thread in the diff when that is what the window shows.
local function item_anchor(S, ctx, thread)
  ctx = here(S, ctx)
  local back = vim.api.nvim_get_current_win()
  if ctx.where == "main" then
    if ctx.page == "files" then
      return under(S, (thread and thread.row) or ctx.row, back)
    end
    return under(S, item_end(S, ctx.row), back)
  end
  if ctx.where == "panel" and thread and thread.row and S.page == "files" then
    return under(S, thread.row, back)
  end
  return nil
end

-- Comments on rows `first`..`last` of the main buffer.
function M.comment(S, first, last)
  local target, err = review.comment_target(S, first, last)
  if not target then
    return notify(err, vim.log.levels.WARN)
  end
  input.open({
    title = ("Comment on %s (pending, not posted yet)"):format(describe(target)),
    save_hint = M.PENDING_HINT,
    anchor = under(S, math.max(first, last)),
  }, function(body)
    review.add_comment(S.pr, target, body, after(S, M.PENDING_DONE, "could not add the comment"))
  end)
end

M.PENDING_HINT =
  "<C-s> or :w add to your pending review (submit it later with S) · <esc><esc> or q cancel"
M.PENDING_DONE =
  "comment added to your pending review, not posted yet: nobody sees it until you submit the review with S"

-- From normal mode: starts a line selection in the diff and says how to finish it.
function M.comment_lines(S)
  if vim.api.nvim_get_current_win() ~= S.main_win then
    vim.api.nvim_set_current_win(S.main_win)
  end
  vim.cmd("normal! V")
  notify("select the lines with j/k, then press c to comment on them")
end

-- Picks one item, asking with `prompt` when there are several; `label(item)` names each.
local function pick(list, prompt, label, cb)
  if #list == 1 then
    return cb(list[1])
  end
  vim.ui.select(list, { prompt = prompt, format_item = label }, function(item)
    if item then
      cb(item)
    end
  end)
end

local function comment_label(item)
  if not item.thread then
    return ("comment on the pull request: %s"):format(first_line(item.comment.body))
  end
  return ("%s:%s %s"):format(
    item.thread.path,
    item.thread.line or "-",
    first_line(item.comment.body)
  )
end

local function thread_label(thread)
  local first = thread.comments[1] or { author = "?", body = "" }
  return ("%s:%s %s: %s"):format(
    thread.path,
    thread.line or "-",
    first.author,
    first_line(first.body)
  )
end

-- Picks one of the viewer's own comments under the cursor, pending or submitted. Someone else's comment is refused
-- plainly, and so is a place with no comment at all.
local function pick_own(S, ctx, prompt, cb)
  ctx = here(S, ctx)
  local found = ctx.own or {}
  if #found == 0 then
    if #ctx.threads > 0 or ctx.comment then
      return notify(
        "that comment is not yours; you can only edit or delete your own comments",
        vim.log.levels.WARN
      )
    end
    if ctx.review or ctx.kind == "body" then
      return notify("this is not a comment; e and D work on your own comments", vim.log.levels.WARN)
    end
    return notify(
      "no comment of yours here; e and D work on your own comments",
      vim.log.levels.WARN
    )
  end
  pick(found, prompt, comment_label, cb)
end

function M.edit(S, ctx)
  pick_own(S, ctx, "Edit which comment?", function(item)
    input.open({
      title = "Edit your comment",
      initial = item.comment.body,
      anchor = item_anchor(S, ctx, item.thread),
    }, function(body)
      local edit = item.issue and review.edit_issue_comment or review.edit_comment
      edit(item.comment.id, body, after(S, "comment updated", "could not update the comment"))
    end)
  end)
end

M.DELETE = "Delete"
M.CANCEL = "Cancel"

function M.delete(S, ctx)
  pick_own(S, ctx, "Delete which comment?", function(item)
    local prompt = ("Delete your comment %q?"):format(first_line(item.comment.body))
    vim.ui.select({ M.DELETE, M.CANCEL }, { prompt = prompt }, function(choice)
      if choice ~= M.DELETE then
        return notify("nothing deleted")
      end
      local delete = item.issue and review.delete_issue_comment or review.delete_comment
      delete(item.comment.id, after(S, "comment deleted", "could not delete the comment"))
    end)
  end)
end

local function pick_thread(S, ctx, prompt, cb)
  local open = here(S, ctx).open
  if #open == 0 then
    return notify("no review thread here; threads show under their line", vim.log.levels.WARN)
  end
  pick(open, prompt, thread_label, cb)
end

function M.reply(S, ctx)
  pick_thread(S, ctx, "Reply to which thread?", function(thread)
    local first = thread.comments[1] or { author = "?" }
    input.open({
      title = "Reply to " .. first.author,
      anchor = item_anchor(S, ctx, thread),
    }, function(body)
      review.reply(
        S.pr,
        thread.id,
        body,
        after(S, "reply added to your pending review", "could not add the reply")
      )
    end)
  end)
end

-- Asks a question whose default is No: `cb(true)` only on an explicit Yes.
local function confirm(prompt, cb)
  require("pr_review.pr_actions").confirm(prompt, nil, cb)
end

-- Comments on rows `first`..`last` at once, as a normal inline comment visible to everyone, not held in the pending
-- review. Asks first, defaulting to No, then reloads the pull request so the new thread shows.
function M.comment_now(S, first, last)
  local target, err = review.comment_target(S, first, last)
  if not target then
    return notify(err, vim.log.levels.WARN)
  end
  local where = describe(target)
  input.open({
    title = ("Comment now on %s (posts at once)"):format(where),
    anchor = under(S, math.max(first, last)),
  }, function(body)
    confirm(
      ("Post this comment on %s now? It is visible to everyone at once, not held in your pending review."):format(
        where
      ),
      function(yes)
        if not yes then
          return notify("comment not posted")
        end
        review.comment_now(
          S.pr,
          target,
          body,
          after(S, "comment posted on " .. where, "could not post the comment")
        )
      end
    )
  end)
end

-- Replies to a thread at once, as a normal reply anyone can see, not through the pending review. Works on any thread
-- with a comment of someone else's or of your own, resolved or not. Asks first, saying it is posted now.
function M.reply_now(S, ctx)
  pick_thread(S, ctx, "Reply now to which thread?", function(thread)
    local first = thread.comments[1]
    if not first or not first.database_id then
      return notify(
        "cannot reply now: GitHub gave no id for the first comment of this thread",
        vim.log.levels.WARN
      )
    end
    local where = ("%s:%s"):format(thread.path, thread.line or thread.original_line or "-")
    input.open({
      title = ("Reply now to %s (posts at once)"):format(first.author),
      anchor = item_anchor(S, ctx, thread),
    }, function(body)
      confirm(
        ("Post this reply on %s now? It is visible to everyone at once, not held in your pending review."):format(
          where
        ),
        function(yes)
          if not yes then
            return notify("reply not posted")
          end
          review.reply_now(
            S.pr,
            first.database_id,
            body,
            after(S, "reply posted on " .. where, "could not post the reply")
          )
        end
      )
    end)
  end)
end

-- A quote of a comment: each line starts with "> ", a blank line is just ">".
function M.quote(text)
  local out = {}
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    out[#out + 1] = line == "" and ">" or ("> " .. line)
  end
  return table.concat(out, "\n")
end

-- The compose window's starting text for a reply to a comment: the author's @mention, then the quote.
function M.quote_text(author, text)
  text = vim.trim(text or "")
  return ("@%s\n\n%s"):format(author, text == "" and "" or (M.quote(text) .. "\n\n"))
end

-- Writes a new comment on the pull request itself and posts it after a confirmation. `quoted` is { author, text } to
-- start from a quote of it, or nil for a comment with no quote. In Conversation the box opens under row `at` (the item
-- being quoted) or, with no `at`, at the end of the page.
function M.new_comment(S, quoted, at)
  local initial = quoted and M.quote_text(quoted.author, quoted.text) or nil
  local title = quoted and ("Reply to %s on #%d"):format(quoted.author, S.pr.number)
    or ("Comment on #%d"):format(S.pr.number)
  local anchor
  if S.page == "conversation" and view.valid_win(S.main_win) then
    anchor = under(
      S,
      at or vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(S.main_win)),
      vim.api.nvim_get_current_win()
    )
  end
  input.open({
    title = title,
    initial = initial,
    append = quoted ~= nil,
    anchor = anchor,
  }, function(body)
    if initial and body == vim.trim(initial) then
      return notify("nothing written beyond the quote; not posted", vim.log.levels.WARN)
    end
    confirm(
      ("Post this comment on #%d now? It is visible to everyone at once."):format(S.pr.number),
      function(yes)
        if not yes then
          return notify("comment not posted")
        end
        review.add_pr_comment(
          S.pr,
          body,
          after(S, "comment posted on the pull request", "could not post the comment")
        )
      end
    )
  end)
end

-- On a comment or a review of the Conversation view: replies with a quote of it and an @mention of its author.
function M.quote_reply(S, ctx)
  local item = here(S, ctx).comment or here(S, ctx).review
  if not item then
    return notify(
      "put the cursor on a comment or a review of the conversation to reply to it",
      vim.log.levels.WARN
    )
  end
  local ctx_row = here(S, ctx).row
  M.new_comment(
    S,
    { author = item.author, text = item.text or item.body },
    ctx_row and item_end(S, ctx_row)
  )
end

-- Resolves the thread here, or unresolves it when it is resolved.
function M.resolve(S, ctx)
  pick_thread(S, ctx, "Resolve or unresolve which thread?", function(thread)
    local resolve = not thread.resolved
    review.set_resolved(
      thread.id,
      resolve,
      after(
        S,
        resolve and "thread resolved" or "thread unresolved",
        resolve and "could not resolve the thread" or "could not unresolve the thread"
      )
    )
  end)
end

-- Folds or unfolds the threads here to their header line.
function M.toggle_threads(S, ctx)
  local list = here(S, ctx).threads
  if #list == 0 then
    return notify("no review thread here", vim.log.levels.WARN)
  end
  local fold = not S.folded[list[1].id]
  for _, thread in ipairs(list) do
    S.folded[thread.id] = fold or nil
  end
  view.draw_threads(S)
  notify(fold and "thread folded" or "thread expanded")
end

-- The GitHub permalink of the line under the cursor, pinned to the head commit (the base for a removed line).
function M.permalink(S, row)
  local info = S.layout.rows[row]
  if not info or not info.file then
    return nil
  end
  local file = S.pr.files[info.file]
  local sha, line = S.pr.head_sha, nil
  if info.kind == "code" then
    if info.line.kind == "del" then
      sha, line = S.pr.base_sha, info.line.old
    else
      line = info.line.new
    end
  end
  local host = (S.pr.url or ""):match("^(https?://[^/]+)") or "https://github.com"
  local url = ("%s/%s/%s/blob/%s/%s"):format(
    host,
    S.pr.owner,
    S.pr.name,
    sha,
    require("pr_review.gh").encode_path(file.path)
  )
  return line and (url .. "#L" .. line) or url
end

function M.copy_permalink(S, ctx)
  ctx = here(S, ctx)
  local row = ctx.where == "main" and ctx.row
    or (ctx.file and S.layout.sections[ctx.file] and S.layout.sections[ctx.file].header)
  local url = row and M.permalink(S, row)
  if not url then
    return notify("no file here to link to", vim.log.levels.WARN)
  end
  vim.fn.setreg('"', url)
  pcall(vim.fn.setreg, "+", url)
  notify("copied " .. url)
end

-- Opens the pull request's own page, with its description, in the browser: the plain URL, whatever is under the cursor.
-- `S` is the session of the current tab, or nil when none is open there.
function M.open_pull_request(S)
  if not S then
    return notify("no review is open in this tab", vim.log.levels.WARN)
  end
  if not S.pr then
    return notify("the pull request is still loading", vim.log.levels.WARN)
  end
  vim.ui.open(S.pr.url)
end

-- Copies the pull request's own URL (the plain one, whatever is under the cursor) to the clipboard and the unnamed
-- register, the clipboard skipped when no provider is set. `S` is the session of the current tab, or nil.
function M.copy_pull_request_url(S)
  if not S then
    return notify("no review is open in this tab", vim.log.levels.WARN)
  end
  if not S.pr then
    return notify("the pull request is still loading", vim.log.levels.WARN)
  end
  vim.fn.setreg('"', S.pr.url)
  pcall(vim.fn.setreg, "+", S.pr.url)
  notify("copied " .. S.pr.url)
end

local function plural(n)
  return ("%d pending comment%s"):format(n, n == 1 and "" or "s")
end

-- Every outcome of a submit goes to one notification, so the next outcome replaces the last. A failure stays on screen
-- until then: a missed error looks just like a review that went through.
M.SUBMIT_NOTICE = "pr_review_submit"

local function submit_notice(text, level)
  local opts = { id = M.SUBMIT_NOTICE }
  if level == vim.log.levels.ERROR then
    opts.timeout = false
  end
  vim.notify("PR review: " .. text, level or vim.log.levels.INFO, opts)
end

-- The question that confirms a submit, naming the outcome in capitals and the pending comments.
function M.confirm_label(event, pending, summary)
  return ("Submit %s with %s%s?"):format(
    event.caps,
    plural(pending),
    summary and " and a summary" or ""
  )
end

-- Submit: first a picker of the three outcomes with nothing chosen for you, then the compose window for the summary
-- (titled with the outcome; <Tab> or <C-t> there changes it), then a confirmation that defaults to No. A Comment review
-- needs a summary only when there is no pending comment, as GitHub requires. Nothing is submitted without the
-- confirmation.
function M.submit(S)
  local pending = #review.pending_comments(S.pr.threads)
  local labels = {}
  for _, event in ipairs(review.EVENTS) do
    labels[#labels + 1] = event.label
  end
  local function needs_summary(index)
    return review.EVENTS[index].event == "COMMENT" and pending == 0
  end
  local prompt = ("Submit your review of #%d (%s): choose the outcome"):format(
    S.pr.number,
    plural(pending)
  )
  vim.ui.select(labels, { prompt = prompt }, function(_, picked)
    if not picked then
      return submit_notice("review not submitted")
    end
    input.open({
      title_for = function(index)
        return ("Submit %s review of #%d · %s%s"):format(
          review.EVENTS[index].caps,
          S.pr.number,
          plural(pending),
          needs_summary(index) and " · summary required" or " · summary optional"
        )
      end,
      allow_empty = function(index)
        return not needs_summary(index)
      end,
      empty_message = "a Comment review with no pending comments needs a summary; write one, or press <Tab> to change the outcome",
      choices = labels,
      choice = picked,
      save_hint = "<C-s> continue · <esc><esc> cancel",
    }, function(body, index)
      local event = review.EVENTS[index or picked]
      confirm(M.confirm_label(event, pending, body ~= ""), function(yes)
        if not yes then
          return submit_notice("review not submitted")
        end
        review.submit(S.pr, event.event, body, function(err, submitted)
          if err then
            return submit_notice(
              ("review NOT submitted on #%d (%s): %s. Press S to try again."):format(
                S.pr.number,
                event.caps,
                (err:gsub("[%s%.]+$", ""))
              ),
              vim.log.levels.ERROR
            )
          end
          submit_notice(
            ("review submitted on #%d: %s%s"):format(
              S.pr.number,
              submitted.state or event.event,
              submitted.url and (" " .. submitted.url) or ""
            )
          )
          view.load(S)
        end)
      end)
    end)
  end)
end

return M
