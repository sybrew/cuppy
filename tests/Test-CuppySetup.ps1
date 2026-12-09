# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'Setup.ps1')

function Assert-CuppyTest {
	param([bool] $Pass, [string] $Message)

	if ( -not $Pass ) { throw $Message }
}

$sid  = 'S-1-5-21-101-102-103-1001'
$path = 'C:\Program Files\Cuppy'

foreach ( $reader in $false, $true ) {
	$spec          = Get-CuppyTaskSpec $path $sid $reader
	$stem          = if ( $reader ) { 'CuppyReader' } else { 'Cuppy' }
	$expectedLevel = if ( $reader ) { 'Highest' } else { 'Limited' }
	Assert-CuppyTest ($spec.Level -ceq $expectedLevel) 'Wrong privilege level'
	Assert-CuppyTest ($spec.Name -ceq "$stem-$sid") 'SID must be included in the task name'
	$arg = if ( $reader ) { '--reader' } else { '--tray' }
	Assert-CuppyTest (
		$spec.Execute -eq (Join-Path $path 'Cuppy.exe') -and $spec.Arguments -ceq $arg
	) 'Task must use the correct no-console GUI worker'
	$task = [pscustomobject]@{
		TaskPath    = '\'
		TaskName    = $spec.Name
		Description = $spec.Description
		Principal   = @{ UserId = $sid }
		Actions     = @([pscustomobject]@{
			Execute          = $spec.Execute
			Arguments        = $spec.Arguments
			WorkingDirectory = $path
		})
	}

	Assert-CuppyTest (Test-CuppyTaskMatch $task $spec $sid) 'Expected exact task to match'
	$task.Principal.UserId = 'S-1-5-18'
	Assert-CuppyTest (-not (Test-CuppyTaskMatch $task $spec $sid)) 'A different principal must not be changed'
	$task.Principal.UserId = $sid
	$task.Actions[0].Arguments += ' -Unrelated'
	Assert-CuppyTest (-not (Test-CuppyTaskMatch $task $spec $sid)) 'An unrelated action must not be changed'
	$task.Actions[0].Execute   = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
	$task.Actions[0].Arguments = '-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' +
		(Join-Path $path ($stem + '.ps1')) + '"'
	Assert-CuppyTest (Test-CuppyTaskMatch $task $spec $sid -AllowLegacy) 'Must migrate our 0.1.1 PowerShell task'
	Assert-CuppyTest (-not (Test-CuppyTaskMatch $task $spec $sid)) 'Must not report an old PowerShell worker ready'
	$task.Actions[0].WorkingDirectory += '-unrelated'
	Assert-CuppyTest (-not (Test-CuppyTaskMatch $task $spec $sid -AllowLegacy)) 'Must preserve a foreign legacy task'
}

foreach ( $name in Get-CuppyRuntimeFiles ) {
	Assert-CuppyTest ([IO.File]::Exists( (Join-Path $root $name) )) "Runtime manifest references missing $name"
}

# Exercise portable copy, repair, ownership and uninstall using ordinary files
# under a unique temporary directory. Never register tasks or touch Program Files.
$temporary = Join-Path ([IO.Path]::GetTempPath()) ('CuppySetupTest-' + [Guid]::NewGuid().ToString())
[void] [IO.Directory]::CreateDirectory( $temporary )

