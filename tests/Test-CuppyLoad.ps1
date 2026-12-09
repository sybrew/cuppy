# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'app\Cuppy.Parser.ps1')
. (Join-Path $root 'app\Cuppy.History.ps1')
. (Join-Path $root 'app\Cuppy.Ui.ps1')
Import-CaffeinatedTypes
$cold  = [Caffeinated.CupIcon]::Get( 'Cold', 0, $false )
$warm  = [Caffeinated.CupIcon]::Get( 'Warm', 0, $false )
$steam = [Caffeinated.CupIcon]::Get( 'Steaming', 3, $false )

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
$mapped = [Caffeinated.DevicePaths]::ToDosPath( $device.ToString() + $suffix )

if ( $cold.Width -lt 16 -or $warm.Width -lt 16 -or $steam.Width -lt 16 ) {
	throw 'Cup icons were not created.'
}

if ( $mapped -ine ($drive + $suffix) ) {
	throw "Device path was not mapped: $mapped"
}

$unmapped = $device.ToString() + 'Extra' + $suffix

if ( [Caffeinated.DevicePaths]::ToDosPath( $unmapped ) -cne $unmapped ) {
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

$coldCup     = [Caffeinated.CupIcon]::Draw( 64, 0, 0, $false )
$steamingCup = [Caffeinated.CupIcon]::Draw( 64, 3, 2, $false )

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

Write-Output "PASS load idleMs=$([Caffeinated.IdleClock]::Milliseconds()) path=$mapped steam=$hotSteam"
