# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

param([switch] $Open, [switch] $CuppyWorker)

$ErrorActionPreference = 'Stop'

function Show-CuppyExistingWindow {
	param([string] $EventName = 'Local\Caffeinated-Show')

	[Threading.EventWaitHandle] $handle = $null
	$rights = [Security.AccessControl.EventWaitHandleRights]::Modify

	if ( -not [Threading.EventWaitHandle]::TryOpenExisting( $EventName, $rights, [ref]$handle ) ) { return $false }

	try {
		return $handle.Set()
	} finally {
		$handle.Dispose()
	}
}

function Open-CuppyFromStart {

	if ( Show-CuppyExistingWindow ) { return }

	$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
	Start-ScheduledTask -TaskPath '\' -TaskName ("Cuppy-" + $sid) -ErrorAction Stop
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

	if ( $Open -or -not (Enter-CuppyLegacyTask $PSCommandPath) ) {
		$mode = if ( $Open ) { '--open' } else { '--tray' }
		Start-Process -FilePath (Join-Path $PSScriptRoot 'Cuppy.exe') -ArgumentList $mode -WorkingDirectory $PSScriptRoot

		return
	}
}

if ( $Open ) {
	try {
		Open-CuppyFromStart
	} catch {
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
Start-Caffeinated
