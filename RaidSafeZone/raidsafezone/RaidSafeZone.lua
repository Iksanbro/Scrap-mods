-- =====================================================================
--  RaidSafeZone — безопасная зона вокруг грядок для рейдов
--  Scrap Mechanic (Survival). Серверная логика работает у хоста.
--
--  Что делает:
--   * заменяет Overworld.sv_e_spawnRaiders: боты рейда никогда не
--     появляются ближе safeRadius к любой грядке или растению;
--   * исправляет спавн: точка ищется кольцами с расширением наружу,
--     отбрасываются вода, постройки, "limiter" (падение с неба у края
--     мира) и слишком большие перепады высот; бот больше не теряется
--     молча после 32 неудачных попыток;
--   * страховка sm.unit.createUnit: рейдер, созданный в зоне любым
--     другим кодом, переносится за её пределы;
--   * чат-команда /raidzone для настройки и визуализации зоны.
--
--  Файл подключается строками, которые установщик добавляет в конец
--  Overworld.lua и SurvivalGame.lua. Повторная загрузка безопасна.
-- =====================================================================

RaidSafeZone = RaidSafeZone or {}
local RSZ = RaidSafeZone

RSZ.VERSION = "1.0.0"
RSZ.TAG = "[RaidSafeZone]"
RSZ.CHAT_TAG = "#ffb000[RaidSafeZone]#ffffff "

-- Ванильные значения рейда (Overworld.sv_e_spawnRaiders)
local RAIDER_LIFETIME_TICKS = 40 * 60 * 5 -- деспавн через 5 минут
local RAY_HALF_HEIGHT = 128
local CELL_SIZE = 64
local HARVESTABLE_SIZES = { 0, 1 } -- tiny и small: грядки и урожай

-- Значения по умолчанию (перекрываются RaidSafeZoneConfig и командой /raidzone)
RSZ.DEFAULTS = {
	enabled = true,
	safeRadius = 40,
	minSpawnDistance = 50,
	maxSpawnDistance = 80,
	expandStep = 16,
	maxSearchDistance = 200,
	attemptsPerRing = 24,
	structureMargin = 4,
	maxHeightDifference = 30,
	horizontalDistance = true,
	protectAttackCenter = true,
	allowLimiterSurface = false,
	guardCreateUnit = true,
	skipIfNoSafeSpot = true,
	onlyHostCanConfigure = true,
	notifyPlayers = true,
	logToConsole = true,
	extraFarmUuids = {},
}

-- Описание настроек, доступных через /raidzone <имя> <значение>
RSZ.SETTINGS = {
	{ key = "safeRadius", names = { "radius", "r", "радиус" }, kind = "number", min = 0, max = 256, desc = "радиус зоны вокруг грядок" },
	{ key = "minSpawnDistance", names = { "min", "мин" }, kind = "number", min = 0, max = 256, desc = "мин. дистанция спавна от фермы" },
	{ key = "maxSpawnDistance", names = { "max", "макс" }, kind = "number", min = 1, max = 384, desc = "макс. дистанция спавна от фермы" },
	{ key = "maxSearchDistance", names = { "limit", "лимит" }, kind = "number", min = 16, max = 512, desc = "предел расширения поиска" },
	{ key = "expandStep", names = { "step", "шаг" }, kind = "number", min = 4, max = 64, desc = "шаг расширения кольца" },
	{ key = "attemptsPerRing", names = { "attempts", "попытки" }, kind = "integer", min = 4, max = 128, desc = "попыток на кольцо" },
	{ key = "structureMargin", names = { "margin", "отступ" }, kind = "number", min = 0, max = 64, desc = "отступ от построек" },
	{ key = "maxHeightDifference", names = { "height", "высота" }, kind = "number", min = 0, max = 256, desc = "макс. перепад высот" },
	{ key = "notifyPlayers", names = { "notify", "уведомления" }, kind = "boolean", desc = "сообщения в чат" },
	{ key = "guardCreateUnit", names = { "guard", "страховка" }, kind = "boolean", desc = "страховка createUnit" },
	{ key = "skipIfNoSafeSpot", names = { "skip", "пропуск" }, kind = "boolean", desc = "не спавнить, если нет места" },
	{ key = "allowLimiterSurface", names = { "limiter" }, kind = "boolean", desc = "спавн на ограничителе мира" },
	{ key = "horizontalDistance", names = { "flat", "2d" }, kind = "boolean", desc = "горизонтальная дистанция" },
	{ key = "protectAttackCenter", names = { "center", "центр" }, kind = "boolean", desc = "защищать центр атаки" },
}

-- Грядки и урожай (hvs_plantables / hvs_soil из ванильной игры)
RSZ.FARM_UUIDS = {
	"b39349ae-9b7e-48e2-8e9d-6f9dc6472fd6", -- hvs_soil (грядка)
	"f68f163d-d4c1-448c-865d-4ebb2826b6ce", -- запущенная грядка
	"d3fdedca-7e1c-45cc-a1db-f0deee381a71", "80cd6e60-154f-46da-8f26-ff30f2961fa2", -- банан
	"bb600268-cd29-4715-babe-5fd02645eb1c", "9b031ec3-bc91-47b9-93fb-df79a8ef3026", -- черника
	"b1a17952-b6a2-436d-81e4-df8ffb552166", "133ae17a-c038-4a55-ab79-f40f6840ab2b", -- апельсин
	"1337f492-aa23-42d0-af7a-fae45b47e55f", "2cedbc23-92c5-4fba-8a08-ecbae23a28e5", -- ананас
	"6dd177f4-3312-4b1e-a986-4421b5e83bff", "18990ae9-62d1-41f7-aab9-5199b31e3e89", -- морковь
	"18efedc5-8706-4ecb-afd4-e9294d3f1052", "1a167796-8162-4990-97a7-b3810b3f94ca", -- свёкла
	"c6f80a93-5b16-45ef-a478-ca56a50f61ae", "534b13a0-3ec1-4558-a77a-cfccf6c3cb3e", -- томат
	"1675314b-0dfc-4d34-b854-0bdf0476221d", "b166b142-792a-4c8f-9d06-f277dab6dba6", -- брокколи
	"ec1cf82f-e8f3-4ca6-8e35-a4bdf0e8e259", "c42ad18d-797b-4196-ab79-86e222d8f767", -- картофель
	"779b5e09-7ce7-4a16-9817-02f5cb8e11f6", "4d923a91-0c98-40f9-ae3f-ef386362ab1c", -- хлопок
}

-- Маркер для визуализации (тот же голографический предпросмотр, что у мешка с почвой)
RSZ.MARKER_UUID = "42c8e4fc-0c38-4aa8-80ea-1835dd982d7c"

RSZ.cl = RSZ.cl or { effects = {}, timeLeft = 0 }
RSZ.random = RSZ.random or math.random

