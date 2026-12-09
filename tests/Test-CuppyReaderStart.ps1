# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'app\Cuppy.Parser.ps1')
Add-Type -Path (Join-Path $root 'windows\Cuppy.Support.cs') -ReferencedAssemblies @('System.Drawing')

$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new( $identity )

if ( -not $principal.IsInRole( [Security.Principal.WindowsBuiltInRole]::Administrator ) ) {
	Write-Output 'SKIP live display query requires an elevated Windows PowerShell session.'

	return
}

# Exercise the same query and parser as the reader without printing process details.
$raw = [Caffeinated.PowerQueries]::DisplayRequests()
[void] (Get-CuppyDisplayRequests $raw)
Write-Output 'PASS live display query and DISPLAY section parsing'
