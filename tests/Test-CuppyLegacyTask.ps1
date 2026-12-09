# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'app\Cuppy.LegacyTask.ps1')
$programFiles = [Environment]::GetFolderPath( 'ProgramFiles' )
$sid          = 'S-1-5-21-99-9-9-1001'
$psHost       = [IO.Path]::Combine( [Environment]::SystemDirectory, 'WindowsPowerShell\v1.0\powershell.exe' )
$switches     = @($psHost, '-NoLogo', '-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File')

foreach ( $installRoot in @((Join-Path $programFiles 'Cuppy'), (Join-Path $programFiles "Cuppy Portable\$sid")) ) {
	foreach ( $name in 'Cuppy.ps1', 'CuppyReader.ps1' ) {
		$file   = Join-Path $installRoot $name
		$legacy = $switches + @($file)

		if ( -not (Test-CuppyLegacyTaskAction $file $legacy $installRoot $programFiles $sid) ) {
			throw "Missed legacy task for $file"
		}

		foreach ( $other in @(@($psHost, '-NoProfile', '-File', $file), ($legacy + @('-Open')), ($legacy + @('-CuppyWorker')) ) ) {
			if ( Test-CuppyLegacyTaskAction $file $other $installRoot $programFiles $sid ) {
				throw 'Took ownership of a normal launch.'
			}
		}

		if ( Test-CuppyLegacyTaskAction $file $legacy $programFiles $programFiles $sid ) {
			throw 'Accepted different task directory.'
		}

		$foreign = Join-Path (Join-Path $programFiles 'Other app') $name

		if ( Test-CuppyLegacyTaskAction $foreign ($switches + @($foreign)) ([IO.Path]::GetDirectoryName( $foreign )) $programFiles $sid ) {
			throw 'Took ownership of a foreign installation.'
		}
	}
}

# Exercise the exact public script dispatch block in isolation. No tray,
# process lookup, task registration, console change or child process needed.
foreach ( $name in 'Cuppy.ps1', 'CuppyReader.ps1' ) {
	$source = Join-Path $root $name
	$tokens = $null
	$errors = $null
	$ast    = [Management.Automation.Language.Parser]::ParseFile( $source, [ref]$tokens, [ref]$errors )

	if ( $errors ) { throw $errors[0] }

	$dispatch = $ast.EndBlock.Statements | Where-Object { $_.Extent.Text.StartsWith( 'if ( -not $CuppyWorker )' ) }

	if ( -not $dispatch ) { throw "Missing $name dispatch." }

	# Substitute just the helper import with a controlled task classification.
	$code = $dispatch.Extent.Text.Replace( ". (Join-Path `$PSScriptRoot 'app\Cuppy.LegacyTask.ps1')", '' )

	foreach ( $old in @($true, $false) ) {
		$script:starts = 0

		function Enter-CuppyLegacyTask { $old }

		function Start-Process { $script:starts++ }

		$CuppyWorker = $false
		$Open        = $false
		$result      = & ([scriptblock]::Create( "param(`$PSScriptRoot)`n" + $code + "`n'inline'" )) $root

		if ( $old -and ($script:starts -ne 0 -or $result -ne 'inline') ) {
			throw 'Legacy PowerShell task detached its worker.'
		}

		if ( -not $old -and ($script:starts -ne 1 -or $result) ) {
			throw 'Manual invocation did not hand off to the GUI launcher.'
		}
	}
}

Write-Output 'PASS legacy tasks retain their worker in place; ordinary tray and reader launches use the windowless host'
