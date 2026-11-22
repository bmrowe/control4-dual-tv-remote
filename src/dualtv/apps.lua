--- App lists for the Dual TV Remote: the home-screen apps each TV reports,
--- merged into one list for the slot and default-app dropdowns.

local M = {}

--- Trim a TV's app name; commas are dropped since Control4 property lists are
--- comma separated.
--- @param name any
--- @return string
function M.clean(name)
  return (tostring(name or ""):gsub(",", ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function key(name)
  return M.clean(name):lower()
end

--- Parse a SAMSUNG_APPS reply ("name|name|...") into a cleaned, de-duplicated list.
--- @param raw string|nil
--- @return string[]
function M.parse(raw)
  local out, seen = {}, {}
  for name in tostring(raw or ""):gmatch("[^|]+") do
    name = M.clean(name)
    if name ~= "" and not seen[name:lower()] then
      seen[name:lower()] = true
      table.insert(out, name)
    end
  end
  return out
end

--- Every app on either TV, sorted case-insensitively. The first spelling seen wins.
--- @param ... string[]
--- @return string[]
function M.merge(...)
  local out, seen = {}, {}
  for i = 1, select("#", ...) do
    for _, name in ipairs(select(i, ...) or {}) do
      name = M.clean(name)
      if name ~= "" and not seen[key(name)] then
        seen[key(name)] = true
        table.insert(out, name)
      end
    end
  end
  table.sort(out, function(a, b)
    return key(a) < key(b)
  end)
  return out
end

--- The entry in `list` matching `name` (case-insensitive), or nil.
--- @param list string[]|nil
--- @param name string|nil
--- @return string|nil
function M.find(list, name)
  local want = key(name)
  if want == "" then
    return nil
  end
  for _, have in ipairs(list or {}) do
    if key(have) == want then
      return have
    end
  end
  return nil
end

return M
