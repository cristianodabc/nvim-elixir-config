-- The review tab page: a fixed-width panel on the left, a one-line tab strip, and below it the view the tab shows: by
-- default one scratch buffer with every changed file stacked as a section (the other views are pr_review.pages). Holds
-- the open sessions and draws a loaded model into them.
local api = require("pr_review.api")
local counts = require("pr_review.counts")
local hints = require("pr_review.hints")
local model = require("pr_review.model")
local pages = require("pr_review.pages")
local panel = require("pr_review.panel")
local render = require("pr_review.render")
local syntax = require("pr_review.syntax")
local threads = require("pr_review.threads")
local viewed = require("pr_review.viewed")

local M = {}

M.sessions = {}

local NS = {
  main = vim.api.nvim_create_namespace("pr_review.main"),
  syntax = vim.api.nvim_create_namespace("pr_review.syntax"),
  threads = vim.api.nvim_create_namespace("pr_review.threads"),
  viewed = vim.api.nvim_create_namespace("pr_review.viewed"),
  summary = vim.api.nvim_create_namespace("pr_review.summary"),
  panel = vim.api.nvim_create_namespace("pr_review.panel"),
  current = vim.api.nvim_create_namespace("pr_review.current"),
}
M.NS = NS

local function key_of(target)
  return ("%s/%s#%d"):format(target.owner, target.name, target.number)
end

local function set_win(win, opts)
  for name, value in pairs(opts) do
    vim.api.nvim_set_option_value(name, value, { win = win, scope = "local" })
  end
end

-- Hybrid numbers: the cursor line shows its own number, the others their distance from it. In the diff the number
-- column sits left of the old and new line numbers drawn inline; `numberwidth` keeps it short. The panel is that many
-- columns wider, so its text keeps the width it was laid out for.
local NUMBER_WIDTH = 3
M.NUMBER_WIDTH = NUMBER_WIDTH

local WIN_OPTS = {
  number = true,
  numberwidth = NUMBER_WIDTH,
  relativenumber = true,
  signcolumn = "no",
  foldcolumn = "0",
  statuscolumn = "",
  wrap = false,
  list = false,
  spell = false,
  cursorline = true,
  colorcolumn = "",
}

local function scratch(name, filetype)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].tabstop = 4
  pcall(vim.api.nvim_buf_set_name, buf, name)
  vim.bo[buf].filetype = filetype
  -- Indent guides and scope lines from other plugins make no sense on a diff.
  vim.b[buf].snacks_indent = false
  vim.b[buf].snacks_scope = false
  vim.b[buf].miniindentscope_disable = true
  return buf
end

