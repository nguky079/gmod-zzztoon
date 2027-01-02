-- ZZZToon: feeds light and head direction to the toon shaders and draws the outline pass.
-- Based on HJT_Shaders by HJT Studio (modified version). GPL-3.0-or-later.

local cvEnable = CreateClientConVar("zzztoon_enable", "1", true, false, "Replace ported characters' materials with toon ones")
local cvFlex = CreateClientConVar("zzztoon_flex", "1", true, false, "Face flexes, 0 = static face")
local cvOutline = CreateClientConVar("zzztoon_outline", "1", true, false, "Draw toon outlines")
local cvOutlineDist = CreateClientConVar("zzztoon_outline_distance", "1500", true, false, "Outlines stop past this distance (units)")
local cvSee = CreateClientConVar("zzztoon_eyes_through_hair", "0.6", true, false, "How strongly eyes and brows show through the hair, 0 = off", 0, 1)
local cvSeeMax = CreateClientConVar("zzztoon_eyes_max", "1", true, false, "How many characters show their eyes through the hair at once, nearest first", 0, 32)
local cvRim = CreateClientConVar("zzztoon_rim", "1", true, false, "Rim light strength, 1 = the game's value", 0, 4)
local cvMap = CreateClientConVar("zzztoon_map_light", "0.6", true, false, "How much map lighting affects the character, 0 = studio light", 0, 1)
local cvMin = CreateClientConVar("zzztoon_min_light", "0.35", true, false, "Darkest the key light may get", 0, 1)
local cvGpu = CreateClientConVar("zzztoon_gpu_skinning", "1", true, false, "Move vertices on the graphics card, 0 = on the processor")
local cvYaw = CreateClientConVar("zzztoon_light_yaw", "-1", true, false, "Fixed light yaw in degrees, -1 = follow the map", -1, 360)

local AMBIENT = Vector(0.18039, 0.19216, 0.2)
local SKY = Vector(0.4, 0.4, 0.82):GetNormalized()
local AXES = { Vector(1, 0, 0), Vector(-1, 0, 0), Vector(0, 1, 0), Vector(0, -1, 0), Vector(0, 0, 1), Vector(0, 0, -1) }

local function luminance(c) return c.x * 0.3 + c.y * 0.59 + c.z * 0.11 end

---------------------------------------------------------------- light

local sun, sunNext = nil, 0

local function sampleLight(ent, st, pos)
	local dir

	if RealTime() >= sunNext then sun, sunNext = util.GetSunInfo(), RealTime() + 1 end
	if sun and sun.direction then
		local tr = util.TraceLine({ start = pos, endpos = pos + sun.direction * 32768, filter = ent, mask = MASK_OPAQUE })
		if tr.HitSky or not tr.Hit then dir = sun.direction end
	end

	-- No sun here: lean towards wherever the map is brightest
	if not dir then
		local sum = Vector(0, 0, 0.0001)
		for _, axis in ipairs(AXES) do
			sum = sum + axis * luminance(render.ComputeLighting(pos, axis))
		end
		dir = sum:GetNormalized() + SKY * 0.5
	end
	dir = Vector(dir.x, dir.y, dir.z)
	dir:Normalize()

	if cvYaw:GetFloat() >= 0 then dir = Angle(-40, cvYaw:GetFloat(), 0):Forward() end

	local c = render.ComputeLighting(pos, dir)
	local k, low = cvMap:GetFloat(), cvMin:GetFloat()
	-- Keep the hue of the map light but limit its range, so the toon bands stay readable
	local peak = math.max(c.x, c.y, c.z, 0.001)
	local level = math.Clamp(peak, low, 1)
	st.goalDir = dir
	st.goalColor = LerpVector(k, Vector(1, 1, 1), c * (level / peak))
end

local states = setmetatable({}, { __mode = "k" })

local function getState(ent)
	local st = states[ent]
	if not st then
		st = { frame = -1, next = 0 }
		states[ent] = st
	end
	if st.frame == FrameNumber() then return st end
	st.frame = FrameNumber()

	if CurTime() >= st.next or st.next > CurTime() + 1 then
		local pos = ent:WorldSpaceCenter()
		-- Less often for characters that stand still or are far away. The random part keeps a crowd out of step.
		local busy = not st.pos or (st.pos:DistToSqr(pos) > 4 and EyePos():DistToSqr(pos) < 800 * 800)
		st.next = CurTime() + (busy and 0.1 or 0.25) * math.Rand(0.8, 1.2)
		st.pos = pos
		sampleLight(ent, st, pos)
		-- Looked up by name, so not every frame
		st.att = ent:LookupAttachment("eyes")
		st.bone = ent:LookupBone("ValveBiped.Bip01_Head1")
	end
	local f = st.dir and math.min(RealFrameTime() * 8, 1) or 1
	st.dir = f == 1 and st.goalDir or LerpVector(f, st.dir, st.goalDir)
	st.color = f == 1 and st.goalColor or LerpVector(f, st.color, st.goalColor)
	return st
end

---------------------------------------------------------------- head

-- Finds the face's forward and left directions. Uses the "eyes" attachment when the model has one. Otherwise it
-- picks the head bone axes that best matched the body's facing so far, as heads rarely turn past 45 degrees.
local headAxes = {}

local function boneAxes(ang)
	local f, r, u = ang:Forward(), ang:Right(), ang:Up()
	return { f, -f, r, -r, u, -u }
end

local function headDirections(ent, att, m)
	if att and att > 0 then
		local a = ent:GetAttachment(att)
		if a then return a.Ang:Forward(), -a.Ang:Right() end
	end

	local body = ent:IsPlayer() and Angle(0, ent:GetRenderAngles() and ent:GetRenderAngles().y or ent:EyeAngles().y, 0) or ent:GetAngles()
	if not m then return body:Forward(), -body:Right() end

	local axes = boneAxes(m:GetAngles())
	local best = headAxes[ent:GetModel()] or { score = -1 }
	headAxes[ent:GetModel()] = best
	local fi, fd, li, ld = 1, -2, 1, -2
	for i, a in ipairs(axes) do
		local d = a:Dot(body:Forward())
		if d > fd then fi, fd = i, d end
		d = a:Dot(-body:Right())
		if d > ld then li, ld = i, d end
	end
	if fd + ld > best.score and fi ~= li then
		best.score, best.fwd, best.left = fd + ld, fi, li
	end
	if not best.fwd then return body:Forward(), -body:Right() end
	return axes[best.fwd], axes[best.left]
end

---------------------------------------------------------------- constants

-- In this order, so that a material can stop after the last one its shader reads
local KEYS = {
	"$c0_x", "$c0_y", "$c0_z", "$c1_x", "$c1_y", "$c1_z", "$c2_x", "$c2_y", "$c2_z", "$c3_x", -- light
	"$c1_w", "$c2_w", -- light direction seen from the head, for prepared faces
	"$c3_y", "$c3_z", "$c3_w", -- head position, for generic faces
	"$c0_w" -- opacity of eyes seen through hair
}
local LIGHT, HEAD, BALL, SEE = 10, 12, 15, 16
-- Smaller changes than this can't be seen
local STEP = {}
for i = 1, #KEYS do STEP[i] = (i > HEAD and i <= BALL) and 0.02 or 0.001 end

