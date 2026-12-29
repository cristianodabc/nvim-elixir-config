-- Dates from GitHub (ISO 8601 in UTC) as the relative text the pull request page shows. Pure: `now` is a parameter, so
-- checks pin the clock.
local M = {}

-- Days since 1970-01-01 for a civil date, so no time zone gets involved.
local function days_from_civil(y, m, d)
  y = m <= 2 and y - 1 or y
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local mp = (m + 9) % 12
  local doy = math.floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
end

-- Seconds since the epoch for "2026-01-01T00:00:00Z", or nil when the text is not that.
function M.parse(iso)
  local y, mo, d, h, mi, s = tostring(iso or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then
    return nil
  end
  return days_from_civil(tonumber(y), tonumber(mo), tonumber(d)) * 86400
    + tonumber(h) * 3600
    + tonumber(mi) * 60
    + tonumber(s)
end

local function unit(n, name)
  return ("%d %s%s ago"):format(n, name, n == 1 and "" or "s")
end

-- "just now", "5 minutes ago", "3 days ago" ... for an ISO date, or "" when it cannot be read.
function M.relative(iso, now)
  local at = M.parse(iso)
  if not at then
    return ""
  end
  local diff = math.max((now or os.time()) - at, 0)
  if diff < 60 then
    return "just now"
  elseif diff < 3600 then
    return unit(math.floor(diff / 60), "minute")
  elseif diff < 86400 then
    return unit(math.floor(diff / 3600), "hour")
  elseif diff < 86400 * 30 then
    return unit(math.floor(diff / 86400), "day")
  elseif diff < 86400 * 365 then
    return unit(math.floor(diff / (86400 * 30)), "month")
  end
  return unit(math.floor(diff / (86400 * 365)), "year")
end

-- "45s", "1m 23s", "2h 5m" for a number of seconds.
function M.duration(seconds)
  seconds = math.max(math.floor(seconds or 0), 0)
  if seconds < 60 then
    return ("%ds"):format(seconds)
  elseif seconds < 3600 then
    return ("%dm %ds"):format(math.floor(seconds / 60), seconds % 60)
  end
  return ("%dh %dm"):format(math.floor(seconds / 3600), math.floor((seconds % 3600) / 60))
end

-- Seconds between two ISO dates, or nil when either is missing.
function M.between(from, to)
  local a, b = M.parse(from), M.parse(to)
  if not a or not b then
    return nil
  end
  return math.max(b - a, 0)
end

return M
