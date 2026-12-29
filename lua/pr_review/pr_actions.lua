-- Actions on the pull request itself, behind `A` (a menu of what applies now) and the direct keys `M` (merge), `gd`
-- (ready or draft) and `gu` (update the branch). Each action reads the live state first (pr_api.fetch_state), offers
-- only what applies to it, names the pull request and the exact effect in a confirmation that defaults to No, sends one
-- request (pr_api.build and pr_api.send), then says what happened or the exact error and refreshes the review tab.
-- A merge shows the current state first and, when anything stands in its way, asks a second time.
local input = require("pr_review.input")
local pr_api = require("pr_review.pr_api")
local pr_state = require("pr_review.pr_state")

local M = {}

M.YES = "Yes"
M.NO = "No"
M.YES_ANYWAY = "Yes, merge anyway"
M.DONE = "Done picking"
M.NO_REVIEWERS = "No reviewers: just mark it ready"
M.MERGE_NOW = "Merge now"
M.MERGE_AUTO = "Enable auto-merge (it merges once checks and reviews pass)"

local function notify(text, level, opts)
  vim.notify("PR review: " .. text, level or vim.log.levels.INFO, opts)
end

local function ref(state)
  return "#" .. state.number
end

-- Asks a yes or no question. No is the first choice, so Enter on a stray keypress answers No. Calls `cb(true)` only on
-- the explicit yes.
local function confirm(prompt, yes, cb)
  vim.ui.select({ M.NO, yes or M.YES }, { prompt = prompt }, function(choice)
    cb(choice ~= nil and choice ~= M.NO)
  end)
end

M.confirm = confirm

-- Picks one item of a list; `cb(item)`, or `cb(nil)` when the pick is dismissed.
local function pick(items, prompt, label, cb)
  vim.ui.select(items, { prompt = prompt, format_item = label }, function(item)
    cb(item)
  end)
end

