-- Офлайн-тесты RaidSafeZone 2.x (рейды через RaidManager).
-- Запуск из корня репозитория: luajit tests/test_raidsafezone.lua
-- (без luajit: python tests/lua_host.py tests/test_raidsafezone.lua — LuaJIT из игры)

package.path = "./tests/?.lua;" .. package.path
local mock = require( "mock_sm" )
local vec3 = mock.vec3

local MOD_DIR = "./RaidSafeZone/raidsafezone/"
local SOIL = "b39349ae-9b7e-48e2-8e9d-6f9dc6472fd6"
local NEGLECTED = "f68f163d-d4c1-448c-865d-4ebb2826b6ce"
local POTATO = "ec1cf82f-e8f3-4ca6-8e35-a4bdf0e8e259"
local CHILI = "81f76937-af88-4882-a64c-bc86a4092c20"

local passed, failed = 0, 0
local function check( cond, msg )
	if cond then
		passed = passed + 1
	else
		failed = failed + 1
		print( "  FAIL: " .. msg )
	end
end

local function test( name, fn )
	print( "* " .. name )
	local ok, err = pcall( fn )
	if not ok then
		failed = failed + 1
		print( "  ERROR: " .. tostring( err ) )
	end
end

local beds = {}
local vanilla = {}

-- ---------------------------------------------------------------------
--  Мир: мок API + заглушки ванильных функций (raid_util.lua, BaseWorld)
-- ---------------------------------------------------------------------

