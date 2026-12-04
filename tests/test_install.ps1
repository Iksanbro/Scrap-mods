# Проверки install.ps1 на поддельной папке игры (только Windows).
# Запуск: powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_install.ps1
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

$repo = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$installer = Join-Path $repo 'RaidSafeZone\install.ps1'
$script:failed = 0
function Ok([string]$msg) { Write-Host "  ok: $msg" }
function Fail([string]$msg) { Write-Host "  FAIL: $msg" -ForegroundColor Red; $script:failed++ }
function Check([bool]$cond, [string]$msg) { if ($cond) { Ok $msg } else { Fail $msg } }

function New-FakeGame([string]$root, [string]$eol) {
	$g = Join-Path $root 'Survival\Scripts\game'
	New-Item -ItemType Directory -Force (Join-Path $g 'worlds') | Out-Null
	$enc = New-Object System.Text.UTF8Encoding($false)
	# как в настоящей игре: в конце Overworld.lua много пустых строк
	$world = "dofile( `"`$SURVIVAL_DATA/Scripts/game/raid_util.lua`" )${eol}Overworld = class( BaseWorld )${eol}function Overworld.server_onFixedUpdate( self ) end${eol}" + ($eol * 19)
	$game = "SurvivalGame = class( nil )${eol}function SurvivalGame.bindChatCommands( self ) end${eol}"
	[System.IO.File]::WriteAllText((Join-Path $g 'worlds\Overworld.lua'), $world, $enc)
	[System.IO.File]::WriteAllText((Join-Path $g 'SurvivalGame.lua'), $game, $enc)
	[System.IO.File]::WriteAllText((Join-Path $g 'raid_util.lua'), "function FilterAndSelectPoints( a, b, c ) end${eol}", $enc)
	return $g
}

function Get-Bytes([string]$path) { return [System.IO.File]::ReadAllBytes($path) }
function Same-Bytes($a, $b) { return [System.Linq.Enumerable]::SequenceEqual([byte[]]$a, [byte[]]$b) }

function Run-Installer([string[]]$installerArgs) {
	$out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer @installerArgs 2>&1
	return @{ Code = $LASTEXITCODE; Out = ($out -join "`n") }
}

foreach ($case in @(@{ Name = 'LF'; Eol = "`n" }, @{ Name = 'CRLF'; Eol = "`r`n" })) {
	Write-Host "== install.ps1, окончания строк $($case.Name)"
	$root = Join-Path ([System.IO.Path]::GetTempPath()) ("rsz-ps1-test-" + [guid]::NewGuid().ToString('N'))
	try {
		$g = New-FakeGame $root $case.Eol
		$worldLua = Join-Path $g 'worlds\Overworld.lua'
		$gameLua = Join-Path $g 'SurvivalGame.lua'
		$origWorld = Get-Bytes $worldLua
		$origGame = Get-Bytes $gameLua

		$r = Run-Installer @('-GamePath', $root)
		Check ($r.Code -eq 0) "установка без ошибок"
		$r = Run-Installer @('-GamePath', $root)
		Check ($r.Code -eq 0) "повторная установка без ошибок"
		$text = [System.IO.File]::ReadAllText($worldLua)
		Check (([regex]::Matches($text, [regex]::Escape('-- [RaidSafeZone] BEGIN'))).Count -eq 1) "в Overworld.lua один блок"
		Check ($text.Contains('RaidSafeZone.patchOverworld( Overworld )')) "блок Overworld на месте"
		$bytes = Get-Bytes $worldLua
		Check (-not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB)) "без BOM"
		if ($case.Name -eq 'LF') { Check (-not $text.Contains("`r")) "LF-файл остался LF" }
		Check (Same-Bytes (Get-Bytes "$worldLua.rsz-backup") $origWorld) "резервная копия = оригинал"
		Check (Test-Path (Join-Path $g 'raidsafezone\RaidSafeZone.lua')) "файлы мода скопированы"

		$r = Run-Installer @('-GamePath', $root, '-Uninstall')
		Check ($r.Code -eq 0) "удаление без ошибок"
		Check (Same-Bytes (Get-Bytes $worldLua) $origWorld) "Overworld.lua возвращён байт в байт (с пустыми строками в конце)"
		Check (Same-Bytes (Get-Bytes $gameLua) $origGame) "SurvivalGame.lua возвращён байт в байт"
		Check (-not (Test-Path (Join-Path $g 'raidsafezone'))) "папка мода удалена"
	} finally {
		Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
	}
}

if ($script:failed -eq 0) {
	Write-Host "install.ps1: все проверки пройдены"
	exit 0
}
Write-Host "install.ps1: провалено проверок: $($script:failed)" -ForegroundColor Red
exit 1
