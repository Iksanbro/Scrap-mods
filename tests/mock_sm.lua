-- Минимальная имитация API Scrap Mechanic для офлайн-тестов RaidSafeZone.
-- Моделирует рельеф, воду (isPointInLiquid), ограничитель мира (limiter),
-- незагруженные клетки (луч ничего не находит), постройки (тела с AABB),
-- грядки (harvestables), навигационную сетку и поиск пути, создание юнитов.

local M = {}

-- ---------------------------------------------------------------- Vec3
local Vec3 = {}
Vec3.__index = Vec3

local function vec3( x, y, z )
	return setmetatable( { x = x or 0, y = y or 0, z = z or 0 }, Vec3 )
end

Vec3.__add = function( a, b ) return vec3( a.x + b.x, a.y + b.y, a.z + b.z ) end
Vec3.__sub = function( a, b ) return vec3( a.x - b.x, a.y - b.y, a.z - b.z ) end
Vec3.__mul = function( a, b )
	if type( a ) == "number" then a, b = b, a end
	return vec3( a.x * b, a.y * b, a.z * b )
end
Vec3.__div = function( a, b ) return vec3( a.x / b, a.y / b, a.z / b ) end
Vec3.__eq = function( a, b ) return a.x == b.x and a.y == b.y and a.z == b.z end
Vec3.__tostring = function( a ) return string.format( "{%.2f, %.2f, %.2f}", a.x, a.y, a.z ) end
function Vec3:length() return math.sqrt( self.x * self.x + self.y * self.y + self.z * self.z ) end
function Vec3:length2() return self.x * self.x + self.y * self.y + self.z * self.z end
function Vec3:rotateZ( a )
	local c, s = math.cos( a ), math.sin( a )
	return vec3( self.x * c - self.y * s, self.x * s + self.y * c, self.z )
end
function Vec3:safeNormalize( fallback )
	local l = self:length()
	if l < 1e-6 then return fallback end
	return vec3( self.x / l, self.y / l, self.z / l )
end
function Vec3:cross( b )
	return vec3( self.y * b.z - self.z * b.y, self.z * b.x - self.x * b.z, self.x * b.y - self.y * b.x )
end
function Vec3:dot( b ) return self.x * b.x + self.y * b.y + self.z * b.z end
-- поворот вокруг оси (формула Родрига)
function Vec3:rotate( angle, axis )
	local k = axis:safeNormalize( vec3( 0, 0, 1 ) )
	local c, s = math.cos( angle ), math.sin( angle )
	local kv = k:cross( self )
	local kd = k:dot( self )
	return vec3(
		self.x * c + kv.x * s + k.x * kd * ( 1 - c ),
		self.y * c + kv.y * s + k.y * kd * ( 1 - c ),
		self.z * c + kv.z * s + k.z * kd * ( 1 - c ) )
end

-- ---------------------------------------------------------------- Uuid
local Uuid = {}
Uuid.__index = Uuid
Uuid.__tostring = function( u ) return u.value end
Uuid.__eq = function( a, b ) return a.value == b.value end
local function uuid( s ) return setmetatable( { value = string.lower( s ) }, Uuid ) end

-- ---------------------------------------------------------------- World state
M.state = {}

function M.reset()
	M.state = {
		tick = 1000,
		terrainHeight = function( x, y ) return 0 end,
		waterAreas = {},     -- { x, y, r, minR, level } — вода до высоты level
		limiterAreas = {},   -- { x, y, r, z }
		holes = {},          -- { x, y, r, minR } — незагруженные клетки: луч ничего не находит
		noNavmesh = {},      -- { x, y, r } — нет навигационной сетки
		bodies = {},         -- { min = vec3, max = vec3, world = ... }
		harvestables = {},   -- [cellKey] = { harvestable... }
		units = {},          -- созданные юниты
		events = {},         -- sm.event.sendToGame / sendToWorld
		chatBindings = {},
		chatMessages = {},
		effects = {},
		raycasts = 0,
		cellCalls = 0,
		pathCalls = 0,
		nextId = 1,
	}
end

local function cellKey( cx, cy ) return cx .. ":" .. cy end

function M.addHarvestable( uuidString, pos )
	local cx, cy = math.floor( pos.x / 64 ), math.floor( pos.y / 64 )
	local key = cellKey( cx, cy )
	M.state.harvestables[key] = M.state.harvestables[key] or {}
	local h = { uuid = uuid( uuidString ), worldPosition = pos, id = M.state.nextId }
	M.state.nextId = M.state.nextId + 1
	function h:getUuid() return self.uuid end
	function h:getPosition() return self.worldPosition end
	table.insert( M.state.harvestables[key], h )
	return h
end

