# Передача работы: RaidSafeZone → чат с доступом к компьютеру

Этот файл содержит всё, что нужно новому чату (Claude Code на компьютере с установленной
Scrap Mechanic), чтобы продолжить работу без истории предыдущего разговора.

---

## 1. Где код

| Что | Значение |
|---|---|
| Репозиторий | https://github.com/Iksanbro/Scrap-mods |
| Ветка | `ccr-d0e89fed-v3q5h5` |
| Коммит с модом | `894ea97ae66942bcf7eea21b8337305bb151d7b8` |
| ZIP ветки | https://github.com/Iksanbro/Scrap-mods/archive/refs/heads/ccr-d0e89fed-v3q5h5.zip |

Получить код на компьютере:

```bash
git clone https://github.com/Iksanbro/Scrap-mods.git
cd Scrap-mods
git checkout ccr-d0e89fed-v3q5h5
```

Если репозиторий уже клонирован: `git fetch origin ccr-d0e89fed-v3q5h5 && git checkout ccr-d0e89fed-v3q5h5`.

---

## 2. Исходная задача (слова пользователя)

> Мне нужен мод на Scrap Mechanic, который исправит спавн и сброс роботов при рейде,
> добавив настраиваемую безопасную зону (радиус) возле грядки, куда нельзя сбрасывать
> и спавнить ботов.

Пользователь пишет по-русски. Документацию, сообщения в чате игры и ответы ведём на русском.

---

## 3. Что уже сделано

Мод **RaidSafeZone** для режима Survival:

* заменяет `Overworld.sv_e_spawnRaiders`: бот рейда никогда не появляется ближе `safeRadius`
  (по умолчанию 40 м) к **любой** грядке или растению;
* исправляет спавн:
  * расстояние считается до каждой грядки, а не до центра одной клетки 64×64;
  * запрещён спавн на ограничителе мира `limiter` («падение с неба»);
  * кольцо поиска расширяется наружу вместо молчаливой потери бота;
  * соблюдается отступ от построек и лимит перепада высот;
* страховка `sm.unit.createUnit`: рейдер (`params.raider == true`), созданный в зоне любым кодом,
  переносится за её пределы или не создаётся;
* чат-команда `/raidzone` (настройки, `check`, `show`, `test`, `reset`…); настройки
  сохраняются в сейве;
* установщики: `install.bat`/`install.ps1` (Windows), `install.sh` (Linux и Steam Deck);
  есть удаление и резервные копии;
* офлайн-тесты на имитации API игры.

Подробное описание для игрока — в [README.md](README.md).

---

## 4. Структура файлов

```
README.md                               описание для игрока (рус.)
HANDOFF.md                              этот файл
.gitattributes                          .bat/.ps1 → CRLF, .sh/.lua → LF
RaidSafeZone/
  raidsafezone/RaidSafeZone.lua         вся логика (~1400 строк)
  raidsafezone/RaidSafeZoneConfig.lua   настройки по умолчанию (глобальная RaidSafeZoneConfig)
  install.bat / uninstall.bat           обёртки: powershell -ExecutionPolicy Bypass -File install.ps1 [-Uninstall]
  install.ps1                           установщик Windows (UTF-8 с BOM — нужно для PS 5.1 и кириллицы)
  install.sh                            установщик Linux / Steam Deck
tests/
  mock_sm.lua                           имитация API SM: vec3, raycast, cell.getHarvestables, body, unit, event, effect, class()
  test_raidsafezone.lua                 284 проверки логики
  test_install.sh                       проверки install.sh на поддельной папке игры
  run_tests.sh                          запуск всех тестов (нужен luajit или lua5.1)
```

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

### Что патчится (`RaidSafeZone.lua`)

