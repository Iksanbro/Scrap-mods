# Передача работы: RaidSafeZone

Этот файл содержит всё, что нужно новому чату (Claude Code на компьютере с установленной
Scrap Mechanic), чтобы продолжить работу без истории предыдущего разговора.

---

## 1. Где код

| Что | Значение |
|---|---|
| Репозиторий | https://github.com/Iksanbro/Scrap-mods |
| Ветка | `ccr-d0e89fed-v3q5h5` (основная) |
| ZIP ветки | https://github.com/Iksanbro/Scrap-mods/archive/refs/heads/ccr-d0e89fed-v3q5h5.zip |
| Версия мода | 2.0.0 (`RSZ.VERSION`) |
| Версия игры, с которой сверялся код | 1.0.5.876 (Steam, Windows) |

---

## 2. Исходная задача (слова пользователя)

> Мне нужен мод на Scrap Mechanic, который исправит спавн и сброс роботов при рейде,
> добавив настраиваемую безопасную зону (радиус) возле грядки, куда нельзя сбрасывать
> и спавнить ботов.

Пользователь пишет по-русски. Документацию, сообщения в чате игры и ответы ведём на русском.

---

## 3. История

* **v1.0.0** написана в облаке без доступа к игре по скриптам из стороннего репозитория
  (Survival 2024 года). Она заменяла `Overworld.sv_e_spawnRaiders` и спавнила ботов сама.
* При сверке с установленной игрой 1.0.5 выяснилось, что рейды полностью переписаны
  (`RaidManager`, `raid_util.lua`, капсулы сброса). Допущения v1 о `UnitManager`,
  `params.wave`, кольце 50–80 м и `params.raider = true` устарели.
* **v2.0.0** переписана под настоящую логику игры. Ванильный спавн мод больше не заменяет,
  а перехватывает выбор точек сброса. Код проверен на имитации API и на настоящем
  `raid_util.lua` из игры. `install.ps1` впервые запущен на Windows, мод установлен в игру.
  **В самой игре мод ещё не запускался.**

---

## 4. Структура файлов

```
README.md                               описание для игрока (рус.)
HANDOFF.md                              этот файл
CLAUDE.md                               инструкции для Claude Code
.gitattributes                          .bat/.ps1 → CRLF, .sh/.lua → LF
RaidSafeZone/
  raidsafezone/RaidSafeZone.lua         вся логика (~2000 строк)
  raidsafezone/RaidSafeZoneConfig.lua   настройки по умолчанию (глобальная RaidSafeZoneConfig)
  install.bat / uninstall.bat           обёртки: powershell -ExecutionPolicy Bypass -File install.ps1 [-Uninstall]
  install.ps1                           установщик Windows (UTF-8 с BOM — нужно для PS 5.1 и кириллицы)
  install.sh                            установщик Linux / Steam Deck
tests/
  mock_sm.lua                           имитация API SM: vec3, raycast, вода, навигационная сетка, getWorldPath, грядки, тела, class()
  test_raidsafezone.lua                 250 проверок логики (воспроизведение ванильного бага, вода, стены, команды…)
  test_vanilla_integration.lua          86 проверок: НАСТОЯЩИЙ raid_util.lua из игры + мод (пропускается без игры)
  test_install.sh                       проверки install.sh на поддельной папке игры
  run_tests.sh                          запуск всех тестов
  lua_cmd.sh                            выбор интерпретатора: luajit → lua5.1 → python lua_host.py
  lua_host.py                           запуск Lua через LuaJIT игры (Release/lua51.dll) из Python (ctypes)
```

На Windows без `luajit` тесты запускаются так (нужны Git Bash и Python):
`bash tests/run_tests.sh`. Путь к игре: переменная `SM_GAME_PATH` или стандартные библиотеки Steam
(в том числе `B:\SteamLibrary`).

---

## 5. Как устроен мод

### Подключение к игре

Установщик копирует `raidsafezone/` в `Scrap Mechanic/Survival/Scripts/game/raidsafezone/`
и дописывает в **конец** двух файлов игры блок между маркерами:

```lua
-- [RaidSafeZone] BEGIN (added by RaidSafeZone installer, remove with uninstall)
dofile( "$SURVIVAL_DATA/Scripts/game/raidsafezone/RaidSafeZoneConfig.lua" )
dofile( "$SURVIVAL_DATA/Scripts/game/raidsafezone/RaidSafeZone.lua" )
RaidSafeZone.patchOverworld( Overworld )      -- в Survival/Scripts/game/worlds/Overworld.lua
-- RaidSafeZone.patchGame( SurvivalGame )     -- в Survival/Scripts/game/SurvivalGame.lua
-- [RaidSafeZone] END
```

