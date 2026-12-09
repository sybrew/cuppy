# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$script:CuppySections = @(
	'DISPLAY',
	'SYSTEM',
	'AWAYMODE',
	'EXECUTION',
	'PERFBOOST',
	'ACTIVELOCKSCREEN'
)

function ConvertFrom-CuppyRequests {
	param([AllowEmptyString()][string] $Text)

	$sections = @{}

	foreach ( $name in $script:CuppySections ) {
		$sections[$name] = New-Object System.Collections.Generic.List[object]
	}

	$current = $null
	$pending = $null

	foreach ( $raw in ($Text -split "\r?\n") ) {
		$line = $raw.Trim()

		if ( $line -match '^(DISPLAY|SYSTEM|AWAYMODE|EXECUTION|PERFBOOST|ACTIVELOCKSCREEN):$' ) {
			if ( $pending ) {
				Add-CuppyHolder $sections[$current] $pending ''
				$pending = $null
			}
			$current = $Matches[1]

			continue
		}

		if ( -not $current -or $line -eq '' -or $line -eq 'None.' ) { continue }

		if ( $line -match '^\[(PROCESS|DRIVER|SERVICE)\]\s*(.*)$' ) {
			if ( $pending ) {
				Add-CuppyHolder $sections[$current] $pending ''
			}
			$pending = @{ Kind = $Matches[1]; Image = $Matches[2].Trim() }

			continue
		}

		if ( $pending ) {
			Add-CuppyHolder $sections[$current] $pending $line
			$pending = $null
		}
	}

	if ( $pending -and $current ) {
		Add-CuppyHolder $sections[$current] $pending ''
	}

	$result = @{}

	foreach ( $name in $script:CuppySections ) {
		$result.Add( $name, $sections[$name].ToArray() )
	}

	return $result
}

function Add-CuppyHolder {
	param($List, $Pending, [string] $Reason)

	$List.Add( [pscustomobject]@{
		Kind   = [string] $Pending.Kind
		Image  = [string] $Pending.Image
		Reason = $Reason.Trim()
	} ) | Out-Null
}

function Resolve-CuppyHolders {
	param($Sections, [string[]] $Names = $script:CuppySections)

	# Only the tray looks up commands, using its own token and Windows session.
	$session   = [Diagnostics.Process]::GetCurrentProcess().SessionId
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
					try {
						$processes = @(
							Get-CimInstance -ClassName Win32_Process -Filter "SessionId = $session" `
								-Property SessionId, ExecutablePath, CommandLine -ErrorAction Stop
						)
					} catch {
						$processes = @()
					}
				}

				$image   = [Cuppy.DevicePaths]::ToDosPath( $image )
				$matched = New-Object System.Collections.Generic.List[string]

				foreach ( $process in $processes ) {
					if ( $process.SessionId -eq $session -and $process.ExecutablePath -and
						$process.ExecutablePath -ieq $image -and $process.CommandLine ) {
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
	$block = [regex]::Match( $Text, '(?ms)^[ \t]*(?i:DISPLAY):[ \t]*\r?\n(.*?)(?=^[ \t]*[A-Z][A-Z0-9_]*:[ \t]*\r?$|\z)' )

	if ( -not $block.Success ) {
		throw 'Windows did not return a recognizable DISPLAY section. Cuppy expects English powercfg output.'
	}

	$sections    = ConvertFrom-CuppyRequests $block.Value
	$displayText = $block.Groups[1].Value.Trim()

	if ( ($sections.DISPLAY.Count -eq 0 -and $displayText -ne 'None.') -or
		$displayText -match '(?im)^\s*\[(?!(PROCESS|DRIVER|SERVICE)\])' ) {
		throw 'Cuppy could not read all the entries in the DISPLAY section.'
	}

	return @{ DISPLAY = $sections.DISPLAY }
}
