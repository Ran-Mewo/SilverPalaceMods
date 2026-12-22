-- Finds every seat placed in the game's World Partition map cells and writes them as a Lua module.
--   luarun extract.lua <list of .umap paths> <folder of seat mesh packages> <output .lua> [source fingerprint]
-- Cells are UE 5.4 zen packages; their static meshes live in a FastGeoContainer export as a
-- packed stream: per component a transform (twice: local and world), local and world bounds, a
-- tagged collision block, its name ("Static_<mesh>_<n>", "Duplicated_..." or "Instance_..."),
-- its cell actor's name and, for instanced ones, a count and that many 4x4 double matrices.
local list, meshDir, output, source = arg[1], arg[2], arg[3], arg[4] or "-"
local Shape = dofile(arg[0]:gsub("[^/\\]*$", "") .. "shape.lua")

-- Seats: anything named like one, but not swings (nowhere to sit on the frame), loose pillows
-- or tables.
local function IsSeat(mesh)
  return (mesh:find("Chair") or mesh:find("Sofa") or mesh:find("Bench") or mesh:find("Stool") or mesh:find("Ottoman"))
    and not (mesh:find("Swing") or mesh:find("Pillow") or mesh:find("Table"))
end

-- Where the game puts the character on its own bench (SM_Gen_Prop_Chair_Bench_A_Merge_Wood_03),
-- which its sit animations are made for: this far in front of the seat's edge, and on the ground
-- for a seat this high (cm). Every other seat gets places at the same offsets from its own cushion.
local AHEAD, SEAT = 14, 47.5

local function U32(d, o) return (string.unpack("<I4", d, o)) end

