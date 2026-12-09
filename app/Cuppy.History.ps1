# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

function Get-CuppyDataDirectory {

	$dir = Join-Path $env:LOCALAPPDATA 'Cuppy'

	if ( -not (Test-Path -LiteralPath $dir) ) {
		New-Item -ItemType Directory -Path $dir | Out-Null
	}

	return $dir
}

function Get-CuppyHistoryPath {
	return (Join-Path (Get-CuppyDataDirectory) 'sessions.json')
}

function Test-CuppyHistoryTime {
	param($Value)

	return ($Value -is [datetime] -or ($Value -is [string] -and $null -ne ($Value -as [datetime])))
}

function Read-CuppyHistory {

	$path = Get-CuppyHistoryPath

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

	# A damaged timestamp must not prevent the tray from loading the other records.
	$lastStopped = if ( Test-CuppyHistoryTime $data.lastStopped ) { $data.lastStopped }
	$open        = if ( $data.open -and (Test-CuppyHistoryTime $data.open.started) ) { $data.open }

	return @{
		lastStopped = $lastStopped
		open        = $open
		sessions    = $sessions
	}
}

function Save-CuppyHistory {
	param($History)

	$payload = @{
		lastStopped = $History.lastStopped
		open        = $History.open
		sessions    = @($History.sessions | Select-Object -First 100)
	}
	$path = Get-CuppyHistoryPath
	$json = $payload | ConvertTo-Json -Depth 8 -Compress
	[IO.File]::WriteAllText( $path, $json )
}

function Start-CuppySteam {
	param($Holders)

	$history = Read-CuppyHistory

	if ( $history.open ) { return }

	$history.open = @{
		started = (Get-Date).ToString( 'o' )
		holders = @($Holders | ForEach-Object { $_.Image })
	}
	Save-CuppyHistory $history
}

function Stop-CuppySteam {
	$history = Read-CuppyHistory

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
	Save-CuppyHistory $history
}

function Format-CuppyDuration {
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