| Класс.функция | Действие |
|---|---|
| `Overworld.sv_e_spawnRaiders` | обёртка → `RSZ.sv_spawnRaiders`; при `enabled=false` или ошибке до первого бота вызывается ванильная функция (`Overworld.rsz_originalSpawn`) |
| `Overworld.sv_e_rsz_command` (новая) | серверный обработчик `/raidzone` → `RSZ.sv_onCommand` |
| `Overworld.cl_n_rsz_show` (новая) | клиент: голографические маркеры зоны и точек спавна |
| `Overworld.client_onUpdate` | обёртка: таймер скрытия маркеров (`RSZ.cl_update`) |
| `SurvivalGame.bindChatCommands` | обёртка: регистрирует `/raidzone` (если функции нет — обёртка `client_onCreate`) |
| `SurvivalGame.cl_onChatCommand` | обёртка: `/raidzone` → `sendToServer("sv_n_rsz_command")`, остальное — в ваниль |
| `SurvivalGame.sv_n_rsz_command` (новая) | `params.player = player` → `sm.event.sendToWorld(self.sv.saved.overworld, "sv_e_rsz_command", params)` |
| `SurvivalGame.sv_e_rsz_tell` / `sv_e_rsz_broadcast` (новые) | ответы в чат через ванильный `client_showMessage` |
| `sm.unit.createUnit` | обёртка-страховка (`RSZ.installCreateUnitGuard`), только для `params.raider == true` |

Повторная загрузка безопасна: флаг `rsz_patched` на классе, `RaidSafeZone = RaidSafeZone or {}`.

### Алгоритм спавна (`RSZ.sv_spawnRaiders` → `RSZ.findSpawnPosition`)

1. `RSZ.newContext`: собрать грядки и растения в радиусе `maxSearchDistance + safeRadius + 2`
   от `attackPos` (`sm.cell.getHarvestables(cx, cy, size)` для size 0 и 1, фильтр по UUID) в
   пространственную сетку. Собрать AABB тел (`sm.body.getAllBodies` → `body:getWorldAabb()`,
   запасной вариант — по форме `shape`), расширенные на `structureMargin`.
2. Кольца: `inner = min + k*expandStep`, `outer = inner + (max - min)`, пока
   `inner <= maxSearchDistance`. В каждом кольце `attemptsPerRing` случайных точек.
3. Точка в зоне (по горизонтали) отбрасывается до луча. Луч сверху вниз ±128 м, фильтр `-1`
   (как в ванилле). Принимается только `terrainSurface` (и `limiter`, если разрешён).
4. Оценка точки: зона → запрет; постройка → уровень 2; перепад высот → уровень 1; иначе 0.
   Возвращается первая точка уровня 0, иначе лучшая из худших.
5. Создание: `sm.unit.createUnit(uuid, pos, yaw, { temporary, roaming, raider = true, tetherPoint = attackPos, deathTick = tick + 40*60*5 })`.
   Параметры те же, что у ванильного рейдера.
6. Отчёт `RSZ.lastReport`; при пропусках или ослаблении проверок — сообщение в чат (`notifyPlayers`).

### Настройки

Порядок приоритета: `RSZ.DEFAULTS` → `RaidSafeZoneConfig` (файл) → переопределения в сейве
`g_unitManager.saved.raidSafeZone` (через `/raidzone`, сохраняются `g_unitManager:sv_save()`).
Менять может только хост (проверка `player.id == 1`).

---

## 6. На чём основан код (ванильная логика рейдов)

Ванильные скрипты Survival взяты из публичного репозитория
`QuestionableM/Fully-Moddable-Survival-Custom-Game` (коммит `196a34a`, май 2024), а не из
установленной игры. Ключевые факты, на которые опирается мод:

* `UnitManager.sv_onFixedUpdate` при наступлении `attackTick` вызывает
  `sm.event.sendToWorld(self.overworld, "sv_e_spawnRaiders", { attackPos, raiders = { [unitUuid] = count }, wave })`.
* `attackPos` — среднее положение растений в **одной** клетке 64×64 (`sm.cell.getHarvestables(x, y, 0)`).
* Ванильный `Overworld.sv_e_spawnRaiders`: `math.random(50, 80)` от `attackPos`, случайный угол,
  `sm.physics.raycast(pos+128z, pos-128z, nil, -1)`, принимает `limiter` или `terrainSurface`,
  до 32 попыток, иначе бот не создаётся.
* Команды чата: `SurvivalGame.bindChatCommands` (вызывается из `client_onClientDataUpdate`, канал 1)
  → `cl_onChatCommand` → `sendToServer("sv_onChatCommand")` → `sendToWorld(..., "sv_e_onChatCommand")`.
* UUID грядки: `hvs_soil = b39349ae-9b7e-48e2-8e9d-6f9dc6472fd6`. Список культур — `RSZ.FARM_UUIDS`.

