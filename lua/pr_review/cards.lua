-- The cards of the Conversation view, drawn as text so the borders are part of the buffer:
--
--    ╭──────────────────────────────╮
--    │ ● alice commented 2 days ago │   the header: who, what and when
--    ├──────────────────────────────┤
--    │ Looks good to me.            │   the body, when there is one
--    ╰──────────────────────────────╯
--
-- Every card is as wide as the window allows, up to the `card_width` option, and its text is wrapped inside it. The
-- window's own soft wrap would break the right border, so a card is laid out again when the window changes width
-- (pr_review.pages). Pure apart from the display width lookups.
local config = require("pr_review.config")
local segments = require("pr_review.segments")

local M = {}

local MARGIN = " "
local SIDE = "│"
local LEAD = MARGIN .. SIDE .. " "
local FRAME = 5 -- columns around the text: the margin, and a border and a space on each side
local NUMBERS = 5 -- columns kept for the line numbers, enough for 9,999 lines
local MIN_TEXT = 10
local TAB = 4

local QUOTE_BAR = "▎ "
local QUOTE_GROUP = "PRReviewMdQuote"
local BULLETS = { "• ", "◦ ", "▪ ", "☐ ", "☑ ", "⤷ " }

-- The columns of text inside a card in a window `width` columns wide.
function M.text_width(width)
  local card = math.min((width or 80) - NUMBERS, config.options.card_width)
  return math.max(card - FRAME, MIN_TEXT)
end

-- The columns `text` takes, whatever window has focus: strdisplaywidth() would add that window's `linebreak` filler.
-- A control character is drawn as two (`^[`), which nvim_strwidth() counts as one.
local function columns(text)
  local _, controls = text:gsub("[%z\1-\8\10-\31\127]", "")
  return vim.api.nvim_strwidth(text) + controls
end

-- The characters of `text` as { byte offset, columns, character }.
local function cells_of(text)
  local out = {}
  if not text:find("[%c\128-\255]") then
    for i = 1, #text do
      out[i] = { i - 1, 1, text:sub(i, i) }
    end
    return out
  end
  local from = 0
  for i, char in ipairs(vim.fn.split(text, "\\zs")) do
    out[i] = { from, columns(char), char }
    from = from + #char
  end
  return out
end

