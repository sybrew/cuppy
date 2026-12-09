# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Read the package database and extract its cabinet without running an installer.
[CmdletBinding()]
param(
	[Parameter(Mandatory)][string] $Directory,
	[Parameter(Mandatory)][string] $Version,
	[Parameter(Mandatory)][string] $PayloadDirectory
)

$ErrorActionPreference = 'Stop'

$stem       = "Cuppy-$Version-windows-x64"
$msi        = (Get-Item -LiteralPath (Join-Path $Directory "$stem.msi")).FullName
$exe        = (Get-Item -LiteralPath (Join-Path $Directory "$stem-setup.exe")).FullName
$expected   = [IO.File]::ReadAllLines( (Join-Path $PSScriptRoot '..\build\package-files.txt') )
$app        = Join-Path $PayloadDirectory 'Cuppy.exe'
$appVersion = [IO.File]::ReadAllText( (Join-Path $PSScriptRoot '..\VERSION') ).Trim()

if ( [Diagnostics.FileVersionInfo]::GetVersionInfo( $app ).ProductVersion -cne $appVersion -or
	[Reflection.AssemblyName]::GetAssemblyName( $app ).ProcessorArchitecture -ne 'Amd64' ) {
	throw 'Incorrect installed launcher version or architecture. Run build\Build-CuppyLauncher.ps1.'
}

$info = [Diagnostics.FileVersionInfo]::GetVersionInfo( $exe )

if ( $info.ProductName -cne 'Cuppy' -or $info.ProductVersion -cne $Version -or
	[Reflection.AssemblyName]::GetAssemblyName( $exe ).ProcessorArchitecture -ne 'Amd64' ) {
	throw 'Incorrect setup product, version or architecture.'
}

$assembly = [Reflection.Assembly]::ReflectionOnlyLoad( [IO.File]::ReadAllBytes( $exe ) )
$embedded = $assembly.GetManifestResourceStream( [IO.Path]::GetFileName( $msi ) )

try {
	if ( -not $embedded -or (Get-FileHash -InputStream $embedded).Hash -cne (Get-FileHash -LiteralPath $msi).Hash ) {
		throw 'The embedded MSI must match the standalone filename and contents.'
	}
} finally {
	if ( $embedded ) { $embedded.Dispose() }
}

Add-Type -Path (Join-Path $PSScriptRoot 'CuppyPackageResources.cs')

function Assert-CuppyVersion {
	param([string] $Path, [string] $ExpectedVersion)

	$bytes = [CuppySetupResources]::Read( $Path, 24, 1 )
	$xml   = [xml][Text.Encoding]::UTF8.GetString( $bytes )

	if ( $xml.assembly.assemblyIdentity.version -cne "$ExpectedVersion.0" -or
		[Reflection.AssemblyName]::GetAssemblyName( $Path ).Version.ToString() -cne "$ExpectedVersion.0" ) {
		throw "The assembly and Windows manifest versions must match $ExpectedVersion for $Path."
	}
}

Assert-CuppyVersion $app $appVersion
Assert-CuppyVersion $exe $Version

function Read-MsiRows( $Sql, $ColumnCount ) {

	$view = $db.OpenView( $Sql )

	try {
		[void] $view.Execute()

		while ( $row = $view.Fetch() ) {
			$fields = @(for ( $n = 1; $n -le $ColumnCount; ++$n ) { $row.StringData( $n ) })
			[pscustomobject]@{ Fields = $fields }
		}
	} finally {
		[void] $view.Close()
	}
}

