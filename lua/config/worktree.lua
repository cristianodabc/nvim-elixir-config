local M = {}

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "Worktree" })
end

local function systemlist(cmd)
  local output = vim.fn.systemlist(cmd)

  if vim.v.shell_error ~= 0 then
    return nil
  end

  return output
end

local function parse_worktrees(output)
  local worktrees = {}
  local current = nil

  for _, line in ipairs(output) do
    if vim.startswith(line, "worktree ") then
      if current then
        table.insert(worktrees, current)
      end

      current = {
        path = line:sub(10),
        branch = "(detached HEAD)",
      }
    elseif current and vim.startswith(line, "branch ") then
      current.branch = line:sub(8):gsub("^refs/heads/", "")
    elseif current and line == "" then
      table.insert(worktrees, current)
      current = nil
    end
  end

  if current then
    table.insert(worktrees, current)
  end

  return worktrees
end

local function firstmate_home()
  return vim.fs.normalize(vim.env.FM_HOME or "~/Projects/firstmate")
end

-- Firstmate keeps its own clone of each project and puts every task in an
-- isolated worktree of that clone, so those worktrees are invisible from a
-- personal checkout. Map each task's copy to its task id from the home's records.
local function firstmate_tasks()
  local tasks = {}

  for _, meta in ipairs(vim.fn.glob(firstmate_home() .. "/state/*.meta", false, true)) do
    for _, line in ipairs(vim.fn.readfile(meta)) do
      local path = line:match("^worktree=(.+)$")

      if path then
        tasks[vim.fs.normalize(path)] = vim.fn.fnamemodify(meta, ":t:r")
        break
      end
    end
  end

  return tasks
end

local function list_worktrees()
  local cwd = vim.fn.getcwd()
  local output = systemlist({ "git", "-C", cwd, "worktree", "list", "--porcelain" })

  if not output then
    return nil
  end

  local worktrees = parse_worktrees(output)
  local toplevel = systemlist({ "git", "-C", cwd, "rev-parse", "--show-toplevel" })
  local clone = toplevel
    and toplevel[1]
    and (firstmate_home() .. "/projects/" .. vim.fn.fnamemodify(toplevel[1], ":t"))

  if clone and vim.fn.isdirectory(clone) == 1 then
    local extra = systemlist({ "git", "-C", clone, "worktree", "list", "--porcelain" })

    if extra then
      local seen = {}

      for _, item in ipairs(worktrees) do
        seen[vim.fs.normalize(item.path)] = true
      end

      for _, item in ipairs(parse_worktrees(extra)) do
        if not seen[vim.fs.normalize(item.path)] then
          table.insert(worktrees, item)
        end
      end
    end
  end

  local tasks = firstmate_tasks()

  for _, item in ipairs(worktrees) do
    local path = vim.fs.normalize(item.path)

    local slot = path:match("/%.treehouse/[^/]+/(%d+)/")

    if tasks[path] then
      item.title = tasks[path]
    elseif clone and path == vim.fs.normalize(clone) then
      item.title = "firstmate clone"
    elseif slot and item.branch == "(detached HEAD)" then
      item.title = "idle treehouse slot " .. slot
    end
  end

  return worktrees
end

-- Treehouse names its copies by pool slot, so lead with what each one is for:
-- the Firstmate task, or the branch when it is an ordinary worktree.
local function format_item(item, cwd)
  local current = item.path == cwd and "* " or "  "
  local title = item.title or item.branch
  local branch = ""

  -- A task's branch is its id behind a prefix, so only show a branch that adds information.
  if
    item.title
    and item.branch ~= "(detached HEAD)"
    and not item.branch:find(item.title, 1, true)
  then
    branch = item.branch
  end

  local repo = item.repo and string.format("%-22s ", item.repo) or ""

  return string.format(
    "%s%s%-46s %-30s %s",
    current,
    repo,
    title,
    branch,
    vim.fn.fnamemodify(item.path, ":~")
  )
end

