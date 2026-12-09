# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$script:CaffeinatedSections = @(
	'DISPLAY',
	'SYSTEM',
	'AWAYMODE',
	'EXECUTION',
	'PERFBOOST',
	'ACTIVELOCKSCREEN'
)

function ConvertFrom-CaffeinatedRequests {
	param([AllowEmptyString()][string] $Text)

	$sections = @{}

	foreach ( $name in $script:CaffeinatedSections ) {
		$sections[$name] = New-Object System.Collections.Generic.List[object]
	}

	$current = $null
	$pending = $null

	foreach ( $raw in ($Text -split "\r?\n") ) {
		$line = $raw.Trim()

		if ( $line -match '^(DISPLAY|SYSTEM|AWAYMODE|EXECUTION|PERFBOOST|ACTIVELOCKSCREEN):$' ) {
			if ( $pending ) {
				Add-CaffeinatedHolder $sections[$current] $pending ''
				$pending = $null
			}
			$current = $Matches[1]

			continue
		}

		if ( -not $current -or $line -eq '' -or $line -eq 'None.' ) { continue }

		if ( $line -match '^\[(PROCESS|DRIVER|SERVICE)\]\s*(.*)$' ) {
			if ( $pending ) {
				Add-CaffeinatedHolder $sections[$current] $pending ''
			}
			$pending = @{ Kind = $Matches[1]; Image = $Matches[2].Trim() }

			continue
		}

		if ( $pending ) {
			Add-CaffeinatedHolder $sections[$current] $pending $line
			$pending = $null
		}
	}

	if ( $pending -and $current ) {
		Add-CaffeinatedHolder $sections[$current] $pending ''
	}

	$result = @{}

	foreach ( $name in $script:CaffeinatedSections ) {
		$result.Add( $name, $sections[$name].ToArray() )
	}

	return $result
}

function Add-CaffeinatedHolder {
	param($List, $Pending, [string] $Reason)

	$List.Add( [pscustomobject]@{
		Kind   = [string] $Pending.Kind
		Image  = [string] $Pending.Image
		Reason = $Reason.Trim()
	} ) | Out-Null
}

function Resolve-CaffeinatedHolders {
	param($Sections, [string[]] $Names = $script:CaffeinatedSections)

	$processes = $null
	$resolved  = @{}

	foreach ( $name in $Names ) {
		$items = New-Object System.Collections.Generic.List[object]

		foreach ( $holder in @($Sections[$name]) ) {
			if ( $null -eq $holder ) { continue }

			$image    = [string] $holder.Image
			$commands = New-Object System.Collections.Generic.List[string]

			if ( $holder.Kind -eq 'PROCESS' ) {
				# The path and reason from powercfg are still useful without a command line.
				if ( $null -eq $processes ) {
					$processes = @(
						Get-CimInstance -ClassName Win32_Process -Property ExecutablePath, CommandLine -ErrorAction SilentlyContinue
					)
				}

				$image   = [Caffeinated.DevicePaths]::ToDosPath( $image )
				$matched = New-Object System.Collections.Generic.List[string]

				foreach ( $process in $processes ) {
					if ( $process.ExecutablePath -and ($process.ExecutablePath -ieq $image) -and $process.CommandLine ) {
						$matched.Add( [string] $process.CommandLine )
					}
				}
				$primary = @($matched | Where-Object { $_ -notmatch '--type=' })

				if ( $primary.Count -eq 0 ) { $primary = @($matched | Select-Object -First 1) }

				foreach ( $command in $primary ) {
					$text = $command

					if ( $text.Length -gt 500 ) { $text = $text.Substring( 0, 500 ) + '...' }

					$commands.Add( $text )
				}

				if ( $matched.Count -gt $primary.Count ) {
					$commands.Add( ('+' + ($matched.Count - $primary.Count) + ' more processes with the same program') )
				}
			}
			$items.Add( [pscustomobject]@{
				Kind     = [string] $holder.Kind
				Image    = $image
				Reason   = [string] $holder.Reason
				Commands = $commands.ToArray()
			} )
		}
		$resolved.Add( $name, $items.ToArray() )
	}

	return $resolved
}

function Get-CuppyDisplayRequests {
	param([AllowEmptyString()][string] $Text)

	# An unsupported output language must not turn a failed reading into an all-clear.
	$block = [regex]::Match( $Text, '(?ims)^[ \t]*DISPLAY:[ \t]*\r?\n(.*?)(?=^[ \t]*[A-Z]+:[ \t]*\r?$|\z)' )

	if ( -not $block.Success ) {
		throw 'Windows did not return a recognizable DISPLAY section. Cuppy expects English powercfg output.'
	}

	$sections    = ConvertFrom-CaffeinatedRequests $Text
	$displayText = $block.Groups[1].Value.Trim()

	if ( ($sections.DISPLAY.Count -eq 0 -and $displayText -ne 'None.') -or
		$displayText -match '(?im)^\s*\[(?!(PROCESS|DRIVER|SERVICE)\])' ) {
		throw 'Cuppy could not read all the entries in the DISPLAY section.'
	}

	return Resolve-CaffeinatedHolders $sections -Names 'DISPLAY'
}
