-- Actions on an issue, behind the issue page's keys and `A` (a menu of what applies now): comment, close as completed or
-- not planned, reopen, edit the title or the description, add or remove labels, assign or unassign people, and set or
-- clear the milestone. Like the pull request actions (pr_review.pr_actions, whose question and pickers these use), each
-- reads the live state first, offers only what applies, asks a plain question that names the issue and the effect with
-- No as the default, sends one request, says what happened, and reads the issue again. A failure stays on screen: its
-- notification does not time out, and the page shows it at its end until the next action goes through.
local input = require("pr_review.input")
local issue_api = require("pr_review.issue_api")
local issue_state = require("pr_review.issue_state")
local pr_actions = require("pr_review.pr_actions")
local pr_api = require("pr_review.pr_api")

local M = {}

M.NO_MILESTONE = "No milestone"

local function notify(text, level, opts)
  vim.notify("Issues: " .. text, level or vim.log.levels.INFO, opts)
end

local function screen()
  return require("pr_review.issue_screen")
end

local function ref(state)
  return "#" .. state.number
end

-- Sends the request of a confirmed action, then says what happened and reads the issue again. One request at a time.
local function send(S, state, id, arg)
  if S.sending then
    return notify("another issue action is still running; wait for it", vim.log.levels.WARN)
  end
  S.sending = true
  issue_api.send(issue_api.build(state, id, arg), function(err)
    S.sending = nil
    local failed
    if err then
      failed = ("could not %s: %s"):format(issue_state.phrase(state, id), err)
      notify(failed, vim.log.levels.ERROR, { timeout = false })
    else
      notify(issue_state.done_text(state, id, arg))
    end
    screen().after_change(S, failed)
  end)
end

-- Asks the confirmation of an action, then sends it.
local function execute(S, state, id, arg)
  pr_actions.confirm(issue_state.confirm_text(state, id, arg), nil, function(yes)
    if not yes then
      return notify("nothing changed")
    end
    send(S, state, id, arg)
  end)
end

local function pick(items, prompt, label, cb)
  vim.ui.select(items, { prompt = prompt, format_item = label }, cb)
end

local function same(item)
  return item
end

local FLOW = {}

-- The comment is written in the box at the end of the page, then posted after the question.
function FLOW.comment(S, state)
  local anchor
  local buf = S.issue.buf
  if S.page == "issue" and vim.api.nvim_win_is_valid(S.win) then
    anchor = {
      win = S.win,
      row = vim.api.nvim_buf_line_count(buf),
      indent = 0,
      origin = vim.api.nvim_get_current_win(),
    }
  end
  input.open({ title = ("Comment on %s"):format(ref(state)), anchor = anchor }, function(body)
    execute(S, state, "comment", body)
  end)
end

function FLOW.close(S, state)
  pick(issue_state.REASONS, ("Close %s how?"):format(ref(state)), function(entry)
    return entry.label
  end, function(entry)
    if not entry then
      return notify("nothing changed")
    end
    execute(S, state, "close", entry.reason)
  end)
end

function FLOW.reopen(S, state)
  execute(S, state, "reopen")
end

function FLOW.title(S, state)
  input.open(
    { title = ("Edit the title of %s"):format(ref(state)), initial = state.title },
    function(text)
      local title = vim.trim((text:gsub("%s*\n%s*", " ")))
      if title == "" or title == state.title then
        return notify("the title is unchanged")
      end
      execute(S, state, "title", title)
    end
  )
end

function FLOW.description(S, state)
  input.open({
    title = ("Edit the description of %s"):format(ref(state)),
    initial = state.body,
    allow_empty = true,
  }, function(text)
    if text == vim.trim(state.body) then
      return notify("the description is unchanged")
    end
    execute(S, state, "description", text)
  end)
end

