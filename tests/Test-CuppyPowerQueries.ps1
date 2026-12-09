# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
Add-Type -Path (Join-Path $root 'windows\Cuppy.Support.cs') -ReferencedAssemblies System.Drawing
$type  = [Caffeinated.PowerQueries]
$bind  = [Reflection.BindingFlags]'Static,NonPublic'
$query = $type.GetMethod( 'Query', $bind )
$read  = $type.GetMethod( 'Read', $bind )
$info  = $query.Invoke( $null, @('/requests') )

if ( $info.FileName -ne (Join-Path ([Environment]::SystemDirectory) 'powercfg.exe') -or
	$info.WorkingDirectory -ne [Environment]::SystemDirectory -or $info.Arguments -cne '/requests' -or
	$info.UseShellExecute -or -not $info.CreateNoWindow -or
	-not $info.RedirectStandardOutput -or -not $info.RedirectStandardError ) {
	throw 'A system power query would start with the wrong process options.'
}

# Exercise the exact launch and capture path without querying power settings.
$child = Join-Path ([IO.Path]::GetTempPath()) ('CuppyQueryTest-' + [guid]::NewGuid().ToString( 'N' ) + '.exe')

try {
	Add-Type -OutputAssembly $child -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

internal static class QueryFixture {
	[DllImport( "kernel32.dll" )]
	private static extern IntPtr GetConsoleWindow();

	private static int Main( string[] args ) {

		if ( GetConsoleWindow() != IntPtr.Zero )
			return 90;

		if ( args[0] == "wait" ) {
			Thread.Sleep( 5000 );

			return 91;
		}

		if ( args[0] == "fail" ) {
			Console.Error.Write( "query denied" );

			return 19;
		}

		Console.Error.Write( new string( 'e', 100000 ) );
		Console.Out.Write( "DISPLAY:\r\n" + new string( 'x', 100000 ) );

		return 0;
	}
}
'@
	$info.FileName  = $child
	$info.Arguments = 'success'
	$output         = $read.Invoke( $null, @($info, 8000) )

	if ( $output -cne ("DISPLAY:`r`n" + ('x' * 100000)) ) {
		throw 'Output was lost or a console was attached.'
	}

	$info.Arguments = 'fail'
	$failure        = ''

	try {
		$null = $read.Invoke( $null, @($info, 8000) )
	} catch {
		$failure = $_.Exception.GetBaseException().Message
	}

	if ( $failure -notmatch 'code 19.*query denied' ) {
		throw "Expected the exit code and diagnostic, got '$failure'."
	}

	$info.Arguments = 'wait'
	$failure        = $null
	$clock          = [Diagnostics.Stopwatch]::StartNew()

	try {
		$null = $read.Invoke( $null, @($info, 300) )
	} catch {
		$failure = $_.Exception.GetBaseException()
	}

	if ( $failure -isnot [TimeoutException] -or $clock.ElapsedMilliseconds -gt 3000 ) {
		throw 'Hung native query was not bounded.'
	}
} finally {
	[IO.File]::Delete( $child )
}

Write-Output 'PASS trusted, windowless power queries, simultaneous pipe drain, errors and timeout'
