# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

param([switch] $Open, [switch] $Startup, [switch] $CuppyWorker)

$ErrorActionPreference = 'Stop'

function Show-CuppyExistingWindow {
	param([string] $EventName = 'Local\Cuppy-Show')

	[Threading.EventWaitHandle] $handle = $null
	$rights = [Security.AccessControl.EventWaitHandleRights]::Modify

	if ( -not [Threading.EventWaitHandle]::TryOpenExisting( $EventName, $rights, [ref]$handle ) ) { return $false }

	try {
		return $handle.Set()
	} finally {
		$handle.Dispose()
	}
}

function Get-CuppyTaskFolder {

	$scheduler = New-Object -ComObject Schedule.Service
	$scheduler.Connect()

	return $scheduler.GetFolder( '\' )
}

function Start-CuppyAccountTasks {
	param([switch] $Open)

	# Resolve both tasks before starting either. The reader runs with the
	# privileges granted at setup, even when Explorer launches us at sign-in.
	$sid    = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
	$folder = Get-CuppyTaskFolder
	$reader = $folder.GetTask( "CuppyReader-$sid" )
	$tray   = $folder.GetTask( "Cuppy-$sid" )

	# Skip queued (2) and running (4) tasks. Task Scheduler also ignores
	# duplicate starts if another launch races us.
	foreach ( $task in $reader, $tray ) {
		if ( $task.State -notin 2, 4 ) { [void] $task.Run( $null ) }
	}

	if ( -not $Open -or (Show-CuppyExistingWindow) ) { return }

	$until = [DateTime]::UtcNow.AddSeconds( 15 )

	do {
		Start-Sleep -Milliseconds 200

		if ( Show-CuppyExistingWindow ) { return }
	} while ( [DateTime]::UtcNow -lt $until )

	throw 'The tray did not start in this session.'
}

if ( $MyInvocation.InvocationName -eq '.' ) { return }

if ( -not $CuppyWorker ) {
	. (Join-Path $PSScriptRoot 'app\Cuppy.LegacyTask.ps1')

	if ( $Open -or $Startup -or -not (Enter-CuppyLegacyTask $PSCommandPath) ) {
		$mode = if ( $Startup ) { '--startup' } elseif ( $Open ) { '--open' } else { '--tray' }
		Start-Process -FilePath (Join-Path $PSScriptRoot 'Cuppy.exe') -ArgumentList $mode -WorkingDirectory $PSScriptRoot

		return
	}
}

if ( $Startup -or $Open ) {
	try {
		Start-CuppyAccountTasks -Open:$Open
	} catch {
		if ( $Startup ) { exit 1 }

		Add-Type -AssemblyName System.Windows.Forms
		[void] [Windows.Forms.MessageBox]::Show(
			"Cuppy could not open the tray for this account. Run Set up Cuppy from Start, or open Cuppy.exe in the extracted download.",
			'Cuppy', 'OK', 'Warning'
		)
		exit 1
	}

	return
}

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $root 'app\Cuppy.Parser.ps1')
. (Join-Path $root 'app\Cuppy.History.ps1')
. (Join-Path $root 'app\Cuppy.Ui.ps1')
Start-Cuppy
