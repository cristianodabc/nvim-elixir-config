-- Syntax highlighting inside the unified diff. Each hunk is split into its new side (context and added lines) and its
-- old side (context and removed lines); each side is parsed with Neovim's tree-sitter string parser for the file's
-- language, and the captures become extmarks on the rows they came from. A file with no parser keeps the plain diff
-- colors.
local M = {}

local cache = {}

-- The tree-sitter language for a path, or nil when there is no parser for it.
function M.lang_for(path)
  return M.lang(vim.filetype.match({ filename = path }))
end

-- The tree-sitter language for a filetype or language name (a code fence's info string), or nil without a parser.
function M.lang(ft)
  if not ft or ft == "" then
    return nil
  end
  local lang = vim.treesitter.language.get_lang(ft) or ft
  if cache[lang] == nil then
    local ok, added = pcall(vim.treesitter.language.add, lang)
    cache[lang] = (ok and added and vim.treesitter.query.get(lang, "highlights") ~= nil) or false
  end
  return cache[lang] and lang or nil
end

local function priority(metadata, id)
  local value = metadata and (metadata.priority or (metadata[id] and metadata[id].priority))
  return (tonumber(value) or 100)
end

-- Captures for `lines` parsed as `lang`: a list of { start_row, start_col, end_row, end_col, group, priority }, rows
-- 0-based into `lines`. Injected languages (for example SQL in a string) are included when their parser exists.
function M.captures(lang, lines)
  local text = table.concat(lines, "\n")
  local ok, parser = pcall(vim.treesitter.get_string_parser, text, lang)
  if not ok or not parser then
    return {}
  end
  if not pcall(parser.parse, parser, true) then
    return {}
  end
  local out = {}
  parser:for_each_tree(function(tree, ltree)
    local tlang = ltree:lang()
    local query = vim.treesitter.query.get(tlang, "highlights")
    if not query then
      return
    end
    for id, node, metadata in query:iter_captures(tree:root(), text) do
      local name = query.captures[id]
      if name ~= "spell" and name ~= "nospell" and name:sub(1, 1) ~= "_" then
        local sr, sc, er, ec = node:range()
        out[#out + 1] = { sr, sc, er, ec, "@" .. name .. "." .. tlang, priority(metadata, id) }
      end
    end
  end)
  return out
end

-- Splits a hunk into its two sides: each a list of texts and, per text, the buffer row (0-based) it is drawn on.
-- Context lines are parsed on both sides so each side reads as code, but only drawn from the new side.
local function sides(hunk, first_row)
  local new, old = { texts = {}, rows = {} }, { texts = {}, rows = {} }
  for i, line in ipairs(hunk.lines) do
    local row = first_row + i - 1
    if line.kind ~= "del" then
      new.texts[#new.texts + 1] = line.text
      new.rows[#new.texts] = row
    end
    if line.kind ~= "add" then
      old.texts[#old.texts + 1] = line.text
      old.rows[#old.texts] = line.kind == "del" and row or false
    end
  end
  return new, old
end

-- Highlight marks for one hunk drawn from `first_row` (0-based): a list of { row, start_col, end_col, group,
-- priority }, already split per buffer row.
function M.hunk_marks(lang, hunk, first_row)
  local marks = {}
  for _, side in ipairs({ sides(hunk, first_row) }) do
    if #side.texts > 0 then
      for _, cap in ipairs(M.captures(lang, side.texts)) do
        local sr, sc, er, ec, group, prio = cap[1], cap[2], cap[3], cap[4], cap[5], cap[6]
        for r = sr, er do
          local row = side.rows[r + 1]
          local text = side.texts[r + 1]
          if row and text then
            local s = r == sr and sc or 0
            local e = r == er and ec or #text
            e = math.min(e, #text)
            if e > s then
              marks[#marks + 1] = { row, s, e, group, prio }
            end
          end
        end
      end
    end
  end
  return marks
end

-- Highlights one file's hunks in `buf`. `hunk_rows` maps each hunk index to the 0-based row of its first line.
function M.apply_file(buf, ns, file, hunk_rows)
  local lang = M.lang_for(file.path)
  if not lang then
    return false
  end
  for h, hunk in ipairs(file.hunks) do
    for _, mark in ipairs(M.hunk_marks(lang, hunk, hunk_rows[h])) do
      pcall(vim.api.nvim_buf_set_extmark, buf, ns, mark[1], mark[2], {
        end_row = mark[1],
        end_col = mark[3],
        hl_group = mark[4],
        priority = mark[5],
      })
    end
  end
  return true
end

return M
