# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'app\Cuppy.Parser.ps1')
Add-Type -Path (Join-Path $root 'windows\Cuppy.Support.cs') -ReferencedAssemblies System.Drawing
$script:processQueries = 0

function Get-CimInstance {
	param($ClassName, $Property, $ErrorAction)

	$script:processQueries++
	[pscustomobject]@{ ExecutablePath = 'C:\Apps\Player.exe'; CommandLine = '"C:\Apps\Player.exe" demo.mp4' }
	[pscustomobject]@{ ExecutablePath = 'C:\Apps\Audio.exe'; CommandLine = '"C:\Apps\Audio.exe" private.wav' }
}

$audio = @'
DISPLAY:
None.

SYSTEM:
[PROCESS] C:\Apps\Audio.exe
Playing audio.
'@

$clear = Get-CuppyDisplayRequests $audio

if ( $clear.Keys.Count -ne 1 -or $clear.DISPLAY.Count -ne 0 -or $script:processQueries -ne 0 ) {
	throw 'A system-only request must leave the display clear without enumerating process command lines.'
}

$mixed  = $audio.Replace( "None.", "[PROCESS] C:\Apps\Player.exe`nVideo playback.`n[DRIVER] Screen driver`nOutput in use." )
$active = Get-CuppyDisplayRequests $mixed

if ( $active.Keys.Count -ne 1 -or $active.DISPLAY.Count -ne 2 -or $script:processQueries -ne 1 ) {
	throw 'Both display holders should be returned, with one process lookup.'
}

if ( $active.DISPLAY[0].Commands[0] -notlike '*demo.mp4*' -or ($active | ConvertTo-Json -Depth 8) -match 'Audio.exe|private.wav' ) {
	throw 'The reader should only send commands belonging to a display holder.'
}

foreach ( $unsupported in @('', 'SYSTEM:', 'Unrecognized output', "DISPLAY:`n", "DISPLAY:`n[UNKNOWN] holder", "DISPLAY:`nAucune.") ) {
	$failed = $false

	try {
		$null = Get-CuppyDisplayRequests $unsupported
	} catch {
		$failed = $true
	}

	if ( -not $failed ) { throw 'A missing DISPLAY section must be reported as unavailable.' }
}

Write-Output 'PASS display-only reader payload and unsupported output'
