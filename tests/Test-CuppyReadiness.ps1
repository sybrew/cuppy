# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Test the production tray receiver and readiness signal on isolated kernel
# objects. Do not query power settings, write history or change scheduled tasks.
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'Setup.ps1')
. (Join-Path $root 'app\Cuppy.Ui.ps1')
Import-CaffeinatedTypes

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

function Read-CaffeinatedHistory { @{ open = $null } }

function Get-CaffeinatedScreenTimeouts { @{ Monitor = 900; Saver = $null } }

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
$server            = [IO.Pipes.NamedPipeServerStream]::new( $pipeName, 'Out', 1, 'Byte', 'Asynchronous' )

try {
	Assert-CuppyNotReady
	$script:monitoringReady = [Threading.EventWaitHandle]::new( $false, 'ManualReset', $name )
	$connection             = $server.BeginWaitForConnection( $null, $null )
	Start-CaffeinatedPipeReader $pipeName
	Refresh-CaffeinatedView
	Assert-CuppyNotReady

	if ( -not $connection.AsyncWaitHandle.WaitOne( 8000 ) ) { throw 'The test tray did not connect.' }

	$server.EndWaitForConnection( $connection )
	$fixture = @{ ok = $true; taken = (Get-Date).ToString( 'o' ); sections = @{ DISPLAY = @() } }
	$bytes   = [Text.Encoding]::UTF8.GetBytes( ($fixture | ConvertTo-Json -Compress -Depth 4) )
	$server.Write( $bytes, 0, $bytes.Length )
	$server.Dispose()
	$clock = [Diagnostics.Stopwatch]::StartNew()

	while ( $null -eq $script:shared.snapshot -and $clock.Elapsed.TotalSeconds -lt 8 ) {
		Start-Sleep -Milliseconds 50
	}

	if ( $null -eq $script:shared.snapshot ) { throw 'The test tray never received the snapshot.' }

	# A running task, or even a received snapshot, is insufficient until the
	# tray has applied its icon. A valid empty DISPLAY list counts as ready.
	Assert-CuppyNotReady
	Refresh-CaffeinatedView
	Wait-CuppyMonitoring $specs $sid 0

	$script:tasks[$specs[1].Name].State = 'Ready'
	Assert-CuppyNotReady

	$script:tasks[$specs[1].Name].State = 'Running'
	$script:tray.Visible = $false
	Refresh-CaffeinatedView
	Assert-CuppyNotReady

	$script:tray.Visible          = $true
	$script:shared.snapshot.taken = (Get-Date).AddSeconds( -30 ).ToString( 'o' )
	Refresh-CaffeinatedView
	Assert-CuppyNotReady

	$script:shared.snapshot.taken = (Get-Date).ToString( 'o' )
	$script:shared.snapshot.ok    = $false
	Refresh-CaffeinatedView
	Assert-CuppyNotReady

	$script:shared.snapshot.ok = $true
	Refresh-CaffeinatedView
	Wait-CuppyMonitoring $specs $sid 0
} finally {
	$server.Dispose()

	if ( $script:pipeHost ) {
		$script:pipeHost.Stop()
		$script:pipeHost.Dispose()
	}

	if ( $script:monitoringReady ) { $script:monitoringReady.Dispose() }
}

Write-Output 'PASS setup waits for a live tray, two running tasks and a fresh display reading'
