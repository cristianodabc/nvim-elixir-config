-- The Tamriel calendar maps one to one onto ours; names from UESP's calendar page.
local M = {}

local months = {
  "Morning Star",
  "Sun's Dawn",
  "First Seed",
  "Rain's Hand",
  "Second Seed",
  "Midyear",
  "Sun's Height",
  "Last Seed",
  "Hearthfire",
  "Frostfall",
  "Sun's Dusk",
  "Evening Star",
}

-- indexed by os.date's wday, where 1 is Sunday
local weekdays = { "Sundas", "Morndas", "Tirdas", "Middas", "Turdas", "Fredas", "Loredas" }

local function ordinal(day)
  local suffix = "th"

  if day < 11 or day > 13 then
    suffix = ({ "st", "nd", "rd" })[day % 10] or "th"
  end

  return day .. suffix
end

-- The timestamp of a source named after a day, "YYYY-MM-DD" or a path to such a note; nil for anything else.
local function named_day(source)
  if source == nil then
    return nil
  end

  local name = tostring(source):match("[^/]*$"):gsub("%.md$", "")
  local year, month, day = name:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")

  if not year then
    return nil
  end

  local time =
    os.time({ year = tonumber(year), month = tonumber(month), day = tonumber(day), hour = 12 })

  -- os.time rolls an impossible day over into the next month
  if os.date("%Y-%m-%d", time) ~= name then
    return nil
  end

  return time
end

-- "Tirdas, 29th of Evening Star" for the day the source is named after, else for now.
function M.line(source, now)
  local date = os.date("*t", named_day(source) or now or os.time())

  return string.format("%s, %s of %s", weekdays[date.wday], ordinal(date.day), months[date.month])
end

return M
