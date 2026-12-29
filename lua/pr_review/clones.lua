-- Finds a local clone of a pull request's repository, so `o` can open the real file in it (a real path and a project
-- root are what a language server needs) instead of a read-only copy. Every git call goes through `M.git`, so a check
-- can replace it; nothing here changes a repository.
--
-- The search: the current directory's repository first, then each folder of `clone_dirs` (setup option, `~/Projects` by
-- default): the folder named like the repository, then every other repository directly inside the folder. A candidate
-- counts as a clone only when one of its remotes is the pull request's repository, whatever the protocol: ssh, https
-- and git URLs all normalize to owner/name.
local config = require("pr_review.config")

local M = {}

-- Runs `git <args>` in `cwd` and returns the trimmed output, or nil when git fails or is missing.
function M.git(args, cwd)
  local cmd = { "git" }
  vim.list_extend(cmd, args)
  local ok, res = pcall(function()
    return vim.system(cmd, { text = true, cwd = cwd }):wait()
  end)
  if not ok or res.code ~= 0 then
    return nil
  end
  return vim.trim(res.stdout or "")
end

-- "owner/name", lower case, of a remote URL, or nil when it names no repository. Handles
-- git@github.com:owner/name.git, ssh://git@github.com[:22]/owner/name, https://[user[:token]@]github.com/owner/name[.git][/]
-- and git://github.com/owner/name.git. The host is ignored, so an ssh alias from ~/.ssh/config still matches.
function M.normalize(url)
  if type(url) ~= "string" then
    return nil
  end
  local path = vim.trim(url)
  path = path:gsub("^%a[%w+.-]*://", "") -- the scheme
  path = path:gsub("^[^/@]*@", "") -- user (and token): everything up to the host
  path = path:gsub("^[^/:]*", "", 1) -- the host
  path = path:gsub("^:%d+/", "/") -- a port
  path = path:gsub("^[:/]+", "")
  path = path:gsub("/+$", ""):gsub("%.git$", "")
  local owner, name = path:match("^([^/]+)/([^/]+)$")
  if not owner then
    return nil
  end
  return (owner .. "/" .. name):lower()
end

-- Whether a repository directory has a remote that is `owner/name`.
function M.has_remote(root, owner, name)
  local want = (owner .. "/" .. name):lower()
  local out = M.git({ "config", "--get-regexp", "^remote\\..*\\.url$" }, root)
  for line in (out or ""):gmatch("[^\n]+") do
    if M.normalize(line:match("^%S+%s+(.+)$")) == want then
      return true
    end
  end
  return false
end

local function is_dir(path)
  local stat = vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == "directory"
end

-- What `o` needs to know about a clone: its root, HEAD commit, the branch it is on and whether tracked files have
-- uncommitted changes. Untracked files do not count: git itself refuses a checkout that would overwrite them.
function M.describe(root)
  local head = M.git({ "rev-parse", "HEAD" }, root)
  if not head or head == "" then
    return nil
  end
  local branch = M.git({ "rev-parse", "--abbrev-ref", "HEAD" }, root)
  local status = M.git({ "status", "--porcelain", "--untracked-files=no" }, root)
  return {
    root = root,
    head = head,
    branch = (branch and branch ~= "HEAD") and branch or nil,
    dirty = status == nil or status ~= "",
  }
end

-- The root of the working tree that contains `dir`, or nil.
local function toplevel(dir)
  local root = M.git({ "rev-parse", "--show-toplevel" }, dir)
  return root ~= "" and root or nil
end

-- The folders searched for clones, with `~` expanded.
function M.folders()
  local out = {}
  for _, dir in ipairs(config.options.clone_dirs or {}) do
    out[#out + 1] = vim.fn.expand(dir)
  end
  return out
end

-- The clone of `pr` ({ owner, name }) to open files in, described as M.describe does, plus `where` ("cwd" or "folder"),
-- or nil when there is none.
function M.find(pr)
  local seen = {}
  local function try(root, where)
    if not root or seen[root] then
      return nil
    end
    seen[root] = true
    if M.has_remote(root, pr.owner, pr.name) then
      local clone = M.describe(root)
      if clone then
        clone.where = where
        return clone
      end
    end
  end
  local cwd = vim.fn.getcwd()
  local found = try(toplevel(cwd), "cwd")
  if found then
    return found
  end
  for _, dir in ipairs(M.folders()) do
    found = try(is_dir(dir .. "/" .. pr.name) and dir .. "/" .. pr.name or nil, "folder")
    if found then
      return found
    end
    if is_dir(dir) then
      for entry, kind in vim.fs.dir(dir) do
        if kind == "directory" and vim.uv.fs_stat(dir .. "/" .. entry .. "/.git") then
          found = try(dir .. "/" .. entry, "folder")
          if found then
            return found
          end
        end
      end
    end
  end
  return nil
end

-- Whether `path` is `root` or inside it.
function M.inside(path, root)
  local function real(p)
    return vim.uv.fs_realpath(p) or p
  end
  path, root = real(path), real(root)
  return path == root or path:sub(1, #root + 1) == root .. "/"
end

return M
