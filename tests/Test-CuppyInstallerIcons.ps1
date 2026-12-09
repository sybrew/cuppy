# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

[CmdletBinding()]
param(
	[Parameter(Mandatory)][string] $SetupExe,
	[Parameter(Mandatory)][string] $MsiPath,
	[Parameter(Mandatory)][string] $IconPath
)

$ErrorActionPreference = 'Stop'

Add-Type -Path (Join-Path $PSScriptRoot 'CuppyPackageResources.cs')
$exe = (Get-Item -LiteralPath $SetupExe).FullName
$ico = [IO.File]::ReadAllBytes( (Get-Item -LiteralPath $IconPath).FullName )

# csc writes the ICO directory as RT_GROUP_ICON (32512). Each directory entry
# replaces the four-byte file offset with a two-byte RT_ICON resource ID.
$group = [CuppySetupResources]::Read( $exe, 14, 32512 )
$count = [BitConverter]::ToUInt16( $ico, 4 )

if ( $count -eq 0 -or $group.Length -ne 6 + 14 * $count -or
	[Convert]::ToBase64String( $group, 0, 6 ) -cne [Convert]::ToBase64String( $ico, 0, 6 ) ) {
	throw 'The installer icon group differs from the app icon directory.'
}

$sizes = foreach ( $index in 0..($count - 1) ) {
	$entry         = 6 + 16 * $index
	$resourceEntry = 6 + 14 * $index

	if ( [Convert]::ToBase64String( $group, $resourceEntry, 12 ) -cne [Convert]::ToBase64String( $ico, $entry, 12 ) ) {
		throw "Size, depth or length differs for installer icon frame $index."
	}

	$id     = [BitConverter]::ToUInt16( $group, $resourceEntry + 12 )
	$bytes  = [CuppySetupResources]::Read( $exe, 3, $id )
	$length = [BitConverter]::ToUInt32( $ico, $entry + 8 )
	$offset = [BitConverter]::ToUInt32( $ico, $entry + 12 )

	if ( [Convert]::ToBase64String( $bytes ) -cne [Convert]::ToBase64String( $ico, $offset, $length ) ) {
		throw "The installer embeds different artwork in icon frame $index."
	}

	if ( $ico[$entry] ) { [int]$ico[$entry] } else { 256 }
}

foreach ( $required in 16, 32, 48, 256 ) {
	if ( $required -notin $sizes ) { throw "Missing $required px installer icon." }
}

$export = Join-Path ([IO.Path]::GetTempPath()) ('cuppy-icon-' + [guid]::NewGuid().ToString( 'N' ) + '.ico')

try {
	$query = "SELECT ``Data`` FROM ``Icon`` WHERE ``Name``='AppIcon'"
	[CuppyMsiStream]::Extract( (Get-Item -LiteralPath $MsiPath).FullName, $query, $export )

	if ( (Get-FileHash -LiteralPath $IconPath).Hash -cne (Get-FileHash -LiteralPath $export).Hash ) {
		throw 'The MSI AppIcon artwork differs from the app icon.'
	}
} finally {
	[IO.File]::Delete( $export )
}

Write-Output "PASS setup embeds all $count source icon frames and the MSI contains the same ICO."
