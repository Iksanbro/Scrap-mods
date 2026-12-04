-- =====================================================================
--  RaidSafeZone — безопасная зона вокруг грядок для рейдов
--  Scrap Mechanic (Survival) с рейдами через RaidManager (проверено на 1.0.7a).
--  Серверная логика работает у хоста.
--
--  Как ванильная игра выбирает место сброса ботов (raid_util.lua):
--  CreateRaidPath берёт точку в 45 м от центра фермы и, если оттуда
--  нет пути до фермы (стены, вода, скалы), сдвигает её к ферме шагами
--  по 10 % — вплоть до самых грядок. Поэтому боты падают прямо в базу.
--
--  Что делает мод:
--   * FilterAndSelectPoints: точки сброса внутри безопасной зоны
--     (ближе safeRadius к любой грядке или растению) переносятся за её
--     пределы — на землю, не в воду, на навигационную сетку, по
--     возможности туда, откуда есть путь до фермы. Клиенты видят
--     капсулы сброса уже в новых точках;
--   * GenerateRaiderSpawnPositions: боты, которых разброс вокруг точки
--     сброса (до 4 м) задвинул в зону, ставятся в саму точку;
--   * sv_e_spawnRaiders: финальная проверка каждой позиции (в том числе
--     повторное появление потерявшихся ботов и рейды из старых сейвов);
--   * GetRaidCellRange: при большом радиусе загружается больше клеток,
--     чтобы за зоной было где искать место;
--   * страховка sm.unit.createUnit для рейдеров из чужого кода;
--   * чат-команда /raidzone для настройки и визуализации зоны.
--
--  Файл подключается строками, которые установщик добавляет в конец
--  Overworld.lua и SurvivalGame.lua. Повторная загрузка безопасна.
-- =====================================================================

RaidSafeZone = RaidSafeZone or {}
local RSZ = RaidSafeZone

RSZ.VERSION = "2.0.1"
RSZ.TAG = "[RaidSafeZone]"
RSZ.CHAT_TAG = "#ffb000[RaidSafeZone]#ffffff "

local RAY_HALF_HEIGHT = 128
local CELL_SIZE = 64
local VANILLA_ATTACK_RANGE = 45 -- raid_util.lua: MaxAttackRange
local RAID_AREA_RADIUS = 96 -- survival_constants.lua: RAID_RADIUS
local PATH_REACH_DISTANCE = 15 -- raid_util.lua: путь засчитывается, если кончается в 15 м от центра
local MAX_PATH_CHECKS = 12 -- проверок пути на одну точку (getWorldPath не бесплатный)
local NAVMESH_SNAP_DISTANCE = 6
local WALK_ABILITIES = { canWalk = true, canSwim = false }

-- Значения по умолчанию (перекрываются RaidSafeZoneConfig и командой /raidzone)
RSZ.DEFAULTS = {
	enabled = true,
	safeRadius = 30,
	spawnClearance = 6,
	maxSearchDistance = 120,
	expandStep = 6,
	directionsPerRing = 16,
	structureMargin = 4,
	maxHeightDifference = 20,
	requirePath = true,
	raidCellRange = 0,
	horizontalDistance = true,
	protectAttackCenter = true,
	guardCreateUnit = true,
	skipIfNoSafeSpot = true,
	includeNeglectedSoil = false,
	onlyHostCanConfigure = true,
	notifyPlayers = true,
	logToConsole = true,
	extraFarmUuids = {},
}

-- Описание настроек, доступных через /raidzone <имя> <значение>
RSZ.SETTINGS = {
	{ key = "safeRadius", names = { "radius", "r", "радиус" }, kind = "number", min = 0, max = 200, desc = "радиус зоны вокруг грядок" },
	{ key = "spawnClearance", names = { "clearance", "запас" }, kind = "number", min = 0, max = 32, desc = "запас за границей зоны при переносе" },
	{ key = "maxSearchDistance", names = { "limit", "лимит" }, kind = "number", min = 32, max = 256, desc = "насколько далеко от фермы искать место" },
	{ key = "expandStep", names = { "step", "шаг" }, kind = "number", min = 2, max = 32, desc = "шаг поиска наружу" },
	{ key = "directionsPerRing", names = { "attempts", "попытки" }, kind = "integer", min = 4, max = 64, desc = "направлений поиска" },
	{ key = "structureMargin", names = { "margin", "отступ" }, kind = "number", min = 0, max = 32, desc = "отступ от построек" },
	{ key = "maxHeightDifference", names = { "height", "высота" }, kind = "number", min = 0, max = 128, desc = "макс. перепад высот" },
	{ key = "raidCellRange", names = { "cells", "клетки" }, kind = "integer", min = 0, max = 3, desc = "клеток вокруг рейда (0 = авто)" },
	{ key = "requirePath", names = { "path", "путь" }, kind = "boolean", desc = "предпочитать точки с путём до фермы" },
	{ key = "notifyPlayers", names = { "notify", "уведомления" }, kind = "boolean", desc = "сообщения в чат" },
	{ key = "guardCreateUnit", names = { "guard", "страховка" }, kind = "boolean", desc = "страховка createUnit" },
	{ key = "skipIfNoSafeSpot", names = { "skip", "пропуск" }, kind = "boolean", desc = "не сбрасывать, если нет места вне зоны" },
	{ key = "includeNeglectedSoil", names = { "neglected", "заброшенные" }, kind = "boolean", desc = "учитывать заброшенные грядки мира" },
	{ key = "horizontalDistance", names = { "flat", "2d" }, kind = "boolean", desc = "горизонтальная дистанция" },
	{ key = "protectAttackCenter", names = { "center", "центр" }, kind = "boolean", desc = "защищать центр атаки" },
}

-- Грядки и урожай (survival_harvestable.lua, plantables.harvestableset)
RSZ.FARM_UUIDS = {
	"b39349ae-9b7e-48e2-8e9d-6f9dc6472fd6", -- hvs_soil (грядка)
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
	"81f76937-af88-4882-a64c-bc86a4092c20", "4ef9170e-c57b-4b76-9a39-4a111eb5cc0d", -- перец чили
	"1ebfd7c2-89df-4455-a0cc-2a43a718125b", "bd35a291-3ea6-4c89-ab05-606ce1399251", -- пигментный цветок
}
-- Заброшенные грядки, которые генерирует сам мир (hvs_farming_soil_neglected)
RSZ.NEGLECTED_SOIL_UUID = "f68f163d-d4c1-448c-865d-4ebb2826b6ce"

