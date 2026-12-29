-- Whether gh is installed and logged in, checked once per session (`gh auth status`, async) and checked again after a
-- call fails with a login error. When it is not logged in, the user picks between typing a pull request URL and logging
-- in; the login runs in a terminal split and, when it ends, the status is checked again and the flow continues.
local gh = require("pr_review.gh")

local M = {}

M.ENTER_URL = "Enter a pull request URL"
M.LOG_IN = "Log in to GitHub"
M.LOGIN_CMD = { "gh", "auth", "login" }

-- nil until checked, then "ok" or "logged_out". A failed call resets it.
M.state = nil
-- True after the user chose to type a URL: a later login failure is then reported plainly instead of asking again.
M.declined = false

local function notify(text, level)
  vim.notify("PR review: " .. text, level or vim.log.levels.INFO)
end

function M.installed()
  return vim.fn.executable("gh") == 1
end

-- Calls `cb(state)` with "ok", "logged_out" or "missing".
function M.check(cb)
  if not M.installed() then
    return vim.schedule(function()
      cb("missing")
    end)
  end
  if M.state == "ok" then
    return vim.schedule(function()
      cb("ok")
    end)
  end
  gh.run({ "auth", "status" }, nil, function(err)
    if err and gh.is_missing(err) then
      return cb("missing")
    end
    M.state = err and "logged_out" or "ok"
    cb(M.state)
  end)
end

local function prompt_url()
  require("pr_review").prompt()
end

-- Runs the login in a terminal split. When it ends, closes the split, checks again and calls `on_ok` when logged in.
function M.login(on_ok)
  vim.cmd("botright 14new")
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].bufhidden = "wipe"
  local ok, job = pcall(vim.fn.jobstart, M.LOGIN_CMD, {
    term = true,
    on_exit = function()
      vim.schedule(function()
        if vim.api.nvim_win_is_valid(win) then
          pcall(vim.api.nvim_win_close, win, true)
        end
        M.state = nil
        M.check(function(state)
          if state == "ok" then
            M.declined = false
            notify("logged in to GitHub")
            if on_ok then
              on_ok()
            end
          else
            notify("still not logged in to GitHub", vim.log.levels.WARN)
          end
        end)
      end)
    end,
  })
  if not ok or job <= 0 then
    pcall(vim.api.nvim_win_close, win, true)
    return notify("could not start the login: " .. tostring(job), vim.log.levels.ERROR)
  end
  vim.cmd("startinsert")
end

-- Asks what to do when gh is not logged in. `on_ok` continues the interrupted flow after a login.
function M.offer(on_ok)
  vim.ui.select({ M.ENTER_URL, M.LOG_IN }, {
    prompt = "You are not logged in to GitHub. What now?",
  }, function(choice)
    if choice == M.LOG_IN then
      M.login(on_ok)
    elseif choice == M.ENTER_URL then
      M.declined = true
      prompt_url()
    end
  end)
end

-- Runs `on_ok` when gh is installed and logged in; otherwise says what is wrong and offers what can still be done.
function M.ensure(on_ok)
  M.check(function(state)
    if state == "ok" then
      return on_ok()
    end
    if state == "missing" then
      notify(gh.MISSING .. ". You can still enter a pull request URL.", vim.log.levels.WARN)
      return prompt_url()
    end
    M.offer(on_ok)
  end)
end

-- A call failed with a login error in the middle of a session: forget the cached status and ask again, once.
function M.lost()
  M.state = "logged_out"
  if M.declined or M.offering then
    return
  end
  M.offering = true
  vim.schedule(function()
    M.offering = false
    M.offer(nil)
  end)
end

return M
