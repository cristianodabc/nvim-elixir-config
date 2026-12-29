-- `o`: opens the file under the cursor at its line in a normal editing window, preferably as a real file, because a
-- language server (Dexter, lua_ls, ...) attaches only to a buffer that has a real path and a project root.
--   1. A local clone of the pull request's repository is looked for (pr_review.clones): the current directory's
--      repository, then each folder of the `clone_dirs` option.
--   2. When that clone's HEAD is the pull request's head, the real file opens there, in a tab whose directory
--      (`:tcd`) is the clone's root. When the clone is on another commit, a plain question names the clone, its branch
--      and what happens (default No); on yes the pull request is checked out with `gh pr checkout` in that clone, only
--      when its tracked files have no uncommitted changes, and the real file opens. Nothing is ever stashed, reset or
--      discarded: a dirty working tree is refused and left as it was.
--   3. With no clone, a declined question or a refused checkout, the file's content at the head commit opens read-only
--      (a nofile buffer), and a notification says why language servers will not attach there and where a clone is
--      expected.
-- Every buffer `o` opens gets the keys that go back to the review (pr_review.back), and the review's state is not tied
-- to its tab: when the tab is gone, the notification says so. `C` checks the pull request out in the current directory
-- after a confirmation.
local api = require("pr_review.api")
local back = require("pr_review.back")
local clones = require("pr_review.clones")
local config = require("pr_review.config")
local gh = require("pr_review.gh")

local M = {}

-- The tab each clone's files open in, by clone root, so a second `o` reuses it instead of opening another.
M.file_tabs = {}

-- What to open for a row: { path, ref, line } at the head, or at the base for a deleted file.
function M.target(S, row)
  local info = S.layout.rows[row]
  if not info or not info.file then
    return nil
  end
  local file = S.pr.files[info.file]
  if file.status == "D" then
    local line = info.line and info.line.old or 1
    return { path = file.path, ref = S.pr.base_sha, line = line }
  end
  local line = 1
  if info.kind == "code" then
    line = info.line.new
    if not line then
      -- A removed line has no new number: use the next line that exists at the head.
      local hunk = file.hunks[info.hunk]
      local after = false
      line = hunk.new_start
      for _, l in ipairs(hunk.lines) do
        if after and l.new then
          line = l.new
          break
        end
        after = after or l == info.line
      end
    end
  elseif info.kind == "hunk" then
    line = file.hunks[info.hunk].new_start
  end
  return { path = file.path, ref = S.pr.head_sha, line = math.max(line or 1, 1) }
end

local function notify(text, level)
  vim.notify("PR review: " .. text, level or vim.log.levels.INFO)
end

-- A path with the home folder as `~`, for messages.
local function shown(path)
  return vim.fn.fnamemodify(path, ":~")
end

-- Whether the review's tab is gone, and the sentence that says so.
local function review_gone(S)
  local view = require("pr_review.view")
  return view.sessions[S.key] ~= S or not (S.tab and vim.api.nvim_tabpage_is_valid(S.tab))
end

local function gone_note(S)
  return review_gone(S) and " The review tab is closed: gR or :PRReviewBack opens it again." or ""
end

-- The tab the file opens in when the current directory already is the repository: the one the review was opened from,
-- or a new one.
local function editing_window(S)
  if S.prev_tab and vim.api.nvim_tabpage_is_valid(S.prev_tab) and S.prev_tab ~= S.tab then
    vim.api.nvim_set_current_tabpage(S.prev_tab)
  else
    vim.cmd("tabnew")
  end
end

-- The tab for a clone elsewhere: its own, with the directory set to the clone's root so the language server and the
-- project tree attach to the right root, and the tab the user works in keeps its directory.
local function clone_tab(root)
  local tab = M.file_tabs[root]
  if tab and vim.api.nvim_tabpage_is_valid(tab) then
    vim.api.nvim_set_current_tabpage(tab)
  else
    vim.cmd("tabnew")
    M.file_tabs[root] = vim.api.nvim_get_current_tabpage()
  end
  vim.cmd("tcd " .. vim.fn.fnameescape(root))
end

local function show(buf, line)
  vim.api.nvim_win_set_buf(0, buf)
  pcall(vim.api.nvim_win_set_cursor, 0, { math.min(line, vim.api.nvim_buf_line_count(buf)), 0 })
  vim.cmd("normal! zz")
end

local function readonly_buffer(name, path, lines)
  local buf = vim.fn.bufnr(name)
  if buf == -1 then
    buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(buf, name)
  end
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].swapfile = false
  vim.bo[buf].readonly = false
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
  local ft = vim.filetype.match({ filename = path, buf = buf })
  if ft then
    vim.bo[buf].filetype = ft
  end
  return buf
end

-- Opens the real file of a clone at the line. Returns false, changing nothing, when the file is not in the working tree.
local function open_real(S, clone, spot, extra)
  local file = clone.root .. "/" .. spot.path
  if vim.fn.filereadable(file) ~= 1 then
    return false
  end
  if clones.inside(vim.fn.getcwd(), clone.root) then
    editing_window(S)
  else
    clone_tab(clone.root)
  end
  local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(file))
  if not ok then
    notify("could not open " .. file .. ": " .. tostring(err), vim.log.levels.ERROR)
    return true
  end
  -- A language server attaches on the FileType event, so a buffer opened with detection off still gets its filetype.
  if vim.bo.filetype == "" then
    local ft = vim.filetype.match({ filename = file })
    if ft then
      vim.bo.filetype = ft
    end
  end
  pcall(vim.api.nvim_win_set_cursor, 0, { math.min(spot.line, vim.api.nvim_buf_line_count(0)), 0 })
  vim.cmd("normal! zz")
  require("pr_review.keymap").apply_file(vim.api.nvim_get_current_buf())
  local text = (extra or "") .. gone_note(S)
  if text ~= "" then
    notify(vim.trim(text))
  end
  return true