Для Custom Game вместо `$SURVIVAL_DATA` используется `$CONTENT_DATA`
(`install.ps1 -ContentRoot <папка мода>`). Резервные копии оригиналов: `*.lua.rsz-backup`.
Установщик предупреждает, если в `raid_util.lua` нет `function FilterAndSelectPoints`.

### Перехваты (`RaidSafeZone.lua`)

| Что | Действие |
|---|---|
| глобальная `FilterAndSelectPoints(spawnPoints, world, attackPosition)` | хук 1 → `RSZ.sv_fixSpawnPositions`: точки сброса из зоны переносятся за её границу; при `skipIfNoSafeSpot` точки без места убираются (пустой список → `RaidManager` закрывает рейд) |
| глобальная `GenerateRaiderSpawnPositions(world, basePos, count)` | хук 2 → `RSZ.sv_fixRaiderPositions`: позиции из разброса (≤4 м), попавшие в зону, заменяются точкой сброса |
| `Overworld.sv_e_spawnRaiders(self, params)` (унаследована от `BaseWorld`) | хук 3 → `RSZ.sv_guardRaiderPositions`: финальная проверка `params.raiderPositions` / `params.spawnPos` (повторное появление потерявшихся ботов, старые сейвы), затем ванильная функция |
| глобальная `GetRaidCellRange()` | хук 4: `max(ваниль, RSZ.neededCellRange(cfg))` — больше клеток для большого радиуса |
| `sm.unit.createUnit` | страховка (`RSZ.installCreateUnitGuard`) для рейдеров (`params.raidKey` или `params.raider == true`) из чужого кода; внутри хука 3 отключена (`RSZ._inSpawn`) |
| `Overworld.server_onFixedUpdate` | обёртка: если другой скрипт заново загрузил `raid_util.lua` и затёр хуки, они ставятся снова |
| `Overworld.sv_e_rsz_command`, `cl_n_rsz_show`, `client_onUpdate` | команда `/raidzone` на сервере, маркеры на клиенте, таймер маркеров |
| `SurvivalGame.bindChatCommands`, `cl_onChatCommand`, `sv_n_rsz_command`, `sv_e_rsz_tell`, `sv_e_rsz_broadcast` | регистрация `/raidzone`, пересылка в мир, ответы в чат через `client_showMessage` |

Каждый хук вызывает мод через `pcall`; при ошибке возвращается ванильный результат.
Повторная загрузка безопасна: обёртки помечены в `RSZ._wrappers`, `RaidSafeZone = RaidSafeZone or {}`.

### Перенос точки (`RSZ.relocate`)

1. `RSZ.newContext`: грядки и растения вокруг центра (`sm.cell.getHarvestables(x, y[, size])` для
   size = нет, 0, 1; без дублей по `id`), плюс `raid.cropPositions` и сам центр атаки.
   Всё кладётся в пространственную сетку. Габариты построек берутся из `sm.body.getAllBodies` → `getWorldAabb`.
2. Направления: сначала направление ванильной точки от центра, потом соседние (0, +1, −1, +2…,
   всего `directionsPerRing`). По каждому направлению старт — выход из зоны + `spawnClearance`,
   дальше шагами `expandStep` до `searchLimit` (≥ `maxSearchDistance`, растёт с размером фермы).
3. Кандидат: луч сверху вниз (`filter.default - filter.harvestable`), попадание в `terrainSurface`
   или `terrainAsset`, не в воде (`sm.physics.isPointInLiquid`), притяжка к навигационной сетке
   (≤6 м по горизонтали), снова не в зоне. Оценка: 0 — идеально; 1 — нет пути до фермы
   (`getWorldPath`, конец пути ≤15 м от центра; не больше 12 проверок пути на точку);
   2 — перепад высот; 3 — вне навигационной сетки; 4 — рядом постройка.
4. Берётся первая точка с оценкой 0, иначе лучшая из найденных. Если вне зоны нет земли, точка
   убирается (`skipIfNoSafeSpot`) или остаётся ванильной.

### Настройки

Порядок приоритета: `RSZ.DEFAULTS` → `RaidSafeZoneConfig` (файл) → переопределения в сейве
`g_unitManager.saved.raidSafeZone` (через `/raidzone`, сохраняются `g_unitManager:sv_save()`).
Менять может только хост (`player.id == 1`). Значения по умолчанию: `safeRadius = 30`,
`spawnClearance = 6`, `maxSearchDistance = 120`, `expandStep = 6`, `directionsPerRing = 16`,
`structureMargin = 4`, `maxHeightDifference = 20`, `requirePath = true`, `raidCellRange = 0` (авто).

---

## 6. Ванильная логика рейдов (игра 1.0.5.876)

Сверено с файлами установленной игры (`Survival/Scripts/game/`). Сами файлы в репозиторий
не копируются (код Axolot Games).

