-- Renders GitHub-flavored markdown as the plain lines and highlight marks of a buffer, the way the pull request page
-- shows it: headings, lists, task lists, quotes, rules, fenced code (highlighted by tree-sitter when the language has a
-- parser, through pr_review.syntax), bold, italics, strikethrough, inline code, links and autolinks. Images become a
-- placeholder, and HTML tags are dropped (the model has already removed comments and folded <details>). `build` is pure
-- apart from the parser lookup; the marks are drawn by pr_review.panel.apply.
--
-- Marks are { row, start_col, end_col, group, priority, line_hl } with 1-based rows and 0-based byte columns; with
-- `line_hl` the group paints the whole row.
local syntax = require("pr_review.syntax")

local M = {}

local BASE = 100

-- Index of the "]" that closes the "[" at `p`, or nil.
local function match_bracket(src, p)
  local depth, i = 0, p
  while i <= #src do
    local c = src:sub(i, i)
    if c == "\\" then
      i = i + 1
    elseif c == "[" then
      depth = depth + 1
    elseif c == "]" then
      depth = depth - 1
      if depth == 0 then
        return i
      end
    end
    i = i + 1
  end
end

-- Closes the emphasis opened at `p` with `marker`: the next marker not preceded by a space (and, for "_", not followed
-- by a letter), with some text between.
local function find_close(src, p, marker, underscore)
  local from = p + #marker
  while true do
    local s = src:find(marker, from, true)
    if not s then
      return nil
    end
    local before = src:sub(s - 1, s - 1)
    local after = src:sub(s + #marker, s + #marker)
    if s > p + #marker and not before:match("%s") and not (underscore and after:match("[%w]")) then
      return s
    end
    from = s + 1
  end
end

local inline

-- Text of one line without its markup, and the marks over it: { start, end, group } with 0-based columns.
function inline(src)
  local out, marks, len = {}, {}, 0
  local function emit(text)
    if text ~= "" then
      out[#out + 1] = text
      len = len + #text
    end
  end
  local function plain(text, group)
    local start = len
    emit(text)
    if len > start then
      marks[#marks + 1] = { start, len, group }
    end
  end
  -- Emits the rendering of `inner` and marks it with `groups`.
  local function nested(inner, groups)
    local text, inner_marks = inline(inner)
    local start = len
    emit(text)
    for _, mark in ipairs(inner_marks) do
      marks[#marks + 1] = { mark[1] + start, mark[2] + start, mark[3] }
    end
    for _, group in ipairs(groups) do
      if len > start then
        marks[#marks + 1] = { start, len, group }
      end
    end
  end
  local pos = 1
  while pos <= #src do
    local p = src:find("[\\`*_~!%[<h]", pos)
    if not p then
      emit(src:sub(pos))
      break
    end
    emit(src:sub(pos, p - 1))
    local c = src:sub(p, p)
    local after -- where to go on when the token was handled
    if c == "\\" then
      local nx = src:sub(p + 1, p + 1)
      if nx:match("%p") then
        emit(nx)
        after = p + 2
      end
    elseif c == "`" then
      local ticks = src:match("^`+", p)
      local close = src:find(ticks, p + #ticks, true)
      if close then
        plain(vim.trim(src:sub(p + #ticks, close - 1)), "PRReviewMdCode")
        after = close + #ticks
      end
    elseif c == "!" then
      local alt, e = src:match("^!%[([^%]]*)%]%([^)]*%)()", p)
      if alt then
        plain(alt ~= "" and ("[image: %s]"):format(alt) or "[image]", "PRReviewMdImage")
        after = e
      end
    elseif c == "[" then
      local close = match_bracket(src, p)
      local rparen = close
        and src:sub(close + 1, close + 1) == "("
        and src:find(")", close + 2, true)
      if rparen then
        nested(src:sub(p + 1, close - 1), { "PRReviewMdLink" })
        after = rparen + 1
      end
    elseif c == "<" then
      local url, e = src:match("^<(https?://[^>%s]+)>()", p)
      if url then
        plain(url, "PRReviewMdUrl")
        after = e
      end
    elseif c == "h" then
      local url = src:match("^https?://[^%s<>]+", p)
      if url and (p == 1 or not src:sub(p - 1, p - 1):match("[%w_]")) then
        url = url:gsub("[.,;:!?)]+$", "")
        plain(url, "PRReviewMdUrl")
        after = p + #url
      end
    elseif c == "~" then
      local close = src:sub(p, p + 1) == "~~" and src:find("~~", p + 2, true)
      if close and close > p + 2 then
        nested(src:sub(p + 2, close - 1), { "PRReviewMdStrike" })
        after = close + 2
      end
    else -- "*" or "_"
      local run = src:match(c == "*" and "^%*+" or "^_+", p)
      local count = math.min(#run, 3)
      local marker = c:rep(count)
      local next_char = src:sub(p + count, p + count)
      local underscore = c == "_"
      local opens = next_char ~= "" and not next_char:match("%s")
      if underscore and p > 1 and src:sub(p - 1, p - 1):match("[%w]") then
        opens = false
      end
      local close = opens and find_close(src, p, marker, underscore)
      if close then
        local groups = ({
          { "PRReviewMdItalic" },
          { "PRReviewMdBold" },
          { "PRReviewMdBold", "PRReviewMdItalic" },
        })[count]
        nested(src:sub(p + count, close - 1), groups)
        after = close + count
      else
        emit(run)
        after = p + #run
      end
    end
    if after then
      pos = after
    else
      emit(c)
      pos = p + 1
    end
  end
  return table.concat(out), marks
end

M.inline = inline

local HTML_TAGS = {}
for _, tag in ipairs({
  "p",
  "div",
  "span",
  "a",
  "b",
  "i",
  "u",
  "em",
  "strong",
  "code",
  "pre",
  "sub",
  "sup",
  "kbd",
  "hr",
  "h1",
  "h2",
  "h3",
  "h4",
  "h5",
  "h6",
  "ul",
  "ol",
  "li",
  "table",
  "thead",
  "tbody",
  "tr",
  "td",
  "th",
  "details",
  "summary",
  "blockquote",
  "center",
  "picture",
  "source",
  "s",
  "strike",
  "del",
  "ins",
  "font",
}) do
  HTML_TAGS[tag] = true
end

-- A line without the HTML GitHub renders as layout: <br> starts a new line, <img> becomes a placeholder, known tags
-- are dropped and their text stays. Returns one or more lines.
local function clean_line(line)
  line = line:gsub('<img[^>]-alt="([^"]*)"[^>]*>', function(alt)
    return alt ~= "" and ("[image: %s]"):format(alt) or "[image]"
  end)
  line = line:gsub("<img[^>]*>", "[image]")
  line = line:gsub("<[bB][rR]%s*/?>", "\n")
  line = line:gsub("</?(%a[%w]*)[^>]*>", function(name)
    if HTML_TAGS[name:lower()] then
      return ""
    end
  end)
  return vim.split(line, "\n", { plain = true })
end

local function fence_of(line)
  local fence, info = line:match("^%s*(```+)%s*(.-)%s*$")
  if not fence then
    fence, info = line:match("^%s*(~~~+)%s*(.-)%s*$")
  end
  return fence, info
end

-- Splits the source into lines, cleaning HTML outside code fences.
local function source_lines(text)
  local out, fence = {}, nil
  for _, line in ipairs(vim.split((text or ""):gsub("\r", ""), "\n", { plain = true })) do
    local opens = fence_of(line)
    if fence then
      out[#out + 1] = line
      if
        opens
        and opens:sub(1, 1) == fence:sub(1, 1)
        and #opens >= #fence
        and line:match("^%s*[`~]+%s*$")
      then
        fence = nil
      end
    elseif opens then
      fence = opens
      out[#out + 1] = line
    else
      vim.list_extend(out, clean_line(line))
    end
  end
  return out
end

local function is_rule(line)
  local bare = line:gsub("%s", "")
  return #bare >= 3 and (bare:match("^%-+$") or bare:match("^%*+$") or bare:match("^_+$")) ~= nil
end

-- Lays the markdown out. `opts.indent`: columns of indent for every line; `opts.width`: width of a rule.
-- Returns { lines, marks }.
function M.build(text, opts)
  opts = opts or {}
  local pad = string.rep(" ", opts.indent or 0)
  local width = opts.width or 60
  local lines, marks = {}, {}
  -- Adds a row; `row_marks` are { start, end, group, priority, line_hl } relative to `s`.
  local function add(s, row_marks)
    lines[#lines + 1] = s == "" and "" or pad .. s
    for _, mark in ipairs(row_marks or {}) do
      marks[#marks + 1] = { #lines, mark[1] + #pad, mark[2] + #pad, mark[3], mark[4], mark[5] }
    end
  end
  -- A row of rendered inline text after `prefix`, with a base group over all of it.
  local function row(prefix, content, base, prefix_group)
    local rendered, inline_marks = inline(content)
    local row_marks = {}
    if base then
      row_marks[#row_marks + 1] = { 0, #prefix + #rendered, base, BASE }
    end
    if prefix_group and #prefix > 0 then
      row_marks[#row_marks + 1] = { 0, #prefix, prefix_group, BASE + 1 }
    end
    for _, mark in ipairs(inline_marks) do
      row_marks[#row_marks + 1] = { mark[1] + #prefix, mark[2] + #prefix, mark[3] }
    end
    add(prefix .. rendered, row_marks)
  end
  local src = source_lines(text)
  local i, blank = 1, true
  while i <= #src do
    local line = src[i]
    local fence, info = fence_of(line)
    if fence then
      local code = {}
      i = i + 1
      while i <= #src do
        local closing = src[i]:match("^%s*([`~]+)%s*$")
        if closing and closing:sub(1, 1) == fence:sub(1, 1) and #closing >= #fence then
          break
        end
        code[#code + 1] = src[i]
        i = i + 1
      end
      local lang = syntax.lang(info:match("^[%w_+#.-]+"))
      local first = #lines + 1
      for _, code_line in ipairs(code) do
        add("  " .. code_line, { { 0, #code_line + 2, "PRReviewMdCodeBlock", BASE, true } })
      end
      if lang then
        for _, cap in ipairs(syntax.captures(lang, code)) do
          for r = cap[1], cap[3] do
            local text_line = code[r + 1]
            if text_line then
              local s = (r == cap[1] and cap[2] or 0) + 2
              local e = math.min((r == cap[3] and cap[4] or #text_line) + 2, #text_line + 2)
              if e > s then
                marks[#marks + 1] = { first + r, s + #pad, e + #pad, cap[5], cap[6] }
              end
            end
          end
        end
      end
      blank = false
    elseif line:match("^%s*$") then
      if not blank then
        add("")
      end
      blank = true
    elseif line:match("^%s*#+%s") then
      local hashes, content = line:match("^%s*(#+)%s+(.-)%s*#*%s*$")
      local level = math.min(#hashes, 3)
      row("", content, "PRReviewMdH" .. level)
      blank = false
    elseif is_rule(line) then
      add(
        ("─"):rep(math.max(math.min(width, 80), 3)),
        { { 0, math.max(math.min(width, 80), 3) * 3, "PRReviewMdRule", BASE } }
      )
      blank = false
    elseif line:match("^%s*>") then
      local quote, rest = line:match("^%s*(>[>%s]*)(.*)$")
      local _, depth = quote:gsub(">", "")
      row(("▎ "):rep(depth), rest, "PRReviewMdQuote", "PRReviewMdQuote")
      blank = false
    elseif line:match("^%s*[-*+]%s+") or line:match("^%s*%d+[.)]%s+") then
      local lead, bullet, rest = line:match("^(%s*)([-*+])%s+(.*)$")
      if not lead then
        local num
        lead, num, rest = line:match("^(%s*)(%d+)[.)]%s+(.*)$")
        bullet = num .. "."
      end
      local depth = math.floor(#(lead:gsub("\t", "  ")) / 2)
      local indent = string.rep("  ", depth)
      local box, task = rest:match("^%[([ xXx])%]%s+(.*)$")
      if not box then
        box = rest:match("^%[([ xX])%]$")
        task = box and ""
      end
      local glyph, group
      if box then
        glyph = box == " " and "☐" or "☑"
        group = box == " " and "PRReviewMdTodo" or "PRReviewMdDone"
        rest = task
      elseif bullet:match("%d") then
        glyph, group = bullet, "PRReviewMdBullet"
      else
        glyph, group = ({ "•", "◦", "▪" })[math.min(depth + 1, 3)], "PRReviewMdBullet"
      end
      local prefix = indent .. glyph .. " "
      local rendered, inline_marks = inline(rest)
      local row_marks = { { #indent, #indent + #glyph, group, BASE + 1 } }
      for _, mark in ipairs(inline_marks) do
        row_marks[#row_marks + 1] = { mark[1] + #prefix, mark[2] + #prefix, mark[3] }
      end
      if box == "x" or box == "X" then
        row_marks[#row_marks + 1] = { #prefix, #prefix + #rendered, "PRReviewMdDoneText", BASE }
      end
      add(prefix .. rendered, row_marks)
      blank = false
    elseif line:match("^%s*|.*|%s*$") then
      if line:find("%-%-") and line:match("^%s*|[%s:|%-]+|%s*$") then
        add(
          ("─"):rep(math.min(width, 80)),
          { { 0, math.min(width, 80) * 3, "PRReviewMdRule", BASE } }
        )
      else
        local header = src[i + 1]
          and src[i + 1]:find("%-%-")
          and src[i + 1]:match("^%s*|[%s:|%-]+|%s*$")
        row("", vim.trim(line), header and "PRReviewMdBold" or nil)
      end
      blank = false
    else
      local lead = line:match("^%s*")
      row(lead, line:sub(#lead + 1))
      blank = false
    end
    i = i + 1
  end
  if #lines > 0 and lines[#lines] == "" then
    lines[#lines] = nil
  end
  return { lines = lines, marks = marks }
end

return M
