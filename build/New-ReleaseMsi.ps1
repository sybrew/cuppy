# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Build a per-machine x64 MSI from the verified release payload.
[CmdletBinding()]
param(
	[Parameter(Mandatory)][string] $PayloadDirectory,
	[Parameter(Mandatory)][string] $Version,
	[Parameter(Mandatory)][string] $OutputPath
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

if ( $Version -cnotmatch '^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,4})$' ) {
	throw 'Use a three-part numeric MSI version.'
}

$parsed = [version] $Version

if ( $parsed.Major -gt 255 -or $parsed.Minor -gt 255 -or $parsed.Build -gt 65535 ) {
	throw 'The version exceeds Windows Installer limits of 255.255.65535.'
}

$payload  = ( Get-Item -LiteralPath $PayloadDirectory ).FullName.TrimEnd( '\' )
$output   = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath( $OutputPath )
$tempRoot = [IO.Path]::GetFullPath( [IO.Path]::GetTempPath() ).TrimEnd( '\' )
$work     = Join-Path $tempRoot ( 'cuppy-msi-' + [guid]::NewGuid().ToString( 'N' ) )

if ( [IO.File]::Exists( $output ) ) {
	throw "Output already exists: $output"
}

foreach ( $file in 'Cuppy.exe', 'Setup.cmd', 'Setup.ps1', 'Cuppy.ps1', 'CuppyReader.ps1', 'assets/Cuppy.ico' ) {
	if ( -not [IO.File]::Exists( ( Join-Path $payload $file ) ) ) {
		throw "Missing runtime file: $file"
	}
}

# Store the schema in the standard Windows Installer interchange format. Records are built
# from a release allowlist upstream. Fail closed if a path can't be represented exactly.
function Add-Table( $Name, $Columns, $Types, $Keys ) {

	$script:tables[$Name] = [Collections.Generic.List[string]]::new()
	$script:tables[$Name].Add( ( $Columns -replace ' ', "`t" ) )
	$script:tables[$Name].Add( ( $Types -replace ' ', "`t" ) )
	$script:tables[$Name].Add( ( "$Name $Keys" -replace ' ', "`t" ) )
}

function Add-Row( $Name, [string[]] $Fields ) {

	foreach ( $field in $Fields ) {
		if ( $field -cmatch '[^ -~]' ) {
			throw "Unsupported character in table $Name."
		}
	}

	$script:tables[$Name].Add( ( $Fields -join "`t" ) )
}

function Get-Identity( [string] $Value ) {

	$hash = [Security.Cryptography.SHA256]::Create()

	try {
		$bytes = $hash.ComputeHash( [Text.Encoding]::UTF8.GetBytes( 'sybrew/cuppy/msi/' + $Value.ToLowerInvariant() ) )

		return ( [BitConverter]::ToString( $bytes ) ).Replace( '-', '' )
	} finally {
		$hash.Dispose()
	}
}

function Get-StableGuid( [string] $Value ) {

	$digest = ( Get-Identity $Value ).Substring( 0, 32 )

	return ([guid]::ParseExact( $digest, 'N' )).ToString( 'B' ).ToUpperInvariant()
}

function Add-Stream( $Table, $Column, $Key, $Path ) {

	$view   = $db.OpenView( "INSERT INTO ``$Table`` (``Name``, ``$Column``) VALUES (?, ?)" )
	$record = $installer.CreateRecord( 2 )
	$record.StringData( 1 ) = $Key
	[void] $record.SetStream( 2, $Path )
	[void] $view.Execute( $record )
	[void] $view.Close()
}

$tables     = [ordered]@{}
$cabMembers = [Collections.Generic.List[string]]::new()
$root       = Split-Path -Parent $PSScriptRoot

if ( Test-Path -LiteralPath $work ) {
	throw 'The temporary build directory already exists.'
}

try {
	[void] [IO.Directory]::CreateDirectory( $work )
	[void] [IO.Directory]::CreateDirectory( ( Join-Path $work 'files' ) )

	Add-Table Property 'Property Value' 's72 l0' 'Property'
	Add-Table Directory 'Directory Directory_Parent DefaultDir' 's72 S72 l255' 'Directory'
	Add-Table Feature 'Feature Feature_Parent Title Description Display Level Directory_ Attributes' 's38 S38 L64 L255 I2 i2 S72 i2' 'Feature'
	Add-Table Component 'Component ComponentId Directory_ Attributes Condition KeyPath' 's72 S38 s72 i2 S255 S72' 'Component'
	Add-Table FeatureComponents 'Feature_ Component_' 's38 s72' 'Feature_ Component_'
	Add-Table File 'File Component_ FileName FileSize Version Language Attributes Sequence' 's72 s72 l255 i4 S72 S20 I2 i2' 'File'
	Add-Table Media 'DiskId LastSequence DiskPrompt Cabinet VolumeLabel Source' 'i2 i2 L64 S255 S32 S72' 'DiskId'
	Add-Table Shortcut 'Shortcut Directory_ Name Component_ Target Arguments Description Hotkey Icon_ IconIndex ShowCmd WkDir' `
		's72 s72 l128 s72 s72 S255 L255 I2 S72 I2 I2 S72' 'Shortcut'
	Add-Table Upgrade 'UpgradeCode VersionMin VersionMax Language Attributes Remove ActionProperty' `
		's38 S20 S20 S255 i4 S255 s72' 'UpgradeCode VersionMin VersionMax Language Attributes'
	Add-Table Registry 'Registry Root Key Name Value Component_' 's72 i2 l255 L255 L0 s72' 'Registry'
	Add-Table AppSearch 'Property Signature_' 's72 s72' 'Property Signature_'
	Add-Table RegLocator 'Signature_ Root Key Name Type' 's72 i2 s255 S255 I2' 'Signature_'

	# AppSearch opens Signature even for a raw registry value. Keep the table
	# empty so WindowsBuild is treated as a registry value rather than a file.
	Add-Table Signature 'Signature FileName MinVersion MaxVersion MinSize MaxSize MinDate MaxDate Languages' `
		's72 s255 S20 S20 I4 I4 I4 I4 S255' 'Signature'
	Add-Table LaunchCondition 'Condition Description' 's255 l255' 'Condition'
	Add-Table CustomAction 'Action Type Source Target' 's72 i2 S72 S255' 'Action'

	# Each full build is an upgrade, even when its version is unchanged.
	# Keep the upgrade and component identities stable across builds. Only
	# the original package can repair its own installation.
	$upgrade           = '{E11DBBE3-E842-4056-842D-590E199C7754}'
	$productCode       = [guid]::NewGuid().ToString( 'B' ).ToUpperInvariant()
	$upgradeAttributes = 1 -bor 512  # MigrateFeatures and VersionMaxInclusive.

	$properties = [ordered]@{
		ProductName            = 'Cuppy'
		Manufacturer           = 'Sybre Waaijer, CyberWire B.V.'
		ProductVersion         = $Version
		ProductLanguage        = '1033'
		ProductCode            = $productCode
		UpgradeCode            = $upgrade
		ARPPRODUCTICON         = 'AppIcon'
		ALLUSERS               = '1'
		SecureCustomProperties = 'OLDERPRODUCTS;NEWERPRODUCTS;SYSTEMBUILD'
	}

	foreach ( $entry in $properties.GetEnumerator() ) {
		Add-Row Property @( $entry.Key, $entry.Value )
	}

	Add-Row Directory @( 'TARGETDIR', '', 'SourceDir' )
	Add-Row Directory @( 'ProgramFiles64Folder', 'TARGETDIR', '.' )
	Add-Row Directory @( 'CuppyDir', 'ProgramFiles64Folder', 'Cuppy' )
	Add-Row Directory @( 'ProgramMenuFolder', 'TARGETDIR', '.' )
	Add-Row Directory @( 'System64Folder', 'TARGETDIR', '.' )
	Add-Row Feature @( 'Runtime', '', 'Cuppy', '', 1, 1, 'CuppyDir', 0 )

	# release.py staged only these named files from the repository. Never walk the source tree.
	$files = @(
		foreach ( $name in [IO.File]::ReadAllLines( (Join-Path $PSScriptRoot 'package-files.txt') ) ) {
			Get-Item -LiteralPath (Join-Path $payload $name)
		}
	)
	$dirs = @{ '' = 'CuppyDir' }
	$seq  = 0

	foreach ( $file in ( $files | Sort-Object FullName ) ) {
		$relative = $file.FullName.Substring( $payload.Length + 1 ).Replace( '\', '/' )

		if ( $relative -cnotmatch '^(?:\.github/assets/|[a-zA-Z0-9_-]+/)?[a-zA-Z0-9][a-zA-Z0-9_.-]*$' ) {
			throw "Unexpected runtime member: $relative"
		}

		$directory = ''
		$parts     = $relative.Split( '/' )

		for ( $i = 0; $i -lt $parts.Length - 1; ++$i ) {
			$parent    = $dirs[$directory]
			$directory = ( $directory + '/' + $parts[$i] ).TrimStart( '/' )

			if ( -not $dirs.ContainsKey( $directory ) ) {
				$dirs[$directory] = 'D' + ( Get-Identity $directory ).Substring( 0, 24 )
				$dirName          = if ( $parts[$i] -ceq '.github' ) { 'GITHUB|.github' } else { $parts[$i] }
				Add-Row Directory @( $dirs[$directory], $parent, $dirName )
			}
		}

		$digest    = Get-Identity $relative
		$fileId    = 'F' + $digest.Substring( 0, 24 )
		$component = 'C' + $digest.Substring( 0, 24 )
		$shortName = ( 'F' + $digest.Substring( 0, 7 ) + '|' + $file.Name )
		$versioned = $null

		if ( $file.Extension -ieq '.exe' ) {
			$info      = [Diagnostics.FileVersionInfo]::GetVersionInfo( $file.FullName )
			$versioned = $info.FileVersion
		}

		++$seq
		Add-Row Component @( $component, ( Get-StableGuid "component/$relative" ), $dirs[$directory], 256, '', $fileId )
		Add-Row FeatureComponents @( 'Runtime', $component )
		Add-Row File @( $fileId, $component, $shortName, $file.Length, $versioned, '', 512, $seq )
		[IO.File]::Copy( $file.FullName, ( Join-Path $work "files/$fileId" ) )
		$cabMembers.Add( "files\$fileId $fileId" )

		if ( $relative -ceq 'Cuppy.exe' ) { $launcherFile = $fileId }
	}

	# The MSI owns both common Start shortcuts and its own Installed Apps entry.
	# Account setup uses this same launcher from the client UI or Start.
	Add-Row Component @( 'Registration', (Get-StableGuid 'component/registration'), 'CuppyDir', 260, '', 'PackageRoot' )
	Add-Row FeatureComponents @( 'Runtime', 'Registration' )
	Add-Row Registry @( 'PackageRoot', 2, 'SOFTWARE\Cuppy', 'PackageRoot', '[CuppyDir]', 'Registration' )
	Add-Row Shortcut @(
		'SetupLink', 'ProgramMenuFolder', 'CUPSET|Set up Cuppy', 'Registration',
		"[#$launcherFile]", '--setup', 'Repair Cuppy or enable it for this Windows account.',
		'', 'AppIcon', 0, 1, 'CuppyDir'
	)
	Add-Row Shortcut @(
		'TrayLink', 'ProgramMenuFolder', 'Cuppy', 'Registration',
		"[#$launcherFile]", '', 'Open Cuppy.', '', 'AppIcon', 0, 7, 'CuppyDir'
	)
	Add-Row Media @( 1, $seq, '', '#payload.cab', '', '' )
	Add-Row Upgrade @( $upgrade, '', $Version, '', $upgradeAttributes, '', 'OLDERPRODUCTS' )
	Add-Row Upgrade @( $upgrade, $Version, '', '', 2, '', 'NEWERPRODUCTS' )
	Add-Row AppSearch @( 'SYSTEMBUILD', 'WindowsBuild' )
	Add-Row RegLocator @( 'WindowsBuild', 2, 'SOFTWARE\Microsoft\Windows NT\CurrentVersion', 'CurrentBuildNumber', 18 )
	Add-Row LaunchCondition @( 'Installed OR (Msix64 AND NOT Arm64 AND SYSTEMBUILD >= 14393 AND ALLUSERS="1")',
		'Install Cuppy on x64 Windows build 14393 or later for all users.' )
	Add-Row LaunchCondition @( 'Installed OR NOT NEWERPRODUCTS', 'A newer version of Cuppy is installed.' )

	# Only a direct, full-UI installation configures the person running it.
	# The EXE uses passive MSI and configures its own caller. A deployment
	# in session zero can install the files without registering a service SID.
	# Type 18 waits for the installed program and checks its exit code. This
	# happens on the client after the server has committed InstallFinalize.
	Add-Row CustomAction @( 'StartCuppyForUser', 18, $launcherFile, '--setup-interactive-msi' )
	$interactive = 'UILevel = 5 AND NOT Installed AND NOT REMOVE AND NOT REINSTALL AND NOT PATCH AND NOT ReplacedInUseFiles AND UserSID AND UserSID <> "S-1-5-18" AND UserSID <> "S-1-5-19" AND UserSID <> "S-1-5-20"'
	Add-Table InstallUISequence 'Action Condition Sequence' 's72 S255 I2' 'Action'
	$userInterface = [ordered]@{
		FindRelatedProducts = 25
		AppSearch           = 50
		LaunchConditions    = 100
		ValidateProductID   = 700
		CostInitialize      = 800
		FileCost            = 900
		CostFinalize        = 1000
		ExecuteAction       = 1300
		StartCuppyForUser   = 1310
	}

	foreach ( $item in $userInterface.GetEnumerator() ) {
		$condition = if ( $item.Key -eq 'StartCuppyForUser' ) { $interactive } else { '' }
		Add-Row InstallUISequence @( $item.Key, $condition, $item.Value )
	}

	# Embedded executable, deferred commit, no impersonation. It only removes tasks
	# whose principal, names and launch details match the fixed Program Files runtime.
	# Skip upgrades: registrations continue to point at the same protected location.
	# All three use a signed-in task's complete known definition. Rollback
	# restores only tasks that were active before the executable was released.
	$cleanupProduct = $properties.ProductCode
	Add-Row CustomAction @( 'RestoreStoppedTasks', 3330, 'CleanupExe', "restore $cleanupProduct" )
	Add-Row CustomAction @( 'StopTasksForRemoval', 3074, 'CleanupExe', "stop $cleanupProduct" )
	Add-Row CustomAction @( 'ClearStartup', 3586, 'CleanupExe', "unregister $cleanupProduct" )
	$execute = [ordered]@{
		FindRelatedProducts    = 25
		AppSearch              = 50
		LaunchConditions       = 100
		ValidateProductID      = 700
		CostInitialize         = 800
		FileCost               = 900
		CostFinalize           = 1000
		InstallValidate        = 1400
		InstallInitialize      = 1500
		RemoveExistingProducts = 1501
		ProcessComponents      = 1600
		UnpublishFeatures      = 1800
		RestoreStoppedTasks    = 2490
		StopTasksForRemoval    = 2500
		RemoveRegistryValues   = 2600
		RemoveShortcuts        = 3200
		RemoveFiles            = 3500
		InstallFiles           = 4000
		CreateShortcuts        = 4500
		WriteRegistryValues    = 5000
		RegisterUser           = 6000
		RegisterProduct        = 6100
		PublishFeatures        = 6300
		PublishProduct         = 6400
		ClearStartup           = 6500
		InstallFinalize        = 6600
	}

	foreach ( $table in 'InstallExecuteSequence', 'AdminExecuteSequence' ) {
		Add-Table $table 'Action Condition Sequence' 's72 S255 I2' 'Action'

		foreach ( $action in $execute.GetEnumerator() ) {
			if ( $table -eq 'AdminExecuteSequence' -and
				$action.Key -notin 'CostInitialize', 'FileCost', 'CostFinalize', 'InstallValidate',
					'InstallInitialize', 'InstallFiles', 'InstallFinalize' ) {
				continue
			}

			$condition = if ( $action.Key -in 'ClearStartup', 'StopTasksForRemoval', 'RestoreStoppedTasks' ) {
				'REMOVE~="ALL" AND NOT UPGRADINGPRODUCTCODE'
			} else {
				''
			}
			Add-Row $table @( $action.Key, $condition, $action.Value )
		}

		if ( $table -eq 'AdminExecuteSequence' ) {
			Add-Row $table @( 'InstallAdminPackage', '', 3900 )
		}
	}

	$directives = @(
		'.OPTION EXPLICIT', '.Set CabinetNameTemplate=payload.cab', '.Set DiskDirectory1=.',
		'.Set Cabinet=on', '.Set Compress=on', '.Set CompressionType=MSZIP',
		'.Set MaxDiskSize=0', '.Set MaxCabinetSize=0'
	)
	[IO.File]::WriteAllLines(
		( Join-Path $work 'payload.ddf' ),
		[string[]] ( $directives + $cabMembers.ToArray() ),
		[Text.Encoding]::ASCII
	)
	Push-Location -LiteralPath $work

	try {
		& "$env:SystemRoot/System32/makecab.exe" /F payload.ddf | Out-Null

		if ( $LASTEXITCODE ) {
			throw 'Windows cabinet creation failed.'
		}
	} finally {
		Pop-Location
	}

	$compiler = Join-Path $env:SystemRoot 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
	$cleanup  = Join-Path $work 'cleanup.exe'
	& $compiler /nologo /target:exe /platform:x64 /optimize+ /reference:Microsoft.CSharp.dll `
		"/out:$cleanup" (Join-Path $PSScriptRoot 'MsiCleanup.cs')

	if ( $LASTEXITCODE ) {
		throw 'Could not compile uninstall registration cleanup.'
	}

	$installer = New-Object -ComObject WindowsInstaller.Installer
	$msi       = Join-Path $work 'package.msi'
	$db        = $installer.OpenDatabase( $msi, 3 )

	foreach ( $entry in $tables.GetEnumerator() ) {
		$fileName = $entry.Key + '.idt'
		[IO.File]::WriteAllLines( ( Join-Path $work $fileName ), $entry.Value, [Text.Encoding]::ASCII )
		[void] $db.Import( $work, $fileName )
	}

	foreach ( $table in 'Binary', 'Icon' ) {
		$view = $db.OpenView( "CREATE TABLE ``$table`` (``Name`` CHAR(72) NOT NULL, ``Data`` OBJECT NOT NULL PRIMARY KEY ``Name``)" )
		[void] $view.Execute()
		[void] $view.Close()
	}

	Add-Stream '_Streams' 'Data' 'payload.cab' ( Join-Path $work 'payload.cab' )
	Add-Stream 'Binary'   'Data' 'CleanupExe' $cleanup
	Add-Stream 'Icon'     'Data' 'AppIcon' ( Join-Path $payload 'assets/Cuppy.ico' )

	$summary = $db.SummaryInformation( 10 )
	$summary.Property( 2 )  = 'Installation Database'
	$summary.Property( 3 )  = 'Cuppy'
	$summary.Property( 4 )  = 'Sybre Waaijer, CyberWire B.V.'
	$summary.Property( 7 )  = 'x64;1033'
	$summary.Property( 9 )  = [guid]::NewGuid().ToString( 'B' ).ToUpperInvariant()
	$summary.Property( 14 ) = 500  # Windows Installer 5.0
	$summary.Property( 15 ) = 2    # Compressed source; installation requires elevation.
	[void] $summary.Persist()
	[void] $db.Commit()
	[IO.File]::Copy( $msi, $output )
} finally {
	foreach ( $var in 'summary', 'view', 'db', 'installer' ) {
		$value = Get-Variable -Name $var -ValueOnly -ErrorAction SilentlyContinue

		if ( $value -and [Runtime.InteropServices.Marshal]::IsComObject( $value ) ) {
			[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $value )
		}
	}

	[GC]::Collect()
	[GC]::WaitForPendingFinalizers()

	if ( [IO.Directory]::Exists( $work ) -and ( Split-Path -Parent ( Resolve-Path -LiteralPath $work ).Path ) -eq $tempRoot ) {
		[IO.Directory]::Delete( $work, $true )
	}
}