-- Everything the shaders need to know about a character, worked out once a frame
local function getValues(ent)
	local st = getState(ent)
	if st.valueFrame == st.frame then return st end
	st.valueFrame = st.frame

	local m = st.bone and ent:GetBoneMatrix(st.bone)
	local fwd, left = headDirections(ent, st.att, m)
	local h = m and m:GetTranslation() or ent:WorldSpaceCenter()
	st.headPos, st.headFwd = h, fwd

	local d, c = st.dir, st.color
	local amb = Lerp(cvMap:GetFloat(), 1, math.min(luminance(c) * 1.2, 1))
	local v = st.values or {}
	st.values = v
	v[1], v[2], v[3] = d.x, d.y, d.z
	v[4], v[5], v[6] = c.x, c.y, c.z
	v[7], v[8], v[9] = AMBIENT.x * amb, AMBIENT.y * amb, AMBIENT.z * amb
	v[10] = cvRim:GetFloat()
	v[11], v[12] = d:Dot(left), d:Dot(fwd)
	v[13], v[14], v[15] = h.x, h.y, h.z
	v[16] = 0
	return st
end

-- slot remembers what the material holds, as setting a value is much slower than comparing it. Characters with the same
-- model share their materials, so there must be one slot per material and not per character.
local function write(mat, slot, values, count)
	-- Now and then everything, in case something else changed the material
	local all = RealTime() >= (slot.next or 0)
	if all then slot.next = RealTime() + math.Rand(1, 2) end
	for i = 1, count do
		local v, old = values[i], slot[i]
		if all or not old or math.abs(v - old) > STEP[i] then
			slot[i] = v
			mat:SetFloat(KEYS[i], v)
		end
	end
end

-- Hands and ragdolls take their light from the entity that wears them
local function lightOwner(ent)
	local owner = ent:GetClass() == "gmod_hands" and ent:GetOwner()
	return IsValid(owner) and owner or ent
end

-- For prepared materials. Each one gets its own copy of this table, also after it was loaded again.
matproxy.Add({
	name = "ZZZToon",
	init = function(self) self.slot = {} end,
	bind = function(self, mat, ent)
		if not IsValid(ent) then return end
		self.slot = self.slot or {}
		write(mat, self.slot, getValues(lightOwner(ent)).values, HEAD)
	end
})

-- Materials made in here have no proxy and get their values right before they are drawn
local slots = {}

local function newMaterial(name, kv, count)
	for _, c in ipairs({ "c0", "c1", "c2", "c3" }) do
		for _, axis in ipairs({ "x", "y", "z", "w" }) do kv["$" .. c .. "_" .. axis] = 0.5 end
	end
	local mat = CreateMaterial(name, "screenspace_general", kv)
	slots[name] = slots[name] or {}
	return mat, { mat = mat, slot = slots[name], count = count }
end

local function writeAll(list, st)
	for i = 1, #list do
		local w = list[i]
		write(w.mat, w.slot, st.values, w.count)
	end
end

---------------------------------------------------------------- outline pass

local MAT_HIDE = CreateMaterial("zzztoon_hide", "UnlitGeneric", { ["$basetexture"] = "vgui/white", ["$no_draw"] = 1 })
-- [model path] = { info = see getInfo, retry = when to look again if that is false }
local preparedInfo, genericInfo = {}, {}

-- Faces come in an extra version that supports flexes: { base material, outline material }
local function flexVersion(path)
	if not file.Exists("materials/" .. path .. "_zt_f.vmt", "GAME") then return end
	-- Material() also returns its load time, which the extra brackets drop
	return { (Material(path .. "_zt_f")), (Material(path .. "_zt_f_ol")) }
end

-- Prepared materials have $softwareskin, which moves every vertex on the processor again for every pass. This makes a copy
-- of one that leaves it to the graphics card, or nil if that isn't possible.
local function gpuVersion(path)
	if not cvGpu:GetBool() then return end
	local kv = util.KeyValuesToTable(file.Read("materials/" .. path .. ".vmt", "GAME") or "")
	local vs = kv and kv["$vertexshader"]
	if (vs ~= "zzztoon_vs30" and vs ~= "zzztoon_outline_vs30") or tonumber(kv["$softwareskin"]) ~= 1 then return end
	kv["$vertexshader"] = vs:gsub("^zzztoon_", "zzztoon_flex_")
	kv["$softwareskin"], kv.proxies = nil, nil
	local mat, writer = newMaterial("zzztoon_gpu_" .. util.CRC(path), kv, LIGHT)
	if not mat:IsError() then return mat, writer end
end

---------------------------------------------------------------- models with nothing prepared

local SAVE = "zzztoon_models.json"
local added = util.JSONToTable(file.Read(SAVE, "DATA") or "") or {}
for mdl, entry in pairs(added) do if not entry then added[mdl] = nil end end -- saved by an older version
-- { [model path] = true, or { [material path] = kind picked in the menu } }

local FLAG_ADDITIVE, FLAG_ALPHATEST, FLAG_NOCULL, FLAG_TRANSLUCENT = 128, 256, 8192, 2097152

-- body, skin, hair, face or metal, or nil for parts that are better left alone
local function kindOf(path)
	local name = path:match("[^/]*$")
	for _, word in ipairs({ "brown", "flash", "headphone", "headset", "headband", "headgear", "surface" }) do
		name = name:gsub(word, "")
	end
	for _, word in ipairs({ "eye", "iris", "pupil", "cornea", "lash", "brow", "teeth", "tongue", "mouth", "glass" }) do
		if name:find(word, 1, true) then return end
	end
	if name:find("metal", 1, true) then return "metal" end
	if name:find("hair", 1, true) then return "hair" end
	if name:find("face", 1, true) or name:find("head", 1, true) then return "face" end
	if name:find("skin", 1, true) then return "skin" end
	return "body"
end

local function textureName(mat, key)
	local tex = mat:GetTexture(key)
	if tex and not tex:IsError() and not (tex.IsErrorTexture and tex:IsErrorTexture()) then return tex:GetName() end
end

-- The material, its flags and its colour texture, or nothing if it can't be made toon
local function readSource(path)
	local src = Material(path)
	if src:IsError() or not src:GetShader():lower():find("^vertexlitgeneric") then return end
	local flags = src:GetInt("$flags") or 0
	local albedo = textureName(src, "$basetexture")
	if not albedo or bit.band(flags, FLAG_ADDITIVE + FLAG_TRANSLUCENT) ~= 0 then return end
	return src, flags, albedo
end

-- $softwareskin also pushes each mesh through the engine's small dynamic vertex buffer. Very detailed models can stall the
-- game that way, so nothing may use it on those.
local MAX_MESH_VERTS, MAX_MODEL_VERTS = 16000, 50000

-- Reads the vertex counts straight from the .mdl, as util.GetModelMeshes would itself take seconds on such a model
local function isHeavy(mdl)
	local f = file.Open(mdl, "rb", "GAME")
	if not f then return false end
	local size = f:Size()
	local function long(at)
		if at < 0 or at + 4 > size then return 0 end
		f:Seek(at)
		return f:ReadLong() or 0
	end
	local heavy, total = false, 0
	if long(0) == 0x54534449 then -- "IDST"
		local parts = long(236)
		for p = 0, math.min(long(232), 64) - 1 do
			local part = parts + p * 16
			local models, largest = part + long(part + 12), 0
			for m = 0, math.min(long(part + 4), 64) - 1 do
				local model = models + m * 148
				local meshes, verts = model + long(model + 76), 0
				for i = 0, math.min(long(model + 72), 128) - 1 do
					local n = long(meshes + i * 116 + 8)
					verts = verts + n
					heavy = heavy or n > MAX_MESH_VERTS
				end
				largest = math.max(largest, verts) -- only one choice of a bodygroup is drawn
			end
			total = total + largest
		end
	end
	f:Close()
	return heavy or total > MAX_MODEL_VERTS