-- A zen name batch at offset o (1-based): names, and where it ends.
local function Names(d, o)
  local n = U32(d, o)
  if n == 0 then return {}, o + 4 end
  local headers, s = o + 16 + 8 * n, o + 16 + 10 * n
  local names = {}
  for i = 0, n - 1 do
    local b0, b1 = d:byte(headers + 2 * i, headers + 2 * i + 1)
    local len = ((b0 & 0x7f) << 8) | b1
    if b0 & 0x80 ~= 0 then
      local t = {}
      for k = 0, len - 1 do t[#t + 1] = utf8.char((string.unpack("<I2", d, s + 2 * k))) end
      names[i] = table.concat(t)
      s = s + 2 * len
    else
      names[i] = d:sub(s, s + len - 1)
      s = s + len
    end
  end
  return names, s
end

-- The package's name and its FastGeoContainer exports' bytes.
local function Package(d)
  local versioned, headerSize, nameIndex = string.unpack("<I4I4I4", d, 1)
  local exportOff, bundleOff = string.unpack("<i4i4", d, 33)
  local o = 53
  if versioned ~= 0 then o = 73 + 20 * U32(d, 69) end
  local names = Names(d, o)
  local containers = {}
  for e = exportOff + 1, bundleOff - 72 + 1, 72 do
    local off, size, ni, nn = string.unpack("<I8I8I4I4", d, e)
    local name = names[ni] or ""
    if name:find("^FastGeoContainer") then
      containers[#containers + 1] = d:sub(headerSize + off + 1, headerSize + off + size)
    end
  end
  return names[nameIndex] or "", containers
end

-- The component transform (the first transform stored twice) in d between a and b:
-- {qx, qy, qz, qw, x, y, z, sx, sy, sz}.
local function Component(d, a, b)
  for i = a, b - 271 do
    local qx, qy, qz, qw = string.unpack("<dddd", d, i)
    if math.abs(qx * qx + qy * qy + qz * qz + qw * qw - 1) < 1e-4 and d:sub(i, i + 79) == d:sub(i + 80, i + 159) then
      local t = {string.unpack("<dddddddddd", d, i)}
      if t[8] > 0.001 and t[9] > 0.001 and t[10] > 0.001 then
        return t
      end
    end
  end
end

local function Rotate(q, x, y, z) -- quaternion {x, y, z, w} applied to a vector
  local qx, qy, qz, qw = q[1], q[2], q[3], q[4]
  local tx, ty, tz = 2 * (qy * z - qz * y), 2 * (qz * x - qx * z), 2 * (qx * y - qy * x)
  return x + qw * tx + (qy * tz - qz * ty), y + qw * ty + (qz * tx - qx * tz), z + qw * tz + (qx * ty - qy * tx)
end

local function Yaw(q) return math.deg(math.atan(2 * (q[4] * q[3] + q[1] * q[2]), 1 - 2 * (q[2] ^ 2 + q[3] ^ 2))) end

local seats, seen = {}, {}
local function Add(map, mesh, x, y, z, yaw, scale)
  local key = string.format("%s %s %d %d %d", map, mesh, math.floor(x / 10 + 0.5), math.floor(y / 10 + 0.5), math.floor(z / 10 + 0.5))
  if not seen[key] then
    seen[key] = true
    seats[map] = seats[map] or {}
    table.insert(seats[map], {mesh, x, y, z, (yaw + 180) % 360 - 180, scale})
  end
end

local PREFIXES = {"Static_", "Duplicated_", "Instance_"}
local files = 0
for path in io.lines(list) do
  local f = assert(io.open(path, "rb"))
  local d = f:read("a")
  f:close()
  files = files + 1
  local package, containers = Package(d)
  local map = package:match("/Maps/.-([^/]+)/_Generated_/") or package:match("([^/]+)$")
  for _, c in ipairs(containers) do
    -- Every component name, in stream order.
    local found = {}
    for _, prefix in ipairs(PREFIXES) do
      local from = 1
      while true do
        local s = c:find(prefix .. "SM_", from, true)
        if not s then break end
        local e = c:find("\0", s, true)
        local name = e and c:sub(s, e - 1)
        if name and s > 4 and string.unpack("<i4", c, s - 4) == #name + 1 and name:match("^[%w_]+$") then
          found[#found + 1] = {s - 4, e + 1, prefix, name:sub(#prefix + 1):match("^(.-)_%d+$")}
        end
        from = s + 1
      end
    end
    table.sort(found, function(a, b) return a[1] < b[1] end)
    local recordStart = 1
    for _, n in ipairs(found) do
      local start, after, prefix, mesh = n[1], n[2], n[3], n[4]
      if mesh and IsSeat(mesh) then
        local t = Component(c, recordStart, start)
        if t then
          if prefix ~= "Instance_" then
            Add(map, mesh, t[5], t[6], t[7], Yaw(t), t[8])
          else
            -- Instances: a count, then 4x4 double matrices (rows: axes, then position).
            for k = after, math.min(after + 600, #c - 136) do
              local count = string.unpack("<i4", c, k)
              if count > 0 and count < 5000 and k + 4 + 128 * count <= #c + 1 then
                local m = {string.unpack("<dddddddddddddddd", c, k + 4)}
                if m[16] == 1 and m[4] == 0 and m[8] == 0 and m[12] == 0 then
                  for j = 0, count - 1 do
                    m = {string.unpack("<dddddddddddddddd", c, k + 4 + 128 * j)}
                    local s = math.sqrt(m[1] ^ 2 + m[2] ^ 2 + m[3] ^ 2)
                    local x, y, z = Rotate(t, m[13] * t[8], m[14] * t[9], m[15] * t[10])
                    Add(map, mesh, x + t[5], y + t[6], z + t[7], Yaw(t) + math.deg(math.atan(m[2], m[1])), s * t[8])
                  end
                  break
                end
              end
            end
          end
        end
      end
      recordStart = after
    end
  end
end

-- Each mesh's places to sit, measured on its geometry; meshes without a seat (loose cushions,
-- broken pieces) are left out.
-- Stable output (sorted), so a rerun only changes what the game changed.
local names, maps = {}, {}
for map, list in pairs(seats) do
  maps[#maps + 1] = map
  table.sort(list, function(a, b)
    if a[1] ~= b[1] then return a[1] < b[1] end
    if a[2] ~= b[2] then return a[2] < b[2] end
    return a[3] < b[3]
  end)
  for _, s in ipairs(list) do names[s[1]] = true end
end
table.sort(maps)
local sorted = {}
for mesh in pairs(names) do sorted[#sorted + 1] = mesh end
table.sort(sorted)

local meshes, index = {}, {}
for _, mesh in ipairs(sorted) do
  local f = io.open(meshDir .. "/" .. mesh .. ".uasset", "rb")
  local places, foot = nil, nil
  if f then
    places, foot = Shape(f:read("a"))
    f:close()
  end
  if places then
    local slots = {}
    for i, p in ipairs(places) do
      slots[i] = string.format("{%.0f, %.0f, %.0f}", p[1], p[2] + AHEAD, math.max(0, p[3] - SEAT))
    end
    meshes[#meshes + 1] = string.format("  {%q, {%s}, {%.0f, %.0f, %.0f, %.0f}},", mesh, table.concat(slots, ", "), table.unpack(foot))
    index[mesh] = #meshes
  else
    print("no seat on " .. mesh .. (f and "" or " (mesh not found)"))
  end
end

local out = assert(io.open(output, "wb"))
out:write("-- GENERATED by Extract-Seats.ps1 from the game's map files: every placed seat (bench, chair,\n",
  "-- stool, sofa). Don't edit: MoreLikeAAA's build regenerates it when the map files change.\n",
  "-- Source: ", source, "\n",
  "-- meshes[i] = {name, slots {{x, y, z}...} (local, in front of the seat, facing +Y), footprint {centre x, y, half size x, y}}\n",
  "-- maps[name] = flat list: mesh index, x, y, z, yaw, scale, ... (world space)\n",
  "return {\n meshes = {\n", table.concat(meshes, "\n"), "\n },\n maps = {\n")
local total = 0
for _, map in ipairs(maps) do
  local list = seats[map]
  local flat = {}
  for _, s in ipairs(list) do
    if index[s[1]] then
      flat[#flat + 1] = string.format("%d,%.0f,%.0f,%.0f,%.0f,%s", index[s[1]], s[2], s[3], s[4], s[5],
        math.abs(s[6] - 1) < 0.005 and "1" or string.format("%.2f", s[6]))
      total = total + 1
    end
  end
  out:write(string.format("  [%q] = {%s},\n", map, table.concat(flat, ",")))
end
out:write(" },\n}\n")
out:close()
print(string.format("%d cells: %d seats, %d seat meshes -> %s", files, total, #meshes, output))