-- ---------------------------------------------------------------------
--  Журнал
-- ---------------------------------------------------------------------

function RSZ.log( ... )
	local cfgOk, cfg = pcall( RSZ.getConfig )
	if cfgOk and cfg and not cfg.logToConsole then
		return
	end
	print( RSZ.TAG, ... )
end

function RSZ.warn( ... )
	print( RSZ.TAG, "WARNING:", ... )
end

-- ---------------------------------------------------------------------
--  Настройки
-- ---------------------------------------------------------------------

local function findSetting( name )
	if type( name ) ~= "string" then
		return nil
	end
	local lname = string.lower( name )
	for _, setting in ipairs( RSZ.SETTINGS ) do
		if lname == string.lower( setting.key ) then
			return setting
		end
		for _, alias in ipairs( setting.names ) do
			if lname == alias then
				return setting
			end
		end
	end
	return nil
end
RSZ.findSetting = findSetting

local function getSettingMeta( key )
	for _, setting in ipairs( RSZ.SETTINGS ) do
		if setting.key == key then
			return setting
		end
	end
	return nil
end

function RSZ.parseBool( value )
	if type( value ) == "boolean" then
		return value
	end
	if type( value ) == "number" then
		return value ~= 0
	end
	if type( value ) ~= "string" then
		return nil
	end
	local v = string.lower( value )
	if v == "on" or v == "true" or v == "1" or v == "yes" or v == "вкл" or v == "да" then
		return true
	elseif v == "off" or v == "false" or v == "0" or v == "no" or v == "выкл" or v == "нет" then
		return false
	end
	return nil
end

-- Приводит значение настройки к допустимому виду. Возвращает nil, если значение некорректно.
function RSZ.coerceSetting( setting, value )
	if setting.kind == "boolean" then
		return RSZ.parseBool( value )
	end
	local number = tonumber( value )
	if number == nil or number ~= number then -- nil или NaN
		return nil
	end
	if setting.kind == "integer" then
		number = math.floor( number + 0.5 )
	end
	if setting.min and number < setting.min then
		number = setting.min
	end
	if setting.max and number > setting.max then
		number = setting.max
	end
	return number
end

-- Проверяет типы/диапазоны и согласует связанные значения
function RSZ.sanitize( cfg )
	for key, default in pairs( RSZ.DEFAULTS ) do
		if type( cfg[key] ) ~= type( default ) then
			cfg[key] = default
		end
		local meta = getSettingMeta( key )
		if meta then
			local fixed = RSZ.coerceSetting( meta, cfg[key] )
			if fixed == nil then
				fixed = default
			end
			cfg[key] = fixed
		end
	end
	if cfg.maxSpawnDistance < cfg.minSpawnDistance then
		cfg.maxSpawnDistance = cfg.minSpawnDistance
	end
	if cfg.maxSearchDistance < cfg.maxSpawnDistance then
		cfg.maxSearchDistance = cfg.maxSpawnDistance
	end
	return cfg
end

-- Переопределения, сохранённые в сейве (через UnitManager.saved)
function RSZ.getOverrides()
	if g_unitManager and type( g_unitManager.saved ) == "table" then
		local overrides = g_unitManager.saved.raidSafeZone
		if type( overrides ) == "table" then
			return overrides
		end
		return {}
	end
	RSZ._localOverrides = RSZ._localOverrides or {}
	return RSZ._localOverrides
end

-- Возвращает true, если значение сохранено в сейве
function RSZ.setOverride( key, value )
	if g_unitManager and type( g_unitManager.saved ) == "table" then
		if type( g_unitManager.saved.raidSafeZone ) ~= "table" then
			g_unitManager.saved.raidSafeZone = {}
		end
		g_unitManager.saved.raidSafeZone[key] = value
		local ok = pcall( function() g_unitManager:sv_save() end )
		return ok
	end
	RSZ._localOverrides = RSZ._localOverrides or {}
	RSZ._localOverrides[key] = value
	return false
end

function RSZ.clearOverrides()
	if g_unitManager and type( g_unitManager.saved ) == "table" then
		g_unitManager.saved.raidSafeZone = nil
		pcall( function() g_unitManager:sv_save() end )
	end
	RSZ._localOverrides = {}
end

function RSZ.getConfig()
	local cfg = {}
	for key, value in pairs( RSZ.DEFAULTS ) do
		cfg[key] = value
	end
	if type( RaidSafeZoneConfig ) == "table" then
		for key, value in pairs( RaidSafeZoneConfig ) do
			if RSZ.DEFAULTS[key] ~= nil then
				cfg[key] = value
			end
		end
	end
	for key, value in pairs( RSZ.getOverrides() ) do
		if RSZ.DEFAULTS[key] ~= nil then
			cfg[key] = value
		end
	end
	return RSZ.sanitize( cfg )
end

function RSZ.getFarmUuidSet( cfg )
	local set = {}
	for _, uuid in ipairs( RSZ.FARM_UUIDS ) do
		set[uuid] = true
	end
	if cfg and type( cfg.extraFarmUuids ) == "table" then
		for _, uuid in ipairs( cfg.extraFarmUuids ) do
			set[string.lower( tostring( uuid ) )] = true
		end
	end
	return set
end

-- ---------------------------------------------------------------------
--  Пространственная сетка точек ферм (быстрый поиск ближайшей грядки)
-- ---------------------------------------------------------------------

local function gridKey( gx, gy )
	return gx * 65536 + gy
end

function RSZ.newPointGrid( cellSize )
	return { size = math.max( cellSize or 8, 4 ), cells = {}, points = {}, count = 0 }
end

