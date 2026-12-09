# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Generate the Windows assets with Windows PowerShell. Add -Readme to update
# the GitHub artwork too (Python 3 with Pillow is only needed for this option).
[CmdletBinding()]
param([switch] $Readme)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
Add-Type -Path (Join-Path $root 'windows\Cuppy.Support.cs') -ReferencedAssemblies System.Drawing

function Save-CuppyPng {
	param([string] $File, [int] $Size, [int] $Waves, [int] $Phase)

	$bitmap = [Caffeinated.CupIcon]::Draw( $Size, $Waves, $Phase, $false )

	try {
		$bitmap.Save( $File, [Drawing.Imaging.ImageFormat]::Png )
	} finally {
		$bitmap.Dispose()
	}
}

function Save-CuppyApplicationIcon {
	param([string] $File)

	# Draw each resolution independently so the stroke weight stays clear at
	# 16 px and the shell can select native images at fractional DPI settings.
	$sizes = @(16, 20, 24, 28, 32, 36, 40, 48, 56, 64, 72, 80, 96, 128, 192, 256)
	$pngs  = [Collections.Generic.List[byte[]]]::new()

	foreach ( $size in $sizes ) {
		$frame  = [Caffeinated.CupIcon]::Draw( $size, 3, 0, $false )
		$stream = [IO.MemoryStream]::new()

		try {
			$frame.Save( $stream, [Drawing.Imaging.ImageFormat]::Png )
			$pngs.Add( $stream.ToArray() )
		} finally {
			$stream.Dispose()
			$frame.Dispose()
		}
	}

	$writer = [IO.BinaryWriter]::new( [IO.File]::Create( $File ) )

	try {
		$writer.Write( [uint16] 0 )
		$writer.Write( [uint16] 1 )
		$writer.Write( [uint16] $pngs.Count )
		$offset = 6 + (16 * $pngs.Count)

		for ( $i = 0; $i -lt $pngs.Count; $i++ ) {
			$side = [byte]($sizes[$i] % 256)
			$writer.Write( $side )
			$writer.Write( $side )
			$writer.Write( [byte] 0 )
			$writer.Write( [byte] 0 )
			$writer.Write( [uint16] 1 )
			$writer.Write( [uint16] 32 )
			$writer.Write( [uint32] $pngs[$i].Length )
			$writer.Write( [uint32] $offset )
			$offset += $pngs[$i].Length
		}

		foreach ( $png in $pngs ) {
			$writer.Write( $png )
		}
	} finally {
		$writer.Dispose()
	}
}

$assets = Join-Path $root 'assets'
Save-CuppyApplicationIcon (Join-Path $assets 'Cuppy.ico')
Save-CuppyPng (Join-Path $assets 'Cuppy.png') 512 3 0
Save-CuppyPng (Join-Path $assets 'Cuppy-steaming.png') 512 3 0
Save-CuppyPng (Join-Path $assets 'Cuppy-warm.png') 512 1 0

if ( $Readme ) {
	$temp    = [IO.Path]::GetTempPath()
	$scratch = Join-Path $temp ('CuppyArt-' + [guid]::NewGuid().ToString( 'N' ))
	[void] [IO.Directory]::CreateDirectory( $scratch )

	try {
		Save-CuppyPng (Join-Path $scratch 'cold.png') 512 0 0
		Save-CuppyPng (Join-Path $scratch 'warm.png') 512 1 0

		foreach ( $i in 0..7 ) {
			Save-CuppyPng (Join-Path $scratch "steam-$i.png") 512 3 $i
		}

		& python (Join-Path $PSScriptRoot 'readme-art.py') $scratch (Join-Path $root '.github\assets')

		if ( $LASTEXITCODE ) {
			throw 'README art generation failed. Use Python 3 with Pillow installed.'
		}
	} finally {
		foreach ( $name in (@('cold.png', 'warm.png') + @(0..7 | ForEach-Object { "steam-$_.png" })) ) {
			[IO.File]::Delete( (Join-Path $scratch $name) )
		}

		[IO.Directory]::Delete( $scratch )
	}
}

Write-Output 'Generated Cuppy application artwork.'
