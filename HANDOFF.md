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
| Версия мода | 2.0.1 (`RSZ.VERSION`) |
| Версия игры, на которой проверен мод | 1.0.7a.903 «Drilling Thunder» (Steam, Windows; строка `Game version` в начале лога) |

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
* При сверке с установленной игрой (тогда считали, что это 1.0.5; на деле 1.0.7a.903) выяснилось, что рейды полностью переписаны
  (`RaidManager`, `raid_util.lua`, капсулы сброса). Допущения v1 о `UnitManager`,
  `params.wave`, кольце 50–80 м и `params.raider = true` устарели.
* **v2.0.0** переписана под настоящую логику игры. Ванильный спавн мод больше не заменяет,
  а перехватывает выбор точек сброса. Код проверен на имитации API и на настоящем
  `raid_util.lua` из игры. `install.ps1` впервые запущен на Windows, мод установлен в игру.
* **v2.0.1** — по итогам первого запуска в игре (1.0.7a.903, 05.12.2026):
  * v2.0.0 **ломала загрузку мира**: в песочнице Lua игры нет `rawget`
    (`attempt to call global 'rawget' (a nil value)` в `patchGame`, `SurvivalGame.lua` не грузился).
    Проверка флага теперь `cls.rsz_patched == true`. Тесты грузят мод в песочнице
    без `rawget`/`rawset`/`setmetatable`/`debug`/`io`… (`mock.dofileGame`), чтобы такое ловилось офлайн;
  * в отчёте `/raidzone test` больше нет пустого «отброшено:»;
  * `install.ps1` срезал пустые строки в конце файла (у настоящего `Overworld.lua` их 19), и удаление
    не возвращало файл байт в байт. Исправлено, добавлен `tests/test_install.ps1`.
  После исправлений мод прошёл проверку в игре, включая настоящий рейд (раздел 7).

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
  test_raidsafezone.lua                 254 проверки логики (воспроизведение ванильного бага, вода, стены, команды, песочница…)
  test_vanilla_integration.lua          86 проверок: НАСТОЯЩИЙ raid_util.lua из игры + мод (пропускается без игры)
  test_install.sh                       проверки install.sh на поддельной папке игры
  test_install.ps1                      проверки install.ps1 на поддельной папке игры (Windows, запускается из run_tests.sh)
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

## 6. Ванильная логика рейдов (игра 1.0.7a.903)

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
* Рейд: `RaidManager.sv_detectCrop` создаёт рейд на посадку любой культуры с ценностью > 0;
  атака через `RaidIncomingTickTime = 40 * 60` тиков (60 с), каждая новая посадка в первые 10 с
  отодвигает таймер.

### Песочница Lua игры (проверено в игре)

* Нет `rawget` (проверено: ошибка при загрузке). Ванильные скрипты не используют и `rawset`,
  `rawequal`, `setmetatable`, `getmetatable`, `setfenv`, `getfenv`, `load*`, `require`, `debug`, `io`,
  из `os` только `os.clock` — мод на них не опирается, тесты их скрывают (`mock.GAME_HIDDEN_GLOBALS`).
* Глобальные переменные общие у `SurvivalGame.lua`, скрипта мира и скриптового объекта
  `RaidManager`: перехваты из `Overworld.lua` работают в настоящем рейде.
* Изменённые файлы игры отключают достижения: в логе `Achievement Event will not be processed
  core files modified` и трейсбек `SurvivalPlayer.lua:862` (`sm.achievement.addi`) — это ваниль, не мод.

### Читы Survival (для тестов)

В релизе строка, включающая `g_survivalDev`, вырезана, параметр запуска `-dev` не помогает.
Для теста временно дописывали в конец `SurvivalGame.lua` блок
`-- [RSZ-TEST-CHEATS] BEGIN` / `g_survivalDev = true` / `-- [RSZ-TEST-CHEATS] END` (с разрешения
пользователя; после теста блок удалён). Это открывает `/god`, `/seedsplease`, `/timeofday`,
`/timeprogress`, `/stopraid`, `/spawn` и др. Тестовый мир — отдельный сейв «RSZ test».