end

-- Makes toon versions of a normal model material: base, outline and, for faces, the pair with flexes.
-- What they need written before drawing is added to info.write and info.writeOutline.
local function buildGeneric(path, kind, heavy, info)
	kind = kind or kindOf(path)
	if not kind or kind == "original" then return end
	local src, flags, albedo = readSource(path)
	if not src then return end
	local shader = "zzzt_generic" .. kind .. (bit.band(flags, FLAG_ALPHATEST) ~= 0 and "clip" or "")

	local function make(suffix, ps, vs, flex)
		local kv = {
			["$pixshader"] = shader .. ps .. "_ps30",
			["$vertexshader"] = vs .. "_vs30",
			["$basetexture"] = albedo,
			["$texture1"] = textureName(src, "$bumpmap") or "zzztoon/generic/flat",
			["$linearread_texture1"] = 1,
			["$model"] = 1,
			["$vertexnormal"] = 1,
			["$cull"] = (ps == "" and bit.band(flags, FLAG_NOCULL) ~= 0) and 0 or 1,
			["$depthtest"] = 1,
		}
		if not flex then kv["$softwareskin"] = 1 end
		local mat, writer = newMaterial("zzztoon_generic_" .. util.CRC(path) .. "_" .. kind .. suffix, kv, kind == "face" and BALL or LIGHT)
		table.insert(ps == "" and info.write or info.writeOutline, writer)
		return mat
	end

	-- Faces keep a version without flexes, for zzztoon_flex 0
	if heavy or (kind ~= "face" and cvGpu:GetBool()) then
		local base, outline = make("_f", "", "zzztoon_flex", true), make("_f_ol", "ol", "zzztoon_flex_outline", true)
		return base, outline, kind == "face" and { base, outline } or nil
	end
	local base, outline = make("", "", "zzztoon"), make("_ol", "ol", "zzztoon_outline")
	if kind ~= "face" then return base, outline end
	return base, outline, { make("_f", "", "zzztoon_flex", true), make("_f_ol", "ol", "zzztoon_flex_outline", true) }
end

