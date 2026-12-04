-- Минимальная имитация API Scrap Mechanic для офлайн-тестов RaidSafeZone.
-- Моделирует рельеф, воду (areaTrigger), ограничитель мира (limiter),
-- постройки (тела с AABB), грядки (harvestables) и создание юнитов.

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
		waterAreas = {},     -- { x, y, r }
		limiterAreas = {},   -- { x, y, r, z }
		holes = {},          -- { x, y, r } — луч ничего не находит (незагруженная клетка)
		bodies = {},         -- { min = vec3, max = vec3, world = ... }
		harvestables = {},   -- [cellKey] = { harvestable... }
		units = {},          -- созданные юниты
		events = {},         -- sm.event.sendToGame / sendToWorld
		chatBindings = {},
		chatMessages = {},
		effects = {},
		raycasts = 0,
		cellCalls = 0,
	}
end

local function cellKey( cx, cy ) return cx .. ":" .. cy end

function M.addHarvestable( uuidString, pos )
	local cx, cy = math.floor( pos.x / 64 ), math.floor( pos.y / 64 )
	local key = cellKey( cx, cy )
	M.state.harvestables[key] = M.state.harvestables[key] or {}
	local h = { uuid = uuid( uuidString ), pos = pos }
	function h:getUuid() return self.uuid end
	function h:getPosition() return self.pos end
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
		if dx * dx + dy * dy <= c.r * c.r then
			return c
		end
	end
	return nil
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

	sm.physics = {
		filter = { all = -1 },
		raycast = function( from, to, ignore, mask )
			M.state.raycasts = M.state.raycasts + 1
			local x, y = from.x, from.y
			if inCircle( M.state.holes, x, y ) then
				return false, nil
			end
			-- самое высокое препятствие на луче
			local best = nil
			local ground = M.state.terrainHeight( x, y )
			if ground <= from.z and ground >= to.z then
				best = { type = "terrainSurface", z = ground }
			end
			local water = inCircle( M.state.waterAreas, x, y )
			if water and ( ground + 2 ) <= from.z and ( best == nil or ground + 2 > best.z ) then
				best = { type = "areaTrigger", z = ground + 2 }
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
			return true, { type = best.type, pointWorld = vec3( x, y, best.z ) }
		end,
	}

	sm.cell = {
		getHarvestables = function( cx, cy, size )
			M.state.cellCalls = M.state.cellCalls + 1
			if size ~= 0 then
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
			local unit = { uuid = unitUuid, pos = pos, yaw = yaw, params = params }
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

M.vec3 = vec3
M.uuid = uuid
return M
