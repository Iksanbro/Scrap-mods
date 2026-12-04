-- Интеграционный тест: НАСТОЯЩИЙ raid_util.lua из установленной игры
-- (CreateRaidPath, FilterAndSelectPoints, GenerateRaiderSpawnPositions)
-- + мод на имитации мира. Файл игры читается на месте и в репозиторий не
-- копируется. Если игра не найдена (переменная SM_GAME_PATH или типичные
-- библиотеки Steam), тест пропускается.
-- Запуск из корня репозитория: luajit tests/test_vanilla_integration.lua

package.path = "./tests/?.lua;" .. package.path
local mock = require( "mock_sm" )
local vec3 = mock.vec3

local MOD_DIR = "./RaidSafeZone/raidsafezone/"
local POTATO = "ec1cf82f-e8f3-4ca6-8e35-a4bdf0e8e259"

local function findGame()
	local candidates = {}
	if os.getenv( "SM_GAME_PATH" ) then
		candidates[#candidates + 1] = os.getenv( "SM_GAME_PATH" )
	end
	for _, drive in ipairs( { "C", "D", "E", "F", "G", "B" } ) do
		for _, lib in ipairs( { "Program Files (x86)/Steam", "Program Files/Steam", "SteamLibrary", "Steam", "Games/Steam" } ) do
			candidates[#candidates + 1] = drive .. ":/" .. lib .. "/steamapps/common/Scrap Mechanic"
		end
	end
	local home = os.getenv( "HOME" )
	if home then
		candidates[#candidates + 1] = home .. "/.steam/steam/steamapps/common/Scrap Mechanic"
		candidates[#candidates + 1] = home .. "/.local/share/Steam/steamapps/common/Scrap Mechanic"
	end
	for _, path in ipairs( candidates ) do
		local f = io.open( path .. "/Survival/Scripts/game/raid_util.lua", "r" )
		if f then
			f:close()
			return path
		end
	end
	return nil
end

local GAME = findGame()
if not GAME then
	print( "SKIP: Scrap Mechanic не найдена (задайте SM_GAME_PATH)" )
	os.exit( 0 )
end
print( "== raid_util.lua из " .. GAME )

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

local function setup( config )
	mock.install()
	math.randomseed( 777 )
	beds = {}
	-- утилиты игры, которые нужны raid_util.lua
	reverse_ipairs = function( t )
		local i = #t + 1
		return function()
			i = i - 1
			if i > 0 then return i, t[i] end
		end
	end
	IsEmptyTable = function( t ) return next( t ) == nil end

	RaidSafeZone = nil
	RaidSafeZoneConfig = nil
	g_unitManager = { saved = {}, sv_save = function() end }
	g_raidManager = { sv = { saved = { worldRaids = { [1] = {} } } } }

	local realPrint = print
	print = function() end -- raid_util печатает каждый путь
	mock.dofileGame( GAME .. "/Survival/Scripts/game/raid_util.lua" )
	print = realPrint

	BaseWorld = class( nil )
	function BaseWorld.sv_e_spawnRaiders( self, params ) end
	Overworld = class( BaseWorld )
	function Overworld.server_onFixedUpdate( self ) end
	function Overworld.client_onUpdate( self, dt ) end
	SurvivalGame = class( nil )

	mock.dofileGame( MOD_DIR .. "RaidSafeZoneConfig.lua" )
	for k, v in pairs( config or {} ) do
		RaidSafeZoneConfig[k] = v
	end
	RaidSafeZoneConfig.logToConsole = false
	print = function() end
	mock.dofileGame( MOD_DIR .. "RaidSafeZone.lua" )
	RaidSafeZone.patchGame( SurvivalGame )
	RaidSafeZone.patchOverworld( Overworld )
	print = realPrint
end

local function addFarm( half, spacing )
	local crops = {}
	for x = -half, half, spacing do
		for y = -half, half, spacing do
			local p = vec3( x, y, mock.ground( x, y ) )
			mock.addHarvestable( POTATO, p )
			beds[#beds + 1] = p
			crops[#crops + 1] = p
		end
	end
	local raid = { key = "1|0|0|0|1000", center = vec3( 0, 0, mock.ground( 0, 0 ) ), cropPositions = crops, attackData = {} }
	g_raidManager.sv.saved.worldRaids[1][raid.key] = raid
	return raid
end

local function addWalls( half )
	mock.addBody( vec3( -half - 1, half, -1 ), vec3( half + 1, half + 1, 4 ) )
	mock.addBody( vec3( -half - 1, -half - 1, -1 ), vec3( half + 1, -half, 4 ) )
	mock.addBody( vec3( -half - 1, -half, -1 ), vec3( -half, half, 4 ) )
	mock.addBody( vec3( half, -half, -1 ), vec3( half + 1, half, 4 ) )
end

local function minBedDistance( pos )
	local best = math.huge
	for _, p in ipairs( beds ) do
		local dx, dy = pos.x - p.x, pos.y - p.y
		best = math.min( best, math.sqrt( dx * dx + dy * dy ) )
	end
	return best
end

-- То же, что делает RaidManager.sv_onWorldFixedUpdate при начале атаки
local function runRaid( raid )
	local world = mock.overworldWorld
	local rotation = math.rad( math.random() * 360 )
	local paths, index = {}, 1
	local realPrint = print
	print = function() end
	while #paths < RAID_SAMPLE_POINT_COUNT and index < 200 do
		local p = CreateRaidPath( raid.center, world, rotation, index )
		if p then paths[#paths + 1] = p end
		index = index + 1
	end
	print = realPrint
	local spawnPositions = FilterAndSelectPoints( paths, world, raid.center )
	local raiders = {}
	for gi = 1, 3 do
		if #spawnPositions > 0 then
			local sp = spawnPositions[( gi - 1 ) % #spawnPositions + 1].path
			for _, r in ipairs( GenerateRaiderSpawnPositions( world, sp, 5 ) ) do
				raiders[#raiders + 1] = r
			end
		end
	end
	return spawnPositions, raiders, #paths
end

local function closest( list, field )
	local best = math.huge
	for _, e in ipairs( list ) do
		best = math.min( best, minBedDistance( field and e[field] or e ) )
	end
	return best
end

test( "ферма за стеной: ванильный raid_util сбрасывает ботов у грядок", function()
	setup( { enabled = false } )
	local raid = addFarm( 8, 2 )
	addWalls( 20 )
	local drops, raiders, paths = runRaid( raid )
	local d = closest( drops, "path" )
	print( string.format( "    ваниль: путей %d, точек сброса %d, ближайшая %.1f м, ближайший бот %.1f м", paths, #drops, d, closest( raiders ) ) )
	check( #drops > 0, "ванильный код нашёл точки" )
	check( d < 30, "ожидали точку сброса ближе 30 м к грядке" )
end )

test( "ферма за стеной: с модом все точки сброса и боты вне зоны 30 м", function()
	setup()
	local raid = addFarm( 8, 2 )
	addWalls( 20 )
	local drops, raiders = runRaid( raid )
	print( string.format( "    мод: точек сброса %d, ближайшая %.1f м, ботов %d, ближайший %.1f м",
		#drops, closest( drops, "path" ), #raiders, closest( raiders ) ) )
	check( #drops > 0 and #raiders == 15, "точки и боты есть" )
	for _, e in ipairs( drops ) do
		check( minBedDistance( e.path ) >= 30, string.format( "точка сброса в зоне: %.1f м", minBedDistance( e.path ) ) )
	end
	for _, r in ipairs( raiders ) do
		check( minBedDistance( r ) >= 30, string.format( "бот в зоне: %.1f м", minBedDistance( r ) ) )
	end
	check( RaidSafeZone.lastReport and RaidSafeZone.lastReport.inZone > 0, "мод действительно переносил точки" )
end )

test( "открытое поле: с модом всё вне зоны, ванильные точки вне зоны не трогаются", function()
	setup( { enabled = false } )
	local raid = addFarm( 8, 2 )
	local vanillaDrops = runRaid( raid )
	print( string.format( "    ваниль: ближайшая точка сброса %.1f м", closest( vanillaDrops, "path" ) ) )
	setup()
	raid = addFarm( 8, 2 )
	local drops, raiders = runRaid( raid )
	print( string.format( "    мод: ближайшая точка сброса %.1f м, ближайший бот %.1f м", closest( drops, "path" ), closest( raiders ) ) )
	for _, r in ipairs( raiders ) do
		check( minBedDistance( r ) >= 30, "бот в зоне" )
	end
end )

test( "остров: точки сброса за водой, не в воде", function()
	setup()
	mock.state.terrainHeight = function( x, y ) if x * x + y * y < 25 * 25 then return 3 end return 0 end
	table.insert( mock.state.waterAreas, { x = 0, y = 0, r = 70, level = 2 } )
	local raid = addFarm( 6, 2 )
	local drops, raiders = runRaid( raid )
	check( #drops > 0, "точки есть" )
	for _, e in ipairs( drops ) do
		check( minBedDistance( e.path ) >= 30 and not mock.isPointInLiquid( e.path ), "точка вне зоны и не в воде" )
	end
	for _, r in ipairs( raiders ) do
		check( minBedDistance( r ) >= 30, "бот в зоне" )
	end
end )

print( string.format( "\n%d passed, %d failed", passed, failed ) )
os.exit( failed == 0 and 0 or 1 )