function M.addBody( minV, maxV, world )
	local body = { min = minV, max = maxV, world = world or M.overworldWorld }
	function body:getWorldAabb() return self.min, self.max end
	function body:getWorld() return self.world end
	function body:getShapes() return {} end
	table.insert( M.state.bodies, body )
	return body
end

local function inCircle( list, x, y )
	for _, c in ipairs( list ) do
		local dx, dy = x - c.x, y - c.y
		local d2 = dx * dx + dy * dy
		if d2 <= c.r * c.r and ( c.minR == nil or d2 >= c.minR * c.minR ) then
			return c
		end
	end
	return nil
end

local function ground( x, y ) return M.state.terrainHeight( x, y ) end

local function isPointInLiquid( p )
	local water = inCircle( M.state.waterAreas, p.x, p.y )
	return water ~= nil and p.z < ( water.level or 2 )
end

local function bodyAt( x, y, z )
	for _, body in ipairs( M.state.bodies ) do
		if x >= body.min.x and x <= body.max.x and y >= body.min.y and y <= body.max.y and body.max.z > z + 0.5 then
			return body
		end
	end
	return nil
end

-- Узел пути: как PathNode игры (toNode:getPosition())
local function pathStep( pos )
	return { toNode = { getPosition = function() return pos end } }
end