function RSZ.gridAdd( grid, x, y, z )
	local gx = math.floor( x / grid.size )
	local gy = math.floor( y / grid.size )
	local key = gridKey( gx, gy )
	local bucket = grid.cells[key]
	if bucket == nil then
		bucket = {}
		grid.cells[key] = bucket
	end
	local point = { x = x, y = y, z = z }
	bucket[#bucket + 1] = point
	grid.points[#grid.points + 1] = point
	grid.count = grid.count + 1
end

-- Ближайшая точка не дальше maxDist. Возвращает расстояние или nil.
function RSZ.gridNearest( grid, x, y, z, maxDist, horizontal )
	if grid.count == 0 then
		return nil
	end
	local size = grid.size
	local minGX = math.floor( ( x - maxDist ) / size )
	local maxGX = math.floor( ( x + maxDist ) / size )
	local minGY = math.floor( ( y - maxDist ) / size )
	local maxGY = math.floor( ( y + maxDist ) / size )
	local best2 = maxDist * maxDist
	local found = false
	for gx = minGX, maxGX do
		for gy = minGY, maxGY do
			local bucket = grid.cells[gridKey( gx, gy )]
			if bucket then
				for i = 1, #bucket do
					local p = bucket[i]
					local dx = p.x - x
					local dy = p.y - y
					local d2 = dx * dx + dy * dy
					if not horizontal then
						local dz = p.z - z
						d2 = d2 + dz * dz
					end
					if d2 < best2 or ( not found and d2 <= best2 ) then
						best2 = d2
						found = true
					end
				end
			end
		end
	end
	if found then
		return math.sqrt( best2 )
	end
	return nil
end

-- ---------------------------------------------------------------------
--  Сбор данных о мире
-- ---------------------------------------------------------------------

local function harvestableUuid( harvestable )
	return string.lower( tostring( harvestable:getUuid() ) )
end

local function harvestablePosition( harvestable )
	return harvestable:getPosition()
end

-- Все грядки/растения в радиусе radius (по горизонтали) от center
function RSZ.collectFarmPoints( center, radius, cfg )
	local set = RSZ.getFarmUuidSet( cfg )
	local grid = RSZ.newPointGrid( math.max( cfg.safeRadius, 8 ) )
	local minCX = math.floor( ( center.x - radius ) / CELL_SIZE )
	local maxCX = math.floor( ( center.x + radius ) / CELL_SIZE )
	local minCY = math.floor( ( center.y - radius ) / CELL_SIZE )
	local maxCY = math.floor( ( center.y + radius ) / CELL_SIZE )
	local radius2 = radius * radius
	for cx = minCX, maxCX do
		for cy = minCY, maxCY do
			for _, size in ipairs( HARVESTABLE_SIZES ) do
				local ok, list = pcall( sm.cell.getHarvestables, cx, cy, size )
				if ok and type( list ) == "table" then
					for _, harvestable in ipairs( list ) do
						local okUuid, uuid = pcall( harvestableUuid, harvestable )
						if okUuid and set[uuid] then
							local okPos, pos = pcall( harvestablePosition, harvestable )
							if okPos and pos then
								local dx = pos.x - center.x
								local dy = pos.y - center.y
								if dx * dx + dy * dy <= radius2 then
									RSZ.gridAdd( grid, pos.x, pos.y, pos.z )
								end
							end
						end
					end
				end
			end
		end
	end
	return grid
end

local function aabbFromShapes( body )
	local mnx, mny, mnz = math.huge, math.huge, math.huge
	local mxx, mxy, mxz = -math.huge, -math.huge, -math.huge
	local any = false
	for _, shape in ipairs( body:getShapes() ) do
		local p = shape.worldPosition
		local half = 0.5
		local okBox, box = pcall( function() return shape:getBoundingBox() end )
		if okBox and box then
			half = math.max( box.x, box.y, box.z ) * 0.5 + 0.125
		end
		mnx = math.min( mnx, p.x - half )
		mny = math.min( mny, p.y - half )
		mnz = math.min( mnz, p.z - half )
		mxx = math.max( mxx, p.x + half )
		mxy = math.max( mxy, p.y + half )
		mxz = math.max( mxz, p.z + half )
		any = true
	end
	if not any then
		return nil
	end
	return { x = mnx, y = mny, z = mnz }, { x = mxx, y = mxy, z = mxz }
end

local function bodyAabb( body, world )
	if not sm.exists( body ) then
		return nil
	end
	if world ~= nil then
		local okWorld, bodyWorld = pcall( function() return body:getWorld() end )
		if okWorld and bodyWorld ~= nil and bodyWorld ~= world then
			return nil
		end
	end
	local okAabb, mn, mx = pcall( function() return body:getWorldAabb() end )
	if okAabb and mn and mx then
		return mn, mx
	end
	return aabbFromShapes( body )
end

-- Габариты построек рядом с center, расширенные на margin
function RSZ.collectStructures( world, center, radius, margin )
	local boxes = {}
	if margin <= 0 then
		return boxes
	end
	local ok, bodies = pcall( sm.body.getAllBodies )
	if not ok or type( bodies ) ~= "table" then
		return boxes
	end
	local reach = radius + margin
	for _, body in ipairs( bodies ) do
		local okBox, mn, mx = pcall( bodyAabb, body, world )
		if okBox and mn and mx then
			-- пересекается ли габарит с квадратом поиска
			if mx.x >= center.x - reach and mn.x <= center.x + reach
				and mx.y >= center.y - reach and mn.y <= center.y + reach then
				boxes[#boxes + 1] = {
					minX = mn.x - margin, minY = mn.y - margin, minZ = mn.z - margin - 2,
					maxX = mx.x + margin, maxY = mx.y + margin, maxZ = mx.z + margin + 2,
				}
			end
		end
	end
	return boxes
end

function RSZ.pointInBoxes( boxes, p )
	for i = 1, #boxes do
		local b = boxes[i]
		if p.x >= b.minX and p.x <= b.maxX and p.y >= b.minY and p.y <= b.maxY and p.z >= b.minZ and p.z <= b.maxZ then
			return true
		end
	end
	return false
end

-- ---------------------------------------------------------------------
--  Поиск места спавна
-- ---------------------------------------------------------------------

-- Контекст поиска: данные о ферме и постройках вокруг центра атаки
function RSZ.newContext( world, center, cfg )
	local ctx = {
		world = world,
		center = center,
		cfg = cfg,
	}
	local reach = cfg.maxSearchDistance + cfg.safeRadius + 2
	ctx.farm = RSZ.collectFarmPoints( center, reach, cfg )
	ctx.farmPointCount = ctx.farm.count
	if cfg.protectAttackCenter then
		RSZ.gridAdd( ctx.farm, center.x, center.y, center.z )
	end
	ctx.boxes = RSZ.collectStructures( world, center, cfg.maxSearchDistance + 2, cfg.structureMargin )
	return ctx
end

-- true, если точка внутри безопасной зоны (ближе safeRadius к грядке)
function RSZ.isInSafeZone( ctx, p )
	local radius = ctx.cfg.safeRadius
	if radius <= 0 then
		return false
	end
	local d = RSZ.gridNearest( ctx.farm, p.x, p.y, p.z, radius, ctx.cfg.horizontalDistance )
	return d ~= nil and d < radius
end

-- Расстояние до ближайшей грядки (до limit), либо nil
function RSZ.nearestFarmDistance( ctx, p, limit )
	return RSZ.gridNearest( ctx.farm, p.x, p.y, p.z, limit, ctx.cfg.horizontalDistance )
end

-- Луч сверху вниз (как в ванильной игре). Возвращает точку на земле или nil и причину.
function RSZ.probeGround( p, cfg )
	local from = sm.vec3.new( p.x, p.y, p.z + RAY_HALF_HEIGHT )
	local to = sm.vec3.new( p.x, p.y, p.z - RAY_HALF_HEIGHT )
	local ok, success, result = pcall( sm.physics.raycast, from, to, nil, -1 )
	if not ok or not success or not result then
		return nil, "nohit"
	end
	local hitType = result.type
	if hitType == "terrainSurface" or ( hitType == "limiter" and cfg.allowLimiterSurface ) then
		return result.pointWorld, hitType
	end
	return nil, tostring( hitType )
end

-- Уровень "ослабления" для точки на земле:
--   nil — запрещено (зона), 0 — идеально, 1 — нарушена высота, 2 — рядом постройка
function RSZ.evaluateGround( ctx, ground )
	if RSZ.isInSafeZone( ctx, ground ) then
		return nil
	end
	local cfg = ctx.cfg
	if #ctx.boxes > 0 and RSZ.pointInBoxes( ctx.boxes, ground ) then
		return 2
	end
	if cfg.maxHeightDifference > 0 and math.abs( ground.z - ctx.center.z ) > cfg.maxHeightDifference then
		return 1
	end
	return 0
end

-- Ищет место для одного бота. Возвращает pos, relax, ring, distance (или nil)
function RSZ.findSpawnPosition( ctx )
	local cfg = ctx.cfg
	local center = ctx.center
	local band = math.max( cfg.maxSpawnDistance - cfg.minSpawnDistance, 0 )
	local stats = ctx.stats
	local best, bestRelax, bestRing, bestDist
	local ring = 0
	local inner = cfg.minSpawnDistance
	while inner <= cfg.maxSearchDistance do
		local outer = math.min( inner + band, cfg.maxSearchDistance )
		for _ = 1, cfg.attemptsPerRing do
			local d = inner + RSZ.random() * ( outer - inner )
			local angle = RSZ.random() * 2 * math.pi
			local probe = sm.vec3.new( center.x + math.cos( angle ) * d, center.y + math.sin( angle ) * d, center.z )
			if stats then
				stats.probes = stats.probes + 1
			end
			-- дешёвая проверка до луча (по горизонтали она уже окончательная)
			if not ( cfg.horizontalDistance and RSZ.isInSafeZone( ctx, probe ) ) then
				local ground, why = RSZ.probeGround( probe, cfg )
				if ground then
					local relax = RSZ.evaluateGround( ctx, ground )
					if relax == 0 then
						return ground, 0, ring, d
					elseif relax and ( bestRelax == nil or relax < bestRelax ) then
						best, bestRelax, bestRing, bestDist = ground, relax, ring, d
					end
				elseif stats then
					stats.rejected[why] = ( stats.rejected[why] or 0 ) + 1
				end
			elseif stats then
				stats.rejected.zone = ( stats.rejected.zone or 0 ) + 1
			end
		end
		ring = ring + 1
		inner = cfg.minSpawnDistance + ring * cfg.expandStep
	end
	if best then
		return best, bestRelax, bestRing, bestDist
	end
	return nil
end

-- Ванильная точка спавна (используется только при skipIfNoSafeSpot = false)
function RSZ.findVanillaPosition( center )
	for _ = 1, 32 do
		local d = 50 + RSZ.random() * 30
		local angle = RSZ.random() * 2 * math.pi
		local probe = sm.vec3.new( center.x + math.cos( angle ) * d, center.y + math.sin( angle ) * d, center.z )
		local ground = RSZ.probeGround( probe, { allowLimiterSurface = true } )
		if ground then
			return ground
		end
	end
	return nil
end

local function yawTowards( from, to )
	local dx = to.x - from.x
	local dy = to.y - from.y
	return math.atan2( dy, dx ) - math.pi / 2
end
RSZ.yawTowards = yawTowards

local function expandRaiders( raiders )
	local incoming = {}
	if type( raiders ) ~= "table" then
		return incoming
	end
	for uuid, count in pairs( raiders ) do
		for _ = 1, ( tonumber( count ) or 0 ) do
			incoming[#incoming + 1] = uuid
		end
	end
	return incoming
end
RSZ.expandRaiders = expandRaiders

local function createRaider( uuid, pos, yaw, attackPos )
	local deathTick = sm.game.getCurrentTick() + RAIDER_LIFETIME_TICKS -- деспавн через 5 минут (бегство через 4)
	RSZ._spawning = true
	local ok, err = pcall( sm.unit.createUnit, uuid, pos, yaw, { temporary = true, roaming = true, raider = true, tetherPoint = attackPos, deathTick = deathTick } )
	RSZ._spawning = false
	if not ok then
		RSZ.warn( "createUnit failed:", tostring( err ) )
	end
	return ok
end

-- Замена Overworld.sv_e_spawnRaiders
function RSZ.sv_spawnRaiders( worldSelf, params )
	local cfg = RSZ.getConfig()
	local attackPos = params.attackPos
	local incoming = expandRaiders( params.raiders )

	local ctx = RSZ.newContext( worldSelf and worldSelf.world or nil, attackPos, cfg )
	ctx.stats = { probes = 0, rejected = {} }

	local report = {
		tick = sm.game.getCurrentTick(),
		wave = params.wave,
		requested = #incoming,
		spawned = 0,
		relocated = 0,
		relaxed = 0,
		skipped = 0,
		vanillaFallback = 0,
		minFarmDistance = nil,
		maxCenterDistance = 0,
		farmPoints = ctx.farmPointCount,
		safeRadius = cfg.safeRadius,
		attackPos = attackPos,
	}
	RSZ.lastReport = report
	RSZ._spawnedThisCall = 0

	RSZ.log( string.format( "%d raiders incoming (wave %s), farm points: %d, safe radius: %.1f m",
		#incoming, tostring( params.wave ), ctx.farmPointCount, cfg.safeRadius ) )

	for _, uuid in ipairs( incoming ) do
		local pos, relax, ring, dist = RSZ.findSpawnPosition( ctx )
		if pos == nil and not cfg.skipIfNoSafeSpot then
			pos = RSZ.findVanillaPosition( attackPos )
			if pos then
				relax, ring, dist = 3, 0, nil
				report.vanillaFallback = report.vanillaFallback + 1
			end
		end

		if pos then
			if createRaider( uuid, pos, yawTowards( pos, attackPos ), attackPos ) then
				report.spawned = report.spawned + 1
				RSZ._spawnedThisCall = report.spawned
				if ring and ring > 0 then
					report.relocated = report.relocated + 1
				end
				if relax and relax > 0 then
					report.relaxed = report.relaxed + 1
				end
				local farmDist = RSZ.nearestFarmDistance( ctx, pos, cfg.maxSearchDistance * 2 + 64 )
				if farmDist and ( report.minFarmDistance == nil or farmDist < report.minFarmDistance ) then
					report.minFarmDistance = farmDist
				end
				local dx, dy = pos.x - attackPos.x, pos.y - attackPos.y
				report.maxCenterDistance = math.max( report.maxCenterDistance, math.sqrt( dx * dx + dy * dy ) )
			else
				report.skipped = report.skipped + 1
			end
		else
			report.skipped = report.skipped + 1
		end
	end

	report.rejected = ctx.stats.rejected
	report.probes = ctx.stats.probes
	RSZ.log( RSZ.formatReport( report ) )

	if cfg.notifyPlayers and ( report.skipped > 0 or report.relaxed > 0 or report.vanillaFallback > 0 ) then
		RSZ.broadcast( RSZ.CHAT_TAG .. RSZ.formatReport( report ) )
	end
	return report
end

function RSZ.formatReport( r )
	local text = string.format( "Волна %s: появилось %d/%d ботов", tostring( r.wave or "?" ), r.spawned, r.requested )
	if r.minFarmDistance then
		text = text .. string.format( ", ближайший к грядке: %.1f м", r.minFarmDistance )
	end
	if r.relocated > 0 then
		text = text .. string.format( ", отодвинуто дальше: %d", r.relocated )
	end
	if r.relaxed > 0 then
		text = text .. string.format( ", с ослабленными проверками: %d", r.relaxed )
	end
	if r.vanillaFallback > 0 then
		text = text .. string.format( ", в ванильной точке: %d", r.vanillaFallback )
	end
	if r.skipped > 0 then
		text = text .. string.format( ", ПРОПУЩЕНО (нет места вне зоны): %d", r.skipped )
	end
	return text
end

-- ---------------------------------------------------------------------
--  Страховка sm.unit.createUnit
-- ---------------------------------------------------------------------

-- Возвращает: nil — не трогать, pos, yaw — перенести, false — не создавать
function RSZ.guardPosition( position, yaw, params )
	local cfg = RSZ.getConfig()
	if not cfg.enabled or not cfg.guardCreateUnit or cfg.safeRadius <= 0 then
		return nil
	end
	local center = params.tetherPoint or position
	local tick = 0
	pcall( function() tick = sm.game.getCurrentTick() end )
	local cacheKey = string.format( "%d:%.1f:%.1f:%.1f", tick, center.x, center.y, center.z )
	local cache = RSZ._guardCache
	local ctx
	if cache and cache.key == cacheKey then
		ctx = cache.ctx
	else
		ctx = RSZ.newContext( nil, center, cfg )
		RSZ._guardCache = { key = cacheKey, ctx = ctx }
	end
	if not RSZ.isInSafeZone( ctx, position ) then
		return nil
	end
	local pos = RSZ.findSpawnPosition( ctx )
	if pos then
		RSZ.log( "guard: raider moved out of the safe zone" )
		return pos, yawTowards( pos, center )
	end
	if cfg.skipIfNoSafeSpot then
		RSZ.log( "guard: raider inside the safe zone was not created (no free spot)" )
		return false
	end
	return nil
end

function RSZ.installCreateUnitGuard()
	if RSZ._guardInstalled then
		return true
	end
	local ok, err = pcall( function()
		local unitApi = sm.unit
		local original = unitApi.createUnit
		if type( original ) ~= "function" then
			error( "sm.unit.createUnit not found" )
		end
		local function guardedCreateUnit( uuid, position, yaw, params, ... )
			if not RSZ._spawning and type( params ) == "table" and params.raider == true and position ~= nil then
				local okGuard, newPos, newYaw = pcall( RSZ.guardPosition, position, yaw, params )
				if okGuard then
					if newPos == false then
						return nil
					elseif newPos then
						position = newPos
						yaw = newYaw or yaw
					end
				else
					RSZ.warn( "guard error:", tostring( newPos ) )
				end
			end
			return original( uuid, position, yaw, params, ... )
		end
		unitApi.createUnit = guardedCreateUnit
		if unitApi.createUnit ~= guardedCreateUnit then
			error( "sm.unit is read-only" )
		end
		RSZ._originalCreateUnit = original
	end )
	RSZ._guardInstalled = ok
	if not ok then
		RSZ.warn( "createUnit guard unavailable (" .. tostring( err ) .. "), main protection still works" )
	end
	return ok
end

-- ---------------------------------------------------------------------
--  Сообщения в чат (через SurvivalGame.client_showMessage)
-- ---------------------------------------------------------------------

local function gamePatched()
	return type( SurvivalGame ) == "table" and SurvivalGame.sv_e_rsz_tell ~= nil
end

function RSZ.tell( player, lines )
	if type( lines ) == "string" then
		lines = { lines }
	end
	if player ~= nil and gamePatched() then
		local ok = pcall( sm.event.sendToGame, "sv_e_rsz_tell", { player = player, lines = lines } )
		if ok then
			return
		end
	end
	for _, line in ipairs( lines ) do
		print( RSZ.TAG, line )
	end
end

function RSZ.broadcast( lines )
	if type( lines ) == "string" then
		lines = { lines }
	end
	if gamePatched() then
		local ok = pcall( sm.event.sendToGame, "sv_e_rsz_broadcast", { lines = lines } )
		if ok then
			return
		end
	end
	for _, line in ipairs( lines ) do
		print( RSZ.TAG, line )
	end
end

-- ---------------------------------------------------------------------
--  Команда /raidzone
-- ---------------------------------------------------------------------

RSZ.HELP = {
	"/raidzone — текущие настройки и последняя волна",
	"/raidzone radius <м> — радиус безопасной зоны (0 = выкл)",
	"/raidzone min <м> | max <м> — кольцо спавна от фермы",
	"/raidzone limit <м> — насколько далеко можно отодвигать ботов",
	"/raidzone margin <м> — отступ от построек, height <м> — перепад высот",
	"/raidzone on | off — включить/выключить мод",
	"/raidzone notify|guard|skip on/off — уведомления/страховка/пропуск",
	"/raidzone check — расстояние от вас до ближайшей грядки",
	"/raidzone show [сек] — показать границу зоны вокруг ближайшей фермы",
	"/raidzone test [кол-во] — пробный подбор точек спавна (боты не создаются)",
	"/raidzone hide — убрать маркеры, /raidzone reset — сбросить настройки",
}

local function fmtValue( value )
	if type( value ) == "number" then
		if value == math.floor( value ) then
			return string.format( "%d", value )
		end
		return string.format( "%.1f", value )
	end
	if value == true then
		return "вкл"
	elseif value == false then
		return "выкл"
	end
	return tostring( value )
end

function RSZ.statusLines()
	local cfg = RSZ.getConfig()
	local lines = {
		string.format( "%sv%s — %s", RSZ.CHAT_TAG, RSZ.VERSION, cfg.enabled and "#80ff80ВКЛЮЧЁН#ffffff" or "#ff6060ВЫКЛЮЧЕН#ffffff" ),
		string.format( "Зона вокруг грядок: %s м | спавн: %s–%s м от фермы, расширение до %s м (шаг %s)",
			fmtValue( cfg.safeRadius ), fmtValue( cfg.minSpawnDistance ), fmtValue( cfg.maxSpawnDistance ),
			fmtValue( cfg.maxSearchDistance ), fmtValue( cfg.expandStep ) ),
		string.format( "Отступ от построек: %s м | перепад высот: %s м | страховка: %s | пропуск: %s | уведомления: %s",
			fmtValue( cfg.structureMargin ), fmtValue( cfg.maxHeightDifference ), fmtValue( cfg.guardCreateUnit ),
			fmtValue( cfg.skipIfNoSafeSpot ), fmtValue( cfg.notifyPlayers ) ),
	}
	if RSZ.lastReport then
		lines[#lines + 1] = "Последняя волна: " .. RSZ.formatReport( RSZ.lastReport )
	end
	lines[#lines + 1] = "Справка: /raidzone help"
	return lines
end

local function canConfigure( player )
	local cfg = RSZ.getConfig()
	if not cfg.onlyHostCanConfigure then
		return true
	end
	if player == nil then
		return true
	end
	local ok, id = pcall( function() return player.id end )
	return ok and id == 1
end

local function playerPosition( player, worldSelf )
	local ok, pos = pcall( function()
		local character = player.character
		if character and sm.exists( character ) then
			if worldSelf and worldSelf.world and character:getWorld() ~= worldSelf.world then
				return nil
			end
			return character.worldPosition
		end
		return nil
	end )
	if ok then
		return pos
	end
	return nil
end

-- Центр фермы как в ванильной игре: среднее положение грядок в клетке 64x64
function RSZ.findFarmCenterNear( pos, cfg )
	local grid = RSZ.collectFarmPoints( pos, 96, cfg )
	if grid.count == 0 then
		return nil, grid
	end
	local cx = math.floor( pos.x / CELL_SIZE )
	local cy = math.floor( pos.y / CELL_SIZE )
	local sx, sy, sz, n = 0, 0, 0, 0
	for _, p in ipairs( grid.points ) do
		if math.floor( p.x / CELL_SIZE ) == cx and math.floor( p.y / CELL_SIZE ) == cy then
			sx, sy, sz, n = sx + p.x, sy + p.y, sz + p.z, n + 1
		end
	end
	if n == 0 then
		-- в клетке игрока грядок нет — берём ближайшую грядку
		local best, bestD2
		for _, p in ipairs( grid.points ) do
			local dx, dy = p.x - pos.x, p.y - pos.y
			local d2 = dx * dx + dy * dy
			if bestD2 == nil or d2 < bestD2 then
				best, bestD2 = p, d2
			end
		end
		local bx = math.floor( best.x / CELL_SIZE )
		local by = math.floor( best.y / CELL_SIZE )
		for _, p in ipairs( grid.points ) do
			if math.floor( p.x / CELL_SIZE ) == bx and math.floor( p.y / CELL_SIZE ) == by then
				sx, sy, sz, n = sx + p.x, sy + p.y, sz + p.z, n + 1
			end
		end
	end
	return sm.vec3.new( sx / n, sy / n, sz / n ), grid
end

-- Внешняя граница зоны вокруг фермы: по лучам от центра
function RSZ.computeZoneOutline( ctx, center, rays )
	rays = rays or 72
	local cfg = ctx.cfg
	local extent = 0
	for _, p in ipairs( ctx.farm.points ) do
		local dx, dy = p.x - center.x, p.y - center.y
		local d = math.sqrt( dx * dx + dy * dy )
		if d <= 128 then
			extent = math.max( extent, d )
		end
	end
	extent = math.min( extent, cfg.maxSearchDistance )
	local outline = {}
	for i = 0, rays - 1 do
		local angle = ( i / rays ) * 2 * math.pi
		local cosA, sinA = math.cos( angle ), math.sin( angle )
		local d = extent + cfg.safeRadius + 1
		while d > 0 do
			local p = sm.vec3.new( center.x + cosA * d, center.y + sinA * d, center.z )
			if RSZ.isInSafeZone( ctx, p ) then
				break
			end
			d = d - 1
		end
		if d > 0 then
			local p = sm.vec3.new( center.x + cosA * ( d + 1 ), center.y + sinA * ( d + 1 ), center.z )
			local ok, success, result = pcall( sm.physics.raycast, p + sm.vec3.new( 0, 0, 64 ), p - sm.vec3.new( 0, 0, 64 ), nil, -1 )
			if ok and success and result and result.pointWorld then
				p = result.pointWorld
			end
			outline[#outline + 1] = p
		end
	end
	return outline
end

local function sendMarkers( worldSelf, player, boundary, spawns, seconds )
	if worldSelf and worldSelf.network and player then
		pcall( function()
			worldSelf.network:sendToClient( player, "cl_n_rsz_show", { boundary = boundary, spawns = spawns, seconds = seconds } )
		end )
	end
end

local function commandShow( worldSelf, player, arg )
	local cfg = RSZ.getConfig()
	local pos = playerPosition( player, worldSelf )
	if pos == nil then
		RSZ.tell( player, RSZ.CHAT_TAG .. "Команда работает только в основном мире (не в помещениях)." )
		return
	end
	if cfg.safeRadius <= 0 then
		RSZ.tell( player, RSZ.CHAT_TAG .. "Безопасная зона выключена (radius = 0)." )
		return
	end
	local center = RSZ.findFarmCenterNear( pos, cfg )
	if center == nil then
		RSZ.tell( player, RSZ.CHAT_TAG .. "В радиусе 96 м нет грядок." )
		return
	end
	local ctx = RSZ.newContext( worldSelf and worldSelf.world or nil, center, cfg )
	local outline = RSZ.computeZoneOutline( ctx, center, 72 )
	local seconds = math.max( 5, math.min( tonumber( arg ) or 30, 300 ) )
	sendMarkers( worldSelf, player, outline, {}, seconds )
	RSZ.tell( player, RSZ.CHAT_TAG .. string.format( "Граница зоны (%s м) показана на %d с. Грядок рядом: %d.",
		fmtValue( cfg.safeRadius ), seconds, ctx.farmPointCount ) )
end

local function commandTest( worldSelf, player, arg )
	local cfg = RSZ.getConfig()
	local pos = playerPosition( player, worldSelf )
	if pos == nil then
		RSZ.tell( player, RSZ.CHAT_TAG .. "Команда работает только в основном мире (не в помещениях)." )
		return
	end
	local center = RSZ.findFarmCenterNear( pos, cfg ) or pos
	local ctx = RSZ.newContext( worldSelf and worldSelf.world or nil, center, cfg )
	ctx.stats = { probes = 0, rejected = {} }
	local count = math.max( 1, math.min( math.floor( tonumber( arg ) or 10 ), 40 ) )
	local found, relaxed, relocated = 0, 0, 0
	local minFarm, maxCenter
	local spawns = {}
	for _ = 1, count do
		local p, relax, ring = RSZ.findSpawnPosition( ctx )
		if p then
			found = found + 1
			spawns[#spawns + 1] = p
			if relax > 0 then relaxed = relaxed + 1 end
			if ring > 0 then relocated = relocated + 1 end
			local fd = RSZ.nearestFarmDistance( ctx, p, cfg.maxSearchDistance * 2 + 64 )
			if fd and ( minFarm == nil or fd < minFarm ) then minFarm = fd end
			local dx, dy = p.x - center.x, p.y - center.y
			local cd = math.sqrt( dx * dx + dy * dy )
			if maxCenter == nil or cd > maxCenter then maxCenter = cd end
		end
	end
	local outline = {}
	if cfg.safeRadius > 0 and ctx.farmPointCount > 0 then
		outline = RSZ.computeZoneOutline( ctx, center, 72 )
	end
	sendMarkers( worldSelf, player, outline, spawns, 30 )
	local line = string.format( "Тест: найдено мест %d/%d", found, count )
	if minFarm then line = line .. string.format( ", ближайшее к грядке %.1f м", minFarm ) end
	if maxCenter then line = line .. string.format( ", самое дальнее от фермы %.1f м", maxCenter ) end
	if relocated > 0 then line = line .. string.format( ", отодвинуто: %d", relocated ) end
	if relaxed > 0 then line = line .. string.format( ", с ослаблением: %d", relaxed ) end
	local reasons = {}
	for why, n in pairs( ctx.stats.rejected ) do
		reasons[#reasons + 1] = why .. "=" .. n
	end
	table.sort( reasons )
	local lines = { RSZ.CHAT_TAG .. line .. "." }
	if #reasons > 0 then
		lines[#lines + 1] = "Отброшено точек: " .. table.concat( reasons, ", " ) .. " (маркеры-столбики = точки спавна)"
	end
	RSZ.tell( player, lines )
end

local function commandCheck( worldSelf, player )
	local cfg = RSZ.getConfig()
	local pos = playerPosition( player, worldSelf )
	if pos == nil then
		RSZ.tell( player, RSZ.CHAT_TAG .. "Команда работает только в основном мире (не в помещениях)." )
		return
	end
	local ctxCfg = {}
	for k, v in pairs( cfg ) do ctxCfg[k] = v end
	ctxCfg.protectAttackCenter = false
	local grid = RSZ.collectFarmPoints( pos, 128, ctxCfg )
	local ctx = { farm = grid, cfg = ctxCfg }
	local nearest = RSZ.nearestFarmDistance( ctx, pos, 128 )
	local text
	if nearest == nil then
		text = "Грядок в радиусе 128 м нет."
	elseif cfg.safeRadius > 0 and nearest < cfg.safeRadius then
		text = string.format( "Вы ВНУТРИ безопасной зоны: до грядки %.1f м (радиус %s м). Здесь боты не появятся.", nearest, fmtValue( cfg.safeRadius ) )
	else
		text = string.format( "Вы вне зоны: до грядки %.1f м (радиус %s м).", nearest, fmtValue( cfg.safeRadius ) )
	end
	RSZ.tell( player, RSZ.CHAT_TAG .. text .. string.format( " Грядок рядом: %d.", grid.count ) )
end

function RSZ.sv_onCommand( worldSelf, params )
	local player = params.player
	local sub = params[2]
	local value = params[3]
	if type( sub ) == "string" then
		sub = string.lower( sub )
	end

	if sub == nil or sub == "" or sub == "status" or sub == "статус" then
		RSZ.tell( player, RSZ.statusLines() )
		return
	elseif sub == "help" or sub == "помощь" or sub == "?" then
		RSZ.tell( player, RSZ.HELP )
		return
	elseif sub == "last" then
		RSZ.tell( player, RSZ.CHAT_TAG .. ( RSZ.lastReport and RSZ.formatReport( RSZ.lastReport ) or "Рейдов ещё не было." ) )
		return
	elseif sub == "check" or sub == "проверка" then
		commandCheck( worldSelf, player )
		return
	elseif sub == "show" or sub == "показать" then
		commandShow( worldSelf, player, value )
		return
	elseif sub == "test" or sub == "тест" then
		commandTest( worldSelf, player, value )
		return
	elseif sub == "hide" or sub == "скрыть" then
		sendMarkers( worldSelf, player, {}, {}, 0 )
		return
	end

	-- далее — изменение настроек
	if not canConfigure( player ) then
		RSZ.tell( player, RSZ.CHAT_TAG .. "Менять настройки может только хост." )
		return
	end

	if sub == "reset" or sub == "сброс" then
		RSZ.clearOverrides()
		RSZ.tell( player, RSZ.CHAT_TAG .. "Настройки сброшены к значениям из RaidSafeZoneConfig.lua." )
		return
	end

	if tonumber( sub ) ~= nil and value == nil then
		-- "/raidzone 40" — короткая форма для радиуса
		value = sub
		sub = "radius"
	end

	local enable = RSZ.parseBool( sub )
	if enable ~= nil and value == nil then
		RSZ.setOverride( "enabled", enable )
		RSZ.broadcast( RSZ.CHAT_TAG .. ( enable and "Мод включён." or "Мод выключен — рейды как в ванильной игре." ) )
		return
	end

	local setting = findSetting( sub )
	if setting == nil then
		RSZ.tell( player, RSZ.CHAT_TAG .. "Неизвестный параметр: " .. tostring( params[2] ) )
		RSZ.tell( player, RSZ.HELP )
		return
	end
	if value == nil then
		local cfg = RSZ.getConfig()
		RSZ.tell( player, RSZ.CHAT_TAG .. string.format( "%s (%s) = %s", setting.names[1], setting.desc, fmtValue( cfg[setting.key] ) ) )
		return
	end
	local coerced = RSZ.coerceSetting( setting, value )
	if coerced == nil then
		RSZ.tell( player, RSZ.CHAT_TAG .. "Некорректное значение: " .. tostring( value ) )
		return
	end
	local saved = RSZ.setOverride( setting.key, coerced )
	local cfg = RSZ.getConfig()
	local msg = string.format( "%s (%s) = %s", setting.names[1], setting.desc, fmtValue( cfg[setting.key] ) )
	if not saved then
		msg = msg .. " (не сохранено в сейв)"
	end
	RSZ.broadcast( RSZ.CHAT_TAG .. msg )
end

-- ---------------------------------------------------------------------
--  Клиент: маркеры визуализации
-- ---------------------------------------------------------------------

function RSZ.cl_clearMarkers()
	for _, effect in ipairs( RSZ.cl.effects ) do
		pcall( function()
			effect:stop()
			effect:destroy()
		end )
	end
	RSZ.cl.effects = {}
	RSZ.cl.timeLeft = 0
end

local function createMarker( pos )
	local ok, effect = pcall( function()
		local e = sm.effect.createEffect( "ShapeRenderable" )
		e:setParameter( "uuid", sm.uuid.new( RSZ.MARKER_UUID ) )
		e:setParameter( "visualization", true )
		e:setScale( sm.vec3.new( 0.25, 0.25, 0.25 ) )
		e:setPosition( pos )
		e:start()
		return e
	end )
	if ok and effect then
		RSZ.cl.effects[#RSZ.cl.effects + 1] = effect
		return true
	end
	return false
end

function RSZ.cl_showMarkers( data )
	RSZ.cl_clearMarkers()
	if type( data ) ~= "table" or ( data.seconds or 0 ) <= 0 then
		return
	end
	local created, failed = 0, 0
	for _, p in ipairs( data.boundary or {} ) do
		if createMarker( p + sm.vec3.new( 0, 0, 0.15 ) ) then created = created + 1 else failed = failed + 1 end
	end
	for _, p in ipairs( data.spawns or {} ) do
		-- столбик из трёх маркеров — точка, где мог бы появиться бот
		for h = 0, 2 do
			if createMarker( p + sm.vec3.new( 0, 0, 0.25 + h * 0.75 ) ) then created = created + 1 else failed = failed + 1 end
		end
	end
	RSZ.cl.timeLeft = data.seconds
	if failed > 0 and created == 0 then
		pcall( sm.gui.chatMessage, RSZ.CHAT_TAG .. "Не удалось создать маркеры визуализации." )
	end
end

function RSZ.cl_update( dt )
	if RSZ.cl.timeLeft > 0 then
		RSZ.cl.timeLeft = RSZ.cl.timeLeft - ( dt or 0 )
		if RSZ.cl.timeLeft <= 0 then
			RSZ.cl_clearMarkers()
		end
	end
end

function RSZ.cl_bindCommands()
	local ok, err = pcall( sm.game.bindChatCommand, "/raidzone",
		{ { "string", "setting", true }, { "string", "value", true } },
		"cl_onChatCommand",
		"Безопасная зона рейдов вокруг грядок. /raidzone help — справка" )
	if not ok then
		RSZ.warn( "bindChatCommand failed:", tostring( err ) )
	end
end

-- ---------------------------------------------------------------------
--  Патчи классов игры
-- ---------------------------------------------------------------------

function RSZ.patchOverworld( cls )
	cls = cls or Overworld
	if type( cls ) ~= "table" then
		RSZ.warn( "Overworld class not found — raid patch not applied" )
		return false
	end
	if rawget( cls, "rsz_patched" ) then
		return true
	end
	cls.rsz_patched = true

	local originalSpawn = cls.sv_e_spawnRaiders
	if type( originalSpawn ) ~= "function" then
		RSZ.warn( "Overworld.sv_e_spawnRaiders not found — this game version may spawn raiders differently; createUnit guard is the only protection" )
	end
	cls.rsz_originalSpawn = originalSpawn

	cls.sv_e_spawnRaiders = function( self, params )
		local okCfg, cfg = pcall( RSZ.getConfig )
		if not okCfg or not cfg.enabled or type( params ) ~= "table" or params.attackPos == nil then
			if originalSpawn then
				return originalSpawn( self, params )
			end
			return
		end
		RSZ._spawnedThisCall = 0
		local ok, err = pcall( RSZ.sv_spawnRaiders, self, params )
		if not ok then
			RSZ.warn( "spawn error:", tostring( err ) )
			if ( RSZ._spawnedThisCall or 0 ) == 0 and originalSpawn then
				RSZ.warn( "falling back to vanilla raider spawn" )
				return originalSpawn( self, params )
			end
		end
	end

	-- /raidzone приходит сюда из SurvivalGame.sv_n_rsz_command
	cls.sv_e_rsz_command = function( self, params )
		if type( params ) ~= "table" then
			return
		end
		local ok, err = pcall( RSZ.sv_onCommand, self, params )
		if not ok then
			RSZ.warn( "command error:", tostring( err ) )
			RSZ.tell( params.player, RSZ.CHAT_TAG .. "Ошибка: " .. tostring( err ) )
		end
	end

	cls.cl_n_rsz_show = function( self, data )
		local ok, err = pcall( RSZ.cl_showMarkers, data )
		if not ok then
			RSZ.warn( "markers error:", tostring( err ) )
		end
	end

	local originalUpdate = cls.client_onUpdate
	cls.client_onUpdate = function( self, dt, ... )
		if originalUpdate then
			originalUpdate( self, dt, ... )
		end
		pcall( RSZ.cl_update, dt )
	end

	RSZ.installCreateUnitGuard()
	print( RSZ.TAG, "v" .. RSZ.VERSION .. " Overworld patched" )
	return true
end

function RSZ.patchGame( cls )
	cls = cls or SurvivalGame
	if type( cls ) ~= "table" then
		RSZ.warn( "SurvivalGame class not found — /raidzone command not available" )
		return false
	end
	if rawget( cls, "rsz_patched" ) then
		return true
	end
	cls.rsz_patched = true

	if type( cls.bindChatCommands ) == "function" then
		local originalBind = cls.bindChatCommands
		cls.bindChatCommands = function( self, ... )
			originalBind( self, ... )
			RSZ.cl_bindCommands()
		end
	else
		local originalCreate = cls.client_onCreate
		cls.client_onCreate = function( self, ... )
			if originalCreate then
				originalCreate( self, ... )
			end
			RSZ.cl_bindCommands()
		end
	end

	local originalChatCommand = cls.cl_onChatCommand
	cls.cl_onChatCommand = function( self, params, ... )
		if type( params ) == "table" and params[1] == "/raidzone" then
			self.network:sendToServer( "sv_n_rsz_command", params )
			return
		end
		if originalChatCommand then
			return originalChatCommand( self, params, ... )
		end
	end

	cls.sv_n_rsz_command = function( self, params, player )
		if type( params ) ~= "table" then
			return
		end
		params.player = player
		local world
		pcall( function() world = self.sv.saved.overworld end )
		if world == nil then
			pcall( function() world = player.character:getWorld() end )
		end
		if world == nil then
			self.network:sendToClient( player, "client_showMessage", RSZ.CHAT_TAG .. "Основной мир не найден." )
			return
		end
		sm.event.sendToWorld( world, "sv_e_rsz_command", params )
	end

	if cls.client_showMessage == nil then
		cls.client_showMessage = function( self, msg )
			sm.gui.chatMessage( msg )
		end
	end

	cls.sv_e_rsz_tell = function( self, params )
		if type( params ) ~= "table" or params.player == nil then
			return
		end
		for _, line in ipairs( params.lines or {} ) do
			self.network:sendToClient( params.player, "client_showMessage", line )
		end
	end

	cls.sv_e_rsz_broadcast = function( self, params )
		if type( params ) ~= "table" then
			return
		end
		for _, line in ipairs( params.lines or {} ) do
			self.network:sendToClients( "client_showMessage", line )
		end
	end

	RSZ.installCreateUnitGuard()
	print( RSZ.TAG, "v" .. RSZ.VERSION .. " SurvivalGame patched" )
	return true
end
