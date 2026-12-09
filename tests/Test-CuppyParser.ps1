# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'app\Cuppy.Parser.ps1')

function Assert-That {
	param([bool] $Condition, [string] $Message)

	if ( -not $Condition ) { throw $Message }
}

$text    = [IO.File]::ReadAllText( (Join-Path $PSScriptRoot 'fixture-requests.txt') )
$parsed  = ConvertFrom-CaffeinatedRequests $text
$display = @($parsed['DISPLAY'])
$system  = @($parsed['SYSTEM'])
Assert-That ($display.Count -eq 1) "Expected one display holder, got $($display.Count)."
Assert-That ($display[0].Kind -eq 'PROCESS') 'Display holder was not a process.'
Assert-That (
	$display[0].Image -eq '\Device\HarddiskVolume1\Program Files\Example Player\Player.exe'
) 'Display path was parsed incorrectly.'
Assert-That ($display[0].Reason -eq 'Video playback is active.') 'Display reason was parsed incorrectly.'
Assert-That ($system.Count -eq 4) "Expected four system holders, got $($system.Count)."
Assert-That ($system[2].Image -eq 'Legacy Kernel Caller') 'The driver without a reason line was lost.'
Assert-That ($system[2].Reason -eq '') 'Legacy Kernel Caller picked up the next entry as its reason.'
Assert-That (
	$system[3].Kind -eq 'PROCESS' -and $system[3].Reason -eq 'Video playback is active.'
) 'The system process holder was not kept.'
Assert-That (@($parsed['AWAYMODE']).Count -eq 0) 'None. was stored as a holder.'

Write-Output 'PASS parser'
