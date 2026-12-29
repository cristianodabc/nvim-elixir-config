-- The one function that talks to Linear: `post` sends a GraphQL body with curl, asynchronously. The key and the body go
-- to curl on stdin as a config file, so neither shows in the process list, and nothing here writes them anywhere.
-- Checks replace `M.post` with a fake, so nothing in a check reaches Linear.
local M = {}

M.ENDPOINT = "https://api.linear.app/graphql"

-- A value for a double-quoted parameter of a curl config file.
local function quoted(value)
  local escaped = value:gsub('[\\"\n\r\t]', {
    ["\\"] = "\\\\",
    ['"'] = '\\"',
    ["\n"] = "\\n",
    ["\r"] = "\\r",
    ["\t"] = "\\t",
  })
  return '"' .. escaped .. '"'
end

-- The curl command and what it reads on stdin. `-q` leaves the user's curlrc out; redirects are not followed, so the
-- key never goes to another host.
function M.command(key, body)
  local cmd = {
    "curl",
    "-q",
    "--silent",
    "--show-error",
    "--connect-timeout",
    "10",
    "--max-time",
    "30",
    "--write-out",
    "\n%{http_code} %header{retry-after}",
    "--config",
    "-",
    M.ENDPOINT,
  }
  local stdin = table.concat({
    'header = "Content-Type: application/json"',
    "header = " .. quoted("Authorization: " .. key),
    "data-raw = " .. quoted(body),
    "",
  }, "\n")
  return cmd, stdin
end

-- Sends `body` (JSON text) and calls `cb(err, { status, body, retry_after })` on the main loop. `err` is set only when
-- no answer came back; an HTTP error is an answer.
function M.post(key, body, cb)
  local cmd, stdin = M.command(key, body)
  local ok = pcall(vim.system, cmd, { text = true, stdin = stdin }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        local reason = vim.trim(res.stderr or ""):gsub("^curl: %(%d+%)%s*", "")
        return cb(
          "could not reach Linear: "
            .. (reason ~= "" and reason or "curl exited with code " .. res.code)
        )
      end
      local text, status, retry = (res.stdout or ""):match("^(.*)\n(%d+) (%d*)[^\n]*$")
      if not status then
        return cb("could not read Linear's answer")
      end
      cb(nil, { status = tonumber(status), body = text, retry_after = tonumber(retry) })
    end)
  end)
  if not ok then
    vim.schedule(function()
      cb("could not run curl; is it installed?")
    end)
  end
end

return M
