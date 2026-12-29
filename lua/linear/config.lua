-- The plugin's options, as given to `require("linear").setup(opts)`.
--   status_order: the order of the status headings. "active" (the default) is the order of Linear's lists: closest to
--   done first, then the backlog, then what is over. "workflow" is the order of its boards: Backlog, Todo, In Progress,
--   In Review, Done.
local M = {}

M.defaults = { status_order = "active" }

M.options = vim.deepcopy(M.defaults)

-- Replaces the options with the defaults plus `opts`.
function M.set(opts)
  M.options = vim.tbl_extend("force", M.defaults, opts or {})
  return M.options
end

return M
