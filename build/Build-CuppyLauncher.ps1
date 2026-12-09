# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

[CmdletBinding()]
param([string] $OutputPath)

$ErrorActionPreference = 'Stop'

$root    = Split-Path -Parent $PSScriptRoot
$version = [IO.File]::ReadAllText( (Join-Path $root 'VERSION') ).Trim()

if ( $version -notmatch '^\d{1,3}\.\d{1,3}\.\d{1,5}$' ) { throw 'Invalid VERSION.' }

if ( -not $OutputPath ) { $OutputPath = Join-Path $root 'Cuppy.exe' }

$metadata = Join-Path ([IO.Path]::GetTempPath()) ('cuppy-version-' + [guid]::NewGuid().ToString( 'N' ) + '.cs')
$manifest = [IO.Path]::ChangeExtension( $metadata, '.manifest' )

try {
	$template = [IO.File]::ReadAllText( (Join-Path $PSScriptRoot 'SetupLauncher.manifest') )
	[IO.File]::WriteAllText( $manifest, $template.Replace( '@VERSION@', $version ) )

	$source = [IO.File]::ReadAllText( (Join-Path $root 'windows\Cuppy.Launcher.cs') ).Replace( "`r`n", "`n" )
	$hash   = [Security.Cryptography.SHA256]::Create()

	try {
		$digest = [BitConverter]::ToString(
			$hash.ComputeHash( [Text.Encoding]::UTF8.GetBytes( $source ) )
		).Replace( '-', '' ).ToLowerInvariant()
	} finally {
		$hash.Dispose()
	}

	[IO.File]::WriteAllText( $metadata, @"
using System.Reflection;

[assembly: AssemblyVersion( "$version.0" )]
[assembly: AssemblyFileVersion( "$version.0" )]
[assembly: AssemblyInformationalVersion( "$version" )]
[assembly: AssemblyDescription( "Cuppy launcher $digest" )]
"@
	)

	$compiler = Join-Path ([Environment]::GetFolderPath( 'Windows' )) 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
	& $compiler /nologo /target:winexe /platform:x64 /optimize+ /debug- /reference:System.Windows.Forms.dll `
		"/win32icon:$(Join-Path $root 'assets\Cuppy.ico')" `
		"/win32manifest:$manifest" `
		"/out:$OutputPath" $metadata (Join-Path $root 'windows\Cuppy.Launcher.cs')

	if ( $LASTEXITCODE ) { throw 'Could not compile the windowless Cuppy launcher.' }
} finally {
	[IO.File]::Delete( $manifest )
	[IO.File]::Delete( $metadata )
}
