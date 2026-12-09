# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

param([switch] $CuppyWorker)

$ErrorActionPreference = 'Stop'

# The scheduled reader runs elevated. Its cmdlets come from Windows PowerShell.
$env:PSModulePath = "$PSHOME\Modules"

if ( -not $CuppyWorker ) {
	. (Join-Path $PSScriptRoot 'app\Cuppy.LegacyTask.ps1')

	if ( -not (Enter-CuppyLegacyTask $PSCommandPath) ) {
		Start-Process -FilePath (Join-Path $PSScriptRoot 'Cuppy.exe') -ArgumentList '--reader' -WorkingDirectory $PSScriptRoot

		return
	}
}

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $root 'app\Cuppy.Parser.ps1')

$mutex = New-Object Threading.Mutex $false, 'Local\CaffeinatedReader'
$owns  = $false

try {
	$owns = $mutex.WaitOne( 0 )
} catch [Threading.AbandonedMutexException] {
	$owns = $true
}

if ( -not $owns ) { return }

Add-Type -Path (Join-Path $root 'windows\Cuppy.Support.cs') -ReferencedAssemblies @('System.Drawing')

function New-CaffeinatedPipe {

	$sid      = [Security.Principal.WindowsIdentity]::GetCurrent().User
	$security = New-Object System.IO.Pipes.PipeSecurity
	$rights   = [System.IO.Pipes.PipeAccessRights]'Read, Write, CreateNewInstance'
	$rule     = New-Object System.IO.Pipes.PipeAccessRule $sid, $rights, 'Allow'
	$security.AddAccessRule( $rule )

	return New-Object System.IO.Pipes.NamedPipeServerStream(
		('Cuppy-' + $sid.Value),
		'Out',
		1,
		'Byte',
		'Asynchronous',
		65536,
		65536,
		$security
	)
}

function Send-CaffeinatedSnapshot {
	param([string] $Json)

	$pipe = New-CaffeinatedPipe
	$wait = $null

	try {
		$wait = $pipe.BeginWaitForConnection( $null, $null )

		if ( -not $wait.AsyncWaitHandle.WaitOne( 400 ) ) { return }

		$pipe.EndWaitForConnection( $wait )
		$wait  = $null
		$bytes = [Text.Encoding]::UTF8.GetBytes( $Json )
		$pipe.Write( $bytes, 0, $bytes.Length )
		$pipe.Flush()
	} catch {
		# The tray can disconnect between accepting the pipe and reading it.
	} finally {
		$pending = $wait

		if ( $pending ) {
			$pipe.Dispose()

			try { $pipe.EndWaitForConnection( $pending ) } catch { }
		} else {
			$pipe.Dispose()
		}
	}
}

function Get-CaffeinatedSnapshotJson {

	$snapshot = @{
		taken    = (Get-Date).ToString( 'o' )
		ok       = $true
		error    = ''
		sections = $null
	}

	try {
		$raw = [Caffeinated.PowerQueries]::DisplayRequests()
		$snapshot.sections = Get-CuppyDisplayRequests $raw
	} catch {
		$snapshot.ok       = $false
		$snapshot.error    = $_.Exception.Message
		$snapshot.sections = @{ DISPLAY = @() }
	}

	return ($snapshot | ConvertTo-Json -Depth 8 -Compress)
}

$latest = Get-CaffeinatedSnapshotJson
$due    = (Get-Date).AddSeconds( 2 )

while ( $true ) {
	if ( (Get-Date) -ge $due ) {
		$latest = Get-CaffeinatedSnapshotJson
		$due    = (Get-Date).AddSeconds( 2 )
	}

	Send-CaffeinatedSnapshot $latest

	if ( $env:CAFFEINATED_ONCE -eq '1' ) { break }
}
