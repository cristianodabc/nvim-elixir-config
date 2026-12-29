-- The hint line: each review window's winbar names the keys that apply at its cursor, from the key table. It changes
-- as the cursor moves. lualine leaves these windows' winbar alone (plugins/ui.lua lists their filetypes).
local context = require("pr_review.context")
local keymap = require("pr_review.keymap")

local M = {}

local function escape(text)
  return (text:gsub("%%", "%%%%"))
end

-- The items that fit in `width` columns: all of them with wide gaps when they fit; otherwise narrow gaps, dropping
-- items from the end but keeping help last, so a narrow window such as the panel never cuts a hint in half.
function M.fit(items, width)
  local function size(list, gap)
    local n = 1
    for i, item in ipairs(list) do
      n = n + vim.fn.strdisplaywidth(item[1] .. " " .. item[2]) + (i > 1 and gap or 0)
    end
    return n
  end
  if not width or size(items, 3) <= width then
    return items, "   "
  end
  local list = vim.list_slice(items)
  while #list > 2 and size(list, 2) > width do
    table.remove(list, #list - 1)
  end
  return list, "  "
end

-- The winbar string for a context: keys highlighted, labels dimmed, fitted to `width` columns.
function M.winbar(ctx, width)
  return M.bar(keymap.hint_items(ctx), width)
end

-- The winbar string for hint items ({ key, label }), fitted to `width` columns; the issue screen draws its own with it.
function M.bar(all, width)
  local items, gap = M.fit(all, width)
  local parts = {}
  for _, item in ipairs(items) do
    parts[#parts + 1] = ("%%#PRReviewHintKey#%s%%#PRReviewHint# %s"):format(
      escape(item[1]),
      escape(item[2])
    )
  end
  return " " .. table.concat(parts, gap) .. "%*%<"
end

local function set(win, text)
  if win and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_set_option_value("winbar", text, { win = win, scope = "local" })
  end
end

-- Updates one window's hint line from its cursor.
function M.update_win(S, win)
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  local ctx = context.at(S, win, vim.api.nvim_win_get_cursor(win)[1])
  S.hint = S.hint or {}
  S.hint[win == S.panel_win and "panel" or "main"] = keymap.hint_text(ctx)
  set(win, M.winbar(ctx, vim.api.nvim_win_get_width(win)))
end

function M.update(S)
  M.update_win(S, S.main_win)
  M.update_win(S, S.panel_win)
end

return M
