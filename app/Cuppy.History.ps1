# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

function Get-CaffeinatedDataDirectory {

	$dir = Join-Path $env:LOCALAPPDATA 'Caffeinated'

	if ( -not (Test-Path -LiteralPath $dir) ) {
		New-Item -ItemType Directory -Path $dir | Out-Null
	}

	return $dir
}

function Get-CaffeinatedHistoryPath {
	return (Join-Path (Get-CaffeinatedDataDirectory) 'sessions.json')
}

function Read-CaffeinatedHistory {

	$path = Get-CaffeinatedHistoryPath

	if ( -not (Test-Path -LiteralPath $path) ) {
		return @{ lastStopped = $null; open = $null; sessions = @() }
	}

	try {
		$raw  = [IO.File]::ReadAllText( $path )
		$data = $raw | ConvertFrom-Json
	} catch {
		return @{ lastStopped = $null; open = $null; sessions = @() }
	}

	$sessions = @()

	if ( $data.sessions ) {
		$sessions = @($data.sessions)
	}

	return @{
		lastStopped = $data.lastStopped
		open        = $data.open
		sessions    = $sessions
	}
}

function Save-CaffeinatedHistory {
	param($History)

	$payload = @{
		lastStopped = $History.lastStopped
		open        = $History.open
		sessions    = @($History.sessions | Select-Object -First 100)
	}
	$path = Get-CaffeinatedHistoryPath
	$json = $payload | ConvertTo-Json -Depth 8 -Compress
	[IO.File]::WriteAllText( $path, $json )
}

function Start-CaffeinatedSteam {
	param($Holders)

	$history = Read-CaffeinatedHistory

	if ( $history.open ) { return }

	$history.open = @{
		started = (Get-Date).ToString( 'o' )
		holders = @($Holders | ForEach-Object { $_.Image })
	}
	Save-CaffeinatedHistory $history
}

function Stop-CaffeinatedSteam {
	$history = Read-CaffeinatedHistory

	if ( -not $history.open ) { return }

	$started = [datetime] $history.open.started
	$stopped = Get-Date
	$span    = $stopped - $started
	$session = @{
		started         = $history.open.started
		stopped         = $stopped.ToString( 'o' )
		durationSeconds = [int][Math]::Floor( $span.TotalSeconds )
		holders         = @($history.open.holders)
	}
	$history.sessions    = @($session) + @($history.sessions)
	$history.lastStopped = $session.stopped
	$history.open        = $null
	Save-CaffeinatedHistory $history
}

function Format-CaffeinatedDuration {
	param([datetime] $Started, [datetime] $Now)

	$span = $Now - $Started

	if ( $span.TotalHours -ge 1 ) {
		return ('{0}h {1}m' -f [int][Math]::Floor( $span.TotalHours ), $span.Minutes)
	}

	if ( $span.TotalMinutes -ge 1 ) {
		return ('{0}m {1}s' -f [int][Math]::Floor( $span.TotalMinutes ), $span.Seconds)
	}

	return ('{0}s' -f [Math]::Max( 0, [int] $span.TotalSeconds ))
}