-- Как спрашивать sm.cell.getHarvestables: false = без аргумента size
RSZ.HARVESTABLE_SIZES = { false, 0, 1 }

-- Что считается землёй для сброса (тип попадания луча)
RSZ.GROUND_TYPES = { terrainSurface = true, terrainAsset = true }

-- Уровни ослабления проверок (0 = точка идеальна)
RSZ.RELAX_TEXT = {
	[1] = "нет пути до фермы",
	[2] = "перепад высот",
	[3] = "вне навигационной сетки",
	[4] = "рядом постройка",
}

-- Маркер для визуализации (тот же голографический предпросмотр, что у мешка с почвой)
RSZ.MARKER_UUID = "42c8e4fc-0c38-4aa8-80ea-1835dd982d7c"

RSZ.cl = RSZ.cl or { effects = {}, timeLeft = 0 }
RSZ.random = RSZ.random or math.random
RSZ._wrappers = RSZ._wrappers or {}
RSZ.hooks = RSZ.hooks or {}
RSZ._inSpawn = RSZ._inSpawn or 0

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
	-- искать место имеет смысл хотя бы на пару шагов дальше границы зоны
	local minSearch = cfg.safeRadius + cfg.spawnClearance + 2 * cfg.expandStep
	if cfg.maxSearchDistance < minSearch then
		cfg.maxSearchDistance = minSearch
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
	if cfg and cfg.includeNeglectedSoil then
		set[RSZ.NEGLECTED_SOIL_UUID] = true
	end
	if cfg and type( cfg.extraFarmUuids ) == "table" then
		for _, uuid in ipairs( cfg.extraFarmUuids ) do
			set[string.lower( tostring( uuid ) )] = true
		end
	end
	return set
end

-- Сколько клеток вокруг рейда загружать (ванильно 1 = 3x3 клетки)
function RSZ.neededCellRange( cfg )
	if cfg.raidCellRange and cfg.raidCellRange > 0 then
		return cfg.raidCellRange
	end
	if cfg.safeRadius <= 0 then
		return 1
	end
	-- 24 м — типичный радиус фермы; клетка 3x3 гарантирует 64 м от центра в любую сторону
	local reach = cfg.safeRadius + cfg.spawnClearance + 24
	if reach <= CELL_SIZE then
		return 1
	elseif reach <= 2 * CELL_SIZE then
		return 2
	end
	return 3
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

-- Свойство объекта игры: сначала поле (harvestable.uuid), потом метод (harvestable:getUuid())
local function objectField( object, field, method )
	local ok, value = pcall( function() return object[field] end )
	if ok and value ~= nil then
		return value
	end
	ok, value = pcall( function() return object[method]( object ) end )
	if ok then
		return value
	end
	return nil
end
RSZ.objectField = objectField

local function getWorldId( world )
	if world == nil then
		return nil
	end
	local ok, id = pcall( function() return world.id end )
	if ok then
		return id
	end
	return nil
end
RSZ.getWorldId = getWorldId

local function horizontalDistance( a, b )
	local dx, dy = a.x - b.x, a.y - b.y
	return math.sqrt( dx * dx + dy * dy )
end

local function cellHarvestables( cx, cy, size )
	if size == false then
		return pcall( sm.cell.getHarvestables, cx, cy )
	end
	return pcall( sm.cell.getHarvestables, cx, cy, size )
end

-- Все грядки/растения в радиусе radius (по горизонтали) от center
function RSZ.collectFarmPoints( center, radius, cfg, grid )
	local set = RSZ.getFarmUuidSet( cfg )
	grid = grid or RSZ.newPointGrid( math.max( cfg.safeRadius, 8 ) )
	local seen = {}
	local minCX = math.floor( ( center.x - radius ) / CELL_SIZE )
	local maxCX = math.floor( ( center.x + radius ) / CELL_SIZE )
	local minCY = math.floor( ( center.y - radius ) / CELL_SIZE )
	local maxCY = math.floor( ( center.y + radius ) / CELL_SIZE )
	local radius2 = radius * radius
	for cx = minCX, maxCX do
		for cy = minCY, maxCY do
			for _, size in ipairs( RSZ.HARVESTABLE_SIZES ) do
				local ok, list = cellHarvestables( cx, cy, size )
				if ok and type( list ) == "table" then
					for _, harvestable in ipairs( list ) do
						local uuid = objectField( harvestable, "uuid", "getUuid" )
						if uuid ~= nil and set[string.lower( tostring( uuid ) )] then
							local pos = objectField( harvestable, "worldPosition", "getPosition" )
							if pos then
								local id = objectField( harvestable, "id", "getId" )
								local key
								if id ~= nil then
									key = "id" .. tostring( id )
								else
									key = string.format( "%.2f:%.2f:%.2f", pos.x, pos.y, pos.z )
								end
								if not seen[key] then
									seen[key] = true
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
--  Рейды RaidManager
-- ---------------------------------------------------------------------

function RSZ.getWorldRaids( worldId )
	if worldId == nil then
		return nil
	end
	local ok, raids = pcall( function() return g_raidManager.sv.saved.worldRaids[worldId] end )
	if ok and type( raids ) == "table" then
		return raids
	end
	return nil
end

-- Рейд по ключу; worldId = nil — искать во всех мирах
function RSZ.findRaidByKey( worldId, raidKey )
	if raidKey == nil then
		return nil
	end
	if worldId ~= nil then
		local raids = RSZ.getWorldRaids( worldId )
		return raids and raids[raidKey] or nil
	end
	local ok, worldRaids = pcall( function() return g_raidManager.sv.saved.worldRaids end )
	if ok and type( worldRaids ) == "table" then
		for _, raids in pairs( worldRaids ) do
			if type( raids ) == "table" and raids[raidKey] then
				return raids[raidKey]
			end
		end
	end
	return nil
end

-- Рейд, чей центр совпадает с точкой (FilterAndSelectPoints получает raid.center)
function RSZ.findRaidByCenter( worldId, center, tolerance )
	local raids = RSZ.getWorldRaids( worldId )
	if raids == nil or center == nil then
		return nil
	end
	local best, bestD = nil, tolerance or 0.5
	for _, raid in pairs( raids ) do
		if type( raid ) == "table" and raid.center then
			local d = horizontalDistance( raid.center, center )
			if d <= bestD then
				best, bestD = raid, d
			end
		end
	end
	return best
end

-- ---------------------------------------------------------------------
--  Контекст: ферма, постройки и границы поиска вокруг центра рейда
-- ---------------------------------------------------------------------