**Первое, что нужно сделать на компьютере** — сверить эти факты с реальными файлами игры (раздел 8, шаг 1).

---

## 7. Статус проверок

| Проверка | Статус |
|---|---|
| Логика спавна, зона, вода, limiter, постройки, высота, страховка, команды, маркеры, откат на ваниль (`tests/test_raidsafezone.lua`, LuaJIT и Lua 5.1) | ✅ 284/284 на имитации API |
| `install.sh`: установка LF и CRLF, повторная установка, загрузка пропатченных файлов в Lua, Custom Game, удаление с побайтовым возвратом оригиналов | ✅ |
| Синтаксис всех `.lua` (`luajit -b`) | ✅ |
| `install.ps1` / `install.bat` (Windows) | ❌ **не запускались** (в облаке не было PowerShell), проверены только чтением |
| Работа в настоящей игре | ❌ **не проверялась** |

### Допущения об API игры, которые нужно подтвердить в игре

| # | Допущение | Где в коде | Если не так |
|---|---|---|---|
| 1 | В `Overworld.lua` есть `function Overworld.sv_e_spawnRaiders( self, params )` с `params.attackPos/raiders/wave` | `RSZ.patchOverworld` | установщик предупредит; остаётся только страховка `createUnit` |
| 2 | Скрипты игры и миров делят одно Lua-окружение (глобалы видны друг другу) | весь мод | так работает ваниль (`g_unitManager` в Overworld) |
| 3 | `dofile("$SURVIVAL_DATA/Scripts/game/raidsafezone/...")` разрешён из новой папки | блок установщика | перенести файлы в существующую папку игры |
| 4 | `sm.cell.getHarvestables(x, y, 0)` возвращает и грядки, а не только растения | `HARVESTABLE_SIZES = {0, 1}` | добавить нужный size |
| 5 | Есть `Body:getWorldAabb()` и `Body:getWorld()` | `bodyAabb` | есть запасной вариант по `shape.worldPosition` |
| 6 | Вода попадает в луч как `areaTrigger` при фильтре `-1` | `RSZ.probeGround` | добавить проверку воды иначе |
| 7 | Таблица `sm.unit` доступна для записи | `RSZ.installCreateUnitGuard` | в логе будет `createUnit guard unavailable`; основная защита работает |
| 8 | Эффект `ShapeRenderable` + uuid `42c8e4fc-0c38-4aa8-80ea-1835dd982d7c` + `visualization` даёт видимый маркер | `RSZ.MARKER_UUID`, `createMarker` | взять другой uuid (как в `SoilBag.lua`) |
| 9 | Хост — игрок с `id == 1` | `canConfigure` | поменять проверку |
| 10 | Чат показывает кириллицу и цветовые теги `#ffb000` | `RSZ.CHAT_TAG` | убрать теги или кириллицу |
| 11 | `sm.event.sendToGame` из мира вызывает `SurvivalGame.sv_e_*` | `RSZ.tell/broadcast` | в логе будут строки `[RaidSafeZone]` вместо чата |

---

## 8. План работы на компьютере

### Шаг 1. Сверить мод с реальной игрой (до установки)

Папка игры обычно `C:\Program Files (x86)\Steam\steamapps\common\Scrap Mechanic`
(или другая библиотека Steam). PowerShell:

```powershell
$g = "C:\Program Files (x86)\Steam\steamapps\common\Scrap Mechanic\Survival\Scripts\game"
Select-String -Path "$g\worlds\Overworld.lua" -Pattern "function Overworld\.(sv_e_spawnRaiders|client_onUpdate|sv_e_onChatCommand)"
Select-String -Path "$g\SurvivalGame.lua" -Pattern "function SurvivalGame\.(bindChatCommands|cl_onChatCommand|sv_onChatCommand|client_showMessage)|saved\.overworld"
Select-String -Path "$g\managers\UnitManager.lua" -Pattern "sv_e_spawnRaiders|getHarvestables"
Select-String -Path "$g\tools\SoilBag.lua" -Pattern "ShapeRenderable|42c8e4fc"
```

