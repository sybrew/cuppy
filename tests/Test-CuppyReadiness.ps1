# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Test the production tray receiver and readiness signal on isolated kernel
# objects. Do not query power settings, write history or change scheduled tasks.
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'Setup.ps1')
. (Join-Path $root 'app\Cuppy.Ui.ps1')
Import-CuppyTypes

$sid          = 'S-1-5-21-11-22-33-' + [BitConverter]::ToUInt32( [guid]::NewGuid().ToByteArray(), 0 )
$specs        = @((Get-CuppyTaskSpec $root $sid $false), (Get-CuppyTaskSpec $root $sid $true))
$script:tasks = @{}

foreach ( $spec in $specs ) {
	$script:tasks[$spec.Name] = [pscustomobject]@{
		TaskName    = $spec.Name
		TaskPath    = '\'
		Description = $spec.Description
		State       = 'Running'
		Principal   = @{ UserId = $sid }
		Actions     = @([pscustomobject]@{
			Execute          = $spec.Execute
			Arguments        = $spec.Arguments
			WorkingDirectory = $root
		})
	}
}

function Get-ScheduledTask {
	param($TaskPath, $TaskName, $ErrorAction)

	$script:tasks[$TaskName]
}

function Read-CuppyHistory { @{ open = $null } }

function Get-CuppyScreenTimeouts { @{ Monitor = 900; Saver = $null } }

function Send-CuppyTestReading {
	param([object[]] $Display)

	$server = [IO.Pipes.NamedPipeServerStream]::new( $pipeName, 'Out', 1, 'Byte', 'Asynchronous' )

	try {
		$connection = $server.BeginWaitForConnection( $null, $null )

		if ( -not $connection.AsyncWaitHandle.WaitOne( 8000 ) ) { throw 'The test tray did not connect.' }

		$server.EndWaitForConnection( $connection )
		$fixture = @{ ok = $true; taken = (Get-Date).ToString( 'o' ); sections = @{ DISPLAY = $Display } }
		$bytes   = [Text.Encoding]::UTF8.GetBytes( ($fixture | ConvertTo-Json -Compress -Depth 4) )
		$server.Write( $bytes, 0, $bytes.Length )
	} finally {
		$server.Dispose()
	}

	$clock = [Diagnostics.Stopwatch]::StartNew()

	while ( $clock.Elapsed.TotalSeconds -lt 8 ) {
		$reading = $script:shared.snapshot

		if ( $reading -and $reading.taken -eq $fixture.taken -and $reading.sections.DISPLAY.Count -eq $Display.Count ) { return }

		Start-Sleep -Milliseconds 50
	}

	throw 'The test tray never received the expected snapshot.'
}

function Assert-CuppyNotReady {

	$rejected = $false

	try {
		Wait-CuppyMonitoring $specs $sid 0
	} catch {
		if ( $_.Exception.Message -notlike '*has not confirmed*' ) { throw }

		$rejected = $true
	}

	if ( -not $rejected ) { throw 'Setup accepted a tray that was not monitoring.' }
}

$script:form       = [pscustomobject]@{ Visible = $false }
$script:tray       = [pscustomobject]@{ Visible = $true; Text = ''; Icon = $null }
$script:themeMode  = 'Light'
$script:steamFrame = 0
$script:iconKey    = $null
$script:pipeHost   = $null
$pipeName          = 'CuppyReadinessTest-' + [guid]::NewGuid().ToString( 'N' )
$name              = 'Local\Cuppy-Monitoring-' + $sid

try {
	Assert-CuppyNotReady
	$script:monitoringReady = [Threading.EventWaitHandle]::new( $false, 'ManualReset', $name )
	Start-CuppyPipeReader $pipeName
	Refresh-CuppyView
	Assert-CuppyNotReady
	Send-CuppyTestReading @()

	# A running task, or even a received snapshot, is insufficient until the
	# tray has applied its icon. A valid empty DISPLAY list counts as ready.
	Assert-CuppyNotReady
	Refresh-CuppyView
	Wait-CuppyMonitoring $specs $sid 0
	$expected = [Cuppy.CupIcon]::GetTray( $script:state, $script:steamFrame, $false )

	if ( -not [object]::ReferenceEquals( $script:tray.Icon, $expected ) ) {
		throw 'The tray must display the full-scale icon for its current state.'
	}

	$script:tasks[$specs[1].Name].State = 'Ready'
	Assert-CuppyNotReady

	$script:tasks[$specs[1].Name].State = 'Running'
	$script:tray.Visible = $false
	Refresh-CuppyView
	Assert-CuppyNotReady

	$script:tray.Visible          = $true
	$script:shared.snapshot.taken = (Get-Date).AddSeconds( -30 ).ToString( 'o' )
	Refresh-CuppyView
	Assert-CuppyNotReady

	$script:shared.snapshot.taken = (Get-Date).ToString( 'o' )
	$script:shared.snapshot.ok    = $false
	Refresh-CuppyView
	Assert-CuppyNotReady

	$script:shared.snapshot.ok = $true
	Refresh-CuppyView
	Wait-CuppyMonitoring $specs $sid 0

	# A second pipe connection must enrich raw display requests in the tray.
	Send-CuppyTestReading @(@{ Kind = 'DRIVER'; Image = 'Test driver'; Reason = 'Output in use.' })
	$holder = $script:shared.snapshot.sections.DISPLAY[0]

	if ( $holder.Image -cne 'Test driver' -or $null -eq $holder.Commands -or $holder.Commands.Count ) {
		throw 'The tray failed to resolve the display request from the reader.'
	}
} finally {
	if ( $script:pipeHost ) {
		$script:pipeHost.Stop()
		$script:pipeHost.Dispose()
	}

	if ( $script:monitoringReady ) { $script:monitoringReady.Dispose() }
}

Write-Output 'PASS setup waits for a live tray, two running tasks and a fresh display reading'
