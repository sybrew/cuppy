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

# Simulate the account's on-demand tasks. Never contact the real scheduler.
$sid            = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$script:tasks   = @{}
$script:signals = 0

foreach ( $role in 'CuppyReader', 'Cuppy' ) {
	$task = [pscustomobject]@{ State = 3; Starts = 0 }
	Add-Member -InputObject $task -MemberType ScriptMethod -Name Run -Value {
		param($Arguments)

		if ( $this.State -ne 3 -or $null -ne $Arguments ) { throw 'Unexpected task invocation.' }

		$this.Starts++
		$this.State = 4
	}
	$script:tasks["$role-$sid"] = $task
}

function Get-CuppyTaskFolder {

	$folder = [pscustomobject]@{}
	Add-Member -InputObject $folder -MemberType ScriptMethod -Name GetTask -Value {
		param($Name)

		if ( -not $script:tasks.ContainsKey( $Name ) ) { throw 'Unknown task.' }

		return $script:tasks[$Name]
	}

	return $folder
}

function Show-CuppyExistingWindow {

	$script:signals++

	return $script:tasks["Cuppy-$sid"].State -eq 4
}

$reader = $script:tasks["CuppyReader-$sid"]
$tray   = $script:tasks["Cuppy-$sid"]
Start-CuppyAccountTasks
$reader.State = 2
Start-CuppyAccountTasks

if ( $reader.Starts -ne 1 -or $tray.Starts -ne 1 -or $signals ) {
	throw 'Sign-in must start both tasks exactly once without opening a window.'
}

# Starting manually also works when Windows skipped the sign-in command.
$reader.State = $tray.State = 3
Start-CuppyAccountTasks -Open
Start-CuppyAccountTasks -Open

if ( $reader.Starts -ne 2 -or $tray.Starts -ne 2 -or $signals -ne 2 ) {
	throw 'A second open should only signal the existing window.'
}

$reader.State = 3
Start-CuppyAccountTasks -Open
$tray.State = 3
Start-CuppyAccountTasks -Open

if ( $reader.Starts -ne 3 -or $tray.Starts -ne 3 -or $signals -ne 4 ) {
	throw 'Start must recover either stopped task independently.'
}

$reader.State = 3
$script:tasks.Remove( "Cuppy-$sid" )
$failed = $false

try {
	Start-CuppyAccountTasks
} catch {
	$failed = $true
}

if ( -not $failed -or $reader.Starts -ne 3 ) { throw 'A missing tray must not start a lone reader.' }

Write-Output 'PASS silent sign-in and manual startup of both on-demand tasks without duplicate launches'