### Как управлять игрой через управление экраном (computer use)

* Окно принадлежит процессу `scrapmechanic.exe` — доступ запрашивать для него.
  Не запускать игру повторно через `steam://` (второй процесс падает с «Fatal Error»).
* Камера не реагирует на абсолютные движения мыши: поворачивать относительным `mouse_event`
  (`MOUSEEVENTF_MOVE`) через PowerShell; клики и клавиши инструмента работают.
* Чат: Enter → текст → Enter. Почва — слот 5 после `/seedsplease`, ЛКМ по земле;
  семена — ЛКМ, когда прицел точно на грядке (подсказка «Посадить»).

---

## 7. Статус проверок

| Проверка | Статус |
|---|---|
| Логика мода на имитации API; мод грузится в песочнице как в игре, без `rawget` и т. п. (`tests/test_raidsafezone.lua`) | ✅ 254/254 |
| Настоящий `raid_util.lua` из игры + мод (`tests/test_vanilla_integration.lua`): ферма за стеной — без мода ближайшая точка сброса 2,3 м, бот 1,0 м; с модом 36,0 м и 34,4 м; открытое поле; остров | ✅ 86/86 |
| `install.sh`: LF и CRLF, пустые строки в конце файла, повторная установка, загрузка в Lua, Custom Game, удаление байт в байт (Git Bash на Windows) | ✅ |
| `install.ps1` (`tests/test_install.ps1`, Windows 11 / PowerShell 5.1): LF и CRLF, пустые строки в конце файла, повтор без дублей, без BOM, резервные копии, удаление байт в байт | ✅ |
| Установка в настоящую игру: `SurvivalGame.lua` и `worlds/Overworld.lua` = оригинал (`*.rsz-backup`) + один блок мода | ✅ |
| **Загрузка в игре 1.0.7a.903** (новый мир «RSZ test», одиночная игра, 05.12.2026): в логе `raid_util hooks installed: …`, `Overworld patched`, `SurvivalGame patched`; после перезагрузки мира строки появляются снова | ✅ (с 2.0.1; 2.0.0 падала на `rawget`) |
| Команды в игре: `/raidzone` (кириллица, цвета, все перехваты и страховка createUnit — «да»), `help`, `check`, `show` (маркеры видны), `test`, `raids`, `last`, `radius 50`, `reset` → 30 | ✅ |
| Настройка из команды сохраняется в сейве и переживает перезагрузку мира | ✅ |
| **Настоящий рейд** (читы: `/seedsplease`, посадка семян): 17 точек сброса, 1 была в зоне и перенесена, ближайшая к грядке 34,4 м; волны из 3 и 1 бота, ближайшие 40,9 и 40,5 м от грядки; уведомление в чат пришло; ошибок мода в логе нет | ✅ |
| Мультиплеер (команды у гостя, рейд у хоста) | ⏳ не проверялся |
| `uninstall.bat` на настоящей игре и запуск после удаления | ⏳ не проверялся (на поддельной игре удаление возвращает файлы байт в байт) |

### Допущения об API игры