local function set_text(buf, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
end

local function valid_win(win)
  return win and vim.api.nvim_win_is_valid(win)
end

-- What the page views and the sidebar build their windows and buffers from.
M.scratch, M.set_text, M.set_win, M.WIN_OPTS, M.valid_win =
  scratch, set_text, set_win, WIN_OPTS, valid_win

-- The layout and files of the diff the window shows: the pull request's, or the commit's on its page.
local function diff_of(S)
  if S.page == "commit" then
    return S.commit and S.commit.layout, S.commit and S.commit.files
  end
  return S.layout, S.pr and S.pr.files
end

-- Text of the fold that collapses a section: the header, then how many lines it hides.
function M.foldtext()
  local S = M.current()
  local layout, files = nil, nil
  if S then
    layout, files = diff_of(S)
  end
  local row = vim.v.foldstart
  local info = layout and layout.rows[row]
  if not info or info.kind ~= "header" then
    return vim.fn.foldtext()
  end
  local file = files[info.file]
  local chunks = { { "▸ " .. render.header_text(file), "PRReviewHeader" } }
  local hidden = vim.v.foldend - vim.v.foldstart
  chunks[#chunks + 1] =
    { ("  %d line%s collapsed"):format(hidden, hidden == 1 and "" or "s"), "PRReviewMeta" }
  if S.page ~= "commit" and S.viewed[file.path] then
    chunks[#chunks + 1] = { "  ✓ viewed", "PRReviewViewed" }
  end
  return chunks
end

-- The session whose tab is current, or nil.
function M.current()
  local tab = vim.api.nvim_get_current_tabpage()
  for _, S in pairs(M.sessions) do
    if S.tab == tab then
      return S
    end
  end
end

local function section_of(S, row)
  local layout = diff_of(S)
  local info = layout and layout.rows[row]
  return info and info.file
end

local function is_closed(S, row)
  return vim.api.nvim_win_call(S.main_win, function()
    return vim.fn.foldclosed(row) ~= -1
  end)
end

-- Collapses or expands one section's fold of the diff the window shows.
local function fold_section(S, layout, file, collapsed)
  local section = layout.sections[file]
  if not section or section.last <= section.header or not valid_win(S.main_win) then
    return
  end
  vim.api.nvim_win_call(S.main_win, function()
    local closed = vim.fn.foldclosed(section.header) ~= -1
    if collapsed and not closed then
      vim.cmd(("%dfoldclose"):format(section.header))
    elseif not collapsed and closed then
      vim.cmd(("%dfoldopen"):format(section.header))
    end
  end)
end

-- Collapses or expands one file's section of the pull request diff. While another view is showing the folds cannot be
-- reached, so the change waits for the diff to come back (`sync_folds`).
function M.set_collapsed(S, file, collapsed)
  if S.page ~= "files" then
    S.pending_collapse = S.pending_collapse or {}
    S.pending_collapse[file] = collapsed
    return
  end
  fold_section(S, S.layout, file, collapsed)
end

-- One fold per file section of `layout`, all open, in the window's current buffer.
function M.fold_sections(S, layout)
  vim.api.nvim_win_call(S.main_win, function()
    vim.cmd("normal! zE")
    for _, section in ipairs(layout.sections) do
      if section.last > section.header then
        vim.cmd(("%d,%dfold"):format(section.header, section.last))
      end
    end
    vim.cmd("normal! zR")
  end)
end

local function make_folds(S)
  M.fold_sections(S, S.layout)
  for i, file in ipairs(S.pr.files) do
    if S.viewed[file.path] then
      M.set_collapsed(S, i, true)
    end
  end
end

-- Brings the folds of the diff that has just come back into the window up to date: drawn while another view was
-- showing, or marked viewed from the panel.
function M.sync_folds(S)
  if S.page == "files" then
    if S.folds_stale and S.layout then
      S.folds_stale = false
      make_folds(S)
    end
    local pending = S.pending_collapse
    S.pending_collapse = nil
    for file, collapsed in pairs(pending or {}) do
      M.set_collapsed(S, file, collapsed)
    end
  elseif S.page == "commit" and S.commit and S.commit.folds_stale and S.commit.layout then
    S.commit.folds_stale = false
    M.fold_sections(S, S.commit.layout)
  end
end

local function draw_viewed(S)
  vim.api.nvim_buf_clear_namespace(S.buf, NS.viewed, 0, -1)
  for i, file in ipairs(S.pr.files) do
    if S.viewed[file.path] then
      vim.api.nvim_buf_set_extmark(S.buf, NS.viewed, S.layout.sections[i].header - 1, 0, {
        virt_text = { { "✓ viewed", "PRReviewViewed" } },
        virt_text_pos = "right_align",
      })
    end
  end
end

-- GitHub's `Showing N changed files with X additions and Y deletions.` over the first file, as a virtual line so the
-- buffer text and its rows stay the code alone.
local function draw_summary(S)
  vim.api.nvim_buf_clear_namespace(S.buf, NS.summary, 0, -1)
  if #S.pr.files == 0 then
    return
  end
  local sentence = counts.sentence(S.pr)
  local chunks, at = {}, 0
  for _, mark in ipairs(sentence.marks) do
    chunks[#chunks + 1] = { sentence.text:sub(at + 1, mark[1]), "PRReviewMeta" }
    chunks[#chunks + 1] = { sentence.text:sub(mark[1] + 1, mark[2]), mark[3] }
    at = mark[2]
  end
  chunks[#chunks + 1] = { sentence.text:sub(at + 1), "PRReviewMeta" }
  vim.api.nvim_buf_set_extmark(S.buf, NS.summary, 0, 0, {
    virt_lines = { chunks, { { "", "PRReviewMeta" } } },
    virt_lines_above = true,
  })
end

local function draw_panel(S)
  S.panel_built = panel.build(S.pr, S.viewed, panel.WIDTH)
  panel.apply(S.panel_buf, NS.panel, S.panel_built)
end

-- Highlights the panel row of the file under the main cursor, and keeps the panel cursor on it.
function M.follow(S)
  if S.page ~= "files" or not S.layout or not valid_win(S.main_win) or not S.panel_built then
    return
  end
  local row = vim.api.nvim_win_get_cursor(S.main_win)[1]
  local file = section_of(S, row)
  vim.api.nvim_buf_clear_namespace(S.panel_buf, NS.current, 0, -1)
  local prow = file and panel.row_of_file(S.panel_built, file)
  if not prow then
    return
  end
  vim.api.nvim_buf_set_extmark(
    S.panel_buf,
    NS.current,
    prow - 1,
    0,
    { line_hl_group = "PRReviewPanelCurrent" }
  )
  if valid_win(S.panel_win) and vim.api.nvim_get_current_win() ~= S.panel_win then
    pcall(vim.api.nvim_win_set_cursor, S.panel_win, { prow, 0 })
  end
end

-- Syntax highlighting one file per tick, so a large PR shows at once and colors fill in behind it. `owner` holds the
-- `generation` of the drawing; a newer drawing stops this one.
local function highlight_async(owner, files, layout, buf)
  local generation = owner.generation
  local i = 0
  local function step()
    if owner.generation ~= generation or not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    i = i + 1
    local file = files[i]
    if not file then
      return
    end
    local hunk_rows = {}
    for h, sep in ipairs(layout.sections[i].hunks) do
      hunk_rows[h] = sep -- the separator is 1-based, so this is the first code line, 0-based
    end
    syntax.apply_file(buf, NS.syntax, file, hunk_rows)
    vim.schedule(step)
  end
  vim.schedule(step)
end

-- The commit diff's colors (`owner` is the commit's state, which carries its `generation`).
function M.highlight(_, owner, files, layout, buf)
  highlight_async(owner, files, layout, buf)
end

function M.thread_width(S)
  local width = valid_win(S.main_win) and vim.api.nvim_win_get_width(S.main_win) or 100
  return math.min(width - 2, 120)
end

-- Draws the loaded model into the session's buffers.
function M.draw(S)
  S.generation = (S.generation or 0) + 1
  S.layout = render.build(S.pr)
  render.apply(S.buf, NS.main, S.layout)
  vim.api.nvim_buf_clear_namespace(S.buf, NS.syntax, 0, -1)
  S.placed = threads.place(S.pr, S.layout)
  M.draw_threads(S)
  draw_viewed(S)
  draw_summary(S)
  draw_panel(S)
  if valid_win(S.main_win) and S.page == "files" then
    make_folds(S)
  else
    S.folds_stale = true
  end
  highlight_async(S, S.pr.files, S.layout, S.buf)
  M.follow(S)
  pages.after_draw(S)
  hints.update(S)
end

-- Draws the threads again, after one is folded or unfolded.
function M.draw_threads(S)
  S.spans = threads.apply(
    S.buf,
    NS.threads,
    S.pr,
    S.placed,
    render.gutter_width(S.layout),
    M.thread_width(S),
    S.folded
  )
  -- An open compose box sits under the threads it belongs to, so it reserves its rows again after them.
  require("pr_review.inline_input").relayout(S.buf)
end

-- The thread whose first virtual line is at screen row `screenrow`, or nil. `line` is the buffer line the click reports:
-- for a click on the virtual lines under row N, Neovim reports N + 1, so both rows are tried.
function M.thread_at_screen(S, line, screenrow)
  if not S.spans or not valid_win(S.main_win) then
    return nil
  end
  for _, row in ipairs({ line - 1, line }) do
    local spans = S.spans[row]
    local closed = spans
      and vim.api.nvim_win_call(S.main_win, function()
        return vim.fn.foldclosed(row) ~= -1
      end)
    local pos = spans and not closed and vim.fn.screenpos(S.main_win, row, 1)
    if pos and pos.row > 0 then
      local offset = screenrow - pos.row - 1
      for _, span in ipairs(spans) do
        if offset == span.first then
          return S.pr.threads[span.thread]
        end
      end
    end
  end
end

local function remember_cursor(S)
  if S.page ~= "files" or not S.layout or not valid_win(S.main_win) then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(S.main_win)[1]
  local file = section_of(S, row)
  if not file then
    return nil
  end
  return { path = S.pr.files[file].path, offset = row - S.layout.sections[file].header }
end

-- The file under the main cursor and the offset in its section ({ path, offset }), or nil when the diff is not showing.
M.cursor_spot = remember_cursor

local function restore_cursor(S, spot)
  if not spot or S.page ~= "files" or not valid_win(S.main_win) then
    return
  end
  for i, file in ipairs(S.pr.files) do
    if file.path == spot.path then
      local section = S.layout.sections[i]
      local row = math.min(section.header + spot.offset, section.last)
      pcall(vim.api.nvim_win_set_cursor, S.main_win, { row, 0 })
      return
    end
  end
end

local function show_error(S, err)
  if S.pr then
    vim.notify("PR review: " .. err, vim.log.levels.ERROR)
    return
  end
  set_text(
    S.buf,
    { "Could not load " .. S.key .. ":", "", unpack(vim.split(err, "\n", { plain = true })) }
  )
  vim.notify("PR review: " .. err, vim.log.levels.ERROR)
end

-- Fetches the PR and draws it; `cb(err)` runs after.
function M.load(S, cb)
  local spot = remember_cursor(S)
  S.loading = true
  api.fetch(S.target, function(err, meta, files)
    S.loading = false
    if not vim.api.nvim_buf_is_valid(S.buf) then
      return
    end
    if err then
      show_error(S, err)
      return cb and cb(err)
    end
    S.pr = model.build(S.target, meta, files)
    S.viewed = viewed.load(S.pr)
    pages.invalidate(S)
    M.draw(S)
    restore_cursor(S, spot)
    if cb then
      cb(nil, S)
    end
  end)
end

function M.refresh(S, cb)
  if S.loading then
    return
  end
  vim.notify("PR review: refreshing " .. S.key, vim.log.levels.INFO)
  M.load(S, cb)
end

-- Deletes every buffer of the session. They are hidden, not wiped, when their window shows another view, so closing the
-- tab does not take them with it.
function M.wipe(S)
  pcall(vim.api.nvim_del_augroup_by_name, "PRReviewStrip:" .. S.key)
  local bufs = { S.buf, S.panel_buf, S.strip_buf }
  if S.commit and S.commit.buf then
    bufs[#bufs + 1] = S.commit.buf
  end
  for _, buf in pairs(S.page_bufs or {}) do
    bufs[#bufs + 1] = buf
  end
  for _, buf in ipairs(bufs) do
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
end

function M.close(S)
  require("pr_review.back").remember(S)
  M.sessions[S.key] = nil
  -- An open compose box goes first; its float would be in the tab being closed.
  require("pr_review.inline_input").dismiss("the review tab closed", S.main_win)
  if vim.api.nvim_tabpage_is_valid(S.tab) then
    if #vim.api.nvim_list_tabpages() == 1 then
      vim.cmd("tabnew")
    end
    vim.cmd(("tabclose %d"):format(vim.api.nvim_tabpage_get_number(S.tab)))
  end
  M.wipe(S)
  if S.prev_tab and vim.api.nvim_tabpage_is_valid(S.prev_tab) then
    vim.api.nvim_set_current_tabpage(S.prev_tab)
  end
end

-- The view a fresh review starts on: `page` when given, else the `start_page` option ("conversation", the default, or
-- "files"). Any other value of the option means Conversation.
function M.start_page(page)
  if page then
    return page
  end
  return require("pr_review.config").options.start_page == "files" and "files" or "conversation"
end

-- Closes `old` for `S`, which inherits the tab `old` was started from, so closing `S` never comes back to `old`.
local function take_place(S, old)
  if old.prev_tab ~= S.tab then
    S.prev_tab = old.prev_tab
  end
  old.prev_tab = S.tab
  M.close(old)
  require("pr_review.back").remember(S)
end

-- Opens a resolved target ({ owner, name, number }) in its own tab page, or switches to the tab already showing it,
-- where the view stays as it was. `on_ready(S)` sets up the keys once the buffers exist. A new tab starts on
-- `M.start_page(opts.page)` once the pull request is drawn, before `cb(err, S)` runs.
-- `opts.replace` is the session this one takes the place of: it is closed, unless it is the same pull request (kept as
-- it is) or has a box with typed text (nothing is opened).
function M.open(target, on_ready, cb, opts)
  local key = key_of(target)
  local old = opts and opts.replace
  -- It may have been closed while the target was looked up.
  if old and M.sessions[old.key] ~= old then
    old = nil
  end
  if old then
    if old.key == key then
      if cb then
        cb(nil, old)
      end
      return old
    end
    if require("pr_review.input").hold(old.tab) then
      return
    end
  end
  local existing = M.sessions[key]
  if existing and vim.api.nvim_tabpage_is_valid(existing.tab) then
    require("pr_review.back").remember(existing)
    vim.api.nvim_set_current_tabpage(existing.tab)
    if old then
      take_place(existing, old)
    end
    M.refresh(existing, cb)
    return existing
  end
  local S = {
    key = key,
    target = target,
    viewed = {},
    folded = {},
    prev_tab = vim.api.nvim_get_current_tabpage(),
  }
  pages.init(S)
  M.sessions[key] = S
  require("pr_review.back").remember(S)
  vim.cmd("tabnew")
  S.tab = vim.api.nvim_get_current_tabpage()
  S.main_win = vim.api.nvim_get_current_win()
  local placeholder = vim.api.nvim_get_current_buf()
  S.buf = scratch("pr-review://" .. key, "prreview")
  -- Hidden, not wiped, when another view takes the window.
  vim.bo[S.buf].bufhidden = "hide"
  vim.api.nvim_win_set_buf(S.main_win, S.buf)
  if vim.api.nvim_buf_is_valid(placeholder) and placeholder ~= S.buf then
    pcall(vim.api.nvim_buf_delete, placeholder, { force = true })
  end
  local relative = require("pr_review.config").options.relative_numbers
  S.relative = relative
  set_win(
    S.main_win,
    vim.tbl_extend("force", WIN_OPTS, {
      relativenumber = relative,
      foldmethod = "manual",
      foldenable = true,
      foldtext = "v:lua.require'pr_review.view'.foldtext()",
      fillchars = "fold: ",
    })
  )
  vim.cmd(("topleft %dvsplit"):format(panel.WIDTH + NUMBER_WIDTH))
  S.panel_win = vim.api.nvim_get_current_win()
  S.panel_buf = scratch("pr-review://" .. key .. "/files", "prreviewpanel")
  vim.bo[S.panel_buf].bufhidden = "hide" -- the sidebar can close its window and open it again
  vim.api.nvim_win_set_buf(S.panel_win, S.panel_buf)
  set_win(
    S.panel_win,
    vim.tbl_extend(
      "force",
      WIN_OPTS,
      { relativenumber = relative, winfixwidth = true, foldenable = false }
    )
  )
  set_text(S.panel_buf, { " Loading " .. key .. " ..." })
  set_text(S.buf, { "Loading " .. key .. " ..." })
  -- The tab strip: a one-line window above the diff.
  vim.api.nvim_set_current_win(S.main_win)
  vim.cmd("aboveleft 1split")
  S.strip_win = vim.api.nvim_get_current_win()
  S.strip_buf = scratch("pr-review://" .. key .. "/tabs", "prreviewtabs")
  vim.bo[S.strip_buf].bufhidden = "hide"
  vim.api.nvim_win_set_buf(S.strip_win, S.strip_buf)
  set_win(S.strip_win, {
    number = false,
    relativenumber = false,
    signcolumn = "no",
    foldcolumn = "0",
    statuscolumn = "",
    wrap = false,
    list = false,
    spell = false,
    cursorline = false,
    colorcolumn = "",
    winfixheight = true,
    winhighlight = "Normal:PRReviewTabFill,NormalNC:PRReviewTabFill",
  })
  vim.keymap.set("n", "<LeftMouse>", function()
    pages.click(S)
  end, { buffer = S.strip_buf, silent = true, desc = "PR review: switch to the view clicked" })
  -- The strip only shows the tabs; a key press that lands in it goes back to the view.
  vim.api.nvim_create_autocmd("WinEnter", {
    buffer = S.strip_buf,
    callback = function()
      vim.schedule(function()
        if valid_win(S.main_win) and vim.api.nvim_get_current_win() == S.strip_win then
          vim.api.nvim_set_current_win(S.main_win)
        end
      end)
    end,
  })
  vim.api.nvim_set_current_win(S.main_win)
  -- The strip shows its key help only when it fits, and the Conversation cards fit the window, so both are drawn again
  -- when the window changes width.
  vim.api.nvim_create_autocmd("WinResized", {
    group = vim.api.nvim_create_augroup("PRReviewStrip:" .. key, { clear = true }),
    callback = function()
      if M.sessions[key] == S then
        pages.draw_strip(S)
        pages.refit(S)
      end
    end,
  })
  -- Closing the tab by any route takes its buffers with it.
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(S.main_win),
    once = true,
    callback = function()
      -- The window is still there at this point, so its cursor is read before the tab goes.
      if M.sessions[key] == S then
        require("pr_review.back").remember(S)
      end
      vim.schedule(function()
        if M.sessions[key] == S then
          M.sessions[key] = nil
        end
        M.wipe(S)
      end)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = S.buf,
    once = true,
    callback = function()
      if M.sessions[key] == S then
        M.sessions[key] = nil
      end
    end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = S.buf,
    callback = function()
      M.follow(S)
      hints.update(S)
    end,
  })
  vim.api.nvim_create_autocmd("CursorMoved", {
    buffer = S.panel_buf,
    callback = function()
      hints.update_win(S, S.panel_win)
    end,
  })
  require("pr_review.sidebar").track(S)
  if on_ready then
    on_ready(S)
  end
  if old then
    take_place(S, old)
  end
  pages.draw_strip(S)
  hints.update(S)
  local start = M.start_page(opts and opts.page)
  M.load(S, function(err)
    if not err and start ~= S.page then
      pages.show(S, start)
    end
    if cb then
      cb(err, S)
    end
  end)
  return S
end

-- Moves the main cursor to a row, opening its section first, and focuses the main window.
function M.goto_row(S, row)
  if not valid_win(S.main_win) then
    return
  end
  if S.page ~= "files" then
    pages.show(S, "files")
  end
  local file = section_of(S, row)
  if file and S.layout.sections[file].header ~= row then
    M.set_collapsed(S, file, false)
  end
  vim.api.nvim_set_current_win(S.main_win)
  vim.api.nvim_win_set_cursor(S.main_win, { row, 0 })
  vim.cmd("normal! zz")
end

-- From the panel: goes to the file or thread of the context, or opens the submit step on the Review line.
function M.jump(S, ctx)
  if ctx.kind == "status" then
    return require("pr_review.actions").submit(S)
  end
  if ctx.kind == "file" then
    return M.goto_row(S, S.layout.sections[ctx.file].header)
  end
  local thread = ctx.threads[1]
  if thread and thread.row then
    return M.goto_row(S, thread.row)
  end
  if thread then
    vim.notify("PR review: this thread's file is not in the diff", vim.log.levels.WARN)
  end
end

-- Navigation: the next or previous file header, or hunk separator in an open section, from the cursor row.
function M.next_row(S, kind, forward)
  local layout = diff_of(S)
  if not layout then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(S.main_win)[1]
  local count = #layout.lines
  local step = forward and 1 or -1
  local r = row + step
  while r >= 1 and r <= count do
    local info = layout.rows[r]
    if info and info.kind == kind then
      if kind == "header" or not is_closed(S, r) then
        return r
      end
    end
    r = r + step
  end
end

function M.toggle_section(S)
  local row = vim.api.nvim_win_get_cursor(S.main_win)[1]
  local file = section_of(S, row)
  if not file then
    return
  end
  local layout = diff_of(S)
  local header = layout.sections[file].header
  fold_section(S, layout, file, not is_closed(S, header))
  pcall(vim.api.nvim_win_set_cursor, S.main_win, { header, 0 })
end

-- Marks or unmarks a file viewed. Marking collapses its section and moves to the next file, as a review flows.
function M.toggle_viewed(S, file)
  local path = S.pr.files[file].path
  local now = not S.viewed[path]
  S.viewed[path] = now or nil
  local ok, err = viewed.save(S.pr, S.viewed)
  if not ok then
    vim.notify("PR review: could not save viewed marks: " .. tostring(err), vim.log.levels.ERROR)
  end
  draw_viewed(S)
  draw_panel(S)
  M.set_collapsed(S, file, now)
  if now and S.page == "files" and vim.api.nvim_get_current_win() == S.main_win then
    local nexts = S.layout.sections[file + 1]
    pcall(
      vim.api.nvim_win_set_cursor,
      S.main_win,
      { nexts and nexts.header or S.layout.sections[file].header, 0 }
    )
  end
  M.follow(S)
end

-- Flips relative line numbers in the panel and the diff together, and says which way they went.
function M.toggle_relative_numbers(S)
  local now = not S.relative
  S.relative = now
  for _, win in ipairs({ S.main_win, S.panel_win }) do
    if valid_win(win) then
      vim.api.nvim_set_option_value("relativenumber", now, { win = win, scope = "local" })
    end
  end
  vim.notify("PR review: relative line numbers " .. (now and "on" or "off"))
end

-- The file index under the cursor in either window.
function M.file_under_cursor(S)
  local win = vim.api.nvim_get_current_win()
  local row = vim.api.nvim_win_get_cursor(win)[1]
  if win == S.panel_win then
    local item = S.panel_built and S.panel_built.items[row]
    return item and item.kind == "file" and item.file or nil
  end
  return S.page == "files" and section_of(S, row) or nil
end

-- The GitHub "Files changed" URL for a file, anchored on it.
function M.file_url(S, file)
  return ("%s/files#diff-%s"):format(S.pr.url, vim.fn.sha256(S.pr.files[file].path))
end

return M
