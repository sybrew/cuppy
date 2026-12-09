# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'app\Cuppy.Parser.ps1')
. (Join-Path $root 'app\Cuppy.History.ps1')
. (Join-Path $root 'app\Cuppy.Ui.ps1')
Import-CuppyTypes
$cold  = [Cuppy.CupIcon]::Get( 'Cold', 0, $false )
$warm  = [Cuppy.CupIcon]::Get( 'Warm', 0, $false )
$steam = [Cuppy.CupIcon]::Get( 'Steaming', 3, $false )

# Windows assigns device volume numbers per machine.
Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
using System.Text;

public static class CuppyTestDrive {
	[DllImport( "kernel32.dll", CharSet = CharSet.Unicode )]
	public static extern uint QueryDosDevice( string drive, StringBuilder device, int capacity );
}
'@
$drive  = [IO.Path]::GetPathRoot( [Environment]::SystemDirectory ).TrimEnd( '\' )
$device = [Text.StringBuilder]::new( 2048 )

if ( -not [CuppyTestDrive]::QueryDosDevice( $drive, $device, $device.Capacity ) ) {
	throw "Could not read the NT device path for $drive."
}

$suffix = '\Program Files\Example Player\Player.exe'
$mapped = [Cuppy.DevicePaths]::ToDosPath( $device.ToString() + $suffix )

if ( $cold.Width -lt 16 -or $warm.Width -lt 16 -or $steam.Width -lt 16 ) {
	throw 'Cup icons were not created.'
}

if ( $mapped -ine ($drive + $suffix) ) {
	throw "Device path was not mapped: $mapped"
}

$unmapped = $device.ToString() + 'Extra' + $suffix

if ( [Cuppy.DevicePaths]::ToDosPath( $unmapped ) -cne $unmapped ) {
	throw 'A different volume with the same prefix was mapped to the wrong drive.'
}

function Measure-LightSteam {
	param($Bitmap, [int] $Band)

	$count = 0

	for ( $y = 0; $y -lt $Band; $y++ ) {
		for ( $x = 0; $x -lt $Bitmap.Width; $x++ ) {
			$pixel = $Bitmap.GetPixel( $x, $y )

			if ( $pixel.A -gt 40 -and $pixel.R -gt 210 -and $pixel.G -gt 210 -and $pixel.B -gt 210 ) {
				$count++
			}
		}
	}

	return $count
}

$coldCup     = [Cuppy.CupIcon]::Draw( 64, 0, 0, $false )
$steamingCup = [Cuppy.CupIcon]::Draw( 64, 3, 2, $false )

# The rim starts just below row 20 in the 64 px drawing.
$steamRows   = 21
$hotSteam    = Measure-LightSteam $steamingCup $steamRows
$coldSteam   = Measure-LightSteam $coldCup $steamRows
$clear       = 0

for ( $y = 0; $y -lt $steamRows; $y++ ) {
	for ( $x = 0; $x -lt $steamingCup.Width; $x++ ) {
		if ( $steamingCup.GetPixel( $x, $y ).A -lt 20 ) { $clear++ }
	}
}

$coldCup.Dispose()
$steamingCup.Dispose()

if ( $hotSteam -lt 25 -or $coldSteam -ne 0 -or $clear -lt 1000 ) {
	throw "Steam above the cup was not a soft white wave. Light=$hotSteam clear=$clear"
}

# Exercise the tray's history path without reading or changing the user's sessions.
$localData = $env:LOCALAPPDATA
$fixture   = Join-Path ([IO.Path]::GetTempPath()) ('Cuppy-' + [guid]::NewGuid().ToString( 'N' ))
$directory = Join-Path $fixture 'Cuppy'
$history   = Join-Path $directory 'sessions.json'

try {
	$env:LOCALAPPDATA = $fixture
	Start-CuppySteam @([pscustomobject]@{ Image = 'Player.exe' })
	Stop-CuppySteam
	$saved = Read-CuppyHistory

	if ( -not [IO.File]::Exists( $history ) -or $saved.open -or
		$saved.sessions.Count -ne 1 -or $saved.sessions[0].holders[0] -ne 'Player.exe' ) {
		throw 'Cuppy did not save and reload the completed session.'
	}

	$saved.open = @{ started = 'invalid' }
	Save-CuppyHistory $saved
	$recovered = Read-CuppyHistory

	if ( $recovered.open -or -not $recovered.lastStopped -or $recovered.sessions.Count -ne 1 ) {
		throw 'A damaged open timestamp must leave the completed session and stop time intact.'
	}

	$saved.open.started = (Get-Date).ToString( 'o' )
	$saved.lastStopped  = 'invalid'
	Save-CuppyHistory $saved
	$recovered = Read-CuppyHistory

	if ( $recovered.lastStopped -or -not $recovered.open -or $recovered.sessions[0].holders[0] -ne 'Player.exe' ) {
		throw 'A damaged stop time must leave the open and completed sessions intact.'
	}
} finally {
	$env:LOCALAPPDATA = $localData
	[IO.File]::Delete( $history )

	if ( [IO.Directory]::Exists( $directory ) ) { [IO.Directory]::Delete( $directory ) }
	if ( [IO.Directory]::Exists( $fixture ) ) { [IO.Directory]::Delete( $fixture ) }
}

Write-Output "PASS load idleMs=$([Cuppy.IdleClock]::Milliseconds()) path=$mapped steam=$hotSteam"