$base = [IO.Path]::GetFullPath( [IO.Path]::GetTempPath() ).TrimEnd( '\' )
$work = Join-Path $base ('cuppy-package-test-' + [guid]::NewGuid().ToString( 'N' ))

if ( Test-Path -LiteralPath $work ) { throw 'Test directory already exists.' }

[void] [IO.Directory]::CreateDirectory( $work )

try {
	# Read the manifest as data without launching the installer.
	$manifestBytes = [CuppySetupResources]::Read( $exe, 24, 1 )
	$manifest      = New-Object Xml.XmlDocument
	$memory        = [IO.MemoryStream]::new( $manifestBytes )

	try {
		$manifest.Load( $memory )
	} finally {
		$memory.Dispose()
	}

	$ns = [Xml.XmlNamespaceManager]::new( $manifest.NameTable )
	$ns.AddNamespace( 'c', 'urn:schemas-microsoft-com:compatibility.v1' )
	$ns.AddNamespace( 's', 'http://schemas.microsoft.com/SMI/2016/WindowsSettings' )
	$ns.AddNamespace( 'old', 'http://schemas.microsoft.com/SMI/2005/WindowsSettings' )
	$ns.AddNamespace( 'asm', 'urn:schemas-microsoft-com:asm.v1' )
	$ns.AddNamespace( 'trust', 'urn:schemas-microsoft-com:asm.v3' )

	if ( $manifest.SelectSingleNode( '//s:dpiAwareness', $ns ).InnerText -notmatch '^PerMonitorV2,\s*PerMonitor$' -or
		$manifest.SelectSingleNode( '//old:dpiAware', $ns ).InnerText -ne 'true/pm' -or
		-not $manifest.SelectSingleNode( '//c:supportedOS[@Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"]', $ns ) -or
		-not $manifest.SelectSingleNode(
			'//asm:dependentAssembly/asm:assemblyIdentity[@name="Microsoft.Windows.Common-Controls" and @version="6.0.0.0"]',
			$ns
		) -or
		-not $manifest.SelectSingleNode( '//trust:requestedExecutionLevel[@level="asInvoker"]', $ns ) ) {
		throw 'The compiled installer lacks its Windows compatibility, elevation or DPI settings.'
	}

	# Start a windowless probe with exactly the installer's embedded manifest.
	# Windows reports its effective awareness, so this catches namespace or OS
	# activation mistakes that a text comparison of XML would miss.
	$probeSource   = Join-Path $work 'DisplayProbe.cs'
	$probeManifest = Join-Path $work 'DisplayProbe.manifest'
	$probe         = Join-Path $work 'DisplayProbe.exe'
	[IO.File]::WriteAllBytes( $probeManifest, $manifestBytes )
	[IO.File]::WriteAllText( $probeSource, @'
using System;
using System.Runtime.InteropServices;

static class DisplayProbe {
	[DllImport( "user32.dll" )]
	static extern IntPtr GetThreadDpiAwarenessContext();

	[DllImport( "user32.dll" )]
	static extern bool AreDpiAwarenessContextsEqual( IntPtr a, IntPtr b );

	static int Main() {

		IntPtr actual = GetThreadDpiAwarenessContext();
		int expected  = Environment.OSVersion.Version.Build >= 15063 ? -4 : -3;

		if ( !AreDpiAwarenessContextsEqual( actual, (IntPtr)expected ) )
			return 1;

		Console.WriteLine(
			"PASS Windows activated the embedded setup manifest at PerMonitor" + ( expected == -4 ? "V2." : "." )
		);

		return 0;
	}
}
'@ )
	$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
	& $compiler /nologo /target:exe /platform:x64 "/win32manifest:$probeManifest" "/out:$probe" $probeSource

	if ( $LASTEXITCODE ) { throw 'Cannot build installer display probe.' }

	& $probe

	if ( $LASTEXITCODE ) { throw 'Incorrect DPI awareness in an executable with the installer manifest.' }

	# Exercise the compiled error formatter with sample logs only; never start
	# an MSI transaction or write into the system log folder during a build.
	$launcher = ([Reflection.Assembly]::Load( [IO.File]::ReadAllBytes( $exe ) )).GetType( 'SetupLauncher', $true )
	$flags    = [Reflection.BindingFlags]'Static,NonPublic'

	if ( $launcher.GetMethod( 'GetPackageName', $flags ).Invoke( $null, $null ) -cne [IO.Path]::GetFileName( $msi ) ) {
		throw 'Setup must cache the MSI under the original filename for same-product updates.'
	}

	$logPath  = $launcher.GetMethod( 'NewLogPath', $flags ).Invoke( $null, @([guid]::NewGuid()) )

	if ( $logPath -and ([IO.Path]::GetDirectoryName( $logPath ) -ne (Join-Path ([Environment]::GetFolderPath( 'Windows' )) 'Logs') -or
		[IO.Path]::GetFileName( $logPath ) -notmatch '^CuppySetup-[a-f0-9]{32}\.log$') ) { throw 'Unsafe MSI log location.' }
	$reason = $launcher.GetMethod( 'FailureReason', $flags )
	$log    = Join-Path $work 'sample-failure.log'
	[IO.File]::WriteAllText( $log, 'MSI (s) (58:90) [18:00:00:000]: Product: Cuppy -- A newer version of Cuppy is installed.' )

	if ( $reason.Invoke( $null, [string[]]@($log) ) -cne 'A newer version of Cuppy is installed.' ) {
		throw 'Missing MSI explanation.'
	}

	[IO.File]::WriteAllText(
		$log,
		"Action ended 18:00:00: TestAction. Return value 3.`r`nProduct: Cuppy -- Installation operation failed."
	)

	if ( $reason.Invoke( $null, [string[]]@($log) ) -cne 'Windows Installer stopped during TestAction.' ) {
		throw 'Missing failing MSI action.'
	}

	$cab     = Join-Path $work 'payload.cab'
	$members = Join-Path $work 'members'
	[void] [IO.Directory]::CreateDirectory( $members )
	[CuppyMsiStream]::Extract( $msi, "SELECT ``Data`` FROM ``_Streams`` WHERE ``Name``='payload.cab'", $cab )
	& "$env:SystemRoot\System32\expand.exe" $cab '-F:*' $members | Out-Null

	if ( $LASTEXITCODE ) { throw 'Cannot expand embedded cabinet.' }

	$installer = New-Object -ComObject WindowsInstaller.Installer

	# Administrative extraction skips AppSearch and LaunchConditions. Exercise
	# the install path with a restricted MSI session that cannot install files.
	$installer.UILevel = 2
	$session           = $installer.OpenPackage( $msi, 1 )

	try {
		foreach ( $action in 'FindRelatedProducts', 'AppSearch', 'LaunchConditions',
			'ValidateProductID', 'CostInitialize', 'FileCost', 'CostFinalize' ) {
			$status = $session.DoAction( $action )

			if ( $status -ne 1 ) {
				throw "Windows Installer preflight failed at $action (action status $status)."
			}
		}

		$build = [Microsoft.Win32.Registry]::GetValue(
			'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion',
			'CurrentBuildNumber',
			''
		)

		if ( $session.Property( 'SYSTEMBUILD' ) -cne $build ) {
			throw 'AppSearch did not read the Windows build from the registry.'
		}

		$expectedRoot = Join-Path ([Environment]::GetFolderPath( 'ProgramFiles' )) 'Cuppy'

		if ( $session.TargetPath( 'CuppyDir' ).TrimEnd( '\' ) -ne $expectedRoot ) {
			throw 'Windows Installer resolved the wrong program folder.'
		}

		Write-Output "PASS native install preflight and costing on Windows build $build."
	} finally {
		[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $session )
	}

	$db           = $installer.OpenDatabase( $msi, 0 )
	$registration = (
		Read-MsiRows "SELECT ``Type``, ``Source``, ``Target`` FROM ``CustomAction`` WHERE ``Action``='StartCuppyForUser'" 3
	).Fields

	if ( [int]$registration[0] -ne 18 -or $registration[2] -cne '--setup-interactive-msi' ) {
		throw 'MSI registration must wait for the installed windowless client and check success.'
	}

	$exeName = (Read-MsiRows ("SELECT ``FileName`` FROM ``File`` WHERE ``File``='{0}'" -f $registration[1]) 1).Fields[0]

	if ( ($exeName -split '\|')[-1] -cne 'Cuppy.exe' ) {
		throw 'MSI registration references the wrong executable.'
	}

	foreach ( $server in 'InstallExecuteSequence', 'AdminExecuteSequence' ) {
		if ( @(Read-MsiRows "SELECT ``Action`` FROM ``$server`` WHERE ``Action``='StartCuppyForUser'" 1).Count ) {
			throw 'MSI account registration cannot run in the server or admin sequence.'
		}
	}

	$ui = @{}

	foreach ( $row in Read-MsiRows 'SELECT `Action`, `Condition`, `Sequence` FROM `InstallUISequence`' 3 ) {
		$ui[$row.Fields[0]] = $row.Fields
	}

	if ( -not $ui.CostFinalize -or -not $ui.ExecuteAction -or -not $ui.StartCuppyForUser -or
		[int]$ui.CostFinalize[2] -ge [int]$ui.ExecuteAction[2] -or [int]$ui.ExecuteAction[2] -ge [int]$ui.StartCuppyForUser[2] ) {
		throw 'MSI must finish costing and commit the actual installation before enabling monitoring.'
	}

	# Test the MSI expression using the Windows Installer condition evaluator.
	# Substitute private session properties so tests can model other UI levels,
	# accounts and maintenance states without installing or starting anything.
	$condition = $ui.StartCuppyForUser[1] -creplace '\b(UILevel|Installed|REMOVE|REINSTALL|PATCH|ReplacedInUseFiles|UserSID)\b', 'Probe$1'
	$probe     = $installer.OpenPackage( $msi, 1 )

	try {
		$probe.Property( 'ProbeUserSID' ) = 'S-1-5-21-1-1-1-1001'

		foreach ( $level in 2, 3, 4, 5 ) {
			$probe.Property( 'ProbeUILevel' ) = [string]$level

			if ( $probe.EvaluateCondition( $condition ) -ne [int]($level -eq 5) ) {
				throw "Incorrect account startup at UI level $level."
			}
		}

		foreach ( $property in 'Installed', 'REMOVE', 'REINSTALL', 'PATCH', 'ReplacedInUseFiles' ) {
			$probe.Property( "Probe$property" ) = '1'

			if ( $probe.EvaluateCondition( $condition ) -ne 0 ) {
				throw "Account startup enabled with $property."
			}

			$probe.Property( "Probe$property" ) = ''
		}

		foreach ( $sid in 'S-1-5-18', 'S-1-5-19', 'S-1-5-20', '' ) {
			$probe.Property( 'ProbeUserSID' ) = $sid

			if ( $probe.EvaluateCondition( $condition ) -ne 0 ) {
				throw 'Account startup enabled without an interactive user SID.'
			}
		}
	} finally {
		[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $probe )
	}

	Write-Output 'PASS standalone MSI registers only from full client UI after install; quiet, passive and maintenance skip it.'
	$props = @{}

	foreach ( $row in Read-MsiRows 'SELECT `Property`, `Value` FROM `Property`' 2 ) {
		$props[$row.Fields[0]] = $row.Fields[1]
	}

	if ( $props.ProductName -cne 'Cuppy' -or $props.ProductVersion -cne $Version -or $props.ALLUSERS -ne '1' ) {
		throw 'Incorrect MSI product identity or scope.'
	}

	$family      = '{E11DBBE3-E842-4056-842D-590E199C7754}'
	$upgradeRows = @{}

	foreach ( $row in
		Read-MsiRows 'SELECT `ActionProperty`, `UpgradeCode`, `VersionMin`, `VersionMax`, `Attributes`, `Remove`, `Language` FROM `Upgrade`' 7
	) {
		$upgradeRows[$row.Fields[0]] = $row.Fields
	}

	$replace       = $upgradeRows.OLDERPRODUCTS
	$detect        = $upgradeRows.NEWERPRODUCTS
	$expectedFlags = 513  # MigrateFeatures and VersionMaxInclusive.

	if ( $props.UpgradeCode -cne $family -or $upgradeRows.Count -ne 2 -or
		-not $replace -or $replace[1] -cne $family -or $replace[2] -or $replace[3] -cne $Version -or
		[int]$replace[4] -ne $expectedFlags -or $replace[5] -or $replace[6] -or
		-not $detect -or $detect[1] -cne $family -or $detect[2] -cne $Version -or $detect[3] -or
		[int]$detect[4] -ne 2 -or $detect[5] -or $detect[6] -or
		'OLDERPRODUCTS' -cnotin ($props.SecureCustomProperties -split ';') -or
		'NEWERPRODUCTS' -cnotin ($props.SecureCustomProperties -split ';') ) {
		throw 'Incorrect MSI upgrade or downgrade detection range.'
	}

	$summary = $db.SummaryInformation( 0 )

	try {
		$packageCode = $summary.Property( 9 )
	} finally {
		[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $summary )
	}

	if ( [guid]::ParseExact( $props.ProductCode, 'B' ) -eq [guid]::Empty -or
		[guid]::ParseExact( $packageCode, 'B' ) -eq [guid]::Empty -or
		$props.ProductCode -in $family, $packageCode -or $packageCode -eq $family ) {
		throw 'The MSI product, package and upgrade codes must be distinct GUIDs.'
	}

	$dirs = @{}

	foreach ( $row in Read-MsiRows 'SELECT `Directory`, `Directory_Parent`, `DefaultDir` FROM `Directory`' 3 ) {
		$dirs[$row.Fields[0]] = @($row.Fields[1], ($row.Fields[2] -split '\|')[-1])
	}

	if ( $dirs.CuppyDir[0] -cne 'ProgramFiles64Folder' -or $dirs.CuppyDir[1] -cne 'Cuppy' ) {
		throw 'Incorrect installation root.'
	}

	$components = @{}

	foreach ( $row in Read-MsiRows 'SELECT `Component`, `Directory_` FROM `Component`' 2 ) {
		$components[$row.Fields[0]] = $row.Fields[1]
	}

	$seen = @()

	foreach ( $row in Read-MsiRows 'SELECT `File`, `Component_`, `FileName` FROM `File`' 3 ) {
		$dir  = $components[$row.Fields[1]]
		$name = ($row.Fields[2] -split '\|')[-1]

		while ( $dir -cne 'CuppyDir' ) {
			if ( -not $dir -or -not $dirs.ContainsKey( $dir ) ) { throw 'File is outside the runtime.' }

			$name = $dirs[$dir][1] + '/' + $name
			$dir  = $dirs[$dir][0]
		}

		$seen += $name

		if ( $name -cnotin $expected -or (Get-FileHash -LiteralPath (Join-Path $members $row.Fields[0])).Hash -cne
			(Get-FileHash -LiteralPath (Join-Path $PayloadDirectory $name)).Hash ) { throw "Payload mismatch: $name" }
	}

	if ( (Compare-Object $seen $expected -CaseSensitive) -or @(Get-ChildItem -LiteralPath $members -File).Count -ne $seen.Count ) {
		throw 'MSI, cabinet and ZIP member lists differ.'
	}

	$cleanup = (Read-MsiRows "SELECT ``Condition`` FROM ``InstallExecuteSequence`` WHERE ``Action``='ClearStartup'" 1).Fields[0]

	if ( $cleanup -cne 'REMOVE~="ALL" AND NOT UPGRADINGPRODUCTCODE' ) {
		throw 'Incorrect task cleanup condition.'
	}

	$serverSteps = @{}

	foreach ( $row in Read-MsiRows 'SELECT `Action`, `Condition`, `Sequence` FROM `InstallExecuteSequence`' 3 ) {
		$serverSteps[$row.Fields[0]] = $row.Fields
	}

	foreach ( $operation in @(
		@('RestoreStoppedTasks', 3330, 'restore'),
		@('StopTasksForRemoval', 3074, 'stop'),
		@('ClearStartup', 3586, 'unregister')
	) ) {
		$name, $actionType, $mode = $operation
		$op = (Read-MsiRows "SELECT ``Type``, ``Source``, ``Target`` FROM ``CustomAction`` WHERE ``Action``='$name'" 3).Fields

		if ( $serverSteps[$name][1] -cne $cleanup -or [int]$op[0] -ne $actionType -or $op[1] -cne 'CleanupExe' -or
			$op[2] -cne "$mode $($props.ProductCode)" ) { throw "Incorrect MSI task cleanup action: $name" }
	}

	$last = 0

	foreach ( $name in 'InstallInitialize', 'RestoreStoppedTasks', 'StopTasksForRemoval',
		'RemoveFiles', 'ClearStartup', 'InstallFinalize' ) {
		$seq = [int]$serverSteps[$name][2]

		if ( $seq -le $last ) { throw "Incorrect MSI task cleanup ordering: $name" }

		$last = $seq
	}

	$setupLink = (Read-MsiRows "SELECT ``Name`` FROM ``Shortcut`` WHERE ``Shortcut``='SetupLink'" 1).Fields[0]

	if ( $setupLink -cne 'CUPSET|Set up Cuppy' ) { throw 'Set up Cuppy shortcut missing.' }

	Write-Output "PASS setup embeds standalone x64 MSI; all $($seen.Count) installed files match the portable ZIP."
} finally {
	foreach ( $name in 'db', 'installer' ) {
		$value = Get-Variable $name -ValueOnly -ErrorAction SilentlyContinue

		if ( $value ) { [void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $value ) }
	}

	if ( (Split-Path -Parent (Resolve-Path -LiteralPath $work).Path) -eq $base ) {
		Remove-Item -LiteralPath $work -Recurse -Force
	}
}