-- Picks several items one at a time from a fuzzy picker: each pick comes off the list and a "Done" row appears, so a
-- reviewer, label or person is added without a multi-select. `cb(list)` on Done, `cb(nil)` when dismissed. With
-- `none`, the first row before any pick carries that label and picks nobody: `cb({})`.
local function pick_many(items, prompt, label, cb, none)
  local chosen = {}
  local function step()
    local rows = {}
    if #chosen == 0 and none then
      rows[1] = { done = true, text = none }
    elseif #chosen > 0 then
      local names = {}
      for _, item in ipairs(chosen) do
        names[#names + 1] = label(item)
      end
      rows[1] = { done = true, text = ("%s: %s"):format(M.DONE, table.concat(names, ", ")) }
    end
    for _, item in ipairs(items) do
      if not vim.tbl_contains(chosen, item) then
        rows[#rows + 1] = { item = item, text = label(item) }
      end
    end
    if #rows == 0 or (#chosen > 0 and #rows == 1) then
      return cb(chosen)
    end
    vim.ui.select(rows, {
      prompt = #chosen > 0 and (prompt .. " (more, or Done)") or prompt,
      format_item = function(row)
        return row.text
      end,
    }, function(row)
      if not row then
        return cb(nil)
      end
      if row.done then
        return cb(chosen)
      end
      chosen[#chosen + 1] = row.item
      step()
    end)
  end
  step()
end

M.pick_many = pick_many

-- The merge summary in a float that does not take focus, so it stays in view while the questions are asked. Returns a
-- function that closes it. Checks replace this function to read the lines.
function M.show_summary(summary, title)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, summary.lines)
  vim.bo[buf].modifiable = false
  local ns = vim.api.nvim_create_namespace("pr_review.pr_actions")
  for _, row in ipairs(summary.warn) do
    vim.api.nvim_buf_set_extmark(
      buf,
      ns,
      row - 1,
      0,
      { end_col = #summary.lines[row], hl_group = "PRReviewDeleteSign" }
    )
  end
  local width = 40
  for _, line in ipairs(summary.lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line) + 2)
  end
  width = math.min(width, vim.o.columns - 4)
  local height = math.min(#summary.lines, math.max(vim.o.lines - 6, 3))
  local ok, win = pcall(vim.api.nvim_open_win, buf, false, {
    relative = "editor",
    width = width,
    height = height,
    row = 1,
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    title = " " .. title .. " ",
    title_pos = "center",
    focusable = false,
    zindex = 40,
  })
  if ok then
    vim.wo[win].wrap = true
  end
  return function()
    if ok and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
end

-- Sends the request of a confirmed action, then says what happened and refreshes the review tab. One request at a
-- time: a second confirmation while one is on its way is refused.
local function send(S, state, id, arg, finish)
  if S.pr_sending then
    notify("another pull request action is still running; wait for it", vim.log.levels.WARN)
    return finish()
  end
  S.pr_sending = true
  pr_api.send(pr_api.build(state, id, arg), function(err, data)
    S.pr_sending = nil
    finish()
    if not err and id == "merge" then
      err = pr_api.merge_refusal(data)
    end
    if err then
      notify(("could not %s: %s"):format(pr_state.phrase(state, id), err), vim.log.levels.ERROR)
    else
      notify(pr_state.done_text(state, id, arg))
    end
    require("pr_review.view").load(S)
  end)
end

-- Asks the confirmation of an action, and for a merge with warnings the second one, then sends it.
local function execute(S, state, id, arg, finish, warnings)
  confirm(pr_state.confirm_text(state, id, arg), M.YES, function(yes)
    if not yes then
      notify("nothing changed")
      return finish()
    end
    if not warnings or #warnings == 0 then
      return send(S, state, id, arg, finish)
    end
    confirm(pr_state.warning_text(state, warnings), M.YES_ANYWAY, function(sure)
      if not sure then
        notify(("%s not merged"):format(ref(state)))
        return finish()
      end
      send(S, state, id, arg, finish)
    end)
  end)
end

local FLOW = {}

-- Merge: the state first, then the method (only those the repository allows), then now or auto-merge when the checks
-- are not done, then the confirmation, and a second one when the state has warnings.
function FLOW.merge(S, state, finish)
  local warnings = pr_state.merge_warnings(state)
  local close = M.show_summary(
    pr_state.merge_summary(state, warnings),
    ("Merge %s into %s"):format(ref(state), state.base)
  )
  local function stop()
    close()
    finish()
  end
  if #warnings > 0 then
    notify(
      ("%s is not clean to merge: %s"):format(ref(state), table.concat(warnings, "; ")),
      vim.log.levels.WARN
    )
  end
  local function with_method(entry)
    if not entry then
      notify("nothing changed")
      return stop()
    end
    local function now()
      execute(S, state, "merge", entry.method, stop, warnings)
    end
    if not pr_state.auto_merge_offer(state) then
      return now()
    end
    pick(
      { M.MERGE_NOW, M.MERGE_AUTO },
      ("The checks are not done on %s. Merge how?"):format(ref(state)),
      function(item)
        return item
      end,
      function(mode)
        if mode == M.MERGE_AUTO then
          execute(S, state, "auto_merge", entry.method, stop)
        elseif mode == M.MERGE_NOW then
          now()
        else
          notify("nothing changed")
          stop()
        end
      end
    )
  end
  local methods = pr_state.merge_methods(state)
  if #methods == 1 then
    return with_method(methods[1])
  end
  pick(methods, ("Merge %s into %s with:"):format(ref(state), state.base), function(entry)
    return entry.menu
  end, with_method)
end

-- The actions with nothing to pick: one confirmation, one request.
for _, id in ipairs({ "disable_auto_merge", "update", "draft", "close", "reopen" }) do
  FLOW[id] = function(S, state, finish)
    execute(S, state, id, nil, finish)
  end
end

local function reviewer_label(who)
  return who.kind == "team" and ("team " .. who.name) or who.name
end

-- Who can be asked for a review: collaborators and organization teams, minus the author and who is already asked.
-- `cb(err, items)`; a failed team list is told and leaves people only.
local function reviewer_choices(state, cb)
  pr_api.fetch_people(state, true, function(err, people)
    if err then
      return cb(err)
    end
    if people.teams_err then
      notify(
        ("could not list the organization's teams (%s); showing people only"):format(
          people.teams_err
        ),
        vim.log.levels.WARN
      )
    end
    local asked = {}
    for _, who in ipairs(state.reviewers) do
      asked[who.kind .. ":" .. who.name] = true
    end
    local items = {}
    for _, login in ipairs(people.users) do
      if login ~= state.author and not asked["user:" .. login] then
        items[#items + 1] = { kind = "user", name = login }
      end
    end
    for _, slug in ipairs(people.teams) do
      if not asked["team:" .. slug] then
        items[#items + 1] = { kind = "team", name = slug }
      end
    end
    cb(nil, items)
  end)
end

function FLOW.request_reviewers(S, state, finish)
  reviewer_choices(state, function(err, items)
    if err then
      notify(("could not list the people to ask: %s"):format(err), vim.log.levels.ERROR)
      return finish()
    end
    if #items == 0 then
      notify(("nobody left to ask for a review on %s"):format(ref(state)), vim.log.levels.WARN)
      return finish()
    end
    pick_many(
      items,
      ("Request a review on %s from"):format(ref(state)),
      reviewer_label,
      function(list)
        if not list or #list == 0 then
          notify("nothing changed")
          return finish()
        end
        execute(S, state, "request_reviewers", list, finish)
      end
    )
  end)
end

-- Marks the draft ready, then asks the reviewers picked, in that order: nobody is asked about a draft, and a failed
-- request cannot hide that the pull request is already ready. That failure stays on screen until dismissed.
local function send_ready(S, state, list, finish)
  if S.pr_sending then
    notify("another pull request action is still running; wait for it", vim.log.levels.WARN)
    return finish()
  end
  S.pr_sending = true
  local function done(text, level, opts)
    S.pr_sending = nil
    finish()
    notify(text, level, opts)
    require("pr_review.view").load(S)
  end
  pr_api.send(pr_api.build(state, "ready"), function(err)
    if err then
      return done(
        ("could not %s: %s%s"):format(
          pr_state.phrase(state, "ready"),
          err,
          #list > 0 and "; no review was requested" or ""
        ),
        vim.log.levels.ERROR
      )
    end
    if #list == 0 then
      return done(pr_state.done_text(state, "ready"))
    end
    pr_api.send(pr_api.build(state, "request_reviewers", list), function(request_err)
      if request_err then
        return done(
          ("%s is ready for review, but the review request to %s failed: %s. Press A to request it again."):format(
            ref(state),
            table.concat(pr_state.reviewer_names(list), ", "),
            (request_err:gsub("[%s%.]+$", ""))
          ),
          vim.log.levels.ERROR,
          { timeout = false }
        )
      end
      done(pr_state.done_text(state, "ready", list))
    end)
  end)
end

-- Ready for review: the reviewers to ask first (picking nobody is a choice), then one confirmation naming both, then
-- the two requests. When the people cannot be listed it still offers to mark the pull request ready.
function FLOW.ready(S, state, finish)
  local function confirm_ready(list)
    confirm(pr_state.confirm_text(state, "ready", list), M.YES, function(yes)
      if not yes then
        notify("nothing changed")
        return finish()
      end
      send_ready(S, state, list, finish)
    end)
  end
  reviewer_choices(state, function(err, items)
    if err then
      notify(
        ("could not list the people to ask (%s); it can still be marked ready without reviewers"):format(
          err
        ),
        vim.log.levels.WARN
      )
      return confirm_ready({})
    end
    if #items == 0 then
      return confirm_ready({})
    end
    pick_many(
      items,
      ("Mark %s ready for review and request a review from"):format(ref(state)),
      reviewer_label,
      function(list)
        if not list then
          notify("nothing changed")
          return finish()
        end
        confirm_ready(list)
      end,
      M.NO_REVIEWERS
    )
  end)
end

function FLOW.remove_reviewer(S, state, finish)
  pick(
    state.reviewers,
    ("Remove which review request from %s?"):format(ref(state)),
    reviewer_label,
    function(who)
      if not who then
        notify("nothing changed")
        return finish()
      end
      execute(S, state, "remove_reviewer", who, finish)
    end
  )
end

-- Adds labels or people picked from a list the repository offers, minus what the pull request already has.
local function add_from(id, fetch, have, prompt)
  return function(S, state, finish)
    fetch(state, function(err, names)
      if err then
        notify(("could not list the choices: %s"):format(err), vim.log.levels.ERROR)
        return finish()
      end
      local items = {}
      for _, name in ipairs(names) do
        if not vim.tbl_contains(have(state), name) then
          items[#items + 1] = name
        end
      end
      if #items == 0 then
        notify(("nothing left to add on %s"):format(ref(state)), vim.log.levels.WARN)
        return finish()
      end
      pick_many(items, prompt(state), function(name)
        return name
      end, function(list)
        if not list or #list == 0 then
          notify("nothing changed")
          return finish()
        end
        execute(S, state, id, list, finish)
      end)
    end)
  end
end

FLOW.labels_add = add_from("labels_add", pr_api.fetch_labels, function(state)
  return state.labels
end, function(state)
  return ("Add labels to %s"):format(ref(state))
end)

FLOW.assignees_add = add_from("assignees_add", pr_api.fetch_assignable, function(state)
  return state.assignees
end, function(state)
  return ("Assign to %s"):format(ref(state))
end)

local function remove_one(id, field, prompt)
  return function(S, state, finish)
    pick(state[field], prompt(state), function(name)
      return name
    end, function(name)
      if not name then
        notify("nothing changed")
        return finish()
      end
      execute(S, state, id, name, finish)
    end)
  end
end

FLOW.labels_remove = remove_one("labels_remove", "labels", function(state)
  return ("Remove which label from %s?"):format(ref(state))
end)

FLOW.assignees_remove = remove_one("assignees_remove", "assignees", function(state)
  return ("Remove which assignee from %s?"):format(ref(state))
end)

-- The title and the description are written in the compose window.
function FLOW.title(S, state, finish)
  input.open(
    { title = ("Edit the title of %s"):format(ref(state)), initial = state.title },
    function(text)
      local title = vim.trim((text:gsub("%s*\n%s*", " ")))
      if title == "" or title == state.title then
        notify("the title is unchanged")
        return finish()
      end
      execute(S, state, "title", title, finish)
    end
  )
end

function FLOW.description(S, state, finish)
  input.open({
    title = ("Edit the description of %s"):format(ref(state)),
    initial = state.body,
    allow_empty = true,
  }, function(text)
    if text == vim.trim(state.body) then
      notify("the description is unchanged")
      return finish()
    end
    execute(S, state, "description", text, finish)
  end)
end

local function status_text(state)
  local status = state.state == "OPEN" and (state.draft and "draft" or "open")
    or state.state:lower()
  return ("%s · %s · %s ← %s"):format(ref(state), status, state.base, state.head)
end

-- Reads the live state, then calls `cb(state, finish)`; `finish` ends the action.
local function start(S, cb)
  if not S.pr then
    return notify("the pull request is still loading")
  end
  pr_api.fetch_state(S.target, function(err, state)
    if err then
      return notify(
        ("could not read the state of #%d: %s"):format(S.pr.number, err),
        vim.log.levels.ERROR
      )
    end
    cb(state, function() end)
  end)
end

-- Runs one action after checking it applies to the live state: a plain message says why when it does not.
local function run(S, state, id, finish)
  local why = pr_state.unavailable(state, id)
  if why then
    notify(why, vim.log.levels.WARN)
    return finish()
  end
  FLOW[id](S, state, finish)
end

-- `A`: the menu of what applies to the pull request now.
function M.menu(S)
  start(S, function(state, finish)
    local items = pr_state.available(state)
    pick(
      items,
      ("Pull request %s: what do you want to do?"):format(status_text(state)),
      function(item)
        return item.label
      end,
      function(item)
        if not item then
          return finish()
        end
        run(S, state, item.id, finish)
      end
    )
  end)
end

-- A direct key: one action by id.
function M.act(S, id)
  start(S, function(state, finish)
    run(S, state, id, finish)
  end)
end

-- `gd`: marks a draft ready for review with the reviewers picked, or converts a ready pull request to a draft.
function M.toggle_draft(S)
  start(S, function(state, finish)
    run(S, state, state.draft and "ready" or "draft", finish)
  end)
end

return M
