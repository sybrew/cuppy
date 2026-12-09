# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
Add-Type -Path (Join-Path $root 'windows\Cuppy.Support.cs') -ReferencedAssemblies System.Drawing
$assets = Join-Path $root 'assets'
$hot    = [Drawing.Bitmap]::new( (Join-Path $assets 'Cuppy.png') )
$cold   = [Caffeinated.CupIcon]::Draw( 512, 0, 0, $false )

function Assert-CuppyAlignment {
	param([Drawing.Bitmap] $Bitmap)

	# Check the actual silhouette, including the steam and handle. The enamel
	# is centered on the bowl, independently of the full icon's midpoint.
	$left = $top = $markLeft = $markTop = $Bitmap.Width
	$right = $bottom = $markRight = $markBottom = 0

	for ( $y = 0; $y -lt $Bitmap.Height; $y++ ) {
		for ( $x = 0; $x -lt $Bitmap.Width; $x++ ) {
			$pixel = $Bitmap.GetPixel( $x, $y )

			if ( $pixel.A -lt 100 ) { continue }

			$left   = [Math]::Min( $left, $x )
			$right  = [Math]::Max( $right, $x )
			$top    = [Math]::Min( $top, $y )
			$bottom = [Math]::Max( $bottom, $y )

			if ( $pixel.R -gt 190 -and $pixel.G -lt 65 ) {
				$markLeft   = [Math]::Min( $markLeft, $x )
				$markRight  = [Math]::Max( $markRight, $x )
				$markTop    = [Math]::Min( $markTop, $y )
				$markBottom = [Math]::Max( $markBottom, $y )
			}
		}
	}

	if ( [Math]::Abs( $left + $right + 1 - $Bitmap.Width ) -gt 2 -or
		[Math]::Abs( $top + $bottom + 1 - $Bitmap.Height ) -gt 2 ) {
		throw 'The steaming silhouette must have equal opposing margins.'
	}

	if ( [Math]::Abs( ($markLeft + $markRight) / 2 - 212 ) -gt 1 -or
		[Math]::Abs( ($markTop + $markBottom) / 2 - 307 ) -gt 1 ) {
		throw 'The enamel square must sit on the bowl axis just above the middle of its face.'
	}
}

try {
	if ( $hot.Width -ne 512 -or $hot.Width -ne $hot.Height ) {
		throw 'Expected a 512 px square brand PNG.'
	}

	Assert-CuppyAlignment $hot
	$mark = $hot.GetPixel( 212, 307 )

	if ( $mark.R -lt 170 -or $mark.G -gt 85 ) { throw 'The brand mark is not active.' }

	if ( $cold.GetPixel( 212, 307 ).ToArgb() -ne $cold.GetPixel( 212, 456 ).ToArgb() ) {
		throw 'Cold square must match the cup outline.'
	}

	if ( $hot.GetPixel( 168, 263 ).ToArgb() -eq $mark.ToArgb() ) { throw 'Square corner must be rounded.' }

	if ( $hot.GetPixel( 405, 281 ).A -gt 0 -or $hot.GetPixel( 364, 297 ).A -ne 255 ) {
		throw 'Handle hole or porcelain joint is missing.'
	}
} finally {
	$hot.Dispose()
	$cold.Dispose()
}

$bytes = [IO.File]::ReadAllBytes( (Join-Path $assets 'Cuppy.ico') )
$sizes = @()

if ( [BitConverter]::ToUInt16( $bytes, 2 ) -ne 1 ) { throw 'Not an ICO directory.' }

for ( $i = 0; $i -lt [BitConverter]::ToUInt16( $bytes, 4 ); $i++ ) {
	$index  = 6 + 16 * $i
	$size   = if ( $bytes[$index] ) { [int]$bytes[$index] } else { 256 }
	$length = [BitConverter]::ToInt32( $bytes, $index + 8 )
	$offset = [BitConverter]::ToInt32( $bytes, $index + 12 )
	$stream = [IO.MemoryStream]::new( $bytes, $offset, $length, $false )
	$bitmap = [Drawing.Bitmap]::new( $stream )

	try {
		if ( $bitmap.Width -ne $size -or $bitmap.Height -ne $size ) { throw "Invalid ICO entry at $size px." }

		$badge = $bitmap.GetPixel( [int]($size * 0.415), [int]($size * 0.6) )

		if ( $badge.R -lt 170 -or $badge.G -gt 85 ) { throw "Inactive ICO entry at $size px." }

		$sizes += $size
	} finally {
		$bitmap.Dispose()
		$stream.Dispose()
	}
}

foreach ( $size in 16, 20, 24, 28, 32, 36, 40, 48, 56, 64, 72, 80, 96, 128, 192, 256 ) {
	if ( $sizes -notcontains $size ) { throw "Missing $size px icon." }
}

