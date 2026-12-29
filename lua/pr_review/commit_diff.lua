-- One commit's diff in the diff window: opened from the Commits view, laid out like the pull request diff (the same
-- render, folds and syntax colors) and read-only, with no threads, comments or viewed marks. `<bs>` returns to the
-- whole pull request. The pull request's own layout and buffer stay as they were.
local api = require("pr_review.api")
local hints = require("pr_review.hints")
local model = require("pr_review.model")
local render = require("pr_review.render")

local M = {}

local function view()
  return require("pr_review.view")
end

local function pages()
  return require("pr_review.pages")
end

-- The commit's buffer, made on first use with its keys.
local function buffer(S)
  local state = S.commit
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    return state.buf
  end
  state.buf = view().scratch("pr-review://" .. S.key .. "/commit", "prreview")
  vim.bo[state.buf].bufhidden = "hide"
  vim.bo[state.buf].modifiable = false
  require("pr_review.keymap").apply(S, "main", state.buf, "commit")
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = state.buf,
    callback = function()
      hints.update_win(S, S.main_win)
    end,
  })
  return state.buf
end

-- The folds and options the commit's buffer needs in the window, set once the window shows it.
function M.window_options(S)
  local v = view()
  v.set_win(
    S.main_win,
    vim.tbl_extend("force", v.WIN_OPTS, {
      relativenumber = S.relative,
      foldmethod = "manual",
      foldenable = true,
      foldtext = "v:lua.require'pr_review.view'.foldtext()",
      fillchars = "fold: ",
    })
  )
end

-- Opens the diff of `commit` (an entry of the Commits view) and fetches its files.
function M.open(S, commit)
  S.commit = S.commit or {}
  local state = S.commit
  state.current = commit
  state.layout, state.files, state.folds_stale = nil, nil, false
  state.generation = (state.generation or 0) + 1
  local buf = buffer(S)
  view().set_text(buf, { ("Loading commit %s ..."):format(commit.short) })
  vim.api.nvim_buf_clear_namespace(buf, view().NS.main, 0, -1)
  vim.api.nvim_buf_clear_namespace(buf, view().NS.syntax, 0, -1)
  pages().swap(S, "commit")
  M.window_options(S)
  api.fetch_commit(S.target, commit.sha, function(err, _, raw)
    if state.current ~= commit or not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    if err then
      view().set_text(buf, {
        ("Could not load commit %s:"):format(commit.short),
        "",
        unpack(vim.split(err, "\n", { plain = true })),
      })
      return vim.notify("PR review: could not load the commit: " .. err, vim.log.levels.ERROR)
    end
    local files = {}
    for _, file in ipairs(raw or {}) do
      files[#files + 1] = model.file(file)
    end
    model.sort_files(files)
    state.files = files
    state.layout = render.build({ files = files }, "This commit changes no files.")
    render.apply(buf, view().NS.main, state.layout)
    if S.page == "commit" then
      view().fold_sections(S, state.layout)
    else
      state.folds_stale = true
    end
    view().highlight(S, state, files, state.layout, buf)
    hints.update_win(S, S.main_win)
  end)
end

return M
