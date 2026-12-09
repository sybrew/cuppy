# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'Cuppy.ps1')
$name = 'Local\CuppyTest-' + [guid]::NewGuid().ToString()

if ( Show-CuppyExistingWindow $name ) { throw 'Signaled an event before it existed.' }

$event = [Threading.EventWaitHandle]::new( $false, 'AutoReset', $name )

try {
	if ( -not (Show-CuppyExistingWindow $name) -or -not $event.WaitOne( 0 ) ) {
		throw 'Window activation failed.'
	}
} finally {
	$event.Dispose()
}

# After Exit, Start should ask Task Scheduler to own the new tray process.
$script:ready  = $false
$script:starts = 0

function Show-CuppyExistingWindow { return $script:ready }

function Start-ScheduledTask {
	param($TaskPath, $TaskName, $ErrorAction)

	$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value

	if ( $TaskPath -ne '\' -or $TaskName -ne "Cuppy-$sid" ) { throw 'Wrong task.' }

	$script:ready = $true
	$script:starts++
}

Open-CuppyFromStart
Open-CuppyFromStart

if ( $starts -ne 1 ) { throw 'A second open should only signal the existing window.' }

Write-Output 'PASS Start shortcut opens or restarts the task-owned tray'