-- Every task worktree Firstmate currently has, across all repositories.
local function task_worktrees()
  local items = {}

  for _, meta in ipairs(vim.fn.glob(firstmate_home() .. "/state/*.meta", false, true)) do
    local fields = {}

    for _, line in ipairs(vim.fn.readfile(meta)) do
      local key, value = line:match("^(%w+)=(.*)$")

      if key then
        fields[key] = value
      end
    end

    local path = fields.worktree and vim.fs.normalize(fields.worktree)

    if path and vim.fn.isdirectory(path) == 1 then
      table.insert(items, {
        path = path,
        branch = (fields.branch and fields.branch ~= "") and fields.branch or "(detached HEAD)",
        title = vim.fn.fnamemodify(meta, ":t:r"),
        repo = fields.project and vim.fn.fnamemodify(fields.project, ":t") or nil,
      })
    end
  end

  table.sort(items, function(a, b)
    return (a.repo or "") .. a.title < (b.repo or "") .. b.title
  end)

  return items
end

local function update_tree_root(path)
  pcall(function()
    require("nvim-tree.api").tree.change_root(path)
  end)
end

local function switch_to_worktree(path, opts)
  opts = opts or {}

  if not path or vim.fn.isdirectory(path) == 0 then
    notify("Worktree path is not available: " .. (path or "unknown"), vim.log.levels.ERROR)
    return
  end

  if opts.new_tab then
    vim.cmd.tabnew()
  end

  vim.cmd.tcd(vim.fn.fnameescape(path))
  update_tree_root(path)

  if opts.find_file then
    vim.cmd.edit(".")
  end

  notify("Switched tab to " .. path)
end

local function telescope_select(worktrees, opts)
  local ok_pickers, pickers = pcall(require, "telescope.pickers")
  local ok_finders, finders = pcall(require, "telescope.finders")
  local ok_config, telescope_config = pcall(require, "telescope.config")
  local ok_actions, actions = pcall(require, "telescope.actions")
  local ok_state, action_state = pcall(require, "telescope.actions.state")

  if not (ok_pickers and ok_finders and ok_config and ok_actions and ok_state) then
    return false
  end

  local cwd = vim.fs.normalize(vim.fn.getcwd())

  pickers
    .new({}, {
      prompt_title = opts.title or "Git Worktrees",
      finder = finders.new_table({
        results = worktrees,
        entry_maker = function(item)
          return {
            value = item,
            display = format_item(item, cwd),
            ordinal = table.concat({ item.title or "", item.branch, item.path }, " "),
          }
        end,
      }),
      sorter = telescope_config.values.generic_sorter({}),
      attach_mappings = function(prompt_bufnr)
        actions.select_default:replace(function()
          actions.close(prompt_bufnr)

          local selection = action_state.get_selected_entry()

          if selection and selection.value then
            switch_to_worktree(selection.value.path, opts)
          end
        end)

        return true
      end,
    })
    :find()

  return true
end

local function select_worktree(opts)
  local worktrees = (opts.list or list_worktrees)()

  if not worktrees or vim.tbl_isempty(worktrees) then
    notify(
      opts.list and "No Firstmate task worktrees found"
        or "No worktrees found for the current repository",
      vim.log.levels.WARN
    )
    return
  end

  if telescope_select(worktrees, opts) then
    return
  end

  local cwd = vim.fs.normalize(vim.fn.getcwd())

  vim.ui.select(worktrees, {
    prompt = "Select worktree",
    format_item = function(item)
      return format_item(item, cwd)
    end,
  }, function(choice)
    if choice then
      switch_to_worktree(choice.path, opts)
    end
  end)
end

function M.switch()
  select_worktree({ new_tab = false })
end

function M.tab()
  select_worktree({ new_tab = true })
end

-- Task worktrees across every repository, whatever the current directory is.
function M.tasks()
  select_worktree({ new_tab = false, list = task_worktrees, title = "Firstmate Task Worktrees" })
end

function M.setup()
  vim.api.nvim_create_user_command("WorktreeSwitch", function()
    M.switch()
  end, { desc = "Switch this tab to a git worktree for the current repository" })

  vim.api.nvim_create_user_command("WorktreeTab", function()
    M.tab()
  end, { desc = "Open a git worktree in a new tab" })

  vim.api.nvim_create_user_command("WorktreeTasks", function()
    M.tasks()
  end, { desc = "Switch this tab to a Firstmate task worktree in any repository" })
end

return M