end

-- Opens the file's content at `spot.ref` as a read-only buffer, and says why it is not the real file in `reason`.
local function open_readonly(S, spot, reason)
  local pr = S.pr
  local name = ("pr-review://%s/%s/%s/%s"):format(pr.owner, pr.name, spot.ref:sub(1, 12), spot.path)
  local function opened(buf)
    editing_window(S)
    show(buf, spot.line)
    require("pr_review.keymap").apply_file(buf)
    notify(reason .. gone_note(S), vim.log.levels.WARN)
  end
  local existing = vim.fn.bufnr(name)
  if existing ~= -1 then
    return opened(existing)
  end
  notify(("fetching %s at %s"):format(spot.path, spot.ref:sub(1, 7)))
  api.fetch_content(pr.owner, pr.name, spot.path, spot.ref, function(err, lines)
    if err then
      return notify("could not fetch " .. spot.path .. ": " .. err, vim.log.levels.ERROR)
    end
    opened(readonly_buffer(name, spot.path, lines))
  end)
end

local NO_LSP = "This is a read-only copy, so language servers will not attach."

-- Runs `gh pr checkout` for the pull request in `dir` (the current directory when nil), then `cb(err)`.
local function run_checkout(pr, dir, cb)
  gh.run(
    { "pr", "checkout", tostring(pr.number), "--repo", pr.owner .. "/" .. pr.name },
    nil,
    cb,
    dir and { cwd = dir } or nil
  )
end

-- The question before checking the pull request out in a clone. Names the clone, the branch and the effect.
local function checkout_question(pr, clone)
  return ("Check out #%d in %s? It is on %s and its working tree is clean; gh pr checkout switches it to the pull request's branch."):format(
    pr.number,
    shown(clone.root),
    clone.branch or "a detached HEAD"
  )
end

function M.open(S, row)
  local spot = M.target(S, row)
  if not spot then
    return notify("no file on this line", vim.log.levels.WARN)
  end
  back.remember(S)
  local pr = S.pr
  if spot.ref ~= pr.head_sha then
    -- A deleted file exists only at the base commit, in no working tree of the pull request.
    return open_readonly(
      S,
      spot,
      spot.path
        .. " was deleted in this pull request, so this is a read-only copy from the base commit."
    )
  end
  local clone = clones.find(pr)
  if not clone then
    local folders = vim.tbl_map(shown, clones.folders())
    return open_readonly(
      S,
      spot,
      ("no local clone of %s/%s was found (looked in the current directory and %s). %s Clone it to %s/%s and press o again."):format(
        pr.owner,
        pr.name,
        #folders > 0 and table.concat(folders, ", ") or "no folder",
        NO_LSP,
        (config.options.clone_dirs or { "~/Projects" })[1] or "~/Projects",
        pr.name
      )
    )
  end
  if clone.head == spot.ref then
    if open_real(S, clone, spot) then
      return
    end
    return open_readonly(
      S,
      spot,
      ("%s is not in the working tree of %s. %s"):format(spot.path, shown(clone.root), NO_LSP)
    )
  end
  if clone.dirty then
    return open_readonly(
      S,
      spot,
      ("%s has uncommitted changes, so #%d was not checked out and nothing was changed. %s Commit or stash them yourself and press o again."):format(
        shown(clone.root),
        pr.number,
        NO_LSP
      )
    )
  end
  require("pr_review.pr_actions").confirm(checkout_question(pr, clone), nil, function(yes)
    if not yes then
      return open_readonly(
        S,
        spot,
        ("#%d was not checked out and nothing was changed. %s"):format(pr.number, NO_LSP)
      )
    end
    run_checkout(pr, clone.root, function(err)
      if err then
        return open_readonly(
          S,
          spot,
          ("checkout failed in %s: %s. %s"):format(shown(clone.root), err, NO_LSP)
        )
      end
      local after = clones.describe(clone.root) or clone
      local extra = ("Checked out #%d in %s."):format(pr.number, shown(clone.root))
      if after.head ~= spot.ref then
        extra = extra
          .. " The pull request has new commits since this review loaded, so the line can differ: press R in the review."
      end
      if not open_real(S, after, spot, extra) then
        open_readonly(
          S,
          spot,
          ("%s is not in the working tree of %s. %s"):format(spot.path, shown(clone.root), NO_LSP)
        )
      end
    end)
  end)
end

function M.checkout(S)
  local prompt = ("Run gh pr checkout %d in %s?"):format(S.pr.number, vim.fn.getcwd())
  vim.ui.select({ "Check out", "Cancel" }, { prompt = prompt }, function(choice)
    if choice ~= "Check out" then
      return
    end
    run_checkout(S.pr, nil, function(err)
      if err then
        return notify("checkout failed: " .. err, vim.log.levels.ERROR)
      end
      notify(("checked out #%d"):format(S.pr.number))
    end)
  end)
end

return M