* `managers/RaidManager.lua` — скриптовый объект (`sob_managers.sobset`), в `server_onCreate`
  ставит `g_raidManager = self`. `Overworld.server_onFixedUpdate` вызывает
  `RaidManager.Sv_OnWorldFixedUpdate(self.world)` → `g_raidManager:sv_onWorldFixedUpdate(world)`.
  Значит, глобальные переменные общие у скриптового объекта и скрипта мира: поэтому
  подмена глобальной `FilterAndSelectPoints` из `Overworld.lua` видна `RaidManager`.
* Рейд создаётся на посадку урожая (`Sv_DetectCrop`), `raid.center` — геометрическая медиана
  растений, атака через 60 с. Данные: `g_raidManager.sv.saved.worldRaids[worldId][raidKey]`
  с полями `center`, `cropPositions`, `attackData`, `level`, `needsSpawnPoints`.
* Подготовка атаки (`RaidManager.lua`, около строк 960–1010): загружаются клетки
  `GetRaidCellRange()` вокруг центра; `CreateRaidPath(center, world, rotation, index)` вызывается,
  пока не наберётся `RAID_SAMPLE_POINT_COUNT = 18` путей; затем
  `FilterAndSelectPoints(paths, world, raid.center)` → `{ { path = vec3, material }, ... }`;
  для каждой группы `GenerateRaiderSpawnPositions(world, groupSpawnPos, raiderCount)`.
  Точки уходят клиентам в `raid.attackData.spawnPositions` (эффект капсул).
* `raid_util.lua`: `MaxAttackRange = 45`. `CreateRaidPath` берёт точку в 45 м и, если путь до
  фермы кончается дальше 15 м от центра, сдвигает её к ферме на 10 % за шаг. **Это и есть
  причина, по которой у огороженной фермы боты падают на грядки.**
* Появление ботов: `sm.event.sendToWorld(world, "sv_e_spawnRaiders", { raidKey, attackPos = raid.center,
  raiders, spawnPos, raiderPositions })` (строки ~876 и ~924 — повторное появление потерявшихся).
  `BaseWorld.sv_e_spawnRaiders` создаёт юнитов с `{ raidKey, lootType = "farmraid" }`.
* `survival_constants.lua`: `RAID_RADIUS = 96`.
* Чат: `SurvivalGame.bindChatCommands`, `SurvivalGame.cl_onChatCommand`,
  `SurvivalGame.client_showMessage`; мир — `self.sv.saved.overworld`.
* Все функции API, которые использует мод, используются и ванильными скриптами:
  `sm.physics.isPointInLiquid`, `sm.pathfinder.constrainPointToNavMesh`, `sm.pathfinder.getWorldPath`,
  `body:getWorldAabb`, `sm.body.getAllBodies`, `sm.cell.getHarvestables`, `sm.event.sendToGame`,
  эффект `ShapeRenderable` с uuid `42c8e4fc-…`, проверка хоста `id == 1`.
* UUID грядки: `hvs_soil = b39349ae-9b7e-48e2-8e9d-6f9dc6472fd6`. Список культур — `RSZ.FARM_UUIDS`
  (добавлены перец чили и пигментный цветок).

---

## 7. Статус проверок

| Проверка | Статус |
|---|---|
| Логика мода на имитации API (`tests/test_raidsafezone.lua`, LuaJIT игры через `lua_host.py`) | ✅ 250/250 |
| Настоящий `raid_util.lua` из игры + мод (`tests/test_vanilla_integration.lua`): ферма за стеной — без мода ближайшая точка сброса 2,3 м, бот 1,0 м; с модом 36,0 м и 34,4 м; открытое поле; остров | ✅ 86/86 |
| `install.sh`: LF и CRLF, повторная установка, загрузка в Lua, Custom Game, удаление с побайтовым возвратом (Git Bash на Windows) | ✅ |
| `install.ps1` на Windows 11 / PowerShell 5.1 на поддельной папке игры: установка, повтор без дублей, без BOM, резервные копии, загрузка в Lua, удаление с побайтовым возвратом, предупреждение без `raid_util.lua` | ✅ |
| Установка в настоящую игру через `install.ps1` (резервные копии совпадают с оригиналами по SHA1) | ✅ |
| Загрузка мода в игре (строки в `Logs\game-*.log`) | ⏳ не проверялось |
| Команды `/raidzone`, маркеры, настоящий рейд, сохранение настроек, мультиплеер | ⏳ не проверялось |

### Допущения, которые подтвердятся только в игре