-- opts: extraPoints (позиции растений рейда), reach (радиус сбора грядок),
--       protectCenter (false — не считать центр грядкой), structures (false — без построек)
function RSZ.newContext( world, center, cfg, opts )
	opts = opts or {}
	local ctx = {
		world = world,
		center = center,
		cfg = cfg,
		stats = { probes = 0, rejected = {} },
		pathBudget = MAX_PATH_CHECKS,
	}
	local extra = type( opts.extraPoints ) == "table" and opts.extraPoints or {}

	local function collect( reach )
		local grid = RSZ.collectFarmPoints( center, reach, cfg )
		ctx.scannedPoints = grid.count
		for _, p in ipairs( extra ) do
			local okP, x, y, z = pcall( function() return p.x, p.y, p.z end )
			if okP and x and horizontalDistance( { x = x, y = y }, center ) <= reach then
				RSZ.gridAdd( grid, x, y, z )
			end
		end
		return grid
	end

	local reach = opts.reach or ( cfg.maxSearchDistance + cfg.safeRadius + 4 )
	ctx.farm = collect( reach )

	-- размер фермы: самая дальняя грядка этой фермы (в пределах области рейда)
	local extent = 0
	for _, p in ipairs( ctx.farm.points ) do
		local d = horizontalDistance( p, center )
		if d <= RAID_AREA_RADIUS and d > extent then
			extent = d
		end
	end
	ctx.farmExtent = extent

	if opts.reach then
		ctx.searchLimit = cfg.maxSearchDistance
	else
		ctx.searchLimit = math.max( cfg.maxSearchDistance, extent + cfg.safeRadius + cfg.spawnClearance + 2 * cfg.expandStep )
		local needReach = ctx.searchLimit + cfg.safeRadius + 4
		if needReach > reach + 0.5 then
			ctx.farm = collect( needReach )
		end
	end

	ctx.farmPointCount = ctx.farm.count
	if opts.protectCenter ~= false and cfg.protectAttackCenter then
		RSZ.gridAdd( ctx.farm, center.x, center.y, center.z )
	end
	if opts.structures ~= false then
		ctx.boxes = RSZ.collectStructures( world, center, ctx.searchLimit + 2, cfg.structureMargin )
	else
		ctx.boxes = {}
	end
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
	return RSZ.gridNearest( ctx.farm, p.x, p.y, p.z, limit or 512, ctx.cfg.horizontalDistance )
end

-- ---------------------------------------------------------------------
--  Проверка точки на местности
-- ---------------------------------------------------------------------

local function groundFilter()
	local ok, mask = pcall( function()
		local f = sm.physics.filter
		return f.default - f.harvestable -- как в raid_util.lua
	end )
	if ok and type( mask ) == "number" then
		return mask
	end
	return -1
end

local function raycastDown( world, p )
	local from = sm.vec3.new( p.x, p.y, p.z + RAY_HALF_HEIGHT )
	local to = sm.vec3.new( p.x, p.y, p.z - RAY_HALF_HEIGHT )
	if world ~= nil then
		return pcall( sm.physics.raycast, from, to, nil, groundFilter(), world )
	end
	return pcall( sm.physics.raycast, from, to, nil, groundFilter() )
end

function RSZ.isInLiquid( world, point )
	if not ( sm.physics and sm.physics.isPointInLiquid ) then
		return false
	end
	local ok, wet
	if world ~= nil then
		ok, wet = pcall( sm.physics.isPointInLiquid, point, world )
	else
		ok, wet = pcall( sm.physics.isPointInLiquid, point )
	end
	return ok and wet == true
end

-- Луч сверху вниз. Возвращает точку на земле или nil и причину.
function RSZ.probeGround( world, p )
	local ok, success, result = raycastDown( world, p )
	if not ok or not success or not result then
		return nil, "nohit"
	end
	local hitType = tostring( result.type )
	if not RSZ.GROUND_TYPES[hitType] then
		return nil, hitType
	end
	local point = result.pointWorld
	if point == nil then
		return nil, "nohit"
	end
	if RSZ.isInLiquid( world, point ) then
		return nil, "water"
	end
	return point, hitType
end

-- Точка на навигационной сетке рядом с point (или nil)
function RSZ.snapToNavMesh( world, point )
	if world == nil or not ( sm.pathfinder and sm.pathfinder.constrainPointToNavMesh ) then
		return nil
	end
	local ok, snapped, constrained = pcall( sm.pathfinder.constrainPointToNavMesh, world, point, WALK_ABILITIES )
	if not ok or snapped == nil or constrained == false then
		return nil
	end
	local dx, dy, dz = snapped.x - point.x, snapped.y - point.y, snapped.z - point.z
	if dx * dx + dy * dy > NAVMESH_SNAP_DISTANCE * NAVMESH_SNAP_DISTANCE or math.abs( dz ) > 4 then
		return nil
	end
	return snapped
end

