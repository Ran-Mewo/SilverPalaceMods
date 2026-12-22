-- The sittable part of a seat mesh, measured on its real geometry: a cooked static mesh package
-- (.uasset) holds its lower detail levels inline, each a position buffer (u32 12, vertex count,
-- 12, count, 3 floats each) followed by a triangle index buffer (u32 is 32-bit, 1, byte size, indices).
local GRID = 2       -- cm: grid the heights are measured on
local LEVEL = 5      -- cm: this close to the seat's height is still the seat (cushions are round)
local DEPTH = 18     -- cm: a cushion is at least this deep
local PLACE = 60     -- cm of cushion each person takes
local NARROW = 24    -- cm: narrower cushion parts are gaps or trim
local LOW, HIGH = 40, 90 -- cm: seats are this high (lower ones are loose cushions)

-- The first inline detail level: vertices {x, y, z, ...} and indices (from 0).
local function Triangles(d)
  local p = 1
  while true do
    p = d:find("\12\0\0\0", p, true)
    if not p or p + 16 > #d then return end
    local _, count, size, again = string.unpack("<I4I4I4I4", d, p)
    local after = p + 16 + 12 * count
    if count > 12 and size == 12 and again == count and after <= #d then
      for k = after, math.min(#d - 12, after + 200000) do
        local wide, one, bytes = string.unpack("<I4I4I4", d, k)
        local width = wide == 1 and 4 or 2
        if wide <= 1 and one == 1 and bytes > 5 and bytes % (3 * width) == 0 and k + 11 + bytes <= #d then
          local format, index = wide == 1 and "<I4" or "<I2", {}
          for i = 0, bytes // width - 1 do
            local v = string.unpack(format, d, k + 12 + i * width)
            if v >= count then break end
            index[i + 1] = v
          end
          if #index == bytes // width then
            local v = {}
            for i = 1, 3 * count do v[i] = string.unpack("<f", d, p + 12 + 4 * i) end
            return v, index
          end
        end
      end
    end
    p = p + 1
  end
end

-- The mesh seen from above: heights[x][y] = the highest surface there (in grid steps).
local function Heights(d)
  local v, index = Triangles(d)
  if not v then return end
  local heights = {}
  for t = 1, #index, 3 do
    local a, b, c = 3 * index[t], 3 * index[t + 1], 3 * index[t + 2]
    local ax, ay, az, bx, by, bz, cx, cy, cz = v[a + 1], v[a + 2], v[a + 3], v[b + 1], v[b + 2], v[b + 3], v[c + 1], v[c + 2], v[c + 3]
    local det = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
    if math.abs(det) > 1e-6 then
      for gx = math.ceil(math.min(ax, bx, cx) / GRID), math.floor(math.max(ax, bx, cx) / GRID) do
        local column = heights[gx] or {}
        heights[gx] = column
        for gy = math.ceil(math.min(ay, by, cy) / GRID), math.floor(math.max(ay, by, cy) / GRID) do
          local x, y = gx * GRID - cx, gy * GRID - cy
          local u, w = ((by - cy) * x + (cx - bx) * y) / det, ((cy - ay) * x + (ax - cx) * y) / det
          if u >= -1e-3 and w >= -1e-3 and u + w <= 1.001 then
            column[gy] = math.max(column[gy] or -math.huge, u * az + w * bz + (1 - u - w) * cz)
          end
        end
      end
    end
  end
  return heights
end

-- The places to sit, at most 3: {{x, front edge y, seat height}, ...}, and the mesh's footprint
-- {centre x, y, half size x, y}; nothing when there is no seat on it.
return function(d)
  local heights = Heights(d)
  if not heights then return end
  -- The seat's height: the one most of the surface is at.
  local area, seat, most = {}, nil, 0
  local x0, x1, y0, y1 = math.huge, -math.huge, math.huge, -math.huge
  for gx, column in pairs(heights) do
    x0, x1 = math.min(x0, gx * GRID), math.max(x1, gx * GRID)
    for gy, z in pairs(column) do
      y0, y1 = math.min(y0, gy * GRID), math.max(y1, gy * GRID)
      local k = math.floor(z + 0.5)
      area[k] = (area[k] or 0) + 1
    end
  end
  for k = LOW, HIGH do
    local n, sum = 0, 0
    for j = k - 3, k + 3 do n, sum = n + (area[j] or 0), sum + (area[j] or 0) * j end
    if n > most then seat, most = sum / n, n end
  end
  if not seat then return end
  -- The cushions: neighbouring columns with enough of the seat in them (armrests part them).
  local fronts, xs, half = {}, {}, 14 // GRID
  for gx, column in pairs(heights) do
    local n, front = 0, -math.huge
    for gy, z in pairs(column) do
      if math.abs(z - seat) <= LEVEL then n, front = n + 1, math.max(front, gy) end
    end
    if n * GRID >= DEPTH then
      fronts[gx] = front * GRID
      xs[#xs + 1] = gx
    end
  end
  table.sort(xs)
  local places, first = {}, 1
  for i = 1, #xs do
    if xs[i + 1] ~= xs[i] + 1 then
      local a, b = xs[first], xs[i]
      local width = b - a + 1
      if width * GRID >= NARROW then
        local fit = math.max(1, width * GRID // PLACE)
        local n = math.min(3, fit)
        for k = 1, n do
          local x = (a + b) / 2 + (k - (n + 1) / 2) * width / fit
          local front = -math.huge
          for gx = math.floor(x + 0.5) - half, math.floor(x + 0.5) + half do front = math.max(front, fronts[gx] or front) end
          places[#places + 1] = {x * GRID, front, seat}
        end
      end
      first = i + 1
    end
  end
  -- More cushions than the game's 3 places: the middle ones.
  while #places > 3 do
    table.remove(places, #places % 2 == 0 and 1 or #places)
  end
  if places[1] then
    return places, {(x0 + x1) / 2, (y0 + y1) / 2, (x1 - x0) / 2, (y1 - y0) / 2}
  end
end