| # | Допущение | Где в коде | Итог в игре |
|---|---|---|---|
| 1 | Подмена глобальных `FilterAndSelectPoints` и др. из `Overworld.lua` видна `RaidManager` (общие глобальные) | `RSZ.patchRaidUtil` | ✅ в настоящем рейде сработали перехваты точек сброса и разброса ботов |
| 2 | `dofile("$SURVIVAL_DATA/Scripts/game/raidsafezone/...")` разрешён из новой папки | блок установщика | ✅ |
| 3 | `sm.cell.getHarvestables` возвращает грядки | `RSZ.HARVESTABLE_SIZES` | ✅ `/raidzone check` на грядке — «внутри зоны» (см. открытый вопрос ниже) |
| 4 | Таблица `sm.unit` доступна для записи | `RSZ.installCreateUnitGuard` | ✅ «страховка createUnit — да» |
| 5 | Маркер `ShapeRenderable` + uuid `42c8e4fc-…` виден | `RSZ.MARKER_UUID`, `createMarker` | ✅ |
| 6 | Чат показывает кириллицу и цветовые теги `#ffb000` | `RSZ.CHAT_TAG` | ✅ |
| 7 | `sm.event.sendToGame` из мира вызывает `SurvivalGame.sv_e_rsz_*` | `RSZ.tell/broadcast` | ✅ ответы и уведомления приходят в чат |
| 8 | Ключ `raidSafeZone` в `g_unitManager.saved` сохраняется в сейв | `RSZ.setOverride` | ✅ |
| 9 | Повторная загрузка `raid_util.lua` не мешает (хуки восстанавливаются в `server_onFixedUpdate`) | `RSZ.patchOverworld` | ✅ хуки работали в рейде после нескольких минут игры и после перезагрузки мира |
| 10 | В песочнице Lua игры есть всё, что использует мод | весь мод | ❌→✅ нет `rawget`, исправлено в 2.0.1; тесты грузят мод в похожей песочнице (`mock.dofileGame`) |

**Открытый вопрос:** у 4 положенных грядок `/raidzone check` написал «Грядок рядом: 8», а отчёт
рейда — `farm points 9` (8 + посаженное растение). Повторы по `id` отсекаются, так что, похоже,
рядом со стартовой площадкой есть ещё объекты из `RSZ.FARM_UUIDS`. На безопасность это не влияет
(зона только шире), но стоит выяснить, что это за объекты.

---

## 8. Что осталось

1. Мультиплеер: гость вводит `/raidzone` (смотреть можно, менять нельзя), рейд у хоста.
2. `RaidSafeZone\uninstall.bat` на настоящей игре, затем запуск игры без ошибок
   (и снова `install.bat`, если пользователь хочет играть с модом).
3. Открытый вопрос про «Грядок рядом: 8» (раздел 7).
4. По желанию: ферма, обнесённая стеной, в игре — там ваниль сбрасывает ботов внутрь,
   и эффект мода виден нагляднее (на настоящем `raid_util.lua` в тестах он уже подтверждён).

Строки в `Logs\game-*.log` при загрузке мира (2.0.1):
`[RaidSafeZone] raid_util hooks installed: FilterAndSelectPoints, GenerateRaiderSpawnPositions, GetRaidCellRange`,
`[RaidSafeZone] v2.0.1 Overworld patched`, `[RaidSafeZone] v2.0.1 SurvivalGame patched`.
Ошибка `Achievement Event will not be processed core files modified` с трассировкой
`SurvivalPlayer.lua:862` — ванильная: достижения Steam отключаются, пока изменены файлы игры.

Перед изменением файлов игры — спросить пользователя. Исправления — с тестами
(`bash tests/run_tests.sh`), коммиты — в `ccr-d0e89fed-v3q5h5`. В игре установлена 2.0.1,
блок читов из `SurvivalGame.lua` убран. Тестовый мир «RSZ test» остался в сохранениях пользователя.

---

## 9. Готовый текст для нового чата

Скопируйте в новый чат Claude Code, открытый в папке клона репозитория на компьютере с игрой:

```text
Продолжаем работу над модом Scrap Mechanic RaidSafeZone (безопасная зона вокруг грядок для рейдов).
Репозиторий: https://github.com/Iksanbro/Scrap-mods, ветка ccr-d0e89fed-v3q5h5.
Сначала полностью прочитай HANDOFF.md — там контекст, архитектура, статус и план.
Мод 2.0.1 проверен в игре 1.0.7a.903, включая настоящий рейд.
Осталось (раздел 8 HANDOFF.md): мультиплеер, uninstall.bat на настоящей игре,
открытый вопрос про «Грядок рядом: 8».
Перед изменением файлов игры спроси меня. Исправления — с тестами (bash tests/run_tests.sh),
коммить в ветку ccr-d0e89fed-v3q5h5. Общайся со мной по-русски.
```
