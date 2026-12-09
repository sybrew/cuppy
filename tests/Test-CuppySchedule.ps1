# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'app\Cuppy.Ui.ps1')

function Assert-That {
	param([bool] $Condition, [string] $Message)

	if ( -not $Condition ) { throw $Message }
}

$now  = [datetime]'2026-12-09T08:30:00'
$both = Get-CaffeinatedBlankSchedule 0 $now 900 600
Assert-That ($both.Status -eq 'Screensaver at 08:40. Monitor off at 08:45.') $both.Status
Assert-That ($both.Tip -eq 'Screensaver at 08:40. Monitor off at 08:45.') $both.Tip

$due = Get-CaffeinatedBlankSchedule 600000 $now 900 600
Assert-That ($due.Status -eq 'Screensaver is due now. Monitor off at 08:35.') $due.Status

$monitor = Get-CaffeinatedBlankSchedule 0 $now 900 $null
Assert-That ($monitor.Status -eq 'Monitor off at 08:45.') $monitor.Status
Assert-That ($monitor.Menu -eq 'Monitor off at 08:45.') $monitor.Menu

$off = Get-CaffeinatedBlankSchedule 0 $now 0 0
Assert-That ($off.Status -eq 'The monitor timeout and the screensaver are both off.') $off.Status
Assert-That ($off.Tip -eq $off.Status) 'The tray tip shortened the empty schedule.'

$nextDay  = Get-CaffeinatedBlankSchedule 0 ([datetime]'2026-12-09T23:50:00') 1200 $null
$tomorrow = ([datetime]'2026-12-10T00:10:00').ToString( 'ddd HH:mm' )
Assert-That ($nextDay.Status -eq "Monitor off at $tomorrow.") $nextDay.Status

Write-Output 'PASS schedule'