-- For showing eyes and brows through the hair, on prepared models too, or nil:
-- { hair = { [slot] = material that marks it }, eyes = { [slot] = { whole face or eye part, only what isn't skin } },
--   write = what they need written before drawing }
local function buildSee(list, info, kinds)
	local see = { hair = {}, eyes = {}, write = {} }
	for i, path in ipairs(list) do
		path = path:gsub("\\", "/"):lower()
		local name = path:match("[^/]*$")
		local kind = kinds[path] or kindOf(path)
		local eyePart = false
		for _, word in ipairs({ "eye", "iris", "pupil", "lash", "brow" }) do eyePart = eyePart or name:gsub("brown", ""):find(word, 1, true) ~= nil end
		for _, word in ipairs({ "glass", "patch", "wear", "shadow" }) do eyePart = eyePart and not name:find(word, 1, true) end
		local isHair = kind == "hair" and info[i - 1]
		local isEyes = kind == "face" or (eyePart and (not kind or kind == "original"))

		local src, flags, albedo
		if isHair or isEyes then src, flags, albedo = readSource(path) end
		if src then
			local clip = bit.band(flags, FLAG_ALPHATEST) ~= 0 and "clip" or ""
			-- The face map of a prepared material marks eyes and brows. Other light maps use blue for something else.
			local flex = info.flex[i - 1]
			local map = isEyes and flex and textureName(flex[1], "$texture1")
			if map and not (map:find("_zt_l$") or map:find("/lit_l$")) then map = nil end
			local function make(suffix, ps, vs)
				local kv = {
					["$pixshader"] = ps .. clip .. "_ps30",
					["$vertexshader"] = vs .. "_vs30",
					["$basetexture"] = albedo,
					["$texture1"] = map or "zzztoon/generic/flat",
					["$linearread_texture1"] = 1,
					["$model"] = 1,
					["$vertexnormal"] = 1,
					["$cull"] = (isHair and bit.band(flags, FLAG_NOCULL) ~= 0) and 0 or 1,
					["$depthtest"] = 1,
				}
				if isHair then kv["$softwareskin"] = 1 end
				local mat, writer = newMaterial("zzztoon_see_" .. util.CRC(path) .. suffix, kv, SEE)
				see.write[#see.write + 1] = writer
				return mat
			end
			if isHair then
				see.hair[i - 1] = make("_mark", "zzzt_generichair", "zzztoon_mark")
			else
				see.eyes[i - 1] = {
					make("_all", "zzzt_genericface", "zzztoon_flex_seedepth"),
					make("_eyes", map and "zzzt_genericfacemap" or "zzzt_genericfacesee", "zzztoon_flex_see")
				}
			end
		end
	end
	return next(see.hair) and next(see.eyes) and see or nil
end

-- render.MaterialOverrideByIndex only takes slots 0 to 31. Parts past that keep their original look.
local MAX_SLOTS = 32

local function newInfo(count)
	return { count = count, base = {}, flex = {}, write = {}, writeOutline = {} }
end

-- Fills in a slot of info from the prepared material at path
local function prepare(info, slot, path)
	info[slot] = Material(path .. "_zt_ol")
	info.flex[slot] = flexVersion(path)
	if info.flex[slot] then return end
	local base, baseWriter = gpuVersion(path)
	local outline, outlineWriter = gpuVersion(path .. "_zt_ol")
	if not base or not outline then return end
	info.base[slot], info[slot] = base, outline
	table.insert(info.write, baseWriter)
	table.insert(info.writeOutline, outlineWriter)
end

-- The path the ticked models are saved under, or false for brushes and sprites
local modelKeys = {}
local function modelKey(mdl)
	local key = modelKeys[mdl]
	if key == nil then
		key = mdl:lower()
		if key:sub(-4) ~= ".mdl" then key = false end
		modelKeys[mdl] = key
	end
	return key
end

-- Which material slots of this model are toon ones, or false:
-- { count = n, [slot] = outline material, base = { [slot] = replacement material }, flex = { [slot] = flexVersion },
--   write, writeOutline = what materials made in here need written before drawing }
-- A replacement for materials/<path>.vmt lives at materials/zzztoon/<path>.vmt, so the original addon is never touched.
-- Models without prepared materials are only touched when they were added. Hands pass their wearer's entry as force.
local function getInfo(ent, force)
	if ent.ZZZToonInfo then return ent.ZZZToonInfo end
	local mdl = ent:GetModel()
	local key = mdl and modelKey(mdl)
	if not key then return false end
	local generic = added[key] or force
	local cache = generic and genericInfo or preparedInfo
	local known = cache[mdl]
	if known and (known.info or RealTime() < known.retry) then return known.info end

	local info = false
	local all = ent:GetMaterials() or {}
	local list = {}
	for i = 1, math.min(#all, MAX_SLOTS) do list[i] = all[i] end
	local heavy = false
	for i, path in ipairs(list) do
		path = path:gsub("\\", "/"):lower()
		local new = "zzztoon/" .. path
		if file.Exists("materials/" .. new .. "_zt_ol.vmt", "GAME") then
			info = info or newInfo(#list)
			info.base[i - 1] = Material(new)
			prepare(info, i - 1, new)
		elseif file.Exists("materials/" .. path .. "_zt_ol.vmt", "GAME") then
			info = info or newInfo(#list)
			prepare(info, i - 1, path)
		end
	end
	if not info and generic then
		local kinds = istable(generic) and generic or {}
		heavy = isHeavy(mdl)
		local new = newInfo(#list)
		new.generic = true
		for i, path in ipairs(list) do
			path = path:gsub("\\", "/"):lower()
			local base, outline, flex = buildGeneric(path, kinds[path], heavy, new)
			if base then
				info = new
				info.base[i - 1], info[i - 1], info.flex[i - 1] = base, outline, flex
			end
		end
	end
	if info then
		-- The extra passes hide the slots they don't draw, which isn't possible past the limit
		info.partial = #all > MAX_SLOTS
		info.heavy = heavy
		-- Marking the hair needs $softwareskin
		if not info.partial and not heavy then info.see = buildSee(list, info, istable(generic) and generic or {}) end
	end
	-- No materials at all means the model isn't loaded yet
	cache[mdl] = { info = info, retry = (generic or #list == 0) and RealTime() + 2 or math.huge }
	return info
end
cvars.AddChangeCallback("zzztoon_gpu_skinning", function() preparedInfo, genericInfo = {}, {} end, "ZZZToon")

local ENTITY = FindMetaTable("Entity")
ENTITY.ZZZToonDrawModel = ENTITY.ZZZToonDrawModel or ENTITY.DrawModel -- kept when this file is reloaded
local rawDrawModel = ENTITY.ZZZToonDrawModel

-- Material overrides aren't tied to an entity: while they are on, they land on whatever is drawn. So there is only ever one
-- set, and this is what it's for: { ent, info, extra = an outline or eye pass, early = set from a hook, other = drawInside }
local active

-- While zzztoon_bench or zzztoon_draws count: { stats = { [entity] = { [kind of draw] = count } }, frames = n, views = { [name] = count } }
local counting
local function countDraw(ent, kind)
	if not counting then return end
	local t = counting.stats[ent] or {}
	counting.stats[ent] = t
	t[kind] = (t[kind] or 0) + 1
end

-- The scripts behind the draw that is running, the one that started it first. The last one is often just a wrapper that
-- passes on a draw from elsewhere, so it isn't enough by itself.
local function drawCaller()
	local chain = {}
	for level = 2, 60 do
		local at = debug.getinfo(level, "Sl")
		if not at then break end
		local file = at.short_src
		if at.what ~= "C" and at.currentline > 0 and not file:find("zzztoon.lua", 1, true) and not file:find("includes/modules/hook.lua", 1, true) then
			table.insert(chain, 1, file:gsub("^addons/", "") .. ":" .. at.currentline)
		end
	end
	return #chain > 0 and table.concat(chain, " > ") or "the game"
end

local function setMaterials(a)
	local info = a.info
	if #info.write > 0 then writeAll(info.write, getValues(lightOwner(a.ent))) end
	-- screenspace_general doesn't write depth by itself, so it's forced on around every draw
	render.OverrideDepthEnable(true, true)
	for i, mat in pairs(info.base) do render.MaterialOverrideByIndex(i, mat) end
	if cvFlex:GetBool() then
		for i, flex in pairs(info.flex) do render.MaterialOverrideByIndex(i, flex[1]) end
	end
end

local function endDraw()
	if not active then return end
	active = nil
	render.MaterialOverrideByIndex() -- all slots
	render.OverrideDepthEnable(false, false)
end

-- The materials were left on because another addon stopped our Post hook from running
local function clearLeak()
	if not active or active.extra then return end
	if active.early then active.ent.ZZZToonEarly = false end
	endDraw()
end

local function beginDraw(info, ent)
	clearLeak()
	active = { ent = ent, info = info }
	setMaterials(active)
	return active
end

local drawing = false

-- Shadow maps and the like only need the character itself
local SPECIAL_PASS = bit.bor(STUDIO_SHADOWDEPTHTEXTURE or 0, STUDIO_SSAODEPTHTEXTURE or 0)
-- A model with see-through parts is drawn twice, and the second time the engine leaves out everything solid
local TWO_PASS, SEE_THROUGH = STUDIO_TWOPASS or 8, STUDIO_TRANSPARENCY or 0x80000000
local function isSeeThroughHalf(flags) return flags and bit.band(flags, TWO_PASS) ~= 0 and bit.band(flags, SEE_THROUGH) ~= 0 end
-- Before drawing something attached to a character, such as a held weapon, the engine "draws" the character with no flags set.
-- That only updates its bones and shows nothing.
local RENDER = STUDIO_RENDER or 1
local function isBonesOnly(flags) return flags and bit.band(flags, RENDER) == 0 end
local function needsExtras(flags)
	return not flags or not isBonesOnly(flags) and bit.band(flags, SPECIAL_PASS) == 0 and not isSeeThroughHalf(flags)
end
-- Blood and bullet holes belong to the normal draw only
local function extraFlags(flags) return bit.bor(flags or RENDER, STUDIO_SKIP_DECALS or 0) end

local function countNormal(ent, flags)
	if not counting then return end
	local kind = isBonesOnly(flags) and "bones only" or isSeeThroughHalf(flags) and "see-through half" or needsExtras(flags) and "normal" or "depth pass"
	countDraw(ent, string.format("%s [%s] by %s", kind, flags and bit.tohex(flags) or "no flags", drawCaller()))
end

-- An outline is about 0.08 units wide, see ZT_OUTLINE_SCALE. Past this distance that is less than a tenth of a pixel, so the
-- character would be drawn twice for nothing. Scopes and high resolutions move it further out.
local outlineLimit = 1000
local viewCount = 0

local function targetName()
	local rt = render.GetRenderTarget()
	return rt and rt:GetName():lower() or ""
end

hook.Add("PreDrawOpaqueRenderables", "ZZZToonOutline", function()
	local view = render.GetViewSetup()
	viewCount = viewCount + 1
	outlineLimit = math.max(0.83 * view.width * 0.5 / math.tan(math.rad(math.Clamp(view.fov, 1, 170)) * 0.5), 256)
end)

-- Whether this draw should get the outline and eye passes. The game can draw the same character several times in one view, for
-- example when an entity's Draw function doesn't pass its flags on, and only the first time needs them.
local drawnIn = setmetatable({}, { __mode = "k" })
local function wantsExtras(ent, flags)
	if not needsExtras(flags) then return false end
	local target = targetName()
	-- Too wobbly to see an outline in. Through the surface it does show on someone who is in the water.
	if target:find("_rt_waterreflection", 1, true) then return false end
	if target:find("_rt_waterrefraction", 1, true) and ent:WaterLevel() == 0 then return false end

	local seen, eye = drawnIn[ent], EyePos()
	if not seen or seen.frame ~= FrameNumber() then
		seen = { frame = FrameNumber() }
		drawnIn[ent] = seen
	end
	for _, v in ipairs(seen) do
		if v.view == viewCount and v.target == target and v.eye == eye then return false end
	end
	seen[#seen + 1] = { view = viewCount, target = target, eye = Vector(eye.x, eye.y, eye.z) }
	return true
end

local function drawOutline(ent, info, flags)
	if drawing or info.partial or not cvOutline:GetBool() then return end
	local far = math.min(cvOutlineDist:GetFloat(), outlineLimit)
	if EyePos():DistToSqr(ent:GetPos()) > far * far then return end

	drawing = true
	active = { ent = ent, info = info, extra = true }
	if #info.writeOutline > 0 then writeAll(info.writeOutline, getValues(lightOwner(ent))) end
	local useFlex = cvFlex:GetBool()
	for i = 0, info.count - 1 do
		local flex = useFlex and info.flex[i]
		render.MaterialOverrideByIndex(i, flex and flex[2] or info[i] or MAT_HIDE)
	end
	render.OverrideDepthEnable(true, true)
	countDraw(ent, "outline")
	render.CullMode(MATERIAL_CULLMODE_CW) -- show only the inside of the hull
	ent:DrawModel(extraFlags(flags))
	render.CullMode(MATERIAL_CULLMODE_CCW)
	endDraw()
	drawing = false
end

-- Eyes and brows show through the fringe, like in the game. The stencil keeps it to hair that is actually visible.
-- That takes three more passes, so it fades out where eyes get too small to notice and only the nearest characters get it.
local SEE_DISTANCE = 400

-- [state] = distance, for everyone who could have shown their eyes in the last frame
local seeNear = {}
hook.Add("PreRender", "ZZZToonEyes", function()
	if not next(seeNear) then return end
	local order = {}
	for st in pairs(seeNear) do order[#order + 1] = st end
	table.sort(order, function(a, b) return seeNear[a] < seeNear[b] end)
	local max, step = cvSeeMax:GetInt(), RealFrameTime() * 4
	for i, st in ipairs(order) do
		-- Fades, so it doesn't jump from one character to the other
		st.seeFade = math.Clamp((st.seeFade or 0) + (i <= max and step or -step), 0, 1)
	end
	seeNear = {}
end)

local function drawSee(ent, info, flags)
	local see = info.see
	if drawing or not see or cvSee:GetFloat() <= 0 or not cvFlex:GetBool() then return end
	local distance = EyePos():Distance(ent:GetPos())
	local far = math.min(SEE_DISTANCE, outlineLimit * 0.66) -- nearer in small views, such as reflections
	if distance >= far then return end
	if IsValid(halo.RenderedEntity()) then return end -- halos are using the stencil
	local st = getValues(ent)
	-- Only from the front. Worked out per view, as mirrors and water look from somewhere else in the same frame.
	local opacity = math.Clamp((st.headFwd:Dot((EyePos() - st.headPos):GetNormalized()) - 0.2) * 2, 0, 1) * cvSee:GetFloat()
		* math.Clamp((far - distance) / (far * 0.25), 0, 1)
	if opacity <= 0.01 then return end
	seeNear[st] = math.min(seeNear[st] or math.huge, distance)
	opacity = opacity * (st.seeFade or 0)
	if opacity <= 0.01 then return end
	st.values[SEE] = opacity
	writeAll(see.write, st)

	drawing = true
	active = { ent = ent, info = info, extra = true }
	local function pass(pick)
		for i = 0, info.count - 1 do
			render.MaterialOverrideByIndex(i, pick(i) or MAT_HIDE)
		end
		countDraw(ent, "eyes")
		ent:DrawModel(flags)
	end
	flags = extraFlags(flags)

	render.OverrideDepthEnable(true, false)
	render.OverrideColorWriteEnable(true, false)
	render.SetStencilWriteMask(255)
	render.SetStencilTestMask(255)
	render.SetStencilReferenceValue(1)
	render.SetStencilFailOperation(STENCILOPERATION_KEEP)
	render.SetStencilZFailOperation(STENCILOPERATION_KEEP)
	render.ClearStencil()
	render.SetStencilEnable(true)

	-- 1. Mark the visible hair
	render.SetStencilCompareFunction(STENCILCOMPARISONFUNCTION_ALWAYS)
	render.SetStencilPassOperation(STENCILOPERATION_REPLACE)
	pass(function(i) return see.hair[i] end)

	-- 2. There, bring the depth of the whole face in front of the hair, so closed lids still cover the eyes
	render.SetStencilCompareFunction(STENCILCOMPARISONFUNCTION_EQUAL)
	render.SetStencilPassOperation(STENCILOPERATION_KEEP)
	render.OverrideDepthEnable(false, false) -- the engine ignores a new value while the override is on
	render.OverrideDepthEnable(true, true)
	pass(function(i) return see.eyes[i] and see.eyes[i][1] end)

	-- 3. Blend the eyes and brows over the hair
	render.OverrideColorWriteEnable(false, false)
	render.OverrideBlend(true, BLEND_SRC_ALPHA, BLEND_ONE_MINUS_SRC_ALPHA, BLENDFUNC_ADD)
	pass(function(i) return see.eyes[i] and see.eyes[i][2] end)
	render.OverrideBlend(false)

	render.SetStencilCompareFunction(STENCILCOMPARISONFUNCTION_ALWAYS)
	render.SetStencilEnable(false)
	endDraw()
	drawing = false
end

-- Another addon's hook can hide a player after ours has run, and then nothing tells us. The gamemode's own function runs
-- after every hook and only if none of them returned anything, so the materials are set there.
local function preDraw(ent, force, flags)
	if drawing or not IsValid(ent) or not cvEnable:GetBool() then return end
	local info = getInfo(ent, force)
	if info then
		countNormal(ent, flags)
		return beginDraw(info, ent)
	end
end

-- Returns what to draw the extra passes with
local function postDraw(ent, force)
	if drawing or not IsValid(ent) then return end
	if active and active.ent == ent and not active.extra then
		local info = active.info
		endDraw()
		return info
	end
	-- Drawn without the gamemode's function: some hook returned false. Use our hook for this one, until that goes wrong.
	if ent.ZZZToonEarly == nil and cvEnable:GetBool() and getInfo(ent, force) then ent.ZZZToonEarly = true end
end

local function handsForce(hands)
	local owner = IsValid(hands) and hands:GetOwner()
	return IsValid(owner) and added[(owner:GetModel() or ""):lower()] or nil
end

local PRE = {
	PrePlayerDraw = function(ply, flags) return preDraw(ply, nil, flags) end,
	PreDrawPlayerHands = function(hands) return preDraw(hands, handsForce(hands)) end
}
for name, start in pairs(PRE) do
	hook.Add(name, "ZZZToon", function(ent, flags)
		if not IsValid(ent) or not ent.ZZZToonEarly then return end
		local a = start(ent, flags)
		if a then a.early = true end
	end)
end

local function wrapGamemode()
	local gm = GAMEMODE
	if not gm then return end
	gm.ZZZToonOld = gm.ZZZToonOld or {}
	for name, start in pairs(PRE) do
		local old = gm.ZZZToonOld[name]
		if old == nil then
			old = gm[name] or false
			gm.ZZZToonOld[name] = old
		end
		gm[name] = function(self, ent, ...)
			local hide
			if old then hide = old(self, ent, ...) end
			if not hide and not (active and active.ent == ent) then start(ent, ...) end
			return hide
		end
	end
end
hook.Add("Initialize", "ZZZToon", wrapGamemode)
wrapGamemode() -- when this file is reloaded

hook.Add("PostPlayerDraw", "ZZZToon", function(ply, flags)
	local info = postDraw(ply)
	if not info or not wantsExtras(ply, flags) then return end
	drawOutline(ply, info, flags)
	drawSee(ply, info, flags)
end)
hook.Add("PostDrawPlayerHands", "ZZZToon", function(hands) postDraw(hands, handsForce(hands)) end)

-- If a Post hook was skipped anyway, don't let the materials reach the next stage of the frame
for _, name in ipairs({ "PreRender", "PreDrawOpaqueRenderables", "PostDrawOpaqueRenderables", "PreDrawTranslucentRenderables",
	"PostDrawTranslucentRenderables", "PreDrawViewModels", "PreDrawHUD" }) do
	hook.Add(name, "ZZZToon", function() clearLeak() end)
end

-- Hats, weapons and other things that addons draw from inside a player's hooks or a RenderOverride must not get the
-- character's materials, so those are taken off around them.
function ENTITY.DrawModel(ent, flags, ...)
	local a = active
	if not a then return rawDrawModel(ent, flags, ...) end
	if ent ~= a.ent then
		if a.extra then return end -- it was already drawn with the normal pass
		endDraw()
		rawDrawModel(ent, flags, ...)
		if IsValid(a.ent) then
			active = a
			setMaterials(a)
		end
		return
	end
	if not a.other then return rawDrawModel(ent, flags, ...) end

	-- Another addon's RenderOverride draws its model
	local info = a.info
	if render.GetBlend() <= 0 then -- hidden, but the toon shaders would show it
		endDraw()
		rawDrawModel(ent, flags, ...)
	else
		ent.ZZZToonDrawn = FrameNumber()
		a.other = nil
		countNormal(ent, flags or a.flags)
		rawDrawModel(ent, flags, ...)
		endDraw()
		if a.extras then
			drawOutline(ent, info, flags or a.flags)
			drawSee(ent, info, flags or a.flags)
		end
	end
	local engineFlags, extras = a.flags, a.extras
	a = beginDraw(info, ent)
	a.other, a.flags, a.extras = true, engineFlags, extras
end

-- Runs another addon's RenderOverride. The model is shaded at the moment that calls DrawModel, with whatever bones, position
-- or clipping it set up. If it doesn't draw the model, nothing is drawn here either.
local function drawInside(ent, info, flags, other)
	ent.ZZZToonBusy = true
	if info then
		local a = beginDraw(info, ent)
		a.other, a.flags, a.extras = true, flags, wantsExtras(ent, flags)
	end
	local ok, err = pcall(other, ent, flags) -- an error in there must not leave any of this on
	if info then endDraw() end
	ent.ZZZToonBusy = nil
	if not ok then ErrorNoHalt(tostring(err) .. "\n") end
end

local function renderOverride(self, flags)
	-- The other addon may call this function in turn
	if self.ZZZToonBusy then self:DrawModel(flags) return end
	local info = cvEnable:GetBool() and getInfo(self)
	local other = self.ZZZToonOther
	-- Also without toon materials: the other addon's function may call this one, and they'd go round forever
	if other then drawInside(self, info, flags, other) return end
	if not info then self:DrawModel(flags) return end
	self.ZZZToonDrawn = FrameNumber()
	countNormal(self, flags)
	beginDraw(info, self)
	self:DrawModel(flags)
	endDraw()
	if not wantsExtras(self, flags) then return end
	drawOutline(self, info, flags)
	drawSee(self, info, flags)
end

-- Props, NPCs, ragdolls
-- Another addon's RenderOverride keeps running inside ours. Client-only entities that have one are left alone: they are often
-- hidden bodies of first person addons.
local function attach(ent)
	if not IsValid(ent) then return end
	-- Nearly everything on a map ends here, so this comes before the slower checks
	local mdl = ent:GetModel()
	local key = mdl and modelKey(mdl)
	if not key then return end
	local known = preparedInfo[mdl]
	if known and not known.info and not added[key] and RealTime() < known.retry then return end
	if ent:IsPlayer() or ent.ZZZToonSkip or ent.RenderOverride == renderOverride or not getInfo(ent) then return end
	if ent.RenderOverride and ent:EntIndex() <= 0 then return end
	ent.ZZZToonOther = ent.RenderOverride
	ent.RenderOverride = renderOverride
end
hook.Add("NetworkEntityCreated", "ZZZToon", function(ent) timer.Simple(0, function() attach(ent) end) end)
hook.Add("CreateClientsideRagdoll", "ZZZToon", function(_, rag) attach(rag) end)

-- Spawned NPCs can get their real model a moment later, and entities can lose their RenderOverride when the server
-- sends them again, so keep looking. A part of the map at a time, as all at once is a stutter on big ones.
local queue, queueAt = {}, 1
timer.Create("ZZZToon", 0.05, 0, function()
	if not cvEnable:GetBool() then return end
	if queueAt > #queue then queue, queueAt = ents.GetAll(), 1 end
	local last = math.min(queueAt + math.max(math.ceil(#queue / 6), 20) - 1, #queue)
	for i = queueAt, last do attach(queue[i]) end
	queueAt = last + 1
end)

---------------------------------------------------------------- adding models

local function say(text)
	chat.AddText(Color(120, 200, 255), "[ZZZToon] ", color_white, text)
end

-- entry: nil = off, true = on, or a table of picked kinds
local function setEntry(mdl, entry)
	added[mdl] = entry
	file.Write(SAVE, util.TableToJSON(added, true))
	-- Only what depends on the ticked models. Looking up prepared materials for everything on the map again is slow.
	genericInfo = {}
	for _, e in ipairs(ents.GetAll()) do
		if e.RenderOverride == renderOverride and not e.ZZZToonInfo and not getInfo(e) then e.RenderOverride, e.ZZZToonOther = e.ZZZToonOther, nil end
		attach(e)
	end
end

local drawnBy
function drawnBy(ent, f)
	f = f or ent.RenderOverride
	if not f then return "the game" end
	if f == renderOverride then return "ZZZToon" .. (ent.ZZZToonOther and " inside " .. drawnBy(ent, ent.ZZZToonOther) or "") end
	local at = debug.getinfo(f, "S")
	return at.short_src .. ":" .. at.linedefined
end

local function setAdded(ent, on)
	local mdl = ent:GetModel():lower()
	setEntry(mdl, on or nil)
	if on and not getInfo(ent) then
		setEntry(mdl, nil)
		say(mdl .. " has no materials that work with ZZZToon")
	else
		say(mdl .. (on and " added to ZZZToon" or " removed from ZZZToon"))
		if on and not ent:IsPlayer() and ent.RenderOverride and ent.RenderOverride ~= renderOverride then
			say("This one stays as it is, because another addon draws it: " .. drawnBy(ent))
		end
	end
end

concommand.Add("zzztoon_add", function()
	local ply = LocalPlayer()
	setAdded(ply, not added[ply:GetModel():lower()])
end, nil, "Turn toon shading on or off for your current player model")

concommand.Add("zzztoon_debug", function()
	local ent = LocalPlayer():GetEyeTrace().Entity
	if not IsValid(ent) then say("look at a character first") return end
	local mdl = ent:GetModel() or "none"
	local info = getInfo(ent)
	local parts = 0
	if info then for i = 0, info.count - 1 do if info[i] then parts = parts + 1 end end end
	say("class " .. ent:GetClass() .. ", model " .. mdl)
	say("ticked " .. tostring(added[mdl:lower()] ~= nil) .. (info and not info.generic and " (not needed, it has prepared materials)" or "") .. ", enabled " .. tostring(cvEnable:GetBool())
		.. ", toon parts " .. parts .. " of " .. #(ent:GetMaterials() or {}))
	if info and info.heavy then say("very detailed model, skinned on the graphics card: no eyes through hair") end
	if info then say("skinned on the " .. ((info.heavy or cvGpu:GetBool()) and "graphics card" or "processor") .. ", outline stops at " .. math.Round(math.min(cvOutlineDist:GetFloat(), outlineLimit)) .. " units") end
	if info and info.partial then say("more than " .. MAX_SLOTS .. " materials: the rest keep their look, and there are no outlines") end
	say("drawn by " .. drawnBy(ent) .. ", frames since ZZZToon drew it " .. (ent.ZZZToonDrawn and FrameNumber() - ent.ZZZToonDrawn or "never"))
	say("material override '" .. ent:GetMaterial() .. "', head bone " .. tostring(ent:LookupBone("ValveBiped.Bip01_Head1")))
end, nil, "Look at a character that isn't shaded and run this to see why")

properties.Add("zzztoon", {
	MenuLabel = "ZZZToon shading",
	Type = "toggle",
	Order = 1700,
	Filter = function(_, ent)
		return IsValid(ent) and ent:GetModel() ~= nil and ent:LookupBone("ValveBiped.Bip01_Head1") ~= nil
	end,
	Checked = function(_, ent) return added[ent:GetModel():lower()] ~= nil end,
	Action = function(_, ent) setAdded(ent, not added[ent:GetModel():lower()]) end
})

---------------------------------------------------------------- material menu

local KINDS = {
	{ "body", "Clothes / body" }, { "skin", "Skin" }, { "hair", "Hair" }, { "face", "Face" }, { "metal", "Metal" },
	{ "original", "Keep original look" }
}
local KIND_LABEL = {}
for _, k in ipairs(KINDS) do KIND_LABEL[k[1]] = k[2] end

local MARK = "zzztoon_mark"
CreateMaterial(MARK, "UnlitGeneric", { ["$basetexture"] = "vgui/white", ["$color"] = "[1 0.1 0.7]", ["$model"] = 1, ["$nocull"] = 1 })

local menu
local function openMenu(ent)
	if IsValid(menu) then menu:Remove() end
	local current = getInfo(ent)
	if current and not current.generic then
		say("This model has its own prepared materials, so there is nothing to pick")
		return
	end
	local mdl = ent:GetModel():lower()
	local paths = {}
	for i, path in ipairs(ent:GetMaterials() or {}) do paths[i] = path:gsub("\\", "/"):lower() end

	local frame = vgui.Create("DFrame")
	menu = frame
	menu:SetTitle("ZZZToon materials: " .. mdl:match("[^/]*$"))
	menu:SetSize(math.min(860, ScrW()), math.min(600, ScrH()))
	menu:SetSizable(true)
	menu:Center()
	menu:MakePopup()

	-- Preview in the original materials. Drag turns it, the wheel zooms.
	local view = vgui.Create("DModelPanel", menu)
	view:Dock(LEFT)
	view:SetWide(380)
	view:SetModel(mdl)
	local yaw, zoom = 0, 1
	local mins, maxs = Vector(-16, -16, 0), Vector(16, 16, 72)
	if IsValid(view.Entity) then
		view.Entity.ZZZToonSkip = true -- the preview keeps the original materials
		mins, maxs = view.Entity:GetRenderBounds()
	end
	local height = math.max(maxs.z - mins.z, 1)
	local function aim()
		-- Zooming in moves towards the head
		local look = Vector(0, 0, mins.z + height * Lerp(zoom, 0.88, 0.5))
		view:SetFOV(Lerp(zoom, 10, 34))
		view:SetLookAt(look)
		view:SetCamPos(look + Vector(height * 1.35, 0, 0))
	end
	aim()
	function view:DragMousePress() self.dragX = input.GetCursorPos() end
	function view:DragMouseRelease() self.dragX = nil end
	function view:OnMouseWheeled(delta)
		zoom = math.Clamp(zoom - delta * 0.1, 0, 1)
		aim()
		return true
	end
	function view:LayoutEntity(e)
		if self.dragX then
			local x = input.GetCursorPos()
			yaw = yaw + (x - self.dragX) * 0.5
			self.dragX = x
		end
		e:SetAngles(Angle(0, yaw, 0))
	end
	local marked
	local function mark(slot)
		if slot == marked or not IsValid(view.Entity) then return end
		if marked then view.Entity:SetSubMaterial(marked, "") end
		if slot then view.Entity:SetSubMaterial(slot, "!" .. MARK) end
		marked = slot
	end

	local side = vgui.Create("DPanel", menu)
	side:Dock(FILL)
	side:DockMargin(6, 0, 0, 0)
	side:SetPaintBackground(false)

	local on = vgui.Create("DCheckBoxLabel", side)
	on:Dock(TOP)
	on:DockMargin(0, 4, 0, 6)
	on:SetText("Toon shading for this model")
	on:SetChecked(added[mdl] ~= nil)

	local help = vgui.Create("DLabel", side)
	help:Dock(TOP)
	help:DockMargin(0, 0, 0, 6)
	help:SetWrap(true)
	help:SetAutoStretchVertical(true)
	help:SetText("Point at a material to light it up in the preview. Pick Face for everything that moves with expressions.")

	local reset = vgui.Create("DButton", side)
	reset:Dock(BOTTOM)
	reset:DockMargin(0, 6, 0, 0)
	reset:SetText("Set all to automatic")

	local picks = istable(added[mdl]) and table.Copy(added[mdl]) or {}
	local function save()
		setEntry(mdl, table.Copy(picks))
		on:SetChecked(true)
	end
	function on:OnChange(checked) setEntry(mdl, checked and table.Copy(picks) or nil) end

	local list = vgui.Create("DScrollPanel", side)
	list:Dock(FILL)
	local rows, combos = {}, {}
	for i, path in ipairs(paths) do
		local row = vgui.Create("DPanel", list)
		row:Dock(TOP)
		row:DockMargin(0, 0, 4, 4)
		row:DockPadding(8, 3, 4, 3)
		row:SetTall(30)
		if i <= MAX_SLOTS then rows[i - 1] = row end

		local works = i <= MAX_SLOTS and readSource(path) ~= nil
		if works then
			local combo = vgui.Create("DComboBox", row)
			combo:Dock(RIGHT)
			combo:SetWide(190)
			combo:SetSortItems(false)
			combo:AddChoice("Automatic: " .. KIND_LABEL[kindOf(path) or "original"], "auto", picks[path] == nil)
			for _, k in ipairs(KINDS) do combo:AddChoice(k[2], k[1], picks[path] == k[1]) end
			function combo:OnSelect(_, _, kind)
				picks[path] = kind ~= "auto" and kind or nil
				if not frame.resetting then save() end
			end
			combos[#combos + 1] = combo
		else
			local note = vgui.Create("DLabel", row)
			note:Dock(RIGHT)
			note:SetWide(190)
			note:SetDark(true)
			note:SetText("Can't be changed")
			note:SetMouseInputEnabled(true)
			note:SetTooltip(i > MAX_SLOTS and "The game can only replace the first " .. MAX_SLOTS .. " materials of a model."
				or "See-through, or uses a special shader. It keeps its original look.")
		end

		local name = vgui.Create("DLabel", row)
		name:Dock(FILL)
		name:SetDark(true)
		name:SetText(path:match("[^/]*$"))
		name:SetMouseInputEnabled(true)
		name:SetTooltip(path)
	end

	function reset:DoClick()
		frame.resetting = true
		for _, combo in ipairs(combos) do combo:ChooseOptionID(1) end
		frame.resetting = nil
		if added[mdl] then save() end
	end
	function frame:OnRemove()
		if menu == self then menu = nil end
	end
	function side:Think()
		for slot, row in pairs(rows) do
			if row:IsHovered() or row:IsChildHovered() then return mark(slot) end
		end
		mark(nil)
	end
end

concommand.Add("zzztoon_menu", function() openMenu(LocalPlayer()) end, nil, "Pick which materials of your current player model are face, hair, skin and so on")

properties.Add("zzztoon_materials", {
	MenuLabel = "ZZZToon materials...",
	Order = 1701,
	MenuIcon = "icon16/palette.png",
	Filter = function(_, ent)
		return IsValid(ent) and ent:GetModel() ~= nil and ent:LookupBone("ValveBiped.Bip01_Head1") ~= nil
	end,
	Action = function(_, ent) openMenu(ent) end
})

---------------------------------------------------------------- self test

-- Puts a citizen with a built-in five-colour test material where you look. Run it again to remove it.
local testEnt
concommand.Add("zzztoon_test", function()
	if IsValid(testEnt) then testEnt:Remove() testEnt = nil return end
	testEnt = ClientsideModel("models/Humans/Group01/Female_01.mdl")
	if not IsValid(testEnt) then return end
	local ply = LocalPlayer()
	testEnt:SetPos(ply:GetEyeTrace().HitPos)
	testEnt:SetAngles(Angle(0, ply:EyeAngles().y + 180, 0))
	local info = newInfo(#testEnt:GetMaterials())
	for i = 0, info.count - 1 do
		info.base[i] = Material("models/zzztoon/test")
		prepare(info, i, "models/zzztoon/test")
	end
	testEnt.ZZZToonInfo = info
	testEnt.RenderOverride = renderOverride
end)

---------------------------------------------------------------- benchmark

-- Measures what each part costs in the scene you are looking at. Frame rates from different sessions can't be compared, as the
-- rest of the game changes them too, so this goes through all settings in a row, a few times.
local FULL = 5 -- the setting whose draws are listed
local BENCH = {
	{ "off", { enable = 0 } },
	{ "toon materials only", { enable = 1, outline = 0, eyes_through_hair = 0, gpu_skinning = 1 } },
	{ "toon materials only, processor skinning", { enable = 1, outline = 0, eyes_through_hair = 0, gpu_skinning = 0 } },
	{ "+ outline", { enable = 1, outline = 1, eyes_through_hair = 0, gpu_skinning = 1 } },
	{ "+ outline and eyes through hair", { enable = 1, outline = 1, eyes_through_hair = 0.6, gpu_skinning = 1 } },
	{ "+ outline and eyes, processor skinning", { enable = 1, outline = 1, eyes_through_hair = 0.6, gpu_skinning = 0 } }
}
local BENCH_CVARS = { enable = cvEnable, outline = cvOutline, eyes_through_hair = cvSee, gpu_skinning = cvGpu }
local ROUNDS, SETTLE, MEASURE = 4, 1, 1.5
local bench

local function newCount() return { stats = {}, frames = 0, views = {} } end

local function startCounting(count)
	counting = count
	hook.Add("PreDrawOpaqueRenderables", "ZZZToonCount", function(_, sky, sky3d)
		if sky or sky3d then return end
		local view, target = render.GetViewSetup(), targetName()
		local name = string.format("%s %dx%d", target == "" and "screen" or target, view.width, view.height)
		count.views[name] = (count.views[name] or 0) + 1
	end)
	hook.Add("PreRender", "ZZZToonCount", function() count.frames = count.frames + 1 end)
end

local function stopCounting()
	counting = nil
	hook.Remove("PreDrawOpaqueRenderables", "ZZZToonCount")
	hook.Remove("PreRender", "ZZZToonCount")
end

local function reportCount(count)
	local frames = math.max(count.frames, 1)
	say("views per frame:")
	for name, n in SortedPairs(count.views) do say(string.format("  %s: %.1f", name, n / frames)) end
	local list = {}
	for ent, kinds in pairs(count.stats) do
		local total = 0
		for _, n in pairs(kinds) do total = total + n end
		local name = IsValid(ent) and ent:GetClass() .. " " .. (ent:GetModel() or ""):match("[^/]*$") or "removed"
		list[#list + 1] = { total = total, name = name, kinds = kinds }
	end
	table.sort(list, function(x, y) return x.total > y.total end)
	say("draws per frame of " .. #list .. " characters:")
	for i = 1, math.min(#list, 10) do
		say("  " .. list[i].name)
		for kind, n in SortedPairs(list[i].kinds) do say(string.format("    %.1f %s", n / frames, kind)) end
	end
end

local function stopBench()
	if not bench then return end
	for name, value in pairs(bench.saved) do BENCH_CVARS[name]:SetString(value) end
	bench = nil
	stopCounting()
	hook.Remove("PreRender", "ZZZToonBench")
	hook.Remove("ShutDown", "ZZZToonBench")
end

-- Single slow frames come from elsewhere and would spoil an average
local function median(t)
	table.sort(t)
	return t[math.ceil(#t / 2)] or 0
end

local function reportBench(b)
	local off
	for i, row in ipairs(BENCH) do
		local rounds = b.times[i]
		local low, high = math.huge, 0
		for _, ms in ipairs(rounds) do low, high = math.min(low, ms), math.max(high, ms) end
		local ms = median(rounds)
		off = off or ms
		say(string.format("%s: %.2f ms (%.0f fps), %+.2f ms, rounds %.2f to %.2f", row[1], ms, 1000 / ms, ms - off, low, high))
	end
	say("with everything on:")
	reportCount(b.count)
end

local function benchStep()
	local b, now = bench, SysTime()
	if b.start then
		if now < b.start then return end
		if not b.last then
			b.last, b.stop, b.frames = now, now + MEASURE, {}
			if b.at == FULL then startCounting(b.count) end
			return
		end
		b.frames[#b.frames + 1] = (now - b.last) * 1000
		b.last = now
		if now < b.stop then return end
		stopCounting()
		table.insert(b.times[b.at], median(b.frames))
	end

	b.step = b.step + 1
	if b.step > #BENCH * ROUNDS then
		stopBench()
		reportBench(b)
		return
	end
	b.at = (b.step - 1) % #BENCH + 1
	for name, value in pairs(BENCH[b.at][2]) do BENCH_CVARS[name]:SetString(tostring(value)) end
	b.start, b.last = now + SETTLE, nil
end

concommand.Add("zzztoon_bench", function()
	if bench then stopBench() say("stopped") return end
	bench = { step = 0, saved = {}, times = {}, count = newCount() }
	for name, cv in pairs(BENCH_CVARS) do bench.saved[name] = cv:GetString() end
	for i = 1, #BENCH do bench.times[i] = {} end
	say("measuring for " .. #BENCH * ROUNDS * (SETTLE + MEASURE) .. " seconds. Look at your characters, close the console and don't move.")
	hook.Add("PreRender", "ZZZToonBench", benchStep)
	hook.Add("ShutDown", "ZZZToonBench", stopBench) -- the settings are saved when the game closes
end, nil, "Measure what each part of ZZZToon costs in the scene you are looking at")

concommand.Add("zzztoon_draws", function()
	if counting or bench then say("already measuring") return end
	local count = newCount()
	startCounting(count)
	timer.Simple(2, function()
		if counting ~= count then return end
		stopCounting()
		reportCount(count)
	end)
end, nil, "List how often each character is drawn per frame, and by what")
