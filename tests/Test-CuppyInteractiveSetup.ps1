# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Test the shipped EXE's embedded bootstrap without invoking UAC, Windows
# Installer, a scheduled task or an interactive account registration.
[CmdletBinding()]
param([Parameter(Mandatory)][string] $ExePath)

$ErrorActionPreference = 'Stop'

$assembly  = [Reflection.Assembly]::Load( [IO.File]::ReadAllBytes( $ExePath ) )
$launcher  = $assembly.GetType( 'SetupLauncher', $true )
$bootstrap = $launcher.GetMethod( 'Bootstrap', [Reflection.BindingFlags]'Static,NonPublic' )
$resource  = $assembly.GetManifestResourceStream( 'Install-CuppyPayload.ps1' )

if ( -not $resource ) { throw 'Setup bootstrap is missing.' }

$reader = [IO.StreamReader]::new( $resource )

try {
	$functions = $reader.ReadToEnd()
} finally {
	$reader.Dispose()
}

$compiledSource = [IO.File]::ReadAllText( (Join-Path $PSScriptRoot '..\build\Install-CuppyPayload.ps1') )

if ( $functions -cne $compiledSource ) { throw 'The packaged bootstrap differs from its source.' }

$package   = 'C:\Users\O''Brien & Family\Cuppy.msi'
$sid       = 'S-1-5-21-99-9-9-1001'
$sampleLog = 'C:\example\Cuppy setup.log'
$info      = $bootstrap.Invoke( $null, [object[]]@($package, $sid, $sampleLog) )

if ( $info.UseShellExecute -or -not $info.CreateNoWindow -or
	$info.FileName -ne [IO.Path]::Combine( [Environment]::SystemDirectory, 'WindowsPowerShell\v1.0\powershell.exe' ) ) {
	throw 'The elevated GUI worker must start the system PowerShell without a console.'
}

$encoded = ($info.Arguments -split ' ')[-1]
$command = [Text.Encoding]::Unicode.GetString( [Convert]::FromBase64String( $encoded ) )

if ( $info.Arguments.Length -gt 30000 -or -not $command.Contains( $functions ) ) {
	throw 'Invalid embedded bootstrap command.'
}

$tokens = $null
$errors = $null
[void] [Management.Automation.Language.Parser]::ParseInput( $command, [ref]$tokens, [ref]$errors )

if ( $errors ) { throw $errors[0] }

$last = $command.TrimEnd().Substring( $command.LastIndexOf( 'exit (Invoke-CuppyInteractiveInstall' ) )

function Invoke-CuppyInteractiveInstall {
	param($Package, $ExpectedUser, $Log)

	@($Package, $ExpectedUser, $Log)
}

$call   = $last.Substring( 6, $last.Length - 7 )
$actual = @(& ([scriptblock]::Create( $call )))

if ( $actual.Count -ne 3 -or $actual[0] -cne $package -or $actual[1] -cne $sid -or $actual[2] -cne $sampleLog ) {
	throw 'Installer bootstrap changed path or SID data.'
}

# Keep the actual launch flags. Only replace the program body with a harmless
# Windows kernel query so the test cannot install software or display a window.
$probe = @'
Add-Type -TypeDefinition '
using System;
using System.Runtime.InteropServices;

public class CuppyConsole {
	[DllImport( "kernel32.dll" )]
	public static extern IntPtr GetConsoleWindow();
}'

if ( [CuppyConsole]::GetConsoleWindow() -ne [IntPtr]::Zero ) { exit 1 }
exit 0
'@

$info.Arguments = '-NoLogo -NoProfile -NonInteractive -EncodedCommand ' +
	[Convert]::ToBase64String( [Text.Encoding]::Unicode.GetBytes( $probe ) )
$child          = [Diagnostics.Process]::Start( $info )

try {
	if ( -not $child.WaitForExit( 15000 ) -or $child.ExitCode -ne 0 ) {
		throw 'Console-free PowerShell probe failed.'
	}
} finally {
	$child.Dispose()
}

. ([scriptblock]::Create( $functions ))

function Get-CuppyBootstrapPrincipal { @{ Sid = $script:actualSid; Elevated = $script:elevated } }

function Invoke-CuppyMsiInstall {
	param($Package, $Log)

	[void] $script:calls.Add( 'install' )
	$script:msiCode
}

function Start-CuppyInstalledAccount {
	param($Sid)

	if ( $Sid -cne $script:actualSid ) { throw 'Wrong account passed to registration.' }

	[void] $script:calls.Add( 'activate' )

	if ( -not $script:ready ) { throw 'Reader unavailable.' }
}

function Write-CuppyActivationError {
	param($Log, $Message)

	[void] $script:calls.Add( $Message )
}

$script:actualSid = $sid
$script:elevated  = $true
$script:ready     = $true
$script:calls     = [Collections.Generic.List[string]]::new()

function Test-Flow( [int]$MsiCode, [int]$ExpectedCode, [string]$ExpectedSteps ) {

	$script:msiCode = $MsiCode
	$script:calls.Clear()
	$result = Invoke-CuppyInteractiveInstall $package $sid $sampleLog

	if ( $result -ne $ExpectedCode -or ($script:calls -join ',') -cne $ExpectedSteps ) {
		throw "Unexpected install result $result with steps $($script:calls -join ',')."
	}
}

Test-Flow 0 0 'install,activate'
Test-Flow 3010 3010 'install,activate'
Test-Flow 1602 1602 'install'
Test-Flow 1603 1603 'install'

$script:ready = $false
Test-Flow 0 60002 'install,activate,Reader unavailable.'
Test-Flow 3010 60003 'install,activate,Reader unavailable.'

$script:elevated = $false
Test-Flow 0 740 ''

$script:elevated  = $true
$script:actualSid = 'S-1-5-18'
Test-Flow 0 60001 ''

Write-Output 'PASS interactive setup waits for account activation, propagates failures and creates no PowerShell console'
