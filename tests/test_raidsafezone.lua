-- Офлайн-тесты RaidSafeZone. Запуск: luajit tests/test_raidsafezone.lua (из корня репозитория)

package.path = "./tests/?.lua;" .. package.path
local mock = require( "mock_sm" )

local MOD_DIR = "./RaidSafeZone/raidsafezone/"
local SOIL = "b39349ae-9b7e-48e2-8e9d-6f9dc6472fd6"
local POTATO = "c42ad18d-797b-4196-ab79-86e222d8f767"
local CARROT = "6dd177f4-3312-4b1e-a986-4421b5e83bff"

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

-- Логика ванильного Overworld.sv_e_spawnRaiders (для сравнения "до/после")
local function vanillaSpawnRaiders( self, params )
	local attackPos = params.attackPos
	local incoming = {}
	for k, v in pairs( params.raiders ) do
		for _ = 1, v do incoming[#incoming + 1] = k end
	end
	for i = 1, #incoming do
		for _ = 1, 32 do
			local d = math.random( 50, 80 )
			local dir = sm.vec3.new( 0, 1, 0 ):rotateZ( math.rad( math.random( 359 ) ) )
			local unitPos = attackPos + dir * d
			local success, result = sm.physics.raycast( unitPos + sm.vec3.new( 0, 0, 128 ), unitPos + sm.vec3.new( 0, 0, -128 ), nil, -1 )
			if success and ( result.type == "limiter" or result.type == "terrainSurface" ) then
				sm.unit.createUnit( incoming[i], result.pointWorld, 0, { temporary = true, roaming = true, raider = true, tetherPoint = attackPos } )
				break
			end
		end
	end
end

local farmPoints = {}

-- Новый мир: мок API + свежие классы игры + загрузка мода
local function setup( opts )
	opts = opts or {}
	mock.install()
	math.randomseed( opts.seed or 12345 )
	farmPoints = {}

	RaidSafeZone = nil
	RaidSafeZoneConfig = nil
	g_unitManager = { saved = { hostSettings = {} }, saves = 0 }
	function g_unitManager:sv_save() self.saves = self.saves + 1 end

	BaseWorld = class( nil )
	function BaseWorld.client_onUpdate( self, dt ) self.baseUpdates = ( self.baseUpdates or 0 ) + 1 end
	Overworld = class( BaseWorld )
	Overworld.sv_e_spawnRaiders = opts.originalSpawn or vanillaSpawnRaiders
	function Overworld.client_onUpdate( self, dt ) BaseWorld.client_onUpdate( self, dt ) end
	function Overworld.sv_e_onChatCommand( self, params ) self.vanillaChat = params end

	SurvivalGame = class( nil )
	function SurvivalGame.bindChatCommands( self ) self.vanillaBound = true end
	function SurvivalGame.cl_onChatCommand( self, params ) self.vanillaClientChat = params end
	function SurvivalGame.client_showMessage( self, msg ) sm.gui.chatMessage( msg ) end

	dofile( MOD_DIR .. "RaidSafeZoneConfig.lua" )
	if opts.config then
		for k, v in pairs( opts.config ) do RaidSafeZoneConfig[k] = v end
	end
	RaidSafeZoneConfig.logToConsole = false
	dofile( MOD_DIR .. "RaidSafeZone.lua" )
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

local function addFarm( x0, y0, width, depth, spacing, uuidString )
	for x = x0, x0 + width, spacing do
		for y = y0, y0 + depth, spacing do
			local p = mock.vec3( x, y, 0 )
			mock.addHarvestable( uuidString or SOIL, p )
			farmPoints[#farmPoints + 1] = p
		end
	end
end

local function cellCentroid( cx, cy )
	local sx, sy, n = 0, 0, 0
	for _, p in ipairs( farmPoints ) do
		if math.floor( p.x / 64 ) == cx and math.floor( p.y / 64 ) == cy then
			sx, sy, n = sx + p.x, sy + p.y, n + 1
		end
	end
	return mock.vec3( sx / n, sy / n, 0 )
end

local function minFarmDistance( pos )
	local best = math.huge
	for _, p in ipairs( farmPoints ) do
		local dx, dy = pos.x - p.x, pos.y - p.y
		best = math.min( best, math.sqrt( dx * dx + dy * dy ) )
	end
	return best
end

local function raidersOf( n )
	return { [mock.uuid( "totebot" )] = n }
end

-- =====================================================================

test( "ваниль: на большой ферме боты появляются прямо на грядках (воспроизведение бага)", function()
	local world = setup( { config = { enabled = false } } )
	addFarm( -100, -100, 200, 200, 4 ) -- ферма 200x200 м, несколько клеток
	local attack = cellCentroid( 0, 0 )
	world:sv_e_spawnRaiders( { attackPos = attack, raiders = raidersOf( 30 ), wave = 1 } )
	local inside = 0
	for _, u in ipairs( mock.state.units ) do
		if minFarmDistance( u.pos ) < 40 then inside = inside + 1 end
	end
	print( string.format( "    ваниль: %d из %d ботов ближе 40 м к грядкам", inside, #mock.state.units ) )
	check( inside > 0, "ожидали, что ванильный спавн ставит ботов в ферму" )
end )

test( "мод: на той же ферме ни один бот не появляется ближе safeRadius", function()
	local world = setup()
	addFarm( -100, -100, 200, 200, 4 )
	local attack = cellCentroid( 0, 0 )
	world:sv_e_spawnRaiders( { attackPos = attack, raiders = raidersOf( 30 ), wave = 1 } )
	check( #mock.state.units == 30, "должны появиться все 30 ботов, появилось " .. #mock.state.units )
	local closest = math.huge
	for _, u in ipairs( mock.state.units ) do
		closest = math.min( closest, minFarmDistance( u.pos ) )
		check( u.params.raider == true and u.params.tetherPoint == attack, "параметры рейдера сохранены" )
	end
	print( string.format( "    мод: ближайший бот в %.1f м от грядки", closest ) )
	check( closest >= 40, "бот внутри зоны: " .. closest )
	local r = RaidSafeZone.lastReport
	check( r and r.spawned == 30 and r.skipped == 0, "отчёт волны" )
	check( r.relocated > 0, "часть ботов должна быть отодвинута дальше ванильного кольца" )
end )

test( "радиус настраивается: 80 м", function()
	local world = setup( { config = { safeRadius = 80, maxSearchDistance = 300 } } )
	addFarm( -60, -60, 120, 120, 4 )
	world:sv_e_spawnRaiders( { attackPos = cellCentroid( 0, 0 ), raiders = raidersOf( 20 ), wave = 2 } )
	check( #mock.state.units == 20, "все боты появились" )
	for _, u in ipairs( mock.state.units ) do
		check( minFarmDistance( u.pos ) >= 80, "бот ближе 80 м" )
	end
end )

test( "вода, ограничитель мира и дыры не используются для спавна", function()
	local world = setup()
	addFarm( 0, 0, 20, 20, 2 )
	local attack = cellCentroid( 0, 0 )
	-- вода кольцом вокруг фермы до 120 м, ограничитель на востоке
	table.insert( mock.state.waterAreas, { x = attack.x, y = attack.y, r = 120 } )
	table.insert( mock.state.limiterAreas, { x = attack.x + 160, y = attack.y, r = 60, z = 90 } )
	-- "остров" с фермой не залит
	local terrain = mock.state.terrainHeight
	world:sv_e_spawnRaiders( { attackPos = attack, raiders = raidersOf( 15 ), wave = 1 } )
	check( #mock.state.units == 15, "все боты появились за водой: " .. #mock.state.units )
	for _, u in ipairs( mock.state.units ) do
		local dx, dy = u.pos.x - attack.x, u.pos.y - attack.y
		check( dx * dx + dy * dy > 120 * 120, "бот в воде" )
		check( u.pos.z < 1, "бот на ограничителе (упал бы с неба): z=" .. u.pos.z )
	end
end )

test( "постройки: боты не появляются внутри базы и рядом со стенами", function()
	local world = setup()
	addFarm( 0, 0, 16, 16, 2 )
	local attack = cellCentroid( 0, 0 )
	-- база без крыши (тело-стена вокруг), занимает всё кольцо 40..90 м на север
	local base = mock.addBody( mock.vec3( attack.x - 100, attack.y + 40, -1 ), mock.vec3( attack.x + 100, attack.y + 140, 6 ) )
	world:sv_e_spawnRaiders( { attackPos = attack, raiders = raidersOf( 20 ), wave = 1 } )
	check( #mock.state.units == 20, "все боты появились" )
	for _, u in ipairs( mock.state.units ) do
		local p = u.pos
		local inside = p.x >= base.min.x - 4 and p.x <= base.max.x + 4 and p.y >= base.min.y - 4 and p.y <= base.max.y + 4
		check( not inside, "бот в постройке или в пределах отступа" )
	end
end )

test( "перепад высот: на скалу над фермой бот ставится только если нет другого места", function()
	local world = setup()
	addFarm( 0, 0, 16, 16, 2 )
	local attack = cellCentroid( 0, 0 )
	-- на западе высокое плато (+60 м)
	mock.state.terrainHeight = function( x, y ) if x < attack.x - 30 then return 60 end return 0 end
	world:sv_e_spawnRaiders( { attackPos = attack, raiders = raidersOf( 20 ), wave = 1 } )
	for _, u in ipairs( mock.state.units ) do
		check( u.pos.z < 30, "бот на плато, хотя внизу есть место" )
	end
end )

test( "некуда спавнить: боты пропускаются, игроки уведомляются", function()
	local world = setup( { config = { safeRadius = 250, maxSearchDistance = 200 } } )
	addFarm( 0, 0, 16, 16, 2 )
	world:sv_e_spawnRaiders( { attackPos = cellCentroid( 0, 0 ), raiders = raidersOf( 5 ), wave = 3 } )
	check( #mock.state.units == 0, "в зоне не должно быть ботов" )
	check( RaidSafeZone.lastReport.skipped == 5, "5 пропущено" )
	local notified = false
	for _, e in ipairs( mock.state.events ) do
		if e.name == "sv_e_rsz_broadcast" then notified = true end
	end
	check( notified, "уведомление в чат" )
end )

test( "skipIfNoSafeSpot=false: ванильная точка, если зона не оставляет места", function()
	local world = setup( { config = { safeRadius = 250, maxSearchDistance = 200, skipIfNoSafeSpot = false } } )
	addFarm( 0, 0, 16, 16, 2 )
	world:sv_e_spawnRaiders( { attackPos = cellCentroid( 0, 0 ), raiders = raidersOf( 3 ), wave = 1 } )
	check( #mock.state.units == 3, "ванильный запасной вариант" )
	check( RaidSafeZone.lastReport.vanillaFallback == 3, "счётчик ванильных точек" )
end )

test( "выключенный мод вызывает ванильную функцию", function()
	local calls = 0
	local world = setup( { originalSpawn = function() calls = calls + 1 end, config = { enabled = false } } )
	world:sv_e_spawnRaiders( { attackPos = mock.vec3( 0, 0, 0 ), raiders = raidersOf( 3 ), wave = 1 } )
	check( calls == 1, "оригинал вызван" )
end )

test( "ошибка в моде до спавна -> откат на ванильный спавн", function()
	local calls = 0
	local world = setup( { originalSpawn = function() calls = calls + 1 end } )
	local saved = RaidSafeZone.findSpawnPosition
	RaidSafeZone.findSpawnPosition = function() error( "boom" ) end
	world:sv_e_spawnRaiders( { attackPos = mock.vec3( 0, 0, 0 ), raiders = raidersOf( 3 ), wave = 1 } )
	RaidSafeZone.findSpawnPosition = saved
	check( calls == 1, "оригинал вызван при ошибке" )
end )

test( "страховка createUnit: рейдер из чужого кода переносится из зоны", function()
	local world = setup()
	addFarm( 0, 0, 30, 30, 2 )
	local attack = cellCentroid( 0, 0 )
	sm.unit.createUnit( mock.uuid( "haybot" ), attack, 0, { raider = true, tetherPoint = attack } )
	sm.unit.createUnit( mock.uuid( "woc" ), attack, 0, { } ) -- не рейдер — не трогаем
	check( #mock.state.units == 2, "оба юнита созданы" )
	check( minFarmDistance( mock.state.units[1].pos ) >= 40, "рейдер перенесён за зону" )
	check( mock.state.units[2].pos == attack, "обычный юнит не перенесён" )
end )

test( "страховка: нет места -> рейдер не создаётся", function()
	local world = setup( { config = { safeRadius = 250, maxSearchDistance = 200 } } )
	addFarm( 0, 0, 30, 30, 2 )
	local attack = cellCentroid( 0, 0 )
	local r = sm.unit.createUnit( mock.uuid( "haybot" ), attack, 0, { raider = true, tetherPoint = attack } )
	check( r == nil and #mock.state.units == 0, "рейдер не создан" )
end )

test( "грядка без растения и растения тоже считаются фермой", function()
	local world = setup()
	mock.addHarvestable( POTATO, mock.vec3( 10, 10, 0 ) )
	mock.addHarvestable( CARROT, mock.vec3( 200, 10, 0 ) )
	farmPoints = { mock.vec3( 10, 10, 0 ), mock.vec3( 200, 10, 0 ) }
	world:sv_e_spawnRaiders( { attackPos = mock.vec3( 10, 10, 0 ), raiders = raidersOf( 25 ), wave = 1 } )
	for _, u in ipairs( mock.state.units ) do
		check( minFarmDistance( u.pos ) >= 40, "бот у соседней фермы" )
	end
end )

-- ---------------------------------------------------------------- команды

local function lastEventLines( name )
	for i = #mock.state.events, 1, -1 do
		local e = mock.state.events[i]
		if e.name == name then return e.params.lines end
	end
	return nil
end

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

	-- сервер игры пересылает команду в Overworld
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
	world:sv_e_rsz_command( { "/raidzone", "radius", "9999", player = host } )
	check( RaidSafeZone.getConfig().safeRadius == 256, "ограничение сверху" )
	world:sv_e_rsz_command( { "/raidzone", "min", "120", player = host } )
	local cfg = RaidSafeZone.getConfig()
	check( cfg.maxSpawnDistance >= cfg.minSpawnDistance and cfg.maxSearchDistance >= cfg.maxSpawnDistance, "согласование min/max/limit" )
	world:sv_e_rsz_command( { "/raidzone", "off", player = host } )
	check( RaidSafeZone.getConfig().enabled == false, "выключение" )
	world:sv_e_rsz_command( { "/raidzone", "notify", "off", player = host } )
	check( RaidSafeZone.getConfig().notifyPlayers == false, "булев параметр" )
	world:sv_e_rsz_command( { "/raidzone", "reset", player = host } )
	cfg = RaidSafeZone.getConfig()
	check( cfg.enabled == true and cfg.safeRadius == 40, "сброс к конфигу" )
end )

test( "команды настройки: гость не может менять, но может смотреть", function()
	local world = setup()
	local guest = { id = 2 }
	world:sv_e_rsz_command( { "/raidzone", "radius", "5", player = guest } )
	check( RaidSafeZone.getConfig().safeRadius == 40, "радиус не изменён" )
	local lines = lastEventLines( "sv_e_rsz_tell" )
	check( lines and lines[1]:find( "только хост" ), "сообщение об отказе" )
	world:sv_e_rsz_command( { "/raidzone", player = guest } )
	lines = lastEventLines( "sv_e_rsz_tell" )
	check( lines and #lines >= 3, "статус доступен" )
	world:sv_e_rsz_command( { "/raidzone", "help", player = guest } )
	lines = lastEventLines( "sv_e_rsz_tell" )
	check( lines and #lines == #RaidSafeZone.HELP, "справка" )
end )

test( "check/show/test: визуализация и пробный подбор", function()
	local world, sent = setup()
	addFarm( 0, 0, 30, 30, 2 )
	local character = { worldPosition = mock.vec3( 15, 15, 0 ) }
	function character:getWorld() return mock.overworldWorld end
	local player = { id = 1, character = character }

	world:sv_e_rsz_command( { "/raidzone", "check", player = player } )
	local lines = lastEventLines( "sv_e_rsz_tell" )
	check( lines and lines[1]:find( "ВНУТРИ" ), "игрок внутри зоны" )

	world:sv_e_rsz_command( { "/raidzone", "show", "20", player = player } )
	local msg = sent[#sent]
	check( msg and msg.name == "cl_n_rsz_show" and #msg.data.boundary > 60 and msg.data.seconds == 20, "граница отправлена клиенту" )
	-- точки границы лежат примерно на расстоянии радиуса от фермы
	for _, p in ipairs( msg.data.boundary ) do
		local d = minFarmDistance( p )
		check( d >= 39 and d <= 43, string.format( "точка границы на %.1f м", d ) )
	end

	-- клиент рисует маркеры и убирает их по таймеру
	world:cl_n_rsz_show( msg.data )
	local created = #mock.state.effects
	check( created == #msg.data.boundary, "маркеры созданы" )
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
		check( minFarmDistance( p ) >= 40, "тестовая точка в зоне" )
	end
	check( #mock.state.units == 0, "test не создаёт ботов" )
end )

test( "некорректный конфиг исправляется", function()
	setup( { config = { safeRadius = "abc", minSpawnDistance = 90, maxSpawnDistance = 10, attemptsPerRing = 1000, enabled = "yes" } } )
	local cfg = RaidSafeZone.getConfig()
	check( cfg.safeRadius == 40, "строка вместо числа -> значение по умолчанию" )
	check( cfg.maxSpawnDistance == 90, "max >= min" )
	check( cfg.attemptsPerRing == 128, "ограничение попыток" )
	check( cfg.enabled == true, "неверный тип -> по умолчанию" )
end )

test( "повторная загрузка файла не оборачивает функции дважды", function()
	local world = setup()
	local wrapped = Overworld.sv_e_spawnRaiders
	dofile( MOD_DIR .. "RaidSafeZone.lua" )
	RaidSafeZone.patchOverworld( Overworld )
	RaidSafeZone.patchGame( SurvivalGame )
	check( Overworld.sv_e_spawnRaiders == wrapped, "без двойной обёртки" )
	addFarm( 0, 0, 10, 10, 2 )
	world:sv_e_spawnRaiders( { attackPos = cellCentroid( 0, 0 ), raiders = raidersOf( 4 ), wave = 1 } )
	check( #mock.state.units == 4, "работает после перезагрузки" )
end )

test( "производительность: волна 20 ботов на ферме 250x250 м", function()
	local world = setup()
	addFarm( -125, -125, 250, 250, 2 )
	local t0 = os.clock()
	world:sv_e_spawnRaiders( { attackPos = cellCentroid( 0, 0 ), raiders = raidersOf( 20 ), wave = 1 } )
	local dt = os.clock() - t0
	print( string.format( "    %d грядок, %d лучей, %.1f мс", #farmPoints, mock.state.raycasts, dt * 1000 ) )
	check( #mock.state.units == 20, "все появились" )
	check( dt < 1.0, "волна считается быстрее секунды" )
end )

print( string.format( "\n%d passed, %d failed", passed, failed ) )
os.exit( failed == 0 and 0 or 1 )
