-- What the list shows: a view (my issues, a team's, a project's, a search, or a cycle) and the filters on it (status,
-- assignee, label, priority), how they become Linear's `IssueFilter`, and the file that keeps the last choice.
--   view: { kind = "mine" } | { kind = "team" | "project", id, name } | { kind = "search", term }
--         | { kind = "cycle", id, team = { id, key, name }, cycle }, `cycle` as linear.api reads it
--   filters: { status = { name, type }, assignee = { id, name }, label = name, priority = 0..4 }, each nil for any.
--   An assignee's id is a user's, or M.ME or M.NOBODY.
local cycle_view = require("linear.cycle_view")

local M = {}

M.ME = "me"
M.NOBODY = "none"

-- The status types of an issue that is over.
M.CLOSED = { "completed", "canceled", "duplicate" }

M.VIEWS = {
  { kind = "mine", label = "My issues" },
  { kind = "team", label = "Team" },
  { kind = "project", label = "Project" },
  { kind = "search", label = "Search" },
  { kind = "cycle", label = "Cycle" },
}

function M.is_closed(status_type)
  return vim.tbl_contains(M.CLOSED, status_type)
end

-- Linear's filter for a view and its filters, without the split into open and closed issues (linear.api adds it).
function M.query(view, filters)
  local out = {}
  if view.kind == "mine" then
    out.assignee = { isMe = { eq = true } }
  elseif filters.assignee then
    local id = filters.assignee.id
    out.assignee = id == M.ME and { isMe = { eq = true } }
      or id == M.NOBODY and { null = true }
      or { id = { eq = id } }
  end
  if view.kind == "team" or view.kind == "project" then
    out[view.kind] = { id = { eq = view.id } }
  elseif view.kind == "cycle" then
    out.cycle = { id = { eq = view.id } }
  end
  if filters.status then
    out.state = { name = { eq = filters.status.name }, type = { eq = filters.status.type } }
  end
  if filters.label then
    out.labels = { name = { eq = filters.label } }
  end
  if filters.priority then
    out.priority = { eq = filters.priority }
  end
  return out
end

-- The view's title: "My issues", "Engineering", "Search: port option", "Engineering · Cycle 12".
function M.title(view)
  if view.kind == "search" then
    return "Search: " .. (view.term or "")
  elseif view.kind == "cycle" then
    return view.team.name .. " · " .. cycle_view.label(view.cycle)
  end
  return view.kind == "mine" and "My issues" or view.name or "?"
end

M.PRIORITY = { [0] = "No priority", "Urgent", "High", "Medium", "Low" }

-- The filters as words: `Status any · Assignee anyone · Label any · Priority any`.
function M.text(view, filters)
  local assignee = view.kind == "mine" and "you"
    or filters.assignee and filters.assignee.name
    or "anyone"
  return ("Status %s · Assignee %s · Label %s · Priority %s"):format(
    filters.status and filters.status.name or "any",
    assignee,
    filters.label or "any",
    filters.priority and M.PRIORITY[filters.priority] or "any"
  )
end

-- The view and filters are kept in this file, so the next list opens the same way. The API key is never in it.
function M.file()
  return vim.fn.stdpath("state") .. "/linear_view.json"
end

local function text(value)
  return type(value) == "string" and value ~= "" and value or nil
end

-- Keeps only what `query` understands, so an edited or old file cannot break the list.
local function clean(saved)
  local view, filters = { kind = "mine" }, {}
  local v = type(saved.view) == "table" and saved.view or {}
  if (v.kind == "team" or v.kind == "project") and text(v.id) and text(v.name) then
    view = { kind = v.kind, id = v.id, name = v.name }
  end
  local f = type(saved.filters) == "table" and saved.filters or {}
  if type(f.status) == "table" and text(f.status.name) and text(f.status.type) then
    filters.status = { name = f.status.name, type = f.status.type }
  end
  if type(f.assignee) == "table" and text(f.assignee.id) and text(f.assignee.name) then
    filters.assignee = { id = f.assignee.id, name = f.assignee.name }
  end
  filters.label = text(f.label)
  filters.priority = M.PRIORITY[f.priority] and f.priority or nil
  return view, filters
end

-- The saved view and filters, or my issues with no filter when none is saved or the file cannot be read.
function M.load()
  local ok, lines = pcall(vim.fn.readfile, M.file())
  local decoded, saved = pcall(vim.json.decode, ok and table.concat(lines, "\n") or "")
  return clean(decoded and type(saved) == "table" and saved or {})
end

-- Saves the choice. A search is a one-time question, so it is not kept: the next list opens on my issues. A cycle ends,
-- so it is not kept either and the view saved before it stays. Failing to write is not worth interrupting for.
function M.save(view, filters)
  if view.kind == "cycle" then
    view = (M.load())
  end
  local saved = { view = view.kind ~= "search" and view or nil, filters = filters }
  pcall(vim.fn.writefile, { vim.json.encode(saved) }, M.file())
end

return M