-- Adds labels or people picked one at a time from what the repository offers, minus what the issue already has.
local function add_from(id, fetch, field, prompt)
  return function(S, state)
    fetch(state, function(err, names)
      if err then
        return notify(("could not list the choices: %s"):format(err), vim.log.levels.ERROR)
      end
      local items = {}
      for _, name in ipairs(names) do
        if not vim.tbl_contains(state[field], name) then
          items[#items + 1] = name
        end
      end
      if #items == 0 then
        return notify(("nothing left to add on %s"):format(ref(state)), vim.log.levels.WARN)
      end
      pr_actions.pick_many(items, prompt:format(ref(state)), same, function(list)
        if not list or #list == 0 then
          return notify("nothing changed")
        end
        execute(S, state, id, list)
      end)
    end)
  end
end

FLOW.labels_add = add_from("labels_add", pr_api.fetch_labels, "labels", "Add labels to %s")
FLOW.assignees_add = add_from("assignees_add", pr_api.fetch_assignable, "assignees", "Assign to %s")

local function remove_one(id, field, prompt)
  return function(S, state)
    pick(state[field], prompt:format(ref(state)), same, function(name)
      if not name then
        return notify("nothing changed")
      end
      execute(S, state, id, name)
    end)
  end
end

FLOW.labels_remove = remove_one("labels_remove", "labels", "Remove which label from %s?")
FLOW.assignees_remove =
  remove_one("assignees_remove", "assignees", "Remove which assignee from %s?")

-- The open milestones to pick from, the current one marked, and a row that clears it when there is one.
function FLOW.milestone(S, state)
  issue_api.fetch_milestones(state, function(err, milestones)
    if err then
      return notify(("could not list the milestones: %s"):format(err), vim.log.levels.ERROR)
    end
    local current = state.milestone
    local items = {}
    if current then
      items[1] =
        { clear = true, label = ("%s (remove from %s)"):format(M.NO_MILESTONE, current.title) }
    end
    for _, milestone in ipairs(milestones) do
      if not (current and current.number == milestone.number) then
        items[#items + 1] = { milestone = milestone, label = milestone.title }
      end
    end
    if #items == 0 then
      return notify("the repository has no open milestone", vim.log.levels.WARN)
    end
    pick(
      items,
      ("Milestone of %s%s"):format(ref(state), current and (" (now " .. current.title .. ")") or ""),
      function(item)
        return item.label
      end,
      function(item)
        if not item then
          return notify("nothing changed")
        end
        execute(S, state, "milestone", item.milestone or false)
      end
    )
  end)
end

-- Reads the live state of the issue on the page, then calls `cb(state)`.
local function start(S, cb)
  local number = S.issue and S.issue.number
  if S.page ~= "issue" or not number then
    return notify("open an issue first", vim.log.levels.WARN)
  end
  issue_api.fetch_state(
    { owner = S.repo.owner, name = S.repo.name, number = number },
    function(err, data)
      local state, why
      if not err then
        state, why = issue_state.normalize(data)
      end
      if not state then
        return notify(
          ("could not read the state of #%d: %s"):format(number, err or why),
          vim.log.levels.ERROR,
          { timeout = false }
        )
      end
      state.owner = state.owner or S.repo.owner
      state.name = state.name or S.repo.name
      cb(state)
    end
  )
end

-- Runs one action after checking it applies to the live state: a plain message says why when it does not.
local function run(S, state, id)
  local why = issue_state.unavailable(state, id)
  if why then
    return notify(why, vim.log.levels.WARN)
  end
  FLOW[id](S, state)
end

-- `A`: the menu of what applies to the issue now.
function M.menu(S)
  start(S, function(state)
    pick(
      issue_state.available(state),
      ("Issue %s (%s): what do you want to do?"):format(
        ref(state),
        issue_state.state_label(state.state, state.reason):lower()
      ),
      function(item)
        return item.label
      end,
      function(item)
        if item then
          run(S, state, item.id)
        end
      end
    )
  end)
end

-- A direct key: one action by id.
function M.act(S, id)
  start(S, function(state)
    run(S, state, id)
  end)
end

-- `x`: closes an open issue (asking how), reopens a closed one.
function M.close_or_reopen(S)
  start(S, function(state)
    run(S, state, state.state == "CLOSED" and "reopen" or "close")
  end)
end

return M