-- `text` with its tabs as spaces, since a tab's width depends on the column the card puts it at, and `marks` moved along.
local function expand_tabs(text, marks)
  if not text:find("\t", 1, true) then
    return text, marks
  end
  local out, offset, at, len = {}, {}, 0, 0
  for _, cell in ipairs(cells_of(text)) do
    offset[cell[1]] = len
    local char, width = cell[3], cell[2]
    if char == "\t" then
      width = TAB - at % TAB
      char = (" "):rep(width)
    end
    out[#out + 1] = char
    at, len = at + width, len + #char
  end
  offset[#text] = len
  local moved = {}
  for _, mark in ipairs(marks) do
    moved[#moved + 1] =
      { offset[mark[1]] or mark[1], offset[mark[2]] or len, mark[3], mark[4], mark[5] }
  end
  return table.concat(out), moved
end

-- What the rows after the first start with, so wrapped text lines up under its own text: the bars of a quote, or
-- spaces for the indent and the bullet. Returns it and the bytes of `text` it stands for.
local function hang_of(text)
  local at = 1
  while text:sub(at, at + #QUOTE_BAR - 1) == QUOTE_BAR do
    at = at + #QUOTE_BAR
  end
  if at > 1 then
    return text:sub(1, at - 1), at - 1
  end
  local bytes = #text:match("^ *")
  local label = text:match("^%d+%. ", bytes + 1) or text:match("^%x%x%x%x%x%x%x+  ", bytes + 1)
  if label then -- the number of a list item, or the sha of a commit
    bytes = bytes + #label
  end
  for _, bullet in ipairs(BULLETS) do
    if text:sub(bytes + 1, bytes + #bullet) == bullet then
      bytes = bytes + #bullet
      break
    end
  end
  return (" "):rep(columns(text:sub(1, bytes))), bytes
end

-- Wraps one line at `width` columns, at a space where there is one, else in the middle of the word. `marks` are
-- { from, to, group, priority, line_hl } in bytes. `hang` is how many bytes of the line the rows after the first are
-- indented by; without it the line's own indent, bullet or quote bars say. Returns the rows as { text, marks, from,
-- lead } (`from`: the byte of the line the row starts at, `lead`: the bytes added before it) and the line they are
-- cut from.
function M.wrap(text, marks, width, hang)
  text, marks = expand_tabs(text, marks)
  if columns(text) <= width then
    return { { text = text, marks = marks, from = 0, lead = 0 } }, text
  end
  local prefix, skip
  if hang then
    prefix, skip = (" "):rep(columns(text:sub(1, hang))), hang
  else
    prefix, skip = hang_of(text)
  end
  if columns(prefix) > width / 2 then
    prefix, skip = "", 0
  end
  local cells, rows, i = cells_of(text), {}, 1
  while i <= #cells do
    local lead = #rows > 0 and prefix or ""
    local room = width - columns(lead)
    local used, j, cut, word = 0, i, nil, false
    while j <= #cells and used + cells[j][2] <= room do
      if cells[j][3] ~= " " then
        word = word or cells[j][1] >= skip
      elseif word then
        cut = j
      end
      used = used + cells[j][2]
      j = j + 1
    end
    local stop = math.max(j, i + 1) -- the first cell that is not on this row
    if stop <= #cells and cells[stop][3] ~= " " and cut then
      stop = cut
    end
    local from = cells[i][1]
    local to = cells[stop] and cells[stop][1] or #text
    local row = { text = lead .. text:sub(from + 1, to), marks = {}, from = from, lead = #lead }
    if vim.startswith(lead, QUOTE_BAR) then
      row.marks[1] = { 0, #lead, QUOTE_GROUP }
    end
    for _, mark in ipairs(marks) do
      local s, e = math.max(mark[1], from), math.min(mark[2], to)
      if e > s then
        row.marks[#row.marks + 1] =
          { s - from + #lead, e - from + #lead, mark[3], mark[4], mark[5] }
      end
    end
    rows[#rows + 1] = row
    i = stop
    while cells[i] and cells[i][3] == " " do
      i = i + 1
    end
  end
  return rows, text
end

-- Draws a card at the end of the page `w` (a conversation writer with a `sources` table), which was made for a window
-- `w.width` columns wide. `card` is
--   head: the header's colored pieces { text, group }; head_hang: how many bytes of it a wrapped header is indented by
--   body: a writer of M.text_width(w.width) columns with the body, or nil; no rows means no body
--   item: the item of the card's rows, and of the body's rows that have none of their own
--   group: the color of the border
-- The top border belongs to no item, so the first row of an item is its header; the bottom border belongs to the item
-- above it, so whatever opens under the item opens under the card. A wrapped row is noted in `w.sources`.
function M.add(w, card)
  local width = M.text_width(w.width)
  local function rule(left, right, item)
    w.add(MARGIN .. left .. ("─"):rep(width + 2) .. right, card.group, item)
  end
  local function line(text, marks, item, hang)
    local rows, source = M.wrap(text, marks, width, hang)
    for _, row in ipairs(rows) do
      local inside = row.text .. (" "):rep(width - columns(row.text))
      local n = w.add(LEAD .. inside .. " " .. SIDE, nil, item)
      local function mark(from, to, group, priority)
        w.marks[#w.marks + 1] = { n, from, to, group, priority }
      end
      for _, m in ipairs(row.marks) do
        if m[5] then -- a code block paints its row: here the row ends at the border
          mark(#LEAD, #LEAD + #inside, m[3], m[4])
        else
          mark(#LEAD + m[1], #LEAD + m[2], m[3], m[4])
        end
      end
      mark(0, #LEAD, card.group)
      mark(#LEAD + #inside + 1, #LEAD + #inside + 1 + #SIDE, card.group)
      if #rows > 1 then
        local lead = #LEAD + row.lead
        w.sources[n] = { text = source, from = row.from, lead = lead, stop = #LEAD + #row.text }
      end
    end
  end
  rule("╭", "╮")
  local head, head_marks = segments.join(card.head)
  line(head, head_marks, card.item, card.head_hang)
  local body, last = card.body, card.item
  if body and #body.lines > 0 then
    rule("├", "┤", card.item)
    local by_row = {}
    for _, m in ipairs(body.marks) do
      by_row[m[1]] = by_row[m[1]] or {}
      table.insert(by_row[m[1]], { m[2], m[3], m[4], m[5], m[6] })
    end
    for r, text in ipairs(body.lines) do
      last = body.items[r] or card.item
      line(text, by_row[r] or {}, last)
    end
  end
  rule("╰", "╯", last)
end

-- The unwrapped line behind a buffer row and the byte column in it, for something that spans the wrap (a long link).
-- `source` is the row's entry in `sources`, or nil for a row that is not wrapped; `col` may be nil.
function M.unwrap(source, line, col)
  if not source then
    return line, col
  end
  if col and col >= source.lead and col < source.stop then
    return source.text, col - source.lead + source.from
  end
  return source.text, nil
end

return M
