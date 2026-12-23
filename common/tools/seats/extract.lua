-- Finds every seat placed in the game's open world and writes them as a Lua module.
--   luarun extract.lua <list of .umap paths> <folder of seat mesh packages> <output .lua> [source fingerprint]
-- The list holds the World Partition map cells and the levels placed in them, oldest version first
-- (the last one of a package counts). They are UE 5.4 zen packages; a seat is in one of these:
--  * a FastGeoContainer export, a packed stream: per component a transform (twice: local and world),
--    bounds, a tagged collision block, its name ("Static_<mesh>_<n>", "Duplicated_..." or
--    "Instance_..."), its cell actor's name and, for instanced ones, a count and that many 4x4
--    double matrices;
--  * an ordinary StaticMeshComponent export: tagged properties;
--  * a level of its own (building interiors, loaded when the player comes near), placed by a
--    LevelInstance export: its seats, where that puts them.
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

-- A zen name batch at offset o (1-based): names (from 0), and where it ends.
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

-- A package: its name, names, and exports {name, first byte, last byte, outer export's index}.
local function Package(d)
  local versioned, headerSize, nameIndex = string.unpack("<I4I4I4", d, 1)
  local exportOff, bundleOff = string.unpack("<i4i4", d, 33)
  local o = 53
  if versioned ~= 0 then o = 73 + 20 * U32(d, 69) end
  local names = Names(d, o)
  local exports = {}
  for e = exportOff + 1, bundleOff - 72 + 1, 72 do
    local off, size, name = string.unpack("<I8I8I4", d, e)
    exports[#exports + 1] = {name = names[name] or "", from = headerSize + off + 1, to = headerSize + off + size}
  end
  return {data = d, name = names[nameIndex] or "", names = names, exports = exports}
end

-- An export's tagged properties: name -> where its value is. (A tag: name, type as a tree of
-- names with child counts, value size, flags, and by those flags an array index and a GUID.)
local function Properties(p, export)
  local d, at, values = p.data, export.from + 1, {}
  while at + 25 <= export.to do
    local name = p.names[U32(d, at)]
    if not name or name == "None" then break end
    at = at + 8
    local types = 1
    while types > 0 do
      types = types - 1 + string.unpack("<i4", d, at + 8)
      at = at + 12
    end
    local size, flags = string.unpack("<i4B", d, at)
    at = at + 5 + (flags & 1 ~= 0 and 4 or 0) + (flags & 2 ~= 0 and 16 or 0)
    values[name] = values[name] or at
    at = at + size
  end
  return values
end

-- The asset an object property names, for one from another package: that package's name.
local function Imported(p, at)
  local d = p.data
  local index = string.unpack("<i4", d, at)
  if index >= 0 then return "" end
  if not p.imports then
    local list, numbers = Names(d, string.unpack("<i4", d, 49) + 1)
    for i in pairs(list) do
      local number = string.unpack("<i4", d, numbers + 4 * i)
      if number > 0 then list[i] = list[i] .. "_" .. number - 1 end
    end
    p.imports = list
  end
  local import = string.unpack("<I8", d, string.unpack("<i4", d, 29) + 1 - 8 * (index + 1))
  return p.imports[(import >> 32) & 0x3fffffff] or ""
end

-- Where a component's properties put it: x, y, z, yaw, scale.
local function Placement(d, values)
  local x, y, z, yaw, scale = 0, 0, 0, 0, 1
  if values.RelativeLocation then x, y, z = string.unpack("<ddd", d, values.RelativeLocation) end
  if values.RelativeRotation then yaw = select(2, string.unpack("<ddd", d, values.RelativeRotation)) end
  if values.RelativeScale3D then scale = string.unpack("<d", d, values.RelativeScale3D) end
  return x, y, z, yaw, scale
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

local PREFIXES = {"Static_", "Duplicated_", "Instance_"}

-- The seats of a FastGeoContainer's bytes: add(mesh, x, y, z, yaw, scale) for each.
local function PackedSeats(c, add)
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
    local t = mesh and IsSeat(mesh) and Component(c, recordStart, start)
    if t and prefix ~= "Instance_" then
      add(mesh, t[5], t[6], t[7], Yaw(t), t[8])
    elseif t then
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
              add(mesh, x + t[5], y + t[6], z + t[7], Yaw(t) + math.deg(math.atan(m[2], m[1])), s * t[8])
            end
            break
          end
        end
      end
    end
    recordStart = after
  end
end

-- The newest version of every package in the list.
local paths, order = {}, {}
for path in io.lines(list) do
  local f = assert(io.open(path, "rb"))
  local size, name = string.unpack("<I4I4", f:read(12), 5) -- header size, index of its name
  f:seek("set", 0)
  local d = f:read(size)
  f:close()
  local versioned = U32(d, 1)
  local package = Names(d, versioned ~= 0 and 73 + 20 * U32(d, 69) or 53)[name]
  if not paths[package] then order[#order + 1] = package end
  paths[package] = path
end

-- The seats of a package: add(mesh, x, y, z, yaw, scale) for each, those of levels in it included.
local function Seats(package, add)
  local f = assert(io.open(paths[package], "rb"))
  local d = f:read("a")
  f:close()
  local levels = d:find("CookedWorldAsset", 1, true)
  if not (levels or d:find("Chair", 1, true) or d:find("Sofa", 1, true) or d:find("Bench", 1, true) or d:find("Stool", 1, true) or d:find("Ottoman", 1, true)) then
    return
  end
  local p = Package(d)
  for _, export in ipairs(p.exports) do
    if export.name == "FastGeoContainer" or export.name:find("^FastGeoContainer_") then
      PackedSeats(d:sub(export.from, export.to), add)
    elseif export.name:find("^StaticMeshComponent") then
      local values = Properties(p, export)
      local mesh = values.StaticMesh and Imported(p, values.StaticMesh):match("[^/]+$")
      if mesh and IsSeat(mesh) then
        add(mesh, Placement(d, values))
      end
    elseif levels and export.name:find("^LevelInstance") then
      local values = Properties(p, export)
      local level = values.CookedWorldAsset and p.names[U32(d, values.CookedWorldAsset)]
      if paths[level] then
        local root = p.exports[string.unpack("<i4", d, values.RootComponent)]
        local lx, ly, lz, lyaw, lscale = Placement(d, Properties(p, root))
        local cos, sin = math.cos(math.rad(lyaw)) * lscale, math.sin(math.rad(lyaw)) * lscale
        Seats(level, function(mesh, x, y, z, yaw, scale)
          add(mesh, lx + x * cos - y * sin, ly + x * sin + y * cos, lz + z * lscale, yaw + lyaw, scale * lscale)
        end)
      elseif level then
        print("level not found: " .. level)
      end
    end
  end
end

-- The open world: a map with cells. Its own package holds what is always there.
local seats, seen, cells = {}, {}, 0
for _, package in ipairs(order) do
  local world = package:match("^(/Game/Maps/.*)/_Generated_/") or package:match("^/Game/Maps/.*")
  local map = world and world:match("([^/]+)$")
  if map == "SP_OW_Main" then
    cells = cells + 1
    Seats(package, function(mesh, x, y, z, yaw, scale)
      local key = string.format("%s %s %d %d %d", map, mesh, math.floor(x / 10 + 0.5), math.floor(y / 10 + 0.5), math.floor(z / 10 + 0.5))
      if not seen[key] then
        seen[key] = true
        seats[map] = seats[map] or {}
        table.insert(seats[map], {mesh, x, y, z, (yaw + 180) % 360 - 180, scale})
      end
    end)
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
print(string.format("%d cells: %d seats, %d seat meshes -> %s", cells, total, #meshes, output))