Прочитать реальный `Overworld.sv_e_spawnRaiders` целиком и сравнить с разделом 6.
Если отличается — адаптировать `RSZ.sv_spawnRaiders` и параметры `createRaider`.
Проверить, не появились ли новые культуры в `survival_harvestable.lua` (`hvs_growing_*`/`hvs_mature_*`)
и при необходимости добавить их в `RSZ.FARM_UUIDS`.

### Шаг 2. Тесты (по желанию)

Нужен `luajit` или `lua5.1` и bash (Git Bash или WSL): `./tests/run_tests.sh`.

### Шаг 3. Установка (первый реальный запуск `install.ps1`)

Закрыть игру, запустить `RaidSafeZone\install.bat`. Затем проверить:
* в конце `Overworld.lua` и `SurvivalGame.lua` по одному блоку `[RaidSafeZone] BEGIN/END`, в начале файла нет BOM;
* рядом лежат `*.rsz-backup`, есть папка `Scripts\game\raidsafezone\`;
* повторный запуск не дублирует блок, `uninstall.bat` возвращает файлы.

Если упадёт — чинить `install.ps1`; он совместим с Windows PowerShell 5.1.

### Шаг 4. Проверка в игре

1. Загрузить сохранение Survival с грядками. Найти лог игры и убедиться, что в нём есть строки
   `[RaidSafeZone] v1.0.0 SurvivalGame patched`, `... Overworld patched` и нет `WARNING`.
   Лог можно найти так: `Get-ChildItem "$env:APPDATA\Axolot Games\Scrap Mechanic" -Recurse -Filter *.log`
   (точное место уточнить на месте).
2. В чате: `/raidzone` → статус; `/raidzone help`.
3. Встать на грядку → `/raidzone check` → «ВНУТРИ безопасной зоны». Отойти дальше радиуса → «вне зоны».
4. `/raidzone show` → кольцо маркеров примерно на `radius` м от края фермы; исчезает через 30 с.
5. `/raidzone test 10` → столбики-маркеры вне зоны; в чате статистика.
6. `/raidzone radius 60`, выйти в меню, загрузить снова → `/raidzone` показывает 60 (сохранение в сейве).
   `/raidzone reset` → 40.
7. Настоящий рейд. Ванильная команда `/raid <уровень>` есть только в dev-режиме Survival
   (`g_survivalDev`, см. `SurvivalGame.server_onCreate`); иначе дождаться естественного рейда
   (ферма с ценностью урожая ≥ 10, таймер появляется над фермой). Проверить: боты появляются вне
   зоны и идут к ферме; `/raidzone last` показывает отчёт волны.
8. По возможности — мультиплеер: команды у гостя (смотреть можно, менять нельзя), рейд у хоста.
9. Удаление: `uninstall.bat`, затем запуск игры без ошибок.

### Шаг 5. Исправления и коммит

Исправлять по результатам шагов 1–4, обновлять тесты, если меняется логика.
Коммитить в ветку `ccr-d0e89fed-v3q5h5`. В README обновить раздел «Тесты» (отметить проверку в игре).

---

## 9. Готовый текст для нового чата

Скопируйте в новый чат Claude Code, открытый в папке клона репозитория на компьютере с игрой:

```text
Продолжаем работу над модом Scrap Mechanic RaidSafeZone (безопасная зона вокруг грядок для рейдов).
Репозиторий: https://github.com/Iksanbro/Scrap-mods, ветка ccr-d0e89fed-v3q5h5.
Сначала переключись на эту ветку и полностью прочитай HANDOFF.md — там контекст, архитектура,
статус и план. Мод проверен только офлайн на имитации API; install.ps1 и работа в игре не проверялись.
Задачи:
1) Найди папку Scrap Mechanic на этом компьютере и сверь реальные скрипты Survival
   (Overworld.lua, SurvivalGame.lua, UnitManager.lua, SoilBag.lua, survival_harvestable.lua)
   с допущениями из разделов 6 и 7 HANDOFF.md. Покажи расхождения и поправь мод, если нужно.
2) Перед изменением файлов игры спроси меня. Потом запусти RaidSafeZone\install.bat
   (или install.ps1) и проверь результат по шагу 3.
3) Дай мне пошаговый список проверок в игре (шаг 4) и помоги разобрать лог игры.
4) Исправления коммить в ветку ccr-d0e89fed-v3q5h5.
Общайся со мной по-русски.
```
