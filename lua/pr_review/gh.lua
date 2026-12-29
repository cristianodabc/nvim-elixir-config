-- Every GitHub call goes through `gh`, run asynchronously with vim.system. Callbacks run on the main loop as
-- `cb(err, result)`, where `err` is a plain message for the user. A missing gh or a lost login becomes a plain message
-- too, and a lost login offers the login choices (pr_review.auth). Checks replace `M.runner` with a fake, so nothing in
-- a check reaches GitHub.
local M = {}

local function message(res)
  local text = vim.trim(res.stderr or "")
  if text == "" then
    text = vim.trim(res.stdout or "")
  end
  if text == "" then
    text = "gh exited with code " .. tostring(res.code)
  end
  return text
end

-- Runs `gh <args>` with `stdin` (a string or nil) and calls `cb(err, stdout)` on the main loop. `opts.cwd` is the
-- directory to run in, for a repository other than the current one.
function M.runner(args, stdin, cb, opts)
  local cmd = { "gh" }
  vim.list_extend(cmd, args)
  local ok, err = pcall(
    vim.system,
    cmd,
    { text = true, stdin = stdin, cwd = opts and opts.cwd },
    function(res)
      vim.schedule(function()
        if res.code ~= 0 then
          cb(message(res))
        else
          cb(nil, res.stdout)
        end
      end)
    end
  )
  if not ok then
    vim.schedule(function()
      cb("could not run gh: " .. tostring(err))
    end)
  end
end

M.MISSING = "the GitHub CLI (gh) is not installed; install it with `brew install gh`"
M.LOGGED_OUT =
  "you are not logged in to GitHub; log in with `gh auth login` or pick Log in to GitHub"

-- gh's own wording when it has no token or GitHub refuses the token.
local AUTH_ERRORS = {
  "gh auth login",
  "not logged in",
  "bad credentials",
  "requires authentication",
  "http 401",
  "authentication required",
}

function M.is_auth_error(text)
  local lower = (text or ""):lower()
  for _, needle in ipairs(AUTH_ERRORS) do
    if lower:find(needle, 1, true) then
      return true
    end
  end
  return false
end

function M.is_missing(text)
  return (text or ""):find("could not run gh", 1, true) ~= nil
end

-- Runs gh, turning a missing gh or a lost login into a plain message. A lost login also offers the login choices.
function M.run(args, stdin, cb, opts)
  M.runner(args, stdin, function(err, out)
    if err and M.is_missing(err) then
      return cb(M.MISSING)
    end
    if err and args[1] ~= "auth" and M.is_auth_error(err) then
      require("pr_review.auth").lost()
      return cb(M.LOGGED_OUT)
    end
    cb(err, out)
  end, opts)
end

local function decode(text)
  return pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
end

-- Runs gh and decodes its JSON output.
function M.json(args, stdin, cb)
  M.run(args, stdin, function(err, out)
    if err then
      return cb(err)
    end
    local ok, data = decode(out)
    if not ok then
      return cb("could not read the gh output: " .. tostring(data))
    end
    cb(nil, data)
  end)
end

local function graphql_errors(data)
  local messages = {}
  for _, e in ipairs(data.errors or {}) do
    messages[#messages + 1] = e.message
  end
  return table.concat(messages, "; ")
end

-- Sends one GraphQL request as a JSON body on stdin, so variables keep their types, and calls `cb(err, data.data)`.
function M.graphql(query, variables, cb)
  local body = vim.json.encode({ query = query, variables = variables })
  M.run({ "api", "graphql", "--input", "-" }, body, function(err, out)
    -- On a GraphQL error gh exits non-zero but still prints the response, so prefer its messages.
    local ok, data = decode(out or "")
    if ok and type(data) == "table" and data.errors and #data.errors > 0 then
      return cb(graphql_errors(data))
    end
    if err then
      return cb(err)
    end
    if not ok or type(data) ~= "table" then
      return cb("could not read the GitHub response")
    end
    cb(nil, data.data)
  end)
end

-- Encodes each path segment for a REST URL, keeping the slashes.
function M.encode_path(path)
  return (path:gsub("[^%w%-%._~/]", function(c)
    return ("%%%02X"):format(c:byte())
  end))
end

return M