local function setup( opts )
	opts = opts or {}
	mock.install()
	math.randomseed( opts.seed or 12345 )
	beds = {}
	vanilla = { filterCalls = 0, spreadCalls = 0, spawnCalls = 0 }

	RaidSafeZone = nil
	RaidSafeZoneConfig = nil
	g_unitManager = { saved = { hostSettings = {} }, saves = 0 }
	function g_unitManager:sv_save() self.saves = self.saves + 1 end
	g_raidManager = { sv = { saved = { worldRaids = { [1] = {} }, fleeingRaids = {} } } }

	-- raid_util.lua: здесь FilterAndSelectPoints просто превращает точки в { path, material }
	FilterAndSelectPoints = function( spawnPoints, world, attackPosition )
		vanilla.filterCalls = vanilla.filterCalls + 1
		local out = {}
		for i, sp in ipairs( spawnPoints ) do
			out[i] = { path = sp.path, material = "grass" }
		end
		return out
	end
	-- разброс «подсолнухом» до 4 м вокруг точки сброса
	GenerateRaiderSpawnPositions = function( world, basePos, count )
		vanilla.spreadCalls = vanilla.spreadCalls + 1
		local positions = {}
		for i = 1, count do
			local r = math.min( math.sqrt( i - 0.5 ), 4 )
			local th = 2 * math.pi * i / 2.618
			positions[i] = vec3( basePos.x + r * math.cos( th ), basePos.y + r * math.sin( th ), basePos.z )
		end
		return positions
	end
	GetRaidCellRange = function() return 1 end

	BaseWorld = class( nil )
	function BaseWorld.client_onUpdate( self, dt ) self.baseUpdates = ( self.baseUpdates or 0 ) + 1 end
	function BaseWorld.server_onFixedUpdate( self ) self.baseFixed = ( self.baseFixed or 0 ) + 1 end
	function BaseWorld.sv_e_spawnRaiders( self, params )
		vanilla.spawnCalls = vanilla.spawnCalls + 1
		local positions = params.raiderPositions or GenerateRaiderSpawnPositions( self.world, params.spawnPos, #params.raiders )
		for i = 1, #params.raiders do
			sm.unit.createUnit( params.raiders[i], positions[i], 0, { raidKey = params.raidKey, lootType = "farmraid" } )
		end
	end
	Overworld = class( BaseWorld )
	function Overworld.client_onUpdate( self, dt ) BaseWorld.client_onUpdate( self, dt ) end
	function Overworld.server_onFixedUpdate( self ) BaseWorld.server_onFixedUpdate( self ) end

	SurvivalGame = class( nil )
	function SurvivalGame.bindChatCommands( self ) self.vanillaBound = true end
	function SurvivalGame.cl_onChatCommand( self, params ) self.vanillaClientChat = params end
	function SurvivalGame.client_showMessage( self, msg ) sm.gui.chatMessage( msg ) end

	mock.dofileGame( MOD_DIR .. "RaidSafeZoneConfig.lua" )
	for k, v in pairs( opts.config or {} ) do
		RaidSafeZoneConfig[k] = v
	end
	RaidSafeZoneConfig.logToConsole = false
	mock.dofileGame( MOD_DIR .. "RaidSafeZone.lua" )
	RaidSafeZone.random = math.random
	RaidSafeZone.patchGame( SurvivalGame )
	RaidSafeZone.patchOverworld( Overworld )

	local sent = {}
	local world = {
		world = mock.overworldWorld,
		network = {
			sendToClient = function( _, player, name, data ) table.insert( sent, { player = player, name = name, data = data } ) end,
			sendToClients = function( _, name, data ) table.insert( sent, { name = name, data = data } ) end,
		},
	}
	setmetatable( world, { __index = Overworld } )
	return world, sent
end

-- Ферма: грядки с растениями в квадрате вокруг (cx, cy)
local function addFarm( cx, cy, half, spacing, uuidString )
	local crops = {}
	for x = cx - half, cx + half, spacing do
		for y = cy - half, cy + half, spacing do
			local p = vec3( x, y, mock.ground( x, y ) )
			mock.addHarvestable( uuidString or POTATO, p )
			beds[#beds + 1] = p
			crops[#crops + 1] = p
		end
	end
	return crops
end

-- Рейд в RaidManager (центр = середина растений)
local function addRaid( crops, key )
	local sx, sy, sz = 0, 0, 0
	for _, p in ipairs( crops ) do
		sx, sy, sz = sx + p.x, sy + p.y, sz + p.z
	end
	local n = math.max( #crops, 1 )
	local raid = {
		key = key or "1|0|0|0|1000",
		center = vec3( sx / n, sy / n, sz / n ),
		cropPositions = crops,
		level = 2,
		value = 30,
		attackData = {},
	}
	g_raidManager.sv.saved.worldRaids[1][raid.key] = raid
	return raid
end

-- Стена-квадрат вокруг точки (без проходов)
local function addWalls( c, half, height )
	local h = height or 4
	mock.addBody( vec3( c.x - half - 1, c.y + half, -1 ), vec3( c.x + half + 1, c.y + half + 1, h ) )
	mock.addBody( vec3( c.x - half - 1, c.y - half - 1, -1 ), vec3( c.x + half + 1, c.y - half, h ) )
	mock.addBody( vec3( c.x - half - 1, c.y - half, -1 ), vec3( c.x - half, c.y + half, h ) )
	mock.addBody( vec3( c.x + half, c.y - half, -1 ), vec3( c.x + half + 1, c.y + half, h ) )
end

local function minBedDistance( pos )
	local best = math.huge
	for _, p in ipairs( beds ) do
		local dx, dy = pos.x - p.x, pos.y - p.y
		best = math.min( best, math.sqrt( dx * dx + dy * dy ) )
	end
	return best
end

local function flatDistance( a, b )
	local dx, dy = a.x - b.x, a.y - b.y
	return math.sqrt( dx * dx + dy * dy )
end

-- Ванильный CreateRaidPath: 45 м от центра, при отсутствии пути — шаг 10 % к ферме
local function vanillaDropPoints( center, count )
	local points = {}
	local filter = sm.physics.filter.default - sm.physics.filter.harvestable
	for i = 0, 17 do
		local dir = vec3( 1, 0, 0 ):rotateZ( math.rad( 20 * i + 7 ) )
		local mult = 1.0
		while mult > 0.05 do
			local p = center + dir * ( 45 * mult )
			local ok, hit = sm.physics.raycast( p + vec3( 0, 0, 128 ), p - vec3( 0, 0, 128 ), nil, filter )
			if ok and hit.type == "terrainSurface" and not mock.isPointInLiquid( hit.pointWorld ) then
				local path = sm.pathfinder.getWorldPath( mock.overworldWorld, hit.pointWorld, center )
				if #path > 0 and flatDistance( path[#path].toNode:getPosition(), center ) <= 15 then
					points[#points + 1] = { path = hit.pointWorld }
					break
				end
			end
			mult = mult - 0.1
		end
		if #points >= ( count or 3 ) then
			break
		end
	end
	return points
end

-- Конвейер RaidManager: точки сброса -> разброс -> sv_e_spawnRaiders по группам
local function runRaid( world, raid, dropPoints, groupSizes )
	local spawnPositions = FilterAndSelectPoints( dropPoints, world.world, raid.center )
	raid.attackData.spawnPositions = spawnPositions
	if #spawnPositions == 0 then
		return spawnPositions
	end
	for gi, size in ipairs( groupSizes or { 3, 3 } ) do
		local sp = spawnPositions[( gi - 1 ) % #spawnPositions + 1].path
		local rp = GenerateRaiderSpawnPositions( world.world, sp, size )
		local raiders = {}
		for k = 1, size do
			raiders[k] = mock.uuid( "totebot" )
		end
		world:sv_e_spawnRaiders( { raidKey = raid.key, attackPos = raid.center, raiders = raiders, spawnPos = sp, raiderPositions = rp } )
	end
	return spawnPositions
end

local function broadcasts()
	local list = {}
	for _, e in ipairs( mock.state.events ) do
		if e.name == "sv_e_rsz_broadcast" then
			for _, line in ipairs( e.params.lines ) do
				list[#list + 1] = line
			end
		end
	end
	return list
end

local function lastEventLines( name )
	for i = #mock.state.events, 1, -1 do
		local e = mock.state.events[i]
		if e.name == name then return e.params.lines end
	end
	return nil
end

-- =====================================================================
--  Точки сброса
-- =====================================================================

test( "ваниль: ферма за стеной — точки сброса оказываются у самых грядок (воспроизведение бага)", function()
	setup( { config = { enabled = false } } )
	local crops = addFarm( 0, 0, 8, 2 )
	local raid = addRaid( crops )
	addWalls( raid.center, 20 )
	local drops = vanillaDropPoints( raid.center )
	check( #drops == 3, "ванильный алгоритм нашёл 3 точки" )
	local worst = math.huge
	for _, d in ipairs( drops ) do
		worst = math.min( worst, minBedDistance( d.path ) )
	end
	print( string.format( "    ваниль: ближайшая точка сброса в %.1f м от грядки", worst ) )
	check( worst < 30, "ожидали точку сброса внутри 30 м" )
	local result = FilterAndSelectPoints( drops, mock.overworldWorld, raid.center )
	check( result[1].path == drops[1].path, "выключенный мод ничего не меняет" )
	check( RaidSafeZone.lastReport == nil, "без отчёта" )
end )

test( "мод: точки сброса за стеной переносятся за пределы зоны 30 м", function()
	local world = setup()
	local crops = addFarm( 0, 0, 8, 2 )
	local raid = addRaid( crops )
	addWalls( raid.center, 20 )
	local drops = vanillaDropPoints( raid.center )
	local result = FilterAndSelectPoints( drops, world.world, raid.center )
	check( #result == 3, "все точки сохранены: " .. #result )
	local closest = math.huge
	for _, entry in ipairs( result ) do
		local d = minBedDistance( entry.path )
		closest = math.min( closest, d )
		check( d >= 30, string.format( "точка в зоне: %.1f м", d ) )
		check( entry.material == "grass", "остальные поля точки сохранены" )
		check( flatDistance( entry.path, raid.center ) > 25, "точка снаружи стены (с отступом)" )
		check( not mock.isPointInLiquid( entry.path ), "точка не в воде" )
	end
	print( string.format( "    мод: ближайшая точка сброса в %.1f м от грядки", closest ) )
	local r = RaidSafeZone.lastReport
	check( r and r.inZone == 3 and r.relocated == 3 and not r.cancelled, "отчёт: 3 перенесено" )
	check( r.relaxed == 3 and r.relaxedWhy == "нет пути до фермы", "стена: путь не найден — ослабление учтено" )
	check( r.raidKey == raid.key, "рейд найден по центру" )
	local b = broadcasts()
	check( #b == 1 and b[1]:find( "отодвинуто 3" ), "сообщение в чат" )
	check( closest <= 30 + 6 + 6 + 2, string.format( "точка не уходит слишком далеко: %.1f", closest ) )
end )

test( "полный рейд: все боты появляются вне зоны, параметры рейда сохраняются", function()
	local world = setup()
	local crops = addFarm( 0, 0, 8, 2 )
	local raid = addRaid( crops )
	addWalls( raid.center, 20 )
	runRaid( world, raid, vanillaDropPoints( raid.center ), { 5, 4, 6 } )
	check( #mock.state.units == 15, "создано 15 ботов: " .. #mock.state.units )
	for _, u in ipairs( mock.state.units ) do
		check( minBedDistance( u.pos ) >= 30, string.format( "бот в зоне: %.1f м", minBedDistance( u.pos ) ) )
		check( u.params.raidKey == raid.key and u.params.lootType == "farmraid", "параметры ванильного рейдера" )
	end
	check( vanilla.spawnCalls == 3, "ванильный sv_e_spawnRaiders вызван для каждой группы" )
	check( RaidSafeZone.lastWave and RaidSafeZone.lastWave.moved == 0, "финальной проверке нечего исправлять" )
end )

test( "открытая ферма: точка в зоне переносится к границе зоны, с путём до фермы", function()
	local world = setup()
	local crops = addFarm( 0, 0, 6, 2 )
	local raid = addRaid( crops )
	local result = FilterAndSelectPoints( { { path = vec3( 12, 3, 0 ) } }, world.world, raid.center )
	local p = result[1].path
	local d = minBedDistance( p )
	check( d >= 30 and d <= 40, string.format( "точка у границы зоны: %.1f м", d ) )
	check( RaidSafeZone.lastReport.relaxed == 0, "точка без ослаблений (есть путь)" )
	check( p.x > 0, "направление сохранено (восток)" )
end )

test( "точки вне зоны не трогаются, сообщений нет", function()
	local world = setup()
	local crops = addFarm( 0, 0, 6, 2 )
	local raid = addRaid( crops )
	local far = { { path = vec3( 60, 0, 0 ) }, { path = vec3( -50, 20, 0 ) } }
	local result = FilterAndSelectPoints( far, world.world, raid.center )
	check( result[1].path == far[1].path and result[2].path == far[2].path, "позиции прежние" )
	check( RaidSafeZone.lastReport.inZone == 0, "в зоне — 0" )
	check( #broadcasts() == 0, "без сообщений в чат" )
end )

test( "вода: ферма на острове — точки сброса на берегу за водой", function()
	local world = setup()
	mock.state.terrainHeight = function( x, y ) if x * x + y * y < 25 * 25 then return 3 end return 0 end
	table.insert( mock.state.waterAreas, { x = 0, y = 0, r = 70, level = 2 } )
	local crops = addFarm( 0, 0, 6, 2 )
	local raid = addRaid( crops )
	local drops = vanillaDropPoints( raid.center )
	check( #drops == 3, "ванильные точки на острове" )
	local result = FilterAndSelectPoints( drops, world.world, raid.center )
	check( #result == 3, "все точки перенесены" )
	for _, e in ipairs( result ) do
		check( flatDistance( e.path, raid.center ) > 70, string.format( "точка в воде: %.1f м от центра", flatDistance( e.path, raid.center ) ) )
		check( not mock.isPointInLiquid( e.path ), "не в воде" )
	end
end )

test( "перепад высот: плато над фермой используется, только если нет другого места", function()
	local world = setup()
	mock.state.terrainHeight = function( x, y ) if x < -28 then return 60 end return 0 end
	local crops = addFarm( 0, 0, 6, 2 )
	local raid = addRaid( crops )
	local result = FilterAndSelectPoints( { { path = vec3( -10, 0, 0 ) } }, world.world, raid.center )
	check( result[1].path.z < 30, "точка не на плато: z=" .. result[1].path.z )
	check( minBedDistance( result[1].path ) >= 30, "вне зоны" )
end )

test( "некуда сбросить + skip: точки убираются, рейд отменяется, игроки уведомлены", function()
	local world = setup()
	table.insert( mock.state.holes, { x = 0, y = 0, r = 2000, minR = 20 } )
	local crops = addFarm( 0, 0, 6, 2 )
	local raid = addRaid( crops )
	local result = FilterAndSelectPoints( { { path = vec3( 10, 0, 0 ) }, { path = vec3( -10, 0, 0 ) } }, world.world, raid.center )
	check( #result == 0, "пустой список — ванильный RaidManager закроет рейд" )
	check( RaidSafeZone.lastReport.cancelled and RaidSafeZone.lastReport.removed == 2, "отчёт об отмене" )
	local b = broadcasts()
	check( #b == 1 and b[1]:find( "ОТМЕНЁН" ), "сообщение об отмене" )
end )

test( "некуда сбросить + skip=false: остаются ванильные точки", function()
	local world = setup( { config = { skipIfNoSafeSpot = false } } )
	table.insert( mock.state.holes, { x = 0, y = 0, r = 2000, minR = 20 } )
	local crops = addFarm( 0, 0, 6, 2 )
	local raid = addRaid( crops )
	local drops = { { path = vec3( 10, 0, 0 ) } }
	local result = FilterAndSelectPoints( drops, world.world, raid.center )
	check( #result == 1 and result[1].path == drops[1].path, "ванильная точка" )
	check( RaidSafeZone.lastReport.vanillaKept == 1, "счётчик" )
end )

test( "ошибка внутри мода -> ванильный результат", function()
	local world = setup()
	local raid = addRaid( addFarm( 0, 0, 6, 2 ) )
	RaidSafeZone.relocate = function() error( "boom" ) end
	local drops = { { path = vec3( 5, 0, 0 ) } }
	local result = FilterAndSelectPoints( drops, world.world, raid.center )
	check( #result == 1 and result[1].path == drops[1].path, "ванильная точка при ошибке" )
end )

test( "растения рейда защищены, даже если поиск harvestable ничего не вернул", function()
	local world = setup()
	local crops = {}
	for x = -6, 6, 3 do
		crops[#crops + 1] = vec3( x, 0, 0 )
		beds[#beds + 1] = crops[#crops]
	end
	local raid = addRaid( crops )
	local result = FilterAndSelectPoints( { { path = vec3( 0, 10, 0 ) } }, world.world, raid.center )
	check( minBedDistance( result[1].path ) >= 30, "точка вне зоны по cropPositions" )
	check( RaidSafeZone.lastReport.farmPoints == #crops, "грядки взяты из рейда" )
end )

test( "пустая грядка (почва) и новые культуры тоже считаются фермой", function()
	local world = setup()
	local crops = addFarm( 0, 0, 4, 2 )
	addFarm( 45, 0, 0, 2, SOIL ) -- пустая грядка в 45 м к востоку
	addFarm( -45, 0, 0, 2, CHILI ) -- перец чили (новая культура)
	local raid = addRaid( crops )
	local result = FilterAndSelectPoints( { { path = vec3( 40, 0, 0 ) }, { path = vec3( -40, 2, 0 ) } }, world.world, raid.center )
	for _, e in ipairs( result ) do
		check( minBedDistance( e.path ) >= 30, string.format( "точка у грядки: %.1f м", minBedDistance( e.path ) ) )
	end
end )

test( "заброшенные грядки мира не создают зону (по умолчанию)", function()
	local world = setup()
	local raid = addRaid( addFarm( 0, 0, 4, 2 ) )
	mock.addHarvestable( NEGLECTED, vec3( 60, 0, 0 ) )
	local p = { { path = vec3( 62, 0, 0 ) } }
	local result = FilterAndSelectPoints( p, world.world, raid.center )
	check( result[1].path == p[1].path, "у заброшенной грядки сбрасывать можно" )
	setup( { config = { includeNeglectedSoil = true } } )
	raid = addRaid( addFarm( 0, 0, 4, 2 ) )
	mock.addHarvestable( NEGLECTED, vec3( 60, 0, 0 ) )
	result = FilterAndSelectPoints( { { path = vec3( 62, 0, 0 ) } }, mock.overworldWorld, raid.center )
	check( flatDistance( result[1].path, vec3( 60, 0, 0 ) ) >= 30, "с includeNeglectedSoil зона есть" )
end )

-- =====================================================================
--  Разброс, финальная проверка, страховка
-- =====================================================================

test( "разброс: боты, задвинутые в зону, ставятся в точку сброса", function()
	local world = setup()
	local raid = addRaid( addFarm( 0, 0, 0, 2 ) ) -- одна грядка в (0,0)
	local base = vec3( 31, 0, 0 )
	local positions = GenerateRaiderSpawnPositions( world.world, base, 12 )
	local replaced = 0
	for _, p in ipairs( positions ) do
		check( minBedDistance( p ) >= 30, string.format( "бот в зоне: %.1f", minBedDistance( p ) ) )
		if p == base then replaced = replaced + 1 end
	end
	check( replaced > 0, "часть позиций заменена точкой сброса" )
end )

test( "финальная проверка: позиции из старого сейва / повторного появления переносятся", function()
	local world = setup()
	local raid = addRaid( addFarm( 0, 0, 6, 2 ) )
	local raiders = { mock.uuid( "haybot" ), mock.uuid( "totebot" ), mock.uuid( "totebot" ) }
	local inside = { vec3( 3, 3, 0 ), vec3( 3, 3, 0 ), vec3( 50, 0, 0 ) }
	world:sv_e_spawnRaiders( { raidKey = raid.key, attackPos = raid.center, raiders = raiders, raiderPositions = inside } )
	check( #mock.state.units == 3, "все боты созданы" )
	for _, u in ipairs( mock.state.units ) do
		check( minBedDistance( u.pos ) >= 30, "бот вне зоны" )
	end
	check( mock.state.units[3].pos == inside[3], "бот вне зоны не перенесён" )
	check( RaidSafeZone.lastWave.moved == 2, "перенесено 2" )
	check( #broadcasts() == 1, "сообщение в чат" )
end )

test( "финальная проверка без готовых позиций: переносится spawnPos", function()
	local world = setup()
	local raid = addRaid( addFarm( 0, 0, 6, 2 ) )
	world:sv_e_spawnRaiders( { raidKey = raid.key, attackPos = raid.center, raiders = { mock.uuid( "a" ), mock.uuid( "b" ) }, spawnPos = vec3( 2, 2, 0 ) } )
	check( #mock.state.units == 2, "созданы" )
	for _, u in ipairs( mock.state.units ) do
		check( minBedDistance( u.pos ) >= 30, "бот вне зоны" )
	end
end )

test( "финальная проверка: нет места + skip — бот не создаётся", function()
	local world = setup()
	table.insert( mock.state.holes, { x = 0, y = 0, r = 2000, minR = 20 } )
	local raid = addRaid( addFarm( 0, 0, 6, 2 ) )
	world:sv_e_spawnRaiders( { raidKey = raid.key, attackPos = raid.center, raiders = { mock.uuid( "a" ) }, raiderPositions = { vec3( 1, 1, 0 ) } } )
	check( #mock.state.units == 0, "бот в зоне не создан" )
	check( RaidSafeZone.lastWave.removed == 1, "отчёт" )
end )

test( "страховка createUnit: чужой рейдер (raidKey) переносится, обычный юнит — нет", function()
	setup()
	local raid = addRaid( addFarm( 0, 0, 6, 2 ) )
	sm.unit.createUnit( mock.uuid( "haybot" ), vec3( 1, 1, 0 ), 0, { raidKey = raid.key } )
	sm.unit.createUnit( mock.uuid( "woc" ), vec3( 1, 1, 0 ), 0, {} )
	check( #mock.state.units == 2, "оба созданы" )
	check( minBedDistance( mock.state.units[1].pos ) >= 30, "рейдер перенесён" )
	check( mock.state.units[2].pos == vec3( 1, 1, 0 ), "обычный юнит на месте" )
	check( RaidSafeZone.hooks.createUnit == true, "страховка установлена" )
end )

test( "страховка: нет места -> рейдер не создаётся", function()
	setup()
	table.insert( mock.state.holes, { x = 0, y = 0, r = 2000, minR = 20 } )
	local raid = addRaid( addFarm( 0, 0, 6, 2 ) )
	local r = sm.unit.createUnit( mock.uuid( "haybot" ), vec3( 1, 1, 0 ), 0, { raidKey = raid.key } )
	check( r == nil and #mock.state.units == 0, "не создан" )
end )

test( "GetRaidCellRange: авто, ручное значение, выключенный мод", function()
	setup()
	check( GetRaidCellRange() == 1, "радиус 30 -> 1" )
	setup( { config = { safeRadius = 40 } } )
	check( GetRaidCellRange() == 2, "радиус 40 -> 2" )
	setup( { config = { raidCellRange = 3 } } )
	check( GetRaidCellRange() == 3, "cells 3" )
	setup( { config = { safeRadius = 80, enabled = false } } )
	check( GetRaidCellRange() == 1, "мод выключен -> ваниль" )
end )

test( "перезагрузка raid_util.lua: перехваты ставятся снова, без двойной обёртки", function()
	local world = setup()
	check( RaidSafeZone.isOurs( FilterAndSelectPoints ), "перехват на месте" )
	local calls = 0
	FilterAndSelectPoints = function( sp ) calls = calls + 1; return sp end -- «ванильная» функция загружена заново
	world:server_onFixedUpdate()
	check( world.baseFixed == 1, "ванильный server_onFixedUpdate вызван" )
	check( RaidSafeZone.isOurs( FilterAndSelectPoints ), "перехват восстановлен" )
	RaidSafeZone.patchRaidUtil()
	world:server_onFixedUpdate()
	FilterAndSelectPoints( {}, world.world, vec3( 0, 0, 0 ) )
	check( calls == 1, "оригинал вызывается один раз: " .. calls )
end )

test( "повторная загрузка мода не оборачивает функции дважды", function()
	local world = setup()
	local spawn, filter = Overworld.sv_e_spawnRaiders, FilterAndSelectPoints
	mock.dofileGame( MOD_DIR .. "RaidSafeZone.lua" )
	RaidSafeZone.patchOverworld( Overworld )
	RaidSafeZone.patchGame( SurvivalGame )
	check( Overworld.sv_e_spawnRaiders == spawn and FilterAndSelectPoints == filter, "без двойной обёртки" )
	local raid = addRaid( addFarm( 0, 0, 6, 2 ) )
	runRaid( world, raid, { { path = vec3( 5, 0, 0 ) } }, { 4 } )
	check( #mock.state.units == 4 and vanilla.filterCalls == 1, "работает после перезагрузки" )
end )

test( "мод работает в песочнице игры (нет rawget, setmetatable и т. п.)", function()
	-- в игре 1.0.7a мод v2.0.0 падал: «attempt to call global 'rawget'»
	setup()
	local env = mock.gameEnv()
	check( env.rawget == nil and env.rawset == nil and env.setmetatable == nil and env.debug == nil, "песочница скрывает функции" )
	check( SurvivalGame.rsz_patched == true and Overworld.rsz_patched == true, "классы пропатчены" )
	check( RaidSafeZone.patchGame( SurvivalGame ) == true and RaidSafeZone.patchOverworld( Overworld ) == true, "повторный вызов без ошибок" )
end )

-- =====================================================================
--  Команды и визуализация
-- =====================================================================

test( "игра: /raidzone регистрируется и уходит на сервер, минуя ванильный обработчик", function()
	setup()
	local game = setmetatable( { network = {} }, { __index = SurvivalGame } )
	local toServer = {}
	game.network.sendToServer = function( _, name, params ) table.insert( toServer, { name = name, params = params } ) end
	game:bindChatCommands()
	check( game.vanillaBound, "ванильные команды по-прежнему регистрируются" )
	check( #mock.state.chatBindings == 1 and mock.state.chatBindings[1].cmd == "/raidzone", "команда /raidzone зарегистрирована" )
	game:cl_onChatCommand( { "/raidzone", "radius", "30" } )
	check( toServer[1] and toServer[1].name == "sv_n_rsz_command", "команда отправлена на сервер" )
	check( game.vanillaClientChat == nil, "ванильный обработчик не трогали" )
	game:cl_onChatCommand( { "/god" } )
	check( game.vanillaClientChat and game.vanillaClientChat[1] == "/god", "другие команды идут в ваниль" )
	game.sv = { saved = { overworld = mock.overworldWorld } }
	local player = { id = 1 }
	game:sv_n_rsz_command( { "/raidzone", "radius", "30" }, player )
	local ev = mock.state.events[#mock.state.events]
	check( ev.name == "sv_e_rsz_command" and ev.world == mock.overworldWorld and ev.params.player == player, "пересылка в мир" )
end )

test( "команды настройки: хост меняет радиус, значение сохраняется в сейв", function()
	local world = setup()
	local host = { id = 1 }
	world:sv_e_rsz_command( { "/raidzone", "radius", "55", player = host } )
	check( RaidSafeZone.getConfig().safeRadius == 55, "радиус 55" )
	check( g_unitManager.saved.raidSafeZone.safeRadius == 55 and g_unitManager.saves > 0, "сохранено в UnitManager" )
	world:sv_e_rsz_command( { "/raidzone", "радиус", "25", player = host } )
	check( RaidSafeZone.getConfig().safeRadius == 25, "русский алиас" )
	world:sv_e_rsz_command( { "/raidzone", "70", player = host } )
	check( RaidSafeZone.getConfig().safeRadius == 70, "короткая форма /raidzone 70" )
	check( RaidSafeZone.getConfig().maxSearchDistance >= 70 + 6 + 12, "предел поиска согласован с радиусом" )
	world:sv_e_rsz_command( { "/raidzone", "radius", "9999", player = host } )
	check( RaidSafeZone.getConfig().safeRadius == 200, "ограничение сверху" )
	world:sv_e_rsz_command( { "/raidzone", "cells", "2", player = host } )
	check( GetRaidCellRange() == 2, "cells меняет загрузку клеток" )
	world:sv_e_rsz_command( { "/raidzone", "off", player = host } )
	check( RaidSafeZone.getConfig().enabled == false, "выключение" )
	world:sv_e_rsz_command( { "/raidzone", "notify", "off", player = host } )
	check( RaidSafeZone.getConfig().notifyPlayers == false, "булев параметр" )
	world:sv_e_rsz_command( { "/raidzone", "reset", player = host } )
	local cfg = RaidSafeZone.getConfig()
	check( cfg.enabled == true and cfg.safeRadius == 30, "сброс к конфигу" )
end )

test( "команды: гость может смотреть, но не менять; статус показывает перехваты", function()
	local world = setup()
	local guest = { id = 2 }
	world:sv_e_rsz_command( { "/raidzone", "radius", "5", player = guest } )
	check( RaidSafeZone.getConfig().safeRadius == 30, "радиус не изменён" )
	local lines = lastEventLines( "sv_e_rsz_tell" )
	check( lines and lines[1]:find( "только хост" ), "сообщение об отказе" )
	world:sv_e_rsz_command( { "/raidzone", player = guest } )
	lines = lastEventLines( "sv_e_rsz_tell" )
	check( lines and #lines >= 4, "статус доступен" )
	local hookLine = lines[4] or ""
	check( hookLine:find( "точки сброса — да" ) and hookLine:find( "разброс ботов — да" ) and hookLine:find( "проверка перед появлением — да" ), "перехваты активны: " .. hookLine )
	world:sv_e_rsz_command( { "/raidzone", "help", player = guest } )
	lines = lastEventLines( "sv_e_rsz_tell" )
	check( lines and #lines == #RaidSafeZone.HELP, "справка" )
end )

test( "check/show/test/raids: визуализация и пробный подбор", function()
	local world, sent = setup()
	local raid = addRaid( addFarm( 0, 0, 8, 2 ) )
	local character = { worldPosition = vec3( 2, 2, 0 ) }
	function character:getWorld() return mock.overworldWorld end
	local player = { id = 1, character = character }

	world:sv_e_rsz_command( { "/raidzone", "check", player = player } )
	local lines = lastEventLines( "sv_e_rsz_tell" )
	check( lines and lines[1]:find( "ВНУТРИ" ), "игрок внутри зоны" )

	world:sv_e_rsz_command( { "/raidzone", "show", "20", player = player } )
	local msg = sent[#sent]
	check( msg and msg.name == "cl_n_rsz_show" and #msg.data.boundary > 60 and msg.data.seconds == 20, "граница отправлена клиенту" )
	for _, p in ipairs( msg.data.boundary ) do
		local d = minBedDistance( p )
		check( d >= 29 and d <= 32, string.format( "точка границы на %.1f м", d ) )
	end

	world:cl_n_rsz_show( msg.data )
	check( #mock.state.effects == #msg.data.boundary, "маркеры созданы" )
	check( mock.state.effects[1].params.visualization == true, "голографический режим" )
	world:client_onUpdate( 10 )
	check( not mock.state.effects[1].destroyed, "ещё видны" )
	world:client_onUpdate( 11 )
	check( mock.state.effects[1].destroyed, "убраны по таймеру" )
	check( world.baseUpdates == 2, "ванильный client_onUpdate вызывается" )

	world:sv_e_rsz_command( { "/raidzone", "test", "12", player = player } )
	msg = sent[#sent]
	check( #msg.data.spawns == 12, "12 тестовых точек" )
	for _, p in ipairs( msg.data.spawns ) do
		check( minBedDistance( p ) >= 30, "тестовая точка в зоне" )
	end
	lines = lastEventLines( "sv_e_rsz_tell" )
	check( lines and lines[1]:find( "без мода в зоне оказались бы" ), "сравнение с ванилью" )
	local allText = table.concat( lines or {}, "\n" )
	check( not allText:find( "отброшено: $" ) and not allText:find( "отброшено: \n" ), "нет пустого «отброшено:» (было в игре)" )
	check( #mock.state.units == 0, "test не создаёт ботов" )

	raid.attackData.spawnPositions = { { path = vec3( 50, 0, 0 ) }, { path = vec3( 0, -45, 0 ) } }
	world:sv_e_rsz_command( { "/raidzone", "raids", player = player } )
	lines = lastEventLines( "sv_e_rsz_tell" )
	check( lines and lines[2] and lines[2]:find( "атака идёт" ) and lines[2]:find( "Точки сброса до грядок" ), "список рейдов" )
	msg = sent[#sent]
	check( msg.name == "cl_n_rsz_show" and #msg.data.spawns == 2, "маркеры точек сброса" )
end )

test( "некорректный конфиг исправляется", function()
	setup( { config = { safeRadius = "abc", directionsPerRing = 1000, enabled = "yes", raidCellRange = 7, maxSearchDistance = 10 } } )
	local cfg = RaidSafeZone.getConfig()
	check( cfg.safeRadius == 30, "строка вместо числа -> по умолчанию" )
	check( cfg.directionsPerRing == 64, "ограничение направлений" )
	check( cfg.enabled == true, "неверный тип -> по умолчанию" )
	check( cfg.raidCellRange == 3, "ограничение клеток" )
	check( cfg.maxSearchDistance >= 30 + 6 + 12, "предел поиска не меньше зоны" )
end )

test( "производительность: ферма 100x100 м за стеной", function()
	local world = setup()
	local crops = addFarm( 0, 0, 50, 2 )
	local raid = addRaid( crops )
	addWalls( raid.center, 60 )
	local t0 = os.clock()
	local result = FilterAndSelectPoints( { { path = vec3( 30, 0, 0 ) }, { path = vec3( 0, 30, 0 ) }, { path = vec3( -30, -30, 0 ) } }, world.world, raid.center )
	local dt = os.clock() - t0
	print( string.format( "    %d грядок, %d лучей, %d путей, %.1f мс", #beds, mock.state.raycasts, mock.state.pathCalls, dt * 1000 ) )
	check( #result == 3, "все точки найдены" )
	for _, e in ipairs( result ) do
		check( minBedDistance( e.path ) >= 30, "вне зоны" )
	end
	check( dt < 1.0, "считается быстрее секунды" )
end )

print( string.format( "\n%d passed, %d failed", passed, failed ) )
os.exit( failed == 0 and 0 or 1 )