function Assert-CuppyProtectedPath {
	param([string] $Path)

	if ( $Path -ne $temporary -and -not $Path.StartsWith( ($temporary + '\'), [StringComparison]::OrdinalIgnoreCase ) ) {
		throw "Test path outside temp: $Path"
	}
}

function New-CuppyProtectedDirectory {
	param([string] $Path)

	Assert-CuppyProtectedPath $Path
	[void] [IO.Directory]::CreateDirectory( $Path )
}

function Write-CuppyProtectedBytes {
	param([string] $Path, [byte[]] $Bytes)

	Assert-CuppyProtectedPath $Path
	[IO.File]::WriteAllBytes( $Path, $Bytes )
}

$portable = Join-Path (Join-Path $temporary 'Cuppy Portable') $sid
$other    = Join-Path (Join-Path $temporary 'Cuppy Portable') 'another-account.txt'
$extra    = Join-Path $portable 'personal.txt'

try {
	Initialize-CuppyProtectedRuntime $root $portable $temporary $sid $true $false
	Assert-CuppyTest (
		[IO.File]::ReadAllText( (Join-Path $portable 'portable.install') ) -ceq (Get-CuppyPortableMarker $sid)
	) 'Missing ownership marker'
	Assert-CuppyTest (
		-not [IO.File]::Exists( (Join-Path $portable 'build\release.py') )
	) 'The build script must stay out of the portable runtime'
	[IO.File]::WriteAllText( (Join-Path $portable 'CuppyReader.ps1'), 'repair me' )
	Initialize-CuppyProtectedRuntime $root $portable $temporary $sid $true $false
	Assert-CuppyTest (
		(Get-FileHash (Join-Path $root 'CuppyReader.ps1')).Hash -eq
		(Get-FileHash (Join-Path $portable 'CuppyReader.ps1')).Hash
	) 'Repair did not restore expected bytes'

	# Migrate an actual 0.1.1 .lnk inside the fixture; the uninstall registry
	# provider below lives entirely in memory. No real Start or Apps entries.
	& {
		$key      = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\CuppyPortable'
		$oldKey   = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Caffeinated'
		$registry = @{}

		function Test-Path {
			param($LiteralPath)

			if ( $LiteralPath -eq $oldKey ) { return $false }

			if ( $LiteralPath -ne $key ) { throw 'Unexpected registry key' }

			return $registry.ContainsKey( 'InstallLocation' )
		}

		function New-Item {
			param($Path, [switch]$Force)

			if ( $Path -ne $key ) { throw 'Unexpected registry key' }
		}

		function New-ItemProperty {
			param($LiteralPath, $Name, $Value, $PropertyType, [switch]$Force)

			if ( $LiteralPath -ne $key ) { throw 'Unexpected registry key' }

			$registry[$Name] = $Value
		}

		function Get-ItemPropertyValue {
			param($LiteralPath, $Name, $ErrorAction)

			if ( $LiteralPath -ne $key ) { throw 'Unexpected registry key' }

			return $registry[$Name]
		}

		function Remove-Item {
			param($LiteralPath)

			if ( $LiteralPath -ne $key ) { throw 'Unexpected registry key' }

			$registry.Clear()
		}

		$ps       = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
		$shell    = New-Object -ComObject WScript.Shell
		$testLink = Join-Path $temporary 'Cuppy.lnk'

		try {
			$old             = $shell.CreateShortcut( $testLink )
			$old.Description = 'Cuppy display-hold tray'
			$old.TargetPath  = $ps
			$old.Arguments   = '-NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' +
				(Join-Path $portable 'Cuppy.ps1') + '" -Open'
			$old.WorkingDirectory = $portable
			$old.Save()
			Set-CuppyUserRegistration 'PortableInstall' $portable $ps $temporary
			$new      = $shell.CreateShortcut( $testLink )
			$launcher = Join-Path $portable 'Cuppy.exe'
			Assert-CuppyTest ($new.TargetPath -eq $launcher -and -not $new.Arguments) 'Start must open the installed GUI launcher'
			Assert-CuppyTest (
				$registry.UninstallString -eq ('"' + $launcher + '" --uninstall')
			) 'Uninstall must use the GUI launcher'
			Assert-CuppyTest (
				$registry.DisplayVersion -eq [Diagnostics.FileVersionInfo]::GetVersionInfo( $launcher ).ProductVersion
			) 'Apps must display the installed launcher version'
			Set-CuppyUserRegistration 'PortableRemove' $portable $ps $temporary
			Assert-CuppyTest (
				$registry.Count -eq 0 -and -not [IO.File]::Exists( $testLink )
			) 'Uninstall must clear owned Start and Apps entries'
		} finally {
			[IO.File]::Delete( $testLink )
		}
	}

	[IO.File]::WriteAllText( $extra, 'owned by the test' )
	[IO.File]::WriteAllText( $other, 'separate installation' )
	$rejected = $false

	try {
		Remove-CuppyPortableFiles $portable $temporary 'S-1-5-18'
	} catch {
		$rejected = $true
	}

	Assert-CuppyTest $rejected 'Wrong-account removal was accepted'
	Remove-CuppyPortableFiles $portable $temporary $sid
	Assert-CuppyTest ([IO.File]::Exists( $extra ) -and [IO.File]::Exists( $other )) 'Uninstall removed unrelated data'

	foreach ( $name in Get-CuppyRuntimeFiles ) {
		Assert-CuppyTest (-not [IO.File]::Exists( (Join-Path $portable $name) )) "Uninstall left $name"
	}

	$rejected = $false

	try {
		Initialize-CuppyProtectedRuntime $root $portable $temporary $sid $true $false
	} catch {
		$rejected = $true
	}

	Assert-CuppyTest $rejected 'Unmarked non-empty installation accepted'
} finally {
	# Delete only this test's named files and now-empty directories.
	foreach ( $name in @((Get-CuppyRuntimeFiles)) + @('portable.install', 'personal.txt') ) {
		$testFile = Join-Path $portable $name

		if ( [IO.File]::Exists( $testFile ) ) { [IO.File]::Delete( $testFile ) }
	}

	if ( [IO.File]::Exists( $other ) ) { [IO.File]::Delete( $other ) }

	foreach ( $directory in @(
		(Join-Path $portable 'assets'),
		(Join-Path $portable 'app'),
		(Join-Path $portable 'windows'),
		$portable,
		(Split-Path -Parent $portable),
		$temporary
	) ) {
		if ( [IO.Directory]::Exists( $directory ) ) { [IO.Directory]::Delete( $directory, $false ) }
	}
}

Write-Output 'PASS setup task identity, portable install/repair/removal and preservation of unrelated files'
