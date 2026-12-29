-- PR review: a GitHub pull request in its own tab page, laid out like the pull request page: Conversation, Commits,
-- Checks and Files changed, with a tab strip that names the view and its count. A review starts on Conversation, the
-- description first, and `g4` goes to Files changed, a unified diff of every changed file with a file tree, viewed marks
-- and the review threads inline. `start_page = "files"` in setup starts on the diff instead. Reads and writes GitHub
-- through `gh`.
--
-- Opening a review
--   `<leader>gvv`  pick from a list: waiting for your review, then yours, from every organization and personal
--                  repository whatever the current folder, then the other open ones in this repository when the folder
--                  is a GitHub repository. Each group has a heading per repository (newest first) with its count, up
--                  to 100 pull requests a group, with a notice when GitHub has more. In the picker `<c-o>` (or the
--                  "Narrow to one owner" row) narrows the list to one owner or back to all, and `<c-l>` or `<cr>` on a
--                  repository heading lists that repository's open pull requests; the last row takes a number or URL.
--                  A pick from inside a review replaces it, so closing never goes back to the one before; a comment box
--                  with typed text is kept and nothing is opened until it is saved or canceled
--   `<leader>gvw`  the same list with only the pull requests waiting for your review
--   `<leader>gvb`  this branch's pull request
--   `<leader>gvn`  a pull request by number or URL
--   `:PRReview [number, owner/name#N or URL]`, with no argument this branch's pull request
-- When gh is not logged in, the list asks whether to enter a URL or log in; the login runs in a terminal split and the
-- list continues after it.
--
-- Notifications (pr_review.notifications)
--   Polls your unread GitHub notifications every 60 seconds (the first poll a few seconds after startup), shows the
--   count as a badge in the statusline and one line per new item as a toast. `<leader>gn`, or a click on the badge, lists
--   them by repository: `<cr>` opens a pull request in this review view and anything else in the browser (it never marks
--   anything read), `m` marks the thread read, `r` refreshes.
--   A mention, a team mention or a comment (a reply) goes on to the comment itself once the pull request is open: a
--   comment on the pull request puts the cursor on its card in Conversation, an inline review comment goes to its thread
--   in the diff, the same place `<cr>` on a thread pointer goes. The comment is looked up in what the review read, so
--   it costs no request. When it cannot be found (deleted, beyond the first 100 comments, its file no longer in the
--   diff, the conversation did not load) a short warning says so and the pull request stays open as usual. A review
--   request, an assignment or a state change opens the pull request on its start page, as before.
--
-- The views
--   Conversation   the header (title, state, who wants to merge what, reviewers with their state, labels, milestone), the
--                  description as markdown (headings, lists, checkboxes, code, links), then in time order the comment
--                  cards (association badge, `edited`, reactions as words), the timeline events (labels, review requests,
--                  commits, force pushes, closed, merged ...) and the reviews with their state, each with a pointer to its
--                  review threads under it. `<cr>` on a pointer goes to the thread in the diff; reply, edit, delete and
--                  resolve work on it and on your own comments.
--                  The merge box ends it, like GitHub's: review state, checks, conflicts and out-of-date rows, then the
--                  actions that apply (merge, update branch, ready for review, reopen) with their keys; `<cr>` on one runs it
--                  through the same confirmed flow as `M`, `gu` and `gd`.
--   Commits        the commits grouped by day, each with the check mark of its status (read beside the list; the list
--                  shows without it when that read fails), short sha, first message line, author and time. `K` shows the full message,
--                  `<cr>` opens the commit's diff in the diff window (read-only), `<bs>` returns to the whole pull request.
--   Checks         the checks grouped by workflow (a check with no workflow goes under its app, a commit status under
--                  Statuses), worst group first, each with its state as an icon and color and how long it ran. `<cr>` opens
--                  the check's details page in the browser.
--   Files changed  the diff of every file; `g4` from any view, and its key in the Conversation hint line.
-- A new review tab opens on Conversation (`start_page`, see setup); opening a pull request whose tab is open switches to
-- it as it was, and `:PRReviewBack` returns to the view and file it was left on. Switch with `g1` `g2` `g3` `g4` (Conversation, Commits, Checks, Files changed), `]v` `[v` for the next and previous
-- view, or a click on the strip. Conversation, Commits and Checks load when first opened.
--
-- In the review tab
-- Each window's winbar names the keys that apply at the cursor, `?` shows every key, and `<cr>` (`a` in the panel)
-- opens a menu of what applies at the cursor. The panel's top line shows your pending review and submits it on `S` or
-- a click. Every action also has a `<leader>gv` alias, so which-key lists them under the PR review group. The key table
-- in keymap.lua generates the mappings, the which-key entries, the hint line, the menu and the help window; this list
-- mirrors it.
--   `]f` `[f`      `<leader>gvf` `<leader>gvF`   next / previous file
--   `]c` `[c`      `<leader>gvh` `<leader>gvH`   next / previous hunk
--   `<cr>` panel   `<leader>gvj`   open the file or thread under the cursor; on the Review line, submit
--   `<cr>` views   `<leader>gvi`   open the item under the cursor in Conversation, Commits or Checks
--   `g1` `g2`      `<leader>gv1`   show Conversation `<leader>gv2` Commits
--   `g3` `g4`      `<leader>gv3`   show Checks `<leader>gv4` Files changed
--   `]v` `[v`      `<leader>gv]`   next view; `<leader>gv[` previous view
--   `K`            `<leader>gvm`   the full message of the commit under the cursor (Commits)
--   `<bs>`         `<leader>gvP`   from a commit's diff, back to the whole pull request
--   `gb`           `<leader>gvs`   hide or show the file panel; the diff or view takes the full width while it is hidden
--   `c`            `<leader>gvc`   comment on this line in your pending review (not posted yet: nobody sees it until you submit)
--   `V` then `c`   `<leader>gvl`   comment on a range of lines in your pending review (the same)
--   `gc`           `<leader>gvG`   comment now: posts one inline comment at once, visible to everyone (asks first)
--   `V` then `gc`  `<leader>gvG`   comment now on a range of lines (asks first)
--   `r`            `<leader>gvr`   reply to the thread in your pending review (nobody sees it until you submit)
--   `gr`           `<leader>gvg`   reply now: posts a normal reply at once, visible to everyone (asks first)
--   `gq`           `<leader>gvQ`   Conversation: reply to a comment or review with a quote and an @mention (asks first)
--   `gn`           `<leader>gvN`   Conversation: write a new comment on the pull request (asks first)
--   `e` `E`        `<leader>gve`   edit your comment: pending, submitted, or one on the pull request
--   `D`            `<leader>gvD`   delete your comment (asks first); someone else's comment is refused
--   `X`            `<leader>gvX`   resolve or unresolve the thread
--   click          `<leader>gvt`   fold or unfold the threads on the line (click a thread's first line)
--   `S`            `<leader>gvS`   submit: pick Approve, Comment or Request changes (no default), a summary, then confirm
--   `A`            `<leader>gvA`   pull request actions (menu of what applies now, see below)
--   `M`            `<leader>gvM`   merge the pull request
--   `gd`           `<leader>gvd`   mark ready for review and request reviewers, or convert to draft
--   `gu`           `<leader>gvu`   update the branch from the base branch
--   `x`            `<leader>gvx`   mark the file viewed, or not viewed
--   `C`            `<leader>gvC`   check out the pull request locally (asks first)
--   `R`            `<leader>gvR`   refresh from GitHub
--   `za`           `<leader>gvz`   collapse or expand the file
--   `o`            `<leader>gvo`   open the file at this line: the real file in a local clone of the repository (see below)
--   `gR`           `<leader>gvB`   in a file `o` opened: back to the review; `:PRReviewBack` does the same anywhere
--   menu only      `<leader>gvy`   copy the permalink of this line
--   `gx`           `<leader>gvO`   open the file's diff, or the pull request, in the browser; `<leader>gx` does the same
--   `gX`           `<leader>gvp`   open the pull request's own page, with its description, never a line, file or comment;
--                                  `<leader>gX` does the same, and `:PRReviewOpen` from any buffer of the review's tab
--   `gY`           `<leader>gvY`   copy the pull request's own link to the clipboard, to share it;
--                                  `<leader>gY` does the same, and `:PRReviewCopyLink` from any buffer of the review's tab
--   `<cr>` `a`     `<leader>gva`   actions for the cursor (menu)
--   `gL`           `<leader>gvL`   toggle relative line numbers in both windows (`relative_numbers` in setup)
--   `?` `g?`       `<leader>gv?`   show every key
--   `q`            `<leader>gvq`   close the review tab
--
-- Issues (pr_review.issue_screen)
--   `<leader>gvI` or `:Issues` lists the current repository's issues in their own tab, laid out like the Issues tab:
--   open by default; `s` shows open, closed or all; `gl` `ga` `gw` `g/` filter by label, assignee, author and a search,
--   `F` picks a filter and `X` clears them. Each row shows the state, title, labels, number, age, author, assignees and
--   comment count. `<cr>` opens the issue like its GitHub page: title, state, author, assignees, labels, milestone, the
--   description, then the comments and events in time order with their reactions, and a box of actions at the end.
--   There `gn` comments, `x` closes (as completed or not planned) or reopens, `T` and `E` edit the title and the
--   description, `gl` `gL` add and remove labels, `ga` `gA` assign and unassign, `gm` sets the milestone and `A` lists
--   all of them; each reads the issue's live state and asks first (No is the default). `gY` copies the issue link, `gx`
--   opens it in the browser, `<bs>` goes back to the list, `?` shows every key. `:Issues 12`, `:Issues owner/name#12` or
--   an issue URL opens one issue; a number that is a pull request opens here in the review tab. In a pull request's
--   Conversation, `<cr>` on a Linked issue, a `#12`, `owner/name#12` or an issue link opens it in the issue screen.
--
-- Opening a file (`o`, pr_review.open) and going back (pr_review.back)
-- `o` opens the real file, because a language server such as Dexter attaches only to a buffer with a real path and a
-- project root. It looks for a local clone of the pull request's repository: the current directory's repository, then
-- each folder of the `clone_dirs` option (`~/Projects` by default; the clone is the folder named like the repository, or
-- any repository in the folder whose remote is owner/name, ssh or https). When the clone's HEAD is the pull request's
-- head, the file opens there in a tab whose directory (`:tcd`) is the clone's root. Otherwise it asks "Check out #N in
-- <clone>?" naming the branch it is on (default No); on yes it runs `gh pr checkout` there and opens the file. A clone
-- with uncommitted changes to tracked files is refused and left alone: nothing is stashed, reset or discarded. With no
-- clone, a No, or a refusal, the file opens as a read-only copy from GitHub and a notification says why language servers
-- do not attach there and where a clone is expected (`~/Projects/<repository>`).
-- Every buffer `o` opens has `gR` and `<leader>gvB`. They switch to the review tab, and when that tab was closed they
-- open the same pull request again in the same view on the same file (read again from GitHub). The last review is
-- remembered outside its tab, so `:PRReviewBack` works the same from any window; `<leader>gvB` is global as well.
--
-- Acting on the pull request itself (pr_review.pr_actions)
-- `A` reads the live state from GitHub and lists only what applies to it: Merge (a merge commit, squash or rebase,
-- limited to what the repository allows, or auto-merge when the checks are not done), Update branch, Mark ready for
-- review, Convert to draft, Request reviewers (collaborators and organization teams), Remove a requested reviewer,
-- Close, Reopen, Disable auto-merge, add or remove labels and assignees, and edit the title or the description. `M`,
-- `gd` and `gu` go straight to merge, ready or draft, and update branch. Each asks a plain question that names the pull
-- request and the effect, for example "Merge #123 into main with squash?", and the answer defaults to No. Merge first
-- shows approvals, requested changes, checks, mergeable state and conflicts, and asks a second time when checks fail
-- or are not done, changes are requested, nobody approved, or it conflicts. When GitHub refuses, its own reason is
-- shown. After any action the pull request is read again and the panel, the tab strip and the view are drawn anew.
--
-- Two ways to comment on a line. `c` (and `V` then `c`) adds the comment to your pending review: the comment box says
-- it is pending, and after saving the notification says it is not posted yet and that `S` submits the review. `gc` (and
-- `V` then `gc`) posts a single inline comment at once through the REST create review comment call, after a plain
-- confirmation that defaults to No; the pull request is then read again so the thread shows in the diff, the Threads list
-- and the Conversation view. GitHub's refusal (a line outside the diff, a stale head, no permission) is explained.
--
-- The comment box (pr_review.inline_input) is inline, like GitHub's: it opens right under the line, range, thread or
-- comment it is about, the rows below move down instead of being covered, and nothing is dimmed. It has a title row, a
-- box that grows with the text up to 12 rows and then scrolls, and a footer with the keys. It covers a comment on a
-- line or a range, comment now, reply and reply now (under the thread), edit (under the comment, with its text filled
-- in), and in Conversation a new comment (at the end of the page), a quote reply and an edit (under their item). From
-- the file panel it opens under the thread in the diff. <C-s> or :w saves, <esc><esc> or q cancels, asking first when
-- there is typed text. The box follows its line when the window scrolls or resizes, and closes on save, cancel, another
-- view or a refresh (text typed in it is then kept in the unnamed register) and when the review tab closes. Only one box
-- is open at a time: starting another focuses the open one when it has text, and replaces it when it is untouched. The
-- submit step's summary, the title and the description have no line to sit under, and the window too small for a box has
-- none either, so those are a framed float in the middle of the screen with the same keys; in the submit step <Tab> or
-- <C-t> changes the outcome, shown in the title. Submit asks for the outcome first, with nothing chosen for you; a
-- Comment review needs a summary only when there is no pending comment. The mouse: click a file in the panel to open
-- it, the Review line to submit, and a thread's first line to fold or unfold it.
local M = {}

local configured = false

-- Opens a target: "" for the current branch's PR, a number, "owner/name#N" or a pull request URL. A new review tab
-- starts on the `start_page` view, or on `opts.page` when given; `opts.replace` is a session it takes the place of.
function M.open(arg, cb, opts)
  local api = require("pr_review.api")
  local target, err = api.parse_target(arg)
  if not target then
    vim.notify(err, vim.log.levels.ERROR)
    return cb and cb(err)
  end
  api.resolve(target, function(resolve_err, resolved)
    if resolve_err then
      vim.notify("PR review: " .. resolve_err, vim.log.levels.ERROR)
      return cb and cb(resolve_err)
    end
    require("pr_review.view").open(resolved, require("pr_review.keys").setup, cb, opts)
  end)
end

-- Asks for a number or URL, then opens it. `opts` as in `M.open`.
function M.prompt(opts)
  vim.ui.input({ prompt = "Pull request number or URL: " }, function(input)
    if input and vim.trim(input) ~= "" then
      M.open(input, nil, opts)
    end
  end)
end

-- Lists the pull requests to review (pr_review.list) once gh is installed and logged in, and opens the one picked.
-- `opts.only = "review"` lists only those waiting for the viewer's review.
function M.pick(opts)
  require("pr_review.auth").ensure(function()
    require("pr_review.list").pick(opts)
  end)
end

-- Goes back to the last review: its tab, or the same pull request opened again when the tab is gone.
function M.back()
  require("pr_review.back").go()
end

-- Opens the pull request page of the review in the current tab in the browser, from any buffer.
function M.open_page()
  require("pr_review.actions").open_pull_request(require("pr_review.view").current())
end

-- Copies the pull request link of the review in the current tab to the clipboard, from any buffer.
function M.copy_link()
  require("pr_review.actions").copy_pull_request_url(require("pr_review.view").current())
end

-- The issue screen: "" lists the current repository's issues; a number, `#12`, `owner/name#12` or an issue URL opens
-- one issue. `cb(err)` runs once an issue is drawn. A lost login is told and offered like everywhere (pr_review.gh).
function M.issues(arg, cb)
  require("pr_review.issue_screen").open(arg, cb)
end

-- `opts.start_page` (default "conversation"): the view a new review tab opens on; "files" opens on the diff.
-- `opts.relative_numbers` (default true): hybrid line numbers in the file panel and the diff.
-- `opts.clone_dirs` (default { "~/Projects" }): the folders searched for a local clone when `o` opens a file.
-- `opts.icons` (default "auto"): "nerd" for Nerd Font glyphs, "plain" for Unicode marks that need no special font; "auto"
-- takes Nerd Font glyphs when `vim.g.have_nerd_font` is set or nvim-web-devicons is loaded.
function M.setup(opts)
  require("pr_review.config").set(opts)
  if configured then
    return
  end
  configured = true
  local hl = require("pr_review.hl")
  hl.setup()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("PRReviewHighlights", { clear = true }),
    callback = hl.setup,
  })
  vim.api.nvim_create_user_command("PRReview", function(opts)
    M.open(opts.args)
  end, {
    nargs = "?",
    desc = "Review a pull request: a number, owner/name#N or a URL; none for the current branch",
  })
  vim.api.nvim_create_user_command("PRReviewBack", M.back, {
    desc = "Back to the last pull request review: its tab, or opened again when the tab is gone",
  })
  vim.api.nvim_create_user_command("PRReviewOpen", M.open_page, {
    desc = "Open this tab's pull request page, with its description, in the browser",
  })
  vim.api.nvim_create_user_command("PRReviewCopyLink", M.copy_link, {
    desc = "Copy this tab's pull request link to the clipboard",
  })
  vim.api.nvim_create_user_command("Issues", function(opts)
    M.issues(opts.args)
  end, {
    nargs = "?",
    desc = "The repository's issues; or one issue: a number, owner/name#N or an issue URL",
  })
end

return M
