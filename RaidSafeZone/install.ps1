<#
  RaidSafeZone — установщик для Windows.

  Запуск: двойной клик по install.bat (или uninstall.bat для удаления).
  Вручную:
    powershell -ExecutionPolicy Bypass -File install.ps1 [-GamePath "D:\Steam\steamapps\common\Scrap Mechanic"]
    powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
  Для Custom Game (копия Survival в моде):
    install.ps1 -ContentRoot "C:\...\Mods\MyCustomGame" -ContentAlias '$CONTENT_DATA'
#>
param(
	[string]$GamePath = "",
	[string]$ContentRoot = "",
	[string]$ContentAlias = "",
	[switch]$Uninstall,
	[switch]$ResetConfig
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$ModSource = Join-Path $Here 'raidsafezone'
$ModFolderName = 'raidsafezone'
$MarkerBegin = '-- [RaidSafeZone] BEGIN'
$MarkerEnd = '-- [RaidSafeZone] END'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Say([string]$text, [string]$color = 'Gray') { Write-Host $text -ForegroundColor $color }

function Test-GameRoot([string]$path) {
	if ([string]::IsNullOrWhiteSpace($path)) { return $false }
	return (Test-Path -LiteralPath (Join-Path $path 'Survival\Scripts\game\SurvivalGame.lua'))
}

function Get-SteamLibraries {
	$roots = New-Object System.Collections.Generic.List[string]
	foreach ($key in @('HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
		try {
			$item = Get-ItemProperty -Path $key -ErrorAction Stop
			foreach ($name in @('SteamPath', 'InstallPath')) {
				$value = $item.$name
				if ($value) { $roots.Add(($value -replace '/', '\')) }
			}
		} catch {}
	}
	foreach ($p in @("${env:ProgramFiles(x86)}\Steam", "$env:ProgramFiles\Steam", 'C:\Steam', 'D:\Steam', 'D:\SteamLibrary', 'E:\SteamLibrary')) {
		if ($p) { $roots.Add($p) }
	}
	$libraries = New-Object System.Collections.Generic.List[string]
	foreach ($root in ($roots | Select-Object -Unique)) {
		if (-not (Test-Path -LiteralPath $root)) { continue }
		$libraries.Add($root)
		$vdf = Join-Path $root 'steamapps\libraryfolders.vdf'
		if (Test-Path -LiteralPath $vdf) {
			foreach ($line in [System.IO.File]::ReadAllLines($vdf)) {
				if ($line -match '"path"\s+"([^"]+)"') {
					$libraries.Add(($Matches[1] -replace '\\\\', '\'))
				}
			}
		}
	}
	return $libraries | Select-Object -Unique
}

function Find-GameRoot {
	if ($GamePath) {
		if (Test-GameRoot $GamePath) { return (Resolve-Path -LiteralPath $GamePath).Path }
		throw "В папке '$GamePath' не найден Survival\Scripts\game\SurvivalGame.lua"
	}
	# установщик лежит внутри папки игры?
	$dir = $Here
	for ($i = 0; $i -lt 4 -and $dir; $i++) {
		if (Test-GameRoot $dir) { return $dir }
		$dir = Split-Path -Parent $dir
	}
	foreach ($lib in Get-SteamLibraries) {
		$candidate = Join-Path $lib 'steamapps\common\Scrap Mechanic'
		if (Test-GameRoot $candidate) { return $candidate }
	}
	Say 'Папка Scrap Mechanic не найдена автоматически.' Yellow
	$manual = Read-Host 'Вставьте путь к папке игры (например D:\SteamLibrary\steamapps\common\Scrap Mechanic)'
	$manual = $manual.Trim('"', ' ')
	if (Test-GameRoot $manual) { return $manual }
	throw "В папке '$manual' не найден Survival\Scripts\game\SurvivalGame.lua"
}

function Read-Text([string]$path) { return [System.IO.File]::ReadAllText($path) }
function Write-Text([string]$path, [string]$text) { [System.IO.File]::WriteAllText($path, $text, $Utf8NoBom) }

function Remove-Block([string]$text) {
	$pattern = '(?s)(\r?\n)?' + [regex]::Escape($MarkerBegin) + '.*?' + [regex]::Escape($MarkerEnd) + '[^\r\n]*(\r?\n)?'
	return [regex]::Replace($text, $pattern, '')
}

function Add-Block([string]$path, [string[]]$lines) {
	$text = Remove-Block (Read-Text $path)
	$nl = "`n"
	if ($text.Contains("`r`n")) { $nl = "`r`n" }
	# конец файла не трогаем: Remove-Block убирает ровно пустую строку и блок,
	# и файл игры возвращается байт в байт (в Overworld.lua в конце много пустых строк)
	if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $text += $nl }
	$text = $text + $nl + ($lines -join $nl) + $nl
	Write-Text $path $text
}

function Backup-Once([string]$path) {
	$backup = "$path.rsz-backup"
	if (-not (Test-Path -LiteralPath $backup)) {
		Copy-Item -LiteralPath $path -Destination $backup
		Say "  резервная копия: $backup"
	}
}

function Get-Targets {
	if ($ContentRoot) {
		if (-not (Test-Path -LiteralPath (Join-Path $ContentRoot 'Scripts\game\SurvivalGame.lua'))) {
			throw "В '$ContentRoot' нет Scripts\game\SurvivalGame.lua"
		}
		$alias = '$CONTENT_DATA'
		if ($ContentAlias) { $alias = $ContentAlias }
		return @{ Root = (Resolve-Path -LiteralPath $ContentRoot).Path; Alias = $alias }
	}
	$game = Find-GameRoot
	return @{ Root = (Join-Path $game 'Survival'); Alias = '$SURVIVAL_DATA'; Game = $game }
}

function Invoke-Install {
	$t = Get-Targets
	$scripts = Join-Path $t.Root 'Scripts\game'
	$gameLua = Join-Path $scripts 'SurvivalGame.lua'
	$worldLua = Join-Path $scripts 'worlds\Overworld.lua'
	Say "Папка скриптов: $scripts" Cyan

	if (-not (Test-Path -LiteralPath $worldLua)) { throw "Не найден $worldLua" }
	if (-not (Test-Path -LiteralPath (Join-Path $ModSource 'RaidSafeZone.lua'))) { throw "Рядом с установщиком нет папки raidsafezone" }

	$raidUtil = Join-Path $scripts 'raid_util.lua'
	if (-not (Test-Path -LiteralPath $raidUtil) -or ((Read-Text $raidUtil) -notmatch 'function\s+FilterAndSelectPoints')) {
		Say 'ВНИМАНИЕ: в raid_util.lua не найдена FilterAndSelectPoints. Эта версия игры выбирает точки сброса иначе;' Yellow
		Say '          мод установится, но будет работать только проверка перед появлением ботов.' Yellow
	}
	if ((Read-Text $gameLua) -notmatch 'SurvivalGame\s*=\s*class') {
		throw 'SurvivalGame.lua не похож на скрипт Survival — установка отменена.'
	}

	# 1. файлы мода
	$dest = Join-Path $scripts $ModFolderName
	New-Item -ItemType Directory -Force -Path $dest | Out-Null
	Copy-Item -LiteralPath (Join-Path $ModSource 'RaidSafeZone.lua') -Destination $dest -Force
	$cfgDest = Join-Path $dest 'RaidSafeZoneConfig.lua'
	if ($ResetConfig -or -not (Test-Path -LiteralPath $cfgDest)) {
		Copy-Item -LiteralPath (Join-Path $ModSource 'RaidSafeZoneConfig.lua') -Destination $dest -Force
	} else {
		Say '  ваш RaidSafeZoneConfig.lua сохранён (для сброса: -ResetConfig)'
	}
	Say "  файлы мода: $dest"

	# 2. подключение в скрипты игры
	$base = "$($t.Alias)/Scripts/game/$ModFolderName"
	$common = @(
		"$MarkerBegin (added by RaidSafeZone installer, remove with uninstall)",
		"dofile( `"$base/RaidSafeZoneConfig.lua`" )",
		"dofile( `"$base/RaidSafeZone.lua`" )"
	)
	Backup-Once $worldLua
	Add-Block $worldLua ($common + @('RaidSafeZone.patchOverworld( Overworld )', $MarkerEnd))
	Say "  подключено: $worldLua"
	Backup-Once $gameLua
	Add-Block $gameLua ($common + @('RaidSafeZone.patchGame( SurvivalGame )', $MarkerEnd))
	Say "  подключено: $gameLua"

	Say ''
	Say 'Готово! RaidSafeZone установлен.' Green
	Say 'В игре: /raidzone — настройки, /raidzone radius 30 — радиус зоны, /raidzone show — показать зону.'
	Say 'После обновления игры или "проверки целостности файлов" в Steam запустите install.bat ещё раз.' Yellow
}

function Invoke-Uninstall {
	$t = Get-Targets
	$scripts = Join-Path $t.Root 'Scripts\game'
	foreach ($file in @((Join-Path $scripts 'SurvivalGame.lua'), (Join-Path $scripts 'worlds\Overworld.lua'))) {
		if (Test-Path -LiteralPath $file) {
			$text = Read-Text $file
			$clean = Remove-Block $text
			if ($clean -ne $text) {
				Write-Text $file $clean
				Say "  отключено: $file"
			}
		}
	}
	$dest = Join-Path $scripts $ModFolderName
	if (Test-Path -LiteralPath $dest) {
		Remove-Item -LiteralPath $dest -Recurse -Force
		Say "  удалено: $dest"
	}
	Say 'RaidSafeZone удалён. Резервные копии *.rsz-backup оставлены рядом с файлами игры.' Green
}

$exitCode = 0
try {
	if ($Uninstall) { Invoke-Uninstall } else { Invoke-Install }
} catch {
	Say ("ОШИБКА: " + $_.Exception.Message) Red
	if ($_.Exception -is [System.UnauthorizedAccessException]) {
		Say 'Нет прав на запись в папку игры: запустите install.bat правой кнопкой -> "Запуск от имени администратора".' Yellow
	}
	$exitCode = 1
}
exit $exitCode
