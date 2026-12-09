# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Test the shipped executable with isolated fixture scripts. No scheduled
# tasks, live tray, display queries or account registration are used here.
$ErrorActionPreference = 'Stop'

$root     = Split-Path -Parent $PSScriptRoot
$tempRoot = [IO.Path]::GetFullPath( [IO.Path]::GetTempPath() ).TrimEnd( '\' )
$work     = Join-Path $tempRoot ('Cuppy launch test ' + [guid]::NewGuid().ToString( 'N' ))
[void] [IO.Directory]::CreateDirectory( $work )
$exe = Join-Path $work 'Cuppy.exe'
[IO.File]::Copy( (Join-Path $root 'Cuppy.exe'), $exe )
$pe     = [IO.File]::ReadAllBytes( $exe )
$header = [BitConverter]::ToInt32( $pe, 60 )

if ( [BitConverter]::ToUInt16( $pe, $header + 24 + 68 ) -ne 2 ) {
	throw 'The packaged Cuppy launcher must be a Windows GUI executable.'
}

$worker = @'
param([switch] $CuppyWorker, [switch] $Open, [switch] $Startup)

$ErrorActionPreference = 'Stop'
Add-Type -Name ConsoleProbe -Namespace CuppyTest -MemberDefinition '
[System.Runtime.InteropServices.DllImport( "kernel32.dll" )]
public static extern System.IntPtr GetConsoleWindow();'

$console = [CuppyTest.ConsoleProbe]::GetConsoleWindow()
[IO.File]::WriteAllText( (Join-Path $PSScriptRoot 'info'), "CuppyWorker=$CuppyWorker console=$console" )

if ( -not $CuppyWorker -or $console -ne [IntPtr]::Zero ) { exit 23 }

if ( $Open ) { exit 41 }

if ( $Startup ) { exit 42 }

[IO.File]::WriteAllText( (Join-Path $PSScriptRoot 'observed'), [string]$PID )
Start-Sleep -Seconds 30
'@

$parent = @'
param([ValidateSet('tray', 'reader')][string] $Mode)

$info                 = [Diagnostics.ProcessStartInfo]::new( (Join-Path $PSScriptRoot 'Cuppy.exe'), ('--' + $Mode) )
$info.UseShellExecute = $false
$p = [Diagnostics.Process]::Start( $info )
[IO.File]::WriteAllText( (Join-Path $PSScriptRoot 'launcher.pid'), [string]$p.Id )
'@

try {
	foreach ( $s in 'Cuppy.ps1', 'CuppyReader.ps1' ) {
		[IO.File]::WriteAllText( (Join-Path $work $s), $worker )
	}

	$parentPath = Join-Path $work 'caller.ps1'
	[IO.File]::WriteAllText( $parentPath, $parent )

	foreach ( $mode in '--tray', '--reader' ) {
		$observed = Join-Path $work 'observed'
		[IO.File]::Delete( $observed )
		$hostPath      = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
		$parentProcess = Start-Process -FilePath $hostPath `
			-ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$parentPath`" $($mode.TrimStart( '-' ))" `
			-WindowStyle Hidden -PassThru

		if ( -not $parentProcess.WaitForExit( 10000 ) -or $parentProcess.ExitCode -ne 0 ) {
			throw 'Test caller did not exit.'
		}

		$launcher = [Diagnostics.Process]::GetProcessById( [int][IO.File]::ReadAllText( (Join-Path $work 'launcher.pid') ) )

		try {
			$until = [DateTime]::UtcNow.AddSeconds( 12 )

			while ( -not [IO.File]::Exists( $observed ) -and -not $launcher.HasExited -and [DateTime]::UtcNow -lt $until ) {
				Start-Sleep -Milliseconds 100
			}

			if ( -not [IO.File]::Exists( $observed ) ) {
				$details = if ( Test-Path -LiteralPath (Join-Path $work 'info') ) {
					Get-Content -LiteralPath (Join-Path $work 'info') -Raw
				} else {
					'No worker observation'
				}

				throw "$mode did not run without a console after its caller exited. $details (exit $($launcher.ExitCode))."
			}

			$child = [Diagnostics.Process]::GetProcessById( [int][IO.File]::ReadAllText( $observed ) )

			try {
				# This is our private copy, never a running instance of the real app.
				if ( $launcher.MainModule.FileName -ine $exe ) { throw 'Refusing to stop another process.' }

				$launcher.Kill()

				if ( -not $child.WaitForExit( 5000 ) ) { throw 'Stopping the launcher orphaned its worker.' }
			} finally {
				$child.Dispose()
			}
		} finally {
			if ( -not $launcher.HasExited -and $launcher.MainModule.FileName -ieq $exe ) { $launcher.Kill() }

			[void] $launcher.WaitForExit( 5000 )
			$launcher.Dispose()
			$parentProcess.Dispose()
		}
	}

	# The short-lived Start activation must propagate the worker exit code.
	$p = Start-Process -FilePath $exe -ArgumentList '--open' -PassThru -Wait -WindowStyle Hidden

	if ( $p.ExitCode -ne 41 ) { throw 'The Start action lost the worker exit code.' }

	$p = Start-Process -FilePath $exe -ArgumentList '--startup' -PassThru -Wait -WindowStyle Hidden

	if ( $p.ExitCode -ne 42 ) { throw 'Sign-in must use the silent startup worker without a console.' }

	Write-Output 'PASS tray and reader have no console, outlive the invoking terminal, and stop with their own scheduler launcher'
} finally {
	if ( (Split-Path -Parent ([IO.Path]::GetFullPath( $work ))) -eq $tempRoot ) {
		foreach ( $name in 'Cuppy.exe', 'Cuppy.ps1', 'CuppyReader.ps1', 'caller.ps1', 'observed', 'launcher.pid', 'info' ) {
			[IO.File]::Delete( (Join-Path $work $name) )
		}

		[IO.Directory]::Delete( $work, $false )
	}
}
