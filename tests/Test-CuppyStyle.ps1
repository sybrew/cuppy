# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Check source files directly so this test also works in a source archive.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

function Test-PowerShellSource {
	param([IO.FileInfo] $File)

	$tokens = $errors = $null
	$tree   = [Management.Automation.Language.Parser]::ParseFile( $File.FullName, [ref] $tokens, [ref] $errors )

	if ( $errors ) {
		throw "$($File.Name) at line $($errors[0].Extent.StartLineNumber) - $($errors[0].Message)"
	}

	$calls = $tree.FindAll( {
		param($Node)

		$Node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $Node.Arguments.Count
	}, $true )

	foreach ( $call in $calls ) {
		$offset = $call.Member.Extent.EndOffset - $call.Extent.StartOffset

		if ( $call.Extent.Text.Substring( $offset ) -notmatch '(?s)^\(\s.*\s\)$' ) {
			throw "$($File.Name) at line $($call.Extent.StartLineNumber) - pad nonempty method arguments."
		}
	}
}

$extensions = '.ps1', '.cs', '.py', '.vbs', '.cmd', '.manifest', '.yml', '.yaml'
$count      = 0

foreach ( $directory in '.', 'app', 'windows', 'build', 'tests', '.github\workflows' ) {
	$path = Join-Path $root $directory

	foreach ( $file in Get-ChildItem -LiteralPath $path -File ) {
		if ( $file.Extension -notin $extensions ) { continue }

		$text = [IO.File]::ReadAllText( $file.FullName )
		$eol  = if ( $file.Extension -eq '.cmd' ) { "`r`n" } else { "`n" }

		if ( -not $text.EndsWith( $eol ) -or $text.Replace( $eol, '' ) -match '[\r\n]' ) {
			throw "$($file.Name) - use LF for source and CRLF for batch files, including the final newline."
		}

		if ( $text -match '(?m)[ \t]+\r?$' ) {
			throw "$($file.Name) - remove trailing whitespace."
		}

		if ( $file.Extension -in '.ps1', '.cs', '.vbs' -and $text -match '(?m)^\t* ' ) {
			throw "$($file.Name) - indent with tabs."
		}

		if ( $file.Extension -in '.py', '.manifest', '.yml', '.yaml' -and $text -match '(?m)^ *\t' ) {
			throw "$($file.Name) - indent with spaces."
		}

		if ( $file.Extension -eq '.ps1' ) {
			Test-PowerShellSource $file
		}
		$count++
	}
}

Write-Output "PASS source formatting and Windows PowerShell syntax across $count files"
