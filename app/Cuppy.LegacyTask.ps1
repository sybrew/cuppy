# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# After a machine-wide MSI upgrade, another user's 0.1.x task may still call
# PowerShell directly until they run Set up Cuppy. Keep that process in the
# foreground of the scheduled task so stop, repair and uninstall still own it.
function Test-CuppyLegacyTaskAction {
	param(
		[string] $File,
		[string[]] $Argv,
		[string] $WorkingDirectory,
		[string] $ProgramFiles,
		[string] $Sid
	)

	$root = [IO.Path]::GetDirectoryName( $File )

	if ( $root -ine $WorkingDirectory.TrimEnd( '\' ) -or
		$root -notin @(
			[IO.Path]::Combine( $ProgramFiles, 'Cuppy' ),
			[IO.Path]::Combine( $ProgramFiles, 'Cuppy Portable', $Sid )
		) ) {
		return $false
	}

	if ( [IO.Path]::GetFileName( $File ) -notin @('Cuppy.ps1', 'CuppyReader.ps1') ) { return $false }

	$hostPath = [IO.Path]::Combine( [Environment]::SystemDirectory, 'WindowsPowerShell\v1.0\powershell.exe' )
	$expected = @(
		$hostPath, '-NoLogo', '-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden',
		'-ExecutionPolicy', 'Bypass', '-File', $File
	)

	if ( $expected.Count -ne $Argv.Count ) { return $false }

	for ( $i = 0; $i -lt $expected.Count; $i++ ) {
		if ( $Argv[$i] -ine $expected[$i] ) { return $false }
	}

	return $true
}

function Enter-CuppyLegacyTask {
	param([string] $File)

	$action = @{
		File             = $File
		Argv             = [Environment]::GetCommandLineArgs()
		WorkingDirectory = [Environment]::CurrentDirectory
		ProgramFiles     = [Environment]::GetFolderPath( 'ProgramFiles' )
		Sid              = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
	}

	if ( -not (Test-CuppyLegacyTaskAction @action) ) {
		return $false
	}

	if ( -not ('Cuppy.LegacyConsole' -as [type]) ) {
		Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;

namespace Cuppy {
	public static class LegacyConsole {
		[DllImport( "kernel32.dll" )]
		private static extern uint GetConsoleProcessList( [Out] uint[] ids, uint count );

		[DllImport( "kernel32.dll" )]
		private static extern bool FreeConsole();

		public static void DetachPrivate( uint pid ) {

			uint[] ids = new uint[2];

			if ( GetConsoleProcessList( ids, 2 ) == 1 && ids[0] == pid )
				FreeConsole();
		}
	}
}
'@
	}

	[Cuppy.LegacyConsole]::DetachPrivate( $PID )

	return $true
}