-- ---------------------------------------------------------------- sm API
function M.install()
	M.reset()
	M.overworldWorld = { id = 1, name = "overworld" }

	sm = {}
	sm.isHost = true
	sm.vec3 = { new = vec3, zero = function() return vec3( 0, 0, 0 ) end }
	sm.uuid = { new = uuid }
	sm.exists = function( obj ) return obj ~= nil end

	sm.game = {
		getCurrentTick = function() return M.state.tick end,
		bindChatCommand = function( cmd, params, callback, help )
			table.insert( M.state.chatBindings, { cmd = cmd, params = params, callback = callback, help = help } )
		end,
	}

	local WATER_BIT = 64
	sm.physics = {
		filter = { all = -1, default = 31, terrainSurface = 1, terrainAsset = 2, harvestable = 4, staticBody = 8, dynamicBody = 16, waterArea = WATER_BIT },
		raycast = function( from, to, ignore, mask, world )
			M.state.raycasts = M.state.raycasts + 1
			M.state.lastRaycastMask = mask
			local x, y = from.x, from.y
			if inCircle( M.state.holes, x, y ) then
				return false, nil
			end
			-- самое высокое препятствие на луче
			local best = nil
			local g = ground( x, y )
			if g <= from.z and g >= to.z then
				best = { type = "terrainSurface", z = g }
			end
			local water = inCircle( M.state.waterAreas, x, y )
			local hitsWater = mask == -1 or ( type( mask ) == "number" and mask >= WATER_BIT and math.floor( mask / WATER_BIT ) % 2 == 1 )
			if water and hitsWater and ( water.level or 2 ) <= from.z and ( best == nil or ( water.level or 2 ) > best.z ) then
				best = { type = "areaTrigger", z = water.level or 2 }
			end
			local limiter = inCircle( M.state.limiterAreas, x, y )
			if limiter and limiter.z <= from.z and ( best == nil or limiter.z > best.z ) then
				best = { type = "limiter", z = limiter.z }
			end
			for _, body in ipairs( M.state.bodies ) do
				if x >= body.min.x and x <= body.max.x and y >= body.min.y and y <= body.max.y and body.max.z <= from.z then
					if best == nil or body.max.z > best.z then
						best = { type = "body", z = body.max.z }
					end
				end
			end
			if best == nil then
				return false, nil
			end
			local result = { type = best.type, pointWorld = vec3( x, y, best.z ) }
			function result:getTerrainAssetMaterialName() return "grass" end
			return true, result
		end,
		-- проверка «скалы» в CreateRaidPath: в имитации скал-ассетов нет
		spherecast = function() return false, nil end,
		isPointInLiquid = function( p, world ) return isPointInLiquid( p ) end,
	}

	-- Навигационная сетка: везде на суше, кроме noNavmesh, воды, дыр и построек
	local function walkable( x, y )
		if inCircle( M.state.holes, x, y ) or inCircle( M.state.noNavmesh, x, y ) then
			return false
		end
		local g = ground( x, y )
		if isPointInLiquid( vec3( x, y, g ) ) then
			return false
		end
		return bodyAt( x, y, g ) == nil
	end
	M.walkable = walkable

	sm.pathfinder = {
		constrainPointToNavMesh = function( world, p, abilities )
			if not walkable( p.x, p.y ) then
				return p, false
			end
			return vec3( p.x, p.y, ground( p.x, p.y ) ), true
		end,
		-- Прямая от from к to шагами по 1 м; путь обрывается у стены, воды, дыры или обрыва (> 2 м на метр)
		getWorldPath = function( world, from, to, abilities )
			M.state.pathCalls = M.state.pathCalls + 1
			local dx, dy = to.x - from.x, to.y - from.y
			local dist = math.sqrt( dx * dx + dy * dy )
			if dist < 0.01 or not walkable( from.x, from.y ) then
				return {}
			end
			local ux, uy = dx / dist, dy / dist
			local steps = math.floor( dist )
			local nodes = {}
			local z = ground( from.x, from.y )
			local travelled, lastNode = 0, 0
			for s = 1, steps do
				local nx, ny = from.x + ux * s, from.y + uy * s
				local nz = ground( nx, ny )
				if not walkable( nx, ny ) or math.abs( nz - z ) > 2 then
					break
				end
				z = nz
				travelled = s
				if s - lastNode >= 4 then
					nodes[#nodes + 1] = pathStep( vec3( nx, ny, nz ) )
					lastNode = s
				end
			end
			if travelled == steps then
				nodes[#nodes + 1] = pathStep( vec3( to.x, to.y, ground( to.x, to.y ) ) )
			elseif travelled > lastNode then
				nodes[#nodes + 1] = pathStep( vec3( from.x + ux * travelled, from.y + uy * travelled, z ) )
			end
			return nodes
		end,
	}

	-- getHarvestables( x, y ) без size возвращает всё, size 0 — то же, остальные размеры пусты
	sm.cell = {
		getHarvestables = function( cx, cy, size )
			M.state.cellCalls = M.state.cellCalls + 1
			if size ~= nil and size ~= 0 then
				return {}
			end
			return M.state.harvestables[cellKey( cx, cy )] or {}
		end,
	}

	sm.body = {
		getAllBodies = function() return M.state.bodies end,
	}

	sm.unit = {
		createUnit = function( unitUuid, pos, yaw, params )
			local unit = { uuid = unitUuid, pos = pos, yaw = yaw, params = params, id = M.state.nextId }
			M.state.nextId = M.state.nextId + 1
			table.insert( M.state.units, unit )
			return unit
		end,
	}

	sm.event = {
		sendToGame = function( name, params ) table.insert( M.state.events, { target = "game", name = name, params = params } ) end,
		sendToWorld = function( world, name, params ) table.insert( M.state.events, { target = "world", world = world, name = name, params = params } ) end,
	}

	sm.gui = {
		chatMessage = function( msg ) table.insert( M.state.chatMessages, msg ) end,
	}

	sm.effect = {
		createEffect = function( name )
			local e = { name = name, params = {}, started = false, destroyed = false }
			function e:setParameter( k, v ) self.params[k] = v end
			function e:setScale( v ) self.scale = v end
			function e:setPosition( v ) self.pos = v end
			function e:start() self.started = true end
			function e:stop() self.started = false end
			function e:destroy() self.destroyed = true end
			table.insert( M.state.effects, e )
			return e
		end,
	}

	-- SM-подобная функция class()
	class = function( base )
		local c = {}
		if base then
			setmetatable( c, { __index = base } )
		end
		return c
	end
end

-- ---------------------------------------------------------------- песочница
-- Стандартные функции Lua, которых нет (или может не быть) в песочнице
-- Scrap Mechanic. rawget проверен в игре 1.0.7a: «attempt to call global
-- 'rawget' (a nil value)». Остальные ванильные скрипты не используют, поэтому
-- мод тоже не должен на них опираться.
M.GAME_HIDDEN_GLOBALS = {
	rawget = true, rawset = true, rawequal = true,
	setmetatable = true, getmetatable = true, setfenv = true, getfenv = true,
	load = true, loadstring = true, loadfile = true, require = true, module = true,
	collectgarbage = true, newproxy = true, gcinfo = true,
	debug = true, io = true, package = true,
}

-- Окружение как в игре: чтение глобальных идёт в _G (кроме скрытых),
-- запись тоже в _G, чтобы тесты видели RaidSafeZone и перехваты.
function M.gameEnv()
	local realG = _G
	local gameOs = { clock = os.clock }
	return setmetatable( {}, {
		__index = function( _, key )
			if M.GAME_HIDDEN_GLOBALS[key] then
				return nil
			end
			if key == "os" then
				return gameOs
			end
			if key == "_G" then
				return realG
			end
			return realG[key]
		end,
		__newindex = function( _, key, value )
			realG[key] = value
		end,
	} )
end

-- dofile, но файл исполняется в окружении игры (без rawget и т. п.)
function M.dofileGame( path )
	local chunk = assert( loadfile( path ) )
	setfenv( chunk, M.gameEnv() )
	return chunk()
end

M.vec3 = vec3
M.uuid = uuid
M.ground = ground
M.isPointInLiquid = isPointInLiquid
return M