-- true — от точки есть путь пешком до фермы, false — нет, nil — не проверить
function RSZ.hasPathToFarm( ctx, from )
	if ctx.world == nil or not ( sm.pathfinder and sm.pathfinder.getWorldPath ) then
		return nil
	end
	local ok, path = pcall( sm.pathfinder.getWorldPath, ctx.world, from, ctx.center, WALK_ABILITIES )
	if not ok or type( path ) ~= "table" or #path == 0 then
		return false
	end
	local okEnd, endPos = pcall( function() return path[#path].toNode:getPosition() end )
	if not okEnd or endPos == nil then
		return false
	end
	local dx, dy, dz = endPos.x - ctx.center.x, endPos.y - ctx.center.y, endPos.z - ctx.center.z
	return dx * dx + dy * dy + dz * dz <= PATH_REACH_DISTANCE * PATH_REACH_DISTANCE
end

-- Оценка точки-кандидата. Возвращает point, relax (0 — идеально) или nil, причина.
function RSZ.evaluateCandidate( ctx, probe )
	local cfg = ctx.cfg
	ctx.stats.probes = ctx.stats.probes + 1
	if cfg.horizontalDistance and RSZ.isInSafeZone( ctx, probe ) then
		return nil, "zone"
	end
	local ground, why = RSZ.probeGround( ctx.world, probe )
	if not ground then
		return nil, why
	end
	local point = ground
	local onMesh = nil
	if ctx.world ~= nil then
		local snapped = RSZ.snapToNavMesh( ctx.world, ground )
		if snapped then
			point = snapped
			onMesh = true
		else
			onMesh = false
		end
	end
	if RSZ.isInSafeZone( ctx, point ) then
		return nil, "zone"
	end
	if #ctx.boxes > 0 and RSZ.pointInBoxes( ctx.boxes, point ) then
		return point, 4
	end
	if onMesh == false then
		return point, 3
	end
	if cfg.maxHeightDifference > 0 and math.abs( point.z - ctx.center.z ) > cfg.maxHeightDifference then
		return point, 2
	end
	if cfg.requirePath and ctx.world ~= nil then
		if ctx.pathBudget <= 0 then
			return point, 1
		end
		ctx.pathBudget = ctx.pathBudget - 1
		if RSZ.hasPathToFarm( ctx, point ) == false then
			return point, 1
		end
	end
	return point, 0
end

-- Расстояние от центра вдоль направления, начиная с которого точки вне зоны
function RSZ.zoneExitDistance( ctx, cosA, sinA, limit )
	local c = ctx.center
	local last = -1
	local p = { x = 0, y = 0, z = c.z }
	for d = 0, math.floor( limit ) do
		p.x = c.x + cosA * d
		p.y = c.y + sinA * d
		if RSZ.isInSafeZone( ctx, p ) then
			last = d
		end
	end
	if last < 0 then
		return 0
	end
	return last + 1
end

-- Новое место для точки original за пределами зоны.
-- Ищет сначала у самой границы зоны в исходном направлении, потом
-- поворачивает и отходит дальше. Возвращает point, relax, distance или nil.
function RSZ.relocate( ctx, original )
	local cfg = ctx.cfg
	local c = ctx.center
	local dx, dy = original.x - c.x, original.y - c.y
	local base
	if dx * dx + dy * dy < 0.01 then
		base = RSZ.random() * 2 * math.pi
	else
		base = math.atan2( dy, dx )
	end
	local n = cfg.directionsPerRing
	local angleStep = 2 * math.pi / n
	local limit = ctx.searchLimit
	local dirs = {}
	for k = 0, n - 1 do
		-- 0, +1, -1, +2, -2 ... шага: сначала исходное направление
		local index = math.ceil( k / 2 )
		local sign = ( k % 2 == 1 ) and 1 or -1
		local angle = base + sign * index * angleStep
		local cosA, sinA = math.cos( angle ), math.sin( angle )
		dirs[#dirs + 1] = {
			cos = cosA,
			sin = sinA,
			start = RSZ.zoneExitDistance( ctx, cosA, sinA, limit ) + cfg.spawnClearance,
		}
	end
	ctx.pathBudget = MAX_PATH_CHECKS
	local best, bestRelax, bestDist
	local ring = 0
	local any = true
	while any do
		any = false
		for _, dir in ipairs( dirs ) do
			local d = dir.start + ring * cfg.expandStep
			if d <= limit then
				any = true
				local probe = sm.vec3.new( c.x + dir.cos * d, c.y + dir.sin * d, c.z )
				local point, relax = RSZ.evaluateCandidate( ctx, probe )
				if point then
					if relax == 0 then
						return point, 0, d
					end
					if bestRelax == nil or relax < bestRelax then
						best, bestRelax, bestDist = point, relax, d
					end
					-- проверки пути кончились: лучше уровня 1 уже не будет
					if bestRelax == 1 and ctx.pathBudget <= 0 then
						return best, bestRelax, bestDist
					end
				else
					local why = tostring( relax )
					ctx.stats.rejected[why] = ( ctx.stats.rejected[why] or 0 ) + 1
				end
			end
		end
		ring = ring + 1
	end
	return best, bestRelax, bestDist
end

local function yawTowards( from, to )
	local dx = to.x - from.x
	local dy = to.y - from.y
	return math.atan2( dy, dx ) - math.pi / 2
end
RSZ.yawTowards = yawTowards

local function posKey( p )
	return string.format( "%.2f:%.2f:%.2f", p.x, p.y, p.z )
end

local function rejectedText( rejected )
	local parts = {}
	for why, n in pairs( rejected or {} ) do
		parts[#parts + 1] = why .. "=" .. n
	end
	if #parts == 0 then
		return "0"
	end
	table.sort( parts )
	return table.concat( parts, ", " )
end

-- ---------------------------------------------------------------------
--  Хук 1: точки сброса (FilterAndSelectPoints)
-- ---------------------------------------------------------------------

function RSZ.formatDropReport( r )
	local text = string.format( "Сброс рейда: точек %d", r.points )
	if r.inZone == 0 then
		text = text .. ", все вне зоны"
	else
		text = text .. string.format( ", в зоне было %d, отодвинуто %d", r.inZone, r.relocated )
	end
	if r.minFarmDistance then
		text = text .. string.format( ", ближайшая к грядке: %.1f м", r.minFarmDistance )
	end
	if r.relaxed > 0 then
		text = text .. string.format( ", с ослаблением (%s): %d", r.relaxedWhy or "?", r.relaxed )
	end
	if r.vanillaKept > 0 then
		text = text .. string.format( ", ОСТАВЛЕНО В ЗОНЕ (нет места): %d", r.vanillaKept )
	end
	if r.removed > 0 then
		text = text .. string.format( ", убрано (нет места): %d", r.removed )
	end
	if r.cancelled then
		text = text .. ". РЕЙД ОТМЕНЁН: вне зоны нет места для сброса"
	end
	return text
end

-- positions: { { path = vec3, material = ... }, ... } — результат ванильной функции
function RSZ.sv_fixSpawnPositions( positions, world, center )
	if type( positions ) ~= "table" or center == nil then
		return positions
	end
	local cfg = RSZ.getConfig()
	if not cfg.enabled or cfg.safeRadius <= 0 then
		return positions
	end
	local raid = RSZ.findRaidByCenter( getWorldId( world ), center )
	local ctx = RSZ.newContext( world, center, cfg, { extraPoints = raid and raid.cropPositions } )
	local report = {
		kind = "drop",
		tick = sm.game.getCurrentTick(),
		raidKey = raid and raid.key,
		center = center,
		safeRadius = cfg.safeRadius,
		farmPoints = ctx.farmPointCount,
		points = 0,
		inZone = 0,
		relocated = 0,
		relaxed = 0,
		removed = 0,
		vanillaKept = 0,
		cancelled = false,
		points_after = {},
	}
	local kept = {}
	local cache = {}
	for _, entry in ipairs( positions ) do
		local pos = type( entry ) == "table" and entry.path or nil
		if pos == nil or type( pos.x ) ~= "number" then
			kept[#kept + 1] = entry
		else
			report.points = report.points + 1
			if RSZ.isInSafeZone( ctx, pos ) then
				report.inZone = report.inZone + 1
				local key = posKey( pos )
				local found = cache[key]
				if found == nil then
					local newPos, relax = RSZ.relocate( ctx, pos )
					found = newPos and { pos = newPos, relax = relax } or false
					cache[key] = found
				end
				if found then
					entry.path = found.pos
					report.relocated = report.relocated + 1
					if found.relax > 0 then
						report.relaxed = report.relaxed + 1
						report.relaxedWhy = RSZ.RELAX_TEXT[found.relax]
					end
					kept[#kept + 1] = entry
				elseif cfg.skipIfNoSafeSpot then
					report.removed = report.removed + 1
				else
					report.vanillaKept = report.vanillaKept + 1
					kept[#kept + 1] = entry
				end
			else
				kept[#kept + 1] = entry
			end
		end
	end
	for _, entry in ipairs( kept ) do
		if type( entry ) == "table" and entry.path then
			report.points_after[#report.points_after + 1] = entry.path
			local d = RSZ.nearestFarmDistance( ctx, entry.path, 512 )
			if d and ( report.minFarmDistance == nil or d < report.minFarmDistance ) then
				report.minFarmDistance = d
			end
		end
	end
	if #kept == 0 and report.points > 0 then
		report.cancelled = true
	end
	report.rejected = ctx.stats.rejected
	report.probes = ctx.stats.probes
	RSZ.lastReport = report

	RSZ.log( string.format( "drop points for raid %s: farm points %d, extent %.1f m, search limit %.1f m",
		tostring( report.raidKey ), ctx.farmPointCount, ctx.farmExtent, ctx.searchLimit ) )
	RSZ.log( RSZ.formatDropReport( report ) .. " | probes " .. report.probes .. ( report.probes > 0 and ( ", rejected: " .. rejectedText( report.rejected ) ) or "" ) )
	if cfg.notifyPlayers and ( report.inZone > 0 or report.cancelled ) then
		RSZ.broadcast( RSZ.CHAT_TAG .. RSZ.formatDropReport( report ) )
	end
	return kept
end

-- ---------------------------------------------------------------------
--  Хук 2: разброс ботов вокруг точки сброса (GenerateRaiderSpawnPositions)
-- ---------------------------------------------------------------------

function RSZ.sv_fixRaiderPositions( positions, world, basePos )
	if type( positions ) ~= "table" or basePos == nil then
		return positions
	end
	local cfg = RSZ.getConfig()
	if not cfg.enabled or cfg.safeRadius <= 0 then
		return positions
	end
	local ctx = RSZ.newContext( world, basePos, cfg, { reach = cfg.safeRadius + 8, protectCenter = false, structures = false } )
	if ctx.farm.count == 0 or RSZ.isInSafeZone( ctx, basePos ) then
		-- точка сброса сама в зоне — разберётся финальная проверка
		return positions
	end
	local moved = 0
	for i, p in ipairs( positions ) do
		if type( p ) == "table" and type( p.x ) == "number" and RSZ.isInSafeZone( ctx, p ) then
			positions[i] = basePos
			moved = moved + 1
		end
	end
	if moved > 0 then
		RSZ.log( string.format( "raider spread: %d of %d positions moved back to the drop point", moved, #positions ) )
	end
	return positions
end

-- ---------------------------------------------------------------------
--  Хук 3: финальная проверка перед созданием ботов (sv_e_spawnRaiders)
-- ---------------------------------------------------------------------

function RSZ.formatWaveReport( r )
	local text = string.format( "Волна: ботов %d", r.requested )
	if r.moved > 0 then
		text = text .. string.format( ", перенесено из зоны %d", r.moved )
	end
	if r.removed > 0 then
		text = text .. string.format( ", не созданы (нет места) %d", r.removed )
	end
	if r.minFarmDistance then
		text = text .. string.format( ", ближайший к грядке: %.1f м", r.minFarmDistance )
	end
	return text
end

function RSZ.sv_guardRaiderPositions( worldSelf, params )
	local cfg = RSZ.getConfig()
	if not cfg.enabled or cfg.safeRadius <= 0 or type( params.raiders ) ~= "table" or params.attackPos == nil then
		return
	end
	local world = worldSelf and worldSelf.world or nil
	local raid = RSZ.findRaidByKey( getWorldId( world ), params.raidKey )
	local center = params.attackPos
	local ctx = RSZ.newContext( world, center, cfg, { extraPoints = raid and raid.cropPositions } )
	local report = { kind = "wave", tick = sm.game.getCurrentTick(), raidKey = params.raidKey, requested = #params.raiders, moved = 0, removed = 0 }

	-- без готовых позиций ванильный код разбросает ботов вокруг spawnPos
	if params.raiderPositions == nil and params.spawnPos ~= nil and RSZ.isInSafeZone( ctx, params.spawnPos ) then
		local newPos = RSZ.relocate( ctx, params.spawnPos )
		if newPos then
			params.spawnPos = newPos
			report.moved = report.moved + #params.raiders
		end
	end

	local positions = params.raiderPositions
	if type( positions ) == "table" then
		local cache = {}
		local keepRaiders, keepPositions = {}, {}
		for i = 1, #params.raiders do
			local p = positions[i]
			local keep = true
			if p ~= nil and RSZ.isInSafeZone( ctx, p ) then
				local key = posKey( p )
				local found = cache[key]
				if found == nil then
					found = RSZ.relocate( ctx, p ) or false
					cache[key] = found
				end
				if found then
					p = found
					report.moved = report.moved + 1
				elseif cfg.skipIfNoSafeSpot then
					keep = false
					report.removed = report.removed + 1
				end
			end
			if keep then
				keepRaiders[#keepRaiders + 1] = params.raiders[i]
				keepPositions[#keepPositions + 1] = p
				if p ~= nil then
					local d = RSZ.nearestFarmDistance( ctx, p, 512 )
					if d and ( report.minFarmDistance == nil or d < report.minFarmDistance ) then
						report.minFarmDistance = d
					end
				end
			end
		end
		params.raiders = keepRaiders
		params.raiderPositions = keepPositions
	end

	RSZ.lastWave = report
	RSZ.log( RSZ.formatWaveReport( report ) )
	if cfg.notifyPlayers and ( report.moved > 0 or report.removed > 0 ) then
		RSZ.broadcast( RSZ.CHAT_TAG .. RSZ.formatWaveReport( report ) )
	end
end

-- ---------------------------------------------------------------------
--  Хук 4: страховка sm.unit.createUnit
-- ---------------------------------------------------------------------

-- Возвращает: nil — не трогать, pos, yaw — перенести, false — не создавать
function RSZ.guardPosition( position, yaw, params )
	local cfg = RSZ.getConfig()
	if not cfg.enabled or not cfg.guardCreateUnit or cfg.safeRadius <= 0 then
		return nil
	end
	local raid = RSZ.findRaidByKey( nil, params.raidKey )
	local center = ( raid and raid.center ) or params.tetherPoint or position
	local tick = 0
	pcall( function() tick = sm.game.getCurrentTick() end )
	local cacheKey = string.format( "%d:%s", tick, posKey( center ) )
	local cache = RSZ._guardCache
	local ctx
	if cache and cache.key == cacheKey then
		ctx = cache.ctx
	else
		ctx = RSZ.newContext( nil, center, cfg, {
			extraPoints = raid and raid.cropPositions,
			protectCenter = ( raid ~= nil or params.tetherPoint ~= nil ),
		} )
		RSZ._guardCache = { key = cacheKey, ctx = ctx }
	end
	if not RSZ.isInSafeZone( ctx, position ) then
		return nil
	end
	local pos = RSZ.relocate( ctx, position )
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

local function isRaiderParams( params )
	return type( params ) == "table" and ( params.raidKey ~= nil or params.raider == true )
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
			if RSZ._inSpawn == 0 and position ~= nil and isRaiderParams( params ) then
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
	RSZ.hooks.createUnit = ok
	if not ok then
		RSZ.warn( "createUnit guard unavailable (" .. tostring( err ) .. "), main protection still works" )
	end
	return ok
end

-- ---------------------------------------------------------------------
--  Подключение к raid_util.lua (глобальные функции ванильной игры)
-- ---------------------------------------------------------------------

local function isOurs( fn )
	return fn ~= nil and RSZ._wrappers[fn] ~= nil
end
RSZ.isOurs = isOurs

local function needsPatch( fn )
	return type( fn ) == "function" and not isOurs( fn )
end

function RSZ.raidUtilNeedsPatch()
	return needsPatch( FilterAndSelectPoints ) or needsPatch( GenerateRaiderSpawnPositions ) or needsPatch( GetRaidCellRange )
end

function RSZ.patchRaidUtil()
	local installed = {}
	if needsPatch( FilterAndSelectPoints ) then
		local original = FilterAndSelectPoints
		local wrapper = function( spawnPoints, world, attackPosition, ... )
			local result = original( spawnPoints, world, attackPosition, ... )
			local ok, fixed = pcall( RSZ.sv_fixSpawnPositions, result, world, attackPosition )
			if ok then
				return fixed
			end
			RSZ.warn( "drop point fix failed:", tostring( fixed ) )
			return result
		end
		RSZ._wrappers[wrapper] = "FilterAndSelectPoints"
		FilterAndSelectPoints = wrapper
		installed[#installed + 1] = "FilterAndSelectPoints"
	end
	if needsPatch( GenerateRaiderSpawnPositions ) then
		local original = GenerateRaiderSpawnPositions
		local wrapper = function( world, basePos, count, ... )
			local positions = original( world, basePos, count, ... )
			local ok, fixed = pcall( RSZ.sv_fixRaiderPositions, positions, world, basePos )
			if ok then
				return fixed
			end
			RSZ.warn( "raider spread fix failed:", tostring( fixed ) )
			return positions
		end
		RSZ._wrappers[wrapper] = "GenerateRaiderSpawnPositions"
		GenerateRaiderSpawnPositions = wrapper
		installed[#installed + 1] = "GenerateRaiderSpawnPositions"
	end
	if needsPatch( GetRaidCellRange ) then
		local original = GetRaidCellRange
		local wrapper = function( ... )
			local base = 1
			local ok, value = pcall( original, ... )
			if ok and type( value ) == "number" then
				base = value
			end
			local okCfg, cfg = pcall( RSZ.getConfig )
			if okCfg and cfg.enabled then
				return math.max( base, RSZ.neededCellRange( cfg ) )
			end
			return base
		end
		RSZ._wrappers[wrapper] = "GetRaidCellRange"
		GetRaidCellRange = wrapper
		installed[#installed + 1] = "GetRaidCellRange"
	end
	RSZ.hooks.dropPoints = isOurs( FilterAndSelectPoints )
	RSZ.hooks.spread = isOurs( GenerateRaiderSpawnPositions )
	RSZ.hooks.cellRange = isOurs( GetRaidCellRange )
	if #installed > 0 then
		print( RSZ.TAG, "raid_util hooks installed: " .. table.concat( installed, ", " ) )
	end
	return RSZ.hooks.dropPoints == true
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
	"/raidzone — текущие настройки и последний рейд",
	"/raidzone radius <м> — радиус безопасной зоны (0 = выкл)",
	"/raidzone on | off — включить/выключить мод",
	"/raidzone check — расстояние от вас до ближайшей грядки",
	"/raidzone show [сек] — показать границу зоны вокруг ближайшей фермы",
	"/raidzone test [кол-во] — куда упали бы боты без мода и с модом (боты не создаются)",
	"/raidzone raids — активные рейды и их точки сброса",
	"/raidzone hide — убрать маркеры, /raidzone reset — сбросить настройки",
	"Ещё: clearance, limit, step, attempts, margin, height, cells, path, notify, guard, skip, neglected <значение>",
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

local function yesNo( value )
	return value and "да" or "#ff6060нет#ffffff"
end

function RSZ.statusLines()
	local cfg = RSZ.getConfig()
	local cells = RSZ.neededCellRange( cfg )
	local lines = {
		string.format( "%sv%s — %s", RSZ.CHAT_TAG, RSZ.VERSION, cfg.enabled and "#80ff80ВКЛЮЧЁН#ffffff" or "#ff6060ВЫКЛЮЧЕН#ffffff" ),
		string.format( "Зона вокруг грядок: %s м | запас при переносе: %s м | поиск до %s м от фермы (шаг %s, направлений %s)",
			fmtValue( cfg.safeRadius ), fmtValue( cfg.spawnClearance ), fmtValue( cfg.maxSearchDistance ),
			fmtValue( cfg.expandStep ), fmtValue( cfg.directionsPerRing ) ),
		string.format( "Отступ от построек: %s м | перепад высот: %s м | путь до фермы: %s | клеток вокруг рейда: %d%s | пропуск: %s | уведомления: %s",
			fmtValue( cfg.structureMargin ), fmtValue( cfg.maxHeightDifference ), fmtValue( cfg.requirePath ),
			cells, cfg.raidCellRange == 0 and " (авто)" or "", fmtValue( cfg.skipIfNoSafeSpot ), fmtValue( cfg.notifyPlayers ) ),
		string.format( "Перехваты: точки сброса — %s, разброс ботов — %s, проверка перед появлением — %s, клетки — %s, страховка createUnit — %s",
			yesNo( RSZ.hooks.dropPoints ), yesNo( RSZ.hooks.spread ), yesNo( RSZ.hooks.spawnGuard ),
			yesNo( RSZ.hooks.cellRange ), yesNo( RSZ.hooks.createUnit ) ),
	}
	if RSZ.lastReport then
		lines[#lines + 1] = "Последний рейд: " .. RSZ.formatDropReport( RSZ.lastReport )
	end
	if RSZ.lastWave then
		lines[#lines + 1] = "Последняя волна: " .. RSZ.formatWaveReport( RSZ.lastWave )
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

-- Центр фермы рядом с pos: центр активного рейда или середина ближайшей группы грядок
function RSZ.findFarmCenterNear( worldSelf, pos, cfg )
	local world = worldSelf and worldSelf.world or nil
	local raids = RSZ.getWorldRaids( getWorldId( world ) )
	if raids then
		local best, bestD
		for _, raid in pairs( raids ) do
			if type( raid ) == "table" and raid.center then
				local d = horizontalDistance( raid.center, pos )
				if d <= RAID_AREA_RADIUS and ( bestD == nil or d < bestD ) then
					best, bestD = raid, d
				end
			end
		end
		if best then
			return best.center, best
		end
	end
	local grid = RSZ.collectFarmPoints( pos, RAID_AREA_RADIUS, cfg )
	if grid.count == 0 then
		return nil, nil
	end
	local nearest, nearestD
	for _, p in ipairs( grid.points ) do
		local d = horizontalDistance( p, pos )
		if nearestD == nil or d < nearestD then
			nearest, nearestD = p, d
		end
	end
	local sx, sy, sz, n = 0, 0, 0, 0
	for _, p in ipairs( grid.points ) do
		if horizontalDistance( p, nearest ) <= RAID_AREA_RADIUS / 2 then
			sx, sy, sz, n = sx + p.x, sy + p.y, sz + p.z, n + 1
		end
	end
	return sm.vec3.new( sx / n, sy / n, sz / n ), nil
end

-- Внешняя граница зоны вокруг фермы: по лучам от центра
function RSZ.computeZoneOutline( ctx, center, rays )
	rays = rays or 72
	local cfg = ctx.cfg
	local outline = {}
	for i = 0, rays - 1 do
		local angle = ( i / rays ) * 2 * math.pi
		local cosA, sinA = math.cos( angle ), math.sin( angle )
		local d = RSZ.zoneExitDistance( ctx, cosA, sinA, math.min( ctx.searchLimit, ctx.farmExtent + cfg.safeRadius + 2 ) )
		if d > 0 then
			local p = sm.vec3.new( center.x + cosA * d, center.y + sinA * d, center.z )
			local ok, success, result = raycastDown( ctx.world, p )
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

local function needOverworld( player )
	RSZ.tell( player, RSZ.CHAT_TAG .. "Команда работает только в основном мире (не в помещениях)." )
end

local function commandShow( worldSelf, player, arg )
	local cfg = RSZ.getConfig()
	local pos = playerPosition( player, worldSelf )
	if pos == nil then
		needOverworld( player )
		return
	end
	if cfg.safeRadius <= 0 then
		RSZ.tell( player, RSZ.CHAT_TAG .. "Безопасная зона выключена (radius = 0)." )
		return
	end
	local center, raid = RSZ.findFarmCenterNear( worldSelf, pos, cfg )
	if center == nil then
		RSZ.tell( player, RSZ.CHAT_TAG .. "В радиусе 96 м нет грядок." )
		return
	end
	local ctx = RSZ.newContext( worldSelf and worldSelf.world or nil, center, cfg, { extraPoints = raid and raid.cropPositions, structures = false } )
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
		needOverworld( player )
		return
	end
	local world = worldSelf and worldSelf.world or nil
	local center, raid = RSZ.findFarmCenterNear( worldSelf, pos, cfg )
	center = center or pos
	local ctx = RSZ.newContext( world, center, cfg, { extraPoints = raid and raid.cropPositions } )
	local count = math.max( 1, math.min( math.floor( tonumber( arg ) or 12 ), 36 ) )
	local vanillaInside, moved, failed, relaxed = 0, 0, 0, 0
	local minFarm, minVanilla
	local spawns = {}
	for i = 1, count do
		-- как в ванили: 45 м от центра, но из-за препятствий точка может сдвинуться к ферме
		local angle = ( ( i - 1 ) + RSZ.random() ) / count * 2 * math.pi
		local d = VANILLA_ATTACK_RANGE * ( 0.1 + 0.9 * RSZ.random() )
		local probe = sm.vec3.new( center.x + math.cos( angle ) * d, center.y + math.sin( angle ) * d, center.z )
		local final = RSZ.probeGround( world, probe ) or probe
		local vd = RSZ.nearestFarmDistance( ctx, final, 512 )
		if vd and ( minVanilla == nil or vd < minVanilla ) then
			minVanilla = vd
		end
		if cfg.enabled and RSZ.isInSafeZone( ctx, final ) then
			vanillaInside = vanillaInside + 1
			local p, relax = RSZ.relocate( ctx, final )
			if p then
				moved = moved + 1
				if relax > 0 then
					relaxed = relaxed + 1
				end
			else
				failed = failed + 1
			end
			final = p
		end
		if final then
			spawns[#spawns + 1] = final
			local fd = RSZ.nearestFarmDistance( ctx, final, 512 )
			if fd and ( minFarm == nil or fd < minFarm ) then
				minFarm = fd
			end
		end
	end
	local outline = {}
	if cfg.safeRadius > 0 and ctx.farmPointCount > 0 then
		outline = RSZ.computeZoneOutline( ctx, center, 72 )
	end
	sendMarkers( worldSelf, player, outline, spawns, 30 )
	local lines = {
		RSZ.CHAT_TAG .. string.format( "Тест %d точек сброса (грядок рядом: %d): без мода в зоне оказались бы %d (ближе всего %.1f м до грядки).",
			count, ctx.farmPointCount, vanillaInside, minVanilla or 0 ),
	}
	local line = string.format( "С модом: отодвинуто %d", moved )
	if relaxed > 0 then
		line = line .. string.format( " (с ослаблением %d)", relaxed )
	end
	if failed > 0 then
		line = line .. string.format( ", НЕ НАШЛОСЬ МЕСТА: %d", failed )
	end
	if minFarm then
		line = line .. string.format( ", ближайшая итоговая точка %.1f м до грядки", minFarm )
	end
	lines[#lines + 1] = line .. ". Столбики-маркеры — итоговые точки, 30 с."
	if ctx.stats.probes > 0 then
		lines[#lines + 1] = "Проверено мест: " .. ctx.stats.probes .. ", отброшено: " .. rejectedText( ctx.stats.rejected )
	end
	RSZ.tell( player, lines )
end

local function commandCheck( worldSelf, player )
	local cfg = RSZ.getConfig()
	local pos = playerPosition( player, worldSelf )
	if pos == nil then
		needOverworld( player )
		return
	end
	local raid = select( 2, RSZ.findFarmCenterNear( worldSelf, pos, cfg ) )
	local ctx = RSZ.newContext( worldSelf and worldSelf.world or nil, pos, cfg, {
		reach = 128, protectCenter = false, structures = false, extraPoints = raid and raid.cropPositions,
	} )
	local nearest = RSZ.nearestFarmDistance( ctx, pos, 128 )
	local text
	if nearest == nil then
		text = "Грядок в радиусе 128 м нет."
	elseif cfg.safeRadius > 0 and nearest < cfg.safeRadius then
		text = string.format( "Вы ВНУТРИ безопасной зоны: до грядки %.1f м (радиус %s м). Сюда боты не упадут.", nearest, fmtValue( cfg.safeRadius ) )
	else
		text = string.format( "Вы вне зоны: до грядки %.1f м (радиус %s м).", nearest, fmtValue( cfg.safeRadius ) )
	end
	RSZ.tell( player, RSZ.CHAT_TAG .. text .. string.format( " Грядок рядом: %d.", ctx.farmPointCount ) )
end

local function commandRaids( worldSelf, player )
	local cfg = RSZ.getConfig()
	local world = worldSelf and worldSelf.world or nil
	local raids = RSZ.getWorldRaids( getWorldId( world ) )
	local lines = {}
	local spawns = {}
	local tick = sm.game.getCurrentTick()
	local pos = playerPosition( player, worldSelf )
	if raids then
		for _, raid in pairs( raids ) do
			if type( raid ) == "table" and raid.center then
				local attack = raid.attackData or {}
				local state
				if attack.attackTick then
					state = string.format( "атака через %d с", math.max( 0, math.floor( ( attack.attackTick - tick ) / 40 ) ) )
				elseif attack.spawnPositions then
					state = "атака идёт"
				elseif raid.needsSpawnPoints then
					state = "подготовка точек сброса"
				else
					state = "?"
				end
				local line = string.format( "Рейд ур.%s (растений %d): %s", tostring( raid.level or "?" ),
					type( raid.cropPositions ) == "table" and #raid.cropPositions or 0, state )
				if pos then
					line = line .. string.format( ", до центра %.0f м", horizontalDistance( pos, raid.center ) )
				end
				if type( attack.spawnPositions ) == "table" then
					local ctx = RSZ.newContext( world, raid.center, cfg, { extraPoints = raid.cropPositions, structures = false, protectCenter = false } )
					local dists = {}
					for _, sp in ipairs( attack.spawnPositions ) do
						if type( sp ) == "table" and sp.path then
							spawns[#spawns + 1] = sp.path
							local d = RSZ.nearestFarmDistance( ctx, sp.path, 512 )
							dists[#dists + 1] = d and string.format( "%.1f", d ) or "?"
						end
					end
					line = line .. ". Точки сброса до грядок: " .. table.concat( dists, ", " ) .. " м"
				end
				lines[#lines + 1] = line
			end
		end
	end
	if #lines == 0 then
		RSZ.tell( player, RSZ.CHAT_TAG .. "Активных рейдов в этом мире нет. Рейд начинается через минуту после посадки семян." )
		return
	end
	table.insert( lines, 1, RSZ.CHAT_TAG .. "Активные рейды:" )
	if #spawns > 0 then
		sendMarkers( worldSelf, player, {}, spawns, 30 )
		lines[#lines + 1] = "Столбики-маркеры — точки сброса, 30 с."
	end
	RSZ.tell( player, lines )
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
		local lines = {}
		if RSZ.lastReport then
			lines[#lines + 1] = RSZ.CHAT_TAG .. RSZ.formatDropReport( RSZ.lastReport )
		end
		if RSZ.lastWave then
			lines[#lines + 1] = RSZ.CHAT_TAG .. RSZ.formatWaveReport( RSZ.lastWave )
		end
		if #lines == 0 then
			lines[1] = RSZ.CHAT_TAG .. "Рейдов ещё не было."
		end
		RSZ.tell( player, lines )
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
	elseif sub == "raids" or sub == "рейды" then
		commandRaids( worldSelf, player )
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
		-- столбик из трёх маркеров — точка, куда упадут боты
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
	if not RSZ.patchRaidUtil() then
		RSZ.warn( "raid_util.lua FilterAndSelectPoints not found — this game version may pick raid drop points differently; only the final spawn check works" )
	end
	if cls.rsz_patched == true then -- rawget в песочнице игры нет
		return true
	end
	cls.rsz_patched = true

	-- sv_e_spawnRaiders наследуется от BaseWorld
	local originalSpawn = cls.sv_e_spawnRaiders
	cls.rsz_originalSpawn = originalSpawn
	if type( originalSpawn ) ~= "function" then
		RSZ.warn( "sv_e_spawnRaiders not found — final spawn check is not active" )
	end
	cls.sv_e_spawnRaiders = function( self, params, ... )
		local okCfg, cfg = pcall( RSZ.getConfig )
		if okCfg and cfg.enabled and type( params ) == "table" then
			local ok, err = pcall( RSZ.sv_guardRaiderPositions, self, params )
			if not ok then
				RSZ.warn( "spawn check failed:", tostring( err ) )
			end
		end
		if originalSpawn then
			RSZ._inSpawn = RSZ._inSpawn + 1
			local ok, err = pcall( originalSpawn, self, params, ... )
			RSZ._inSpawn = RSZ._inSpawn - 1
			if not ok then
				error( err, 0 )
			end
		end
	end
	RSZ.hooks.spawnGuard = type( originalSpawn ) == "function"

	-- если raid_util.lua загрузится заново, перехваты ставятся снова
	local originalFixed = cls.server_onFixedUpdate
	cls.server_onFixedUpdate = function( self, ... )
		if RSZ.raidUtilNeedsPatch() then
			pcall( RSZ.patchRaidUtil )
		end
		if originalFixed then
			return originalFixed( self, ... )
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
	if cls.rsz_patched == true then -- rawget в песочнице игры нет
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