| # | Допущение | Где в коде | Как проверить / если не так |
|---|---|---|---|
| 1 | Подмена глобальных `FilterAndSelectPoints` и др. из `Overworld.lua` видна `RaidManager` (общие глобальные) | `RSZ.patchRaidUtil` | после рейда `/raidzone last` показывает «Сброс рейда: …»; если отчёта нет, ставить хуки иначе (например, из `SurvivalGame.lua` или через `RaidManager`) |
| 2 | `dofile("$SURVIVAL_DATA/Scripts/game/raidsafezone/...")` разрешён из новой папки | блок установщика | в логе строки `v2.0.0 … patched`; иначе перенести файлы в существующую папку |
| 3 | `sm.cell.getHarvestables` с одним из size (нет, 0, 1) возвращает грядки | `RSZ.HARVESTABLE_SIZES` | `/raidzone check` на грядке говорит «внутри зоны» |
| 4 | Таблица `sm.unit` доступна для записи | `RSZ.installCreateUnitGuard` | в `/raidzone` «страховка createUnit — да»; иначе основная защита всё равно работает |
| 5 | Маркер `ShapeRenderable` + uuid `42c8e4fc-…` виден | `RSZ.MARKER_UUID`, `createMarker` | `/raidzone show` |
| 6 | Чат показывает кириллицу и цветовые теги `#ffb000` | `RSZ.CHAT_TAG` | `/raidzone` |
| 7 | `sm.event.sendToGame` из мира вызывает `SurvivalGame.sv_e_rsz_*` | `RSZ.tell/broadcast` | ответы приходят в чат, а не только в лог |
| 8 | Ключ `raidSafeZone` в `g_unitManager.saved` сохраняется в сейв | `RSZ.setOverride` | `/raidzone radius 50`, перезагрузка, `/raidzone` |
| 9 | Повторная загрузка `raid_util.lua` другими скриптами не мешает (хуки восстанавливаются в `server_onFixedUpdate`) | `RSZ.patchOverworld` | в `/raidzone` все перехваты «да» и через минуту игры |

---

## 8. Что осталось: проверка в игре

1. Запустить игру, загрузить сохранение Survival с грядками, выйти в меню (или закрыть игру).
   В самом новом `B:\SteamLibrary\steamapps\common\Scrap Mechanic\Logs\game-*.log` должны быть:
   `[RaidSafeZone] raid_util hooks installed: FilterAndSelectPoints, GenerateRaiderSpawnPositions, GetRaidCellRange`,
   `[RaidSafeZone] v2.0.0 Overworld patched`, `[RaidSafeZone] v2.0.0 SurvivalGame patched`
   и не должно быть `[RaidSafeZone] WARNING` и ошибок Lua из `raidsafezone`.
2. `/raidzone` → настройки, все перехваты «да». `/raidzone help`.
3. Встать на грядку → `/raidzone check` → «внутри зоны». Отойти дальше 30 м → «вне зоны».
4. `/raidzone show` → кольцо маркеров примерно в 30 м от края фермы, исчезает через 30 с.
5. `/raidzone test 10` → столбики-маркеры: где упали бы капсулы без мода и куда мод их переносит.
6. Настоящий рейд: посадить семена (рейд начинается через 60 с после посадки) и сразу
   `/raidzone raids` (таймер, точки сброса и их расстояние до грядок). После сброса —
   `/raidzone last`. Проверить глазами: капсулы падают вне зоны, боты идут к ферме.
   Лучше всего проверять на ферме, обнесённой стеной: там ваниль сбрасывает ботов внутрь.
7. `/raidzone radius 50`, выйти в меню, загрузить снова → `/raidzone` показывает 50.
   `/raidzone reset` → 30.
8. По возможности — мультиплеер: команды у гостя (смотреть можно, менять нельзя), рейд у хоста.
9. Удаление: `RaidSafeZone\uninstall.bat`, затем запуск игры без ошибок.

После проверки: исправить найденное (с тестами), обновить таблицу в разделе 7 и раздел «Тесты»
в README.md, закоммитить в `ccr-d0e89fed-v3q5h5`.

---

## 9. Готовый текст для нового чата

Скопируйте в новый чат Claude Code, открытый в папке клона репозитория на компьютере с игрой:

```text
Продолжаем работу над модом Scrap Mechanic RaidSafeZone (безопасная зона вокруг грядок для рейдов).
Репозиторий: https://github.com/Iksanbro/Scrap-mods, ветка ccr-d0e89fed-v3q5h5.
Сначала полностью прочитай HANDOFF.md — там контекст, архитектура, статус и план.
Мод v2.0.0 сверен с игрой 1.0.5, проверен тестами (в том числе на настоящем raid_util.lua)
и установлен в игру, но в самой игре ещё не запускался.
Задачи:
1) Помоги мне пройти проверки из раздела 8 HANDOFF.md и разобрать лог игры (Logs\game-*.log).
2) Перед изменением файлов игры спроси меня.
3) Исправления — с тестами (bash tests/run_tests.sh), коммить в ветку ccr-d0e89fed-v3q5h5.
Общайся со мной по-русски.
```