function Assert-CuppyReadmeTransparency {
	param([Drawing.Bitmap] $Bitmap, [int] $Side = $Bitmap.Width, [int] $Left = 0, [int] $Top = 0)

	# Sample the open area beside the steam, the handle hole and the porcelain
	# in the same 64-unit coordinates as the tray drawing.
	$scale = $Side / 64.0

	if ( $Bitmap.GetPixel( $Left + [int](54 * $scale), $Top + [int](10 * $scale) ).A -ne 0 -or
		$Bitmap.GetPixel( $Left + [int](50.6 * $scale), $Top + [int](35.1 * $scale) ).A -ne 0 -or
		$Bitmap.GetPixel( $Left + [int](12 * $scale), $Top + [int](34 * $scale) ).A -ne 255 ) {
		throw 'The README cup must have a transparent background and handle opening with solid porcelain.'
	}
}

$readme = Join-Path $root '.github\assets'

foreach ( $state in 'cold', 'warm', 'steaming' ) {
	$thumbnail = [Drawing.Bitmap]::new( (Join-Path $readme "cup-$state.png") )

	try {
		Assert-CuppyReadmeTransparency $thumbnail
	} finally {
		$thumbnail.Dispose()
	}
}

function Assert-CuppyReadmeAnimation {
	param([string] $Name, [int] $Size, [int] $BodyTop)

	$gif  = [Drawing.Image]::FromFile( (Join-Path $readme $Name) )
	$hash = [Security.Cryptography.SHA256]::Create()

	try {
		$time  = [Drawing.Imaging.FrameDimension]::Time
		$count = $gif.GetFrameCount( $time )

		if ( $count -ne 8 -or [BitConverter]::ToUInt16( $gif.GetPropertyItem( 0x5101 ).Value, 0 ) -ne 0 ) {
			throw 'Expected an eight-frame loop.'
		}

		$delays   = $gif.GetPropertyItem( 0x5100 ).Value
		$seen     = @()
		$bodyHash = $null

		if ( $gif.Width -ne $Size -or $gif.Height -ne $Size ) { throw "Incorrect dimensions for $Name." }

		foreach ( $phase in 0..7 ) {
			[void] $gif.SelectActiveFrame( $time, $phase )

			if ( [BitConverter]::ToInt32( $delays, 4 * $phase ) -ne 16 ) {
				throw 'README animation timing differs from the tray.'
			}

			$frame = [Drawing.Bitmap]::new( $gif )

			$region = [Drawing.Rectangle]::new( 0, $BodyTop, $frame.Width, $frame.Height - $BodyTop )
			$body   = $frame.Clone( $region, $frame.PixelFormat )

			try {
				if ( $Name -eq 'cuppy.gif' ) {
					Assert-CuppyReadmeTransparency $frame 224 11 5
					$badge = $frame.GetPixel( 104, 137 )

					# At the 48 px display size, the 32 px gutter occupies 6 px.
					foreach ( $x in 224..255 ) {
						foreach ( $y in 0..255 ) {
							if ( $frame.GetPixel( $x, $y ).A ) { throw 'Keep the right gutter transparent.' }
						}
					}
				} else {
					Assert-CuppyReadmeTransparency $frame
					$badge = $frame.GetPixel( 106, 153 )
				}

				if ( $badge.R -lt 170 -or $badge.G -gt 85 ) {
					throw 'A non-steaming state entered the README animation.'
				}

				foreach ( $bitmap in @($body, $frame) ) {
					$stream = [IO.MemoryStream]::new()

					try {
						$bitmap.Save( $stream, [Drawing.Imaging.ImageFormat]::Png )
						$digest = [BitConverter]::ToString( $hash.ComputeHash( $stream.ToArray() ) )
					} finally {
						$stream.Dispose()
					}

					if ( $bitmap -eq $body ) {
						if ( $bodyHash -and $digest -ne $bodyHash ) { throw 'The cup moved between steam frames.' }

						$bodyHash = $digest
					} else {
						if ( $seen -contains $digest ) { throw 'Duplicate steam phase.' }

						$seen += $digest
					}
				}
			} finally {
				$body.Dispose()
				$frame.Dispose()
			}
		}
	} finally {
		$hash.Dispose()
		$gif.Dispose()
	}
}

# Check the stationary bowl below the last row touched by animated steam.
Assert-CuppyReadmeAnimation 'cuppy.gif' 256 85
Assert-CuppyReadmeAnimation 'cup-steaming.gif' 256 90

Write-Output 'PASS centered silhouette, raised enamel, integrated handle, sixteen ICO sizes and both eight-frame README animations'
