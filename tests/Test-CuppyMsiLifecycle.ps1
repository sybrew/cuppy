# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Install, upgrade, repair and remove the actual MSI on an empty test machine.
[CmdletBinding()]
param(
	[Parameter(Mandatory)][string] $MsiPath,
	[string] $OlderMsiPath,
	[switch] $DisposableMachine
)

$ErrorActionPreference = 'Stop'

if ( -not $DisposableMachine ) {
	throw 'Use this test only on a disposable Windows machine. Pass -DisposableMachine there.'
}

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()

if ( -not ([Security.Principal.WindowsPrincipal]::new( $identity )).IsInRole( [Security.Principal.WindowsBuiltInRole]::Administrator ) ) {
	throw 'Run from an elevated 64-bit Windows PowerShell session on the disposable machine.'
}

if ( -not [Environment]::Is64BitProcess ) { throw 'Use 64-bit Windows PowerShell.' }

. (Join-Path $PSScriptRoot '..\build\Install-CuppyPayload.ps1')

$root      = Join-Path ([Environment]::GetFolderPath( 'ProgramFiles' )) 'Cuppy'
$menu      = [Environment]::GetFolderPath( 'CommonPrograms' )
$marker    = 'HKLM:\SOFTWARE\Cuppy'
$sid       = $identity.User.Value
$taskNames = @("Cuppy-$sid", "CuppyReader-$sid")
$run       = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$command   = '"' + (Join-Path $root 'Cuppy.exe') + '" --startup'

if ( Get-ItemProperty -LiteralPath $run -Name Cuppy -ErrorAction SilentlyContinue ) {
	throw 'Refusing to replace an existing Cuppy startup entry.'
}

foreach ( $path in @($root, $marker, (Join-Path $menu 'Cuppy.lnk'), (Join-Path $menu 'Set up Cuppy.lnk')) ) {
	if ( Test-Path -LiteralPath $path ) {
		throw "Refusing to test over existing Cuppy files or registration at $path."
	}
}

foreach ( $name in $taskNames ) {
	if ( Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue ) {
		throw "Refusing to replace existing task $name."
	}
}

$products  = @()
$installer = New-Object -ComObject WindowsInstaller.Installer

foreach ( $path in @($OlderMsiPath, $MsiPath) ) {
	if ( -not $path ) { continue }

	$file   = Get-Item -LiteralPath $path
	$db     = $installer.OpenDatabase( $file.FullName, 0 )
	$fields = @{}

	foreach ( $field in @('ProductName', 'UpgradeCode', 'ProductCode', 'ProductVersion') ) {
		$view = $db.OpenView( ("SELECT ``Value`` FROM ``Property`` WHERE ``Property`` = '{0}'" -f $field) )
		$view.Execute()
		$fields[$field] = $view.Fetch().StringData( 1 )
		$view.Close()
	}

	if ( $fields.ProductName -ne 'Cuppy' -or $fields.UpgradeCode -ne '{E11DBBE3-E842-4056-842D-590E199C7754}' ) {
		throw 'Unexpected MSI product.'
	}

	if ( $installer.ProductState( $fields.ProductCode ) -ne -1 ) {
		throw 'This product is already registered.'
	}

	$products += [pscustomobject]@{
		Path    = $file.FullName
		Code    = $fields.ProductCode
		Version = [version]$fields.ProductVersion
	}
}

if ( $products.Count -eq 2 -and (
	$products[0].Version -gt $products[1].Version -or $products[0].Code -eq $products[1].Code
) ) { throw 'The first MSI must have a distinct product code and an equal or lower version.' }

$logs = Join-Path ([IO.Path]::GetTempPath()) ('CuppyMsiTest-' + [guid]::NewGuid().ToString( 'N' ))
[void] [IO.Directory]::CreateDirectory( $logs )

function Invoke-TestMsi {
	param([string] $Action, [string] $Package, [string] $Step)

	$log      = Join-Path $logs "$Step.log"
	$argsText = "$Action `"$Package`" /qn /norestart /l*v `"$log`""
	$exe      = Join-Path ([Environment]::SystemDirectory) 'msiexec.exe'
	$p        = Start-Process -FilePath $exe -ArgumentList $argsText -WindowStyle Hidden -PassThru -Wait

	if ( $p.ExitCode -ne 0 ) { throw "Windows Installer failed at $Step ($($p.ExitCode)). See $log." }
}

$latest = $products[-1]

function New-CuppyEqualVersionFixture( $source, $fixture, $fixtureCode, $installer ) {

	# Give the fixture its own product identity while keeping the release version.
	[IO.File]::Copy( $source, $fixture )
	$copy = $installer.OpenDatabase( $fixture, 1 )

	try {
		foreach ( $sql in @(
			"UPDATE ``Property`` SET ``Value``='$fixtureCode' WHERE ``Property``='ProductCode'",
			"UPDATE ``CustomAction`` SET ``Target``='restore $fixtureCode' WHERE ``Action``='RestoreStoppedTasks'",
			"UPDATE ``CustomAction`` SET ``Target``='stop $fixtureCode' WHERE ``Action``='StopTasksForRemoval'",
			"UPDATE ``CustomAction`` SET ``Target``='unregister $fixtureCode' WHERE ``Action``='ClearStartup'"
		) ) {
			$view = $copy.OpenView( $sql )

			try {
				[void] $view.Execute()
			} finally {
				[void] $view.Close()
				[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $view )
			}
		}

		$summary = $copy.SummaryInformation( 1 )
		$summary.Property( 9 ) = [guid]::NewGuid().ToString( 'B' ).ToUpperInvariant()
		[void] $summary.Persist()
		[void] $copy.Commit()
	} finally {
		if ( $summary ) { [void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $summary ) }

		[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $copy )
	}
}

if ( $products.Count -eq 2 -and $products[0].Version -lt $latest.Version ) {
	$fixtureCode = [guid]::NewGuid().ToString( 'B' ).ToUpperInvariant()

	if ( $installer.ProductState( $fixtureCode ) -ne -1 ) {
		throw 'The same-version fixture is already registered.'
	}

	$fixture = Join-Path $logs 'equal-version-fixture.msi'
	New-CuppyEqualVersionFixture $latest.Path $fixture $fixtureCode $installer
	$products = @($products[0], [pscustomobject]@{ Path = $fixture; Code = $fixtureCode; Version = $latest.Version }, $latest)
}

function Add-TestCuppyTaskFixtures {

	# Register realistic actions without starting a GUI on the CI runner.
	. (Join-Path $root 'Setup.ps1')
	$scheduler = New-Object -ComObject Schedule.Service
	$scheduler.Connect()
	$folder = $scheduler.GetFolder( '\' )

	foreach ( $isReader in @($false, $true) ) {
		$spec = Get-CuppyTaskSpec $root $sid $isReader
		Register-CuppyWorker $spec $sid $folder
		$task = $folder.GetTask( $spec.Name )

		if ( $task.Definition.Triggers.Count -ne 0 -or -not $task.Definition.Settings.AllowDemandStart ) {
			throw 'Each Cuppy task must be available on demand with no independent trigger.'
		}
	}

	Set-CuppyStartup 'MsiInstall' (Join-Path $root 'Cuppy.exe')
}

try {
	$previous = $null

	foreach ( $product in $products ) {
		$arguments = Get-CuppyMsiArguments $product.Path ''

		if ( $arguments -isnot [string] -or $arguments -match 'REINSTALL' ) {
			throw 'A different product must use the normal installation path.'
		}

		$step = "install-" + $product.Version + "-" + $product.Code
		Invoke-TestMsi '/i' $product.Path $step

		if ( $installer.ProductState( $product.Code ) -ne 5 ) {
			throw 'Windows Installer did not register the product.'
		}

		if ( $previous ) {
			$log = Join-Path $logs "$step.log"

			if ( -not (Select-String -LiteralPath $log -Pattern ('OLDERPRODUCTS = ' + $previous.Code) -SimpleMatch -Quiet) ) {
				throw 'FindRelatedProducts did not detect the expected upgrade source.'
			}

			if ( $installer.ProductState( $previous.Code ) -ne -1 ) {
				throw 'Upgrade left the previous product registered.'
			}
		}

		if ( $product.Code -eq $products[0].Code ) { Add-TestCuppyTaskFixtures }

		$previous = $product
	}

	if ( (Get-ItemPropertyValue -LiteralPath $marker -Name PackageRoot).TrimEnd( '\' ) -ne $root ) {
		throw 'Incorrect MSI install folder.'
	}

	foreach ( $link in 'Cuppy.lnk', 'Set up Cuppy.lnk' ) {
		if ( -not (Test-Path -LiteralPath (Join-Path $menu $link) -PathType Leaf) ) { throw "Missing $link" }
	}

	$icon = Join-Path $root 'assets\Cuppy.ico'
	$hash = (Get-FileHash -LiteralPath $icon).Hash
	$rebuild = Join-Path $logs 'same-product.msi'
	New-CuppyEqualVersionFixture $latest.Path $rebuild $latest.Code $installer
	$before = $installer.ProductInfo( $latest.Code, 'PackageCode' )
	$code   = Invoke-CuppyMsiInstall $rebuild (Join-Path $logs 'same-product.log')

	if ( $code -ne 0 -or $before -eq $installer.ProductInfo( $latest.Code, 'PackageCode' ) ) {
		throw "The setup EXE's MSI command failed to recache a rebuild of the same product ($code)."
	}

	Remove-Item -LiteralPath $icon
	Invoke-TestMsi '/fp' $latest.Code 'repair'

	if ( (Get-FileHash -LiteralPath $icon).Hash -ne $hash ) { throw 'Repair did not restore the icon.' }

	foreach ( $name in $taskNames ) {
		if ( -not (Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue) ) {
			throw "Upgrade or repair removed task $name."
		}
	}

	if ( (Get-ItemPropertyValue -LiteralPath $run -Name Cuppy) -cne $command ) {
		throw 'Upgrade or repair lost the single Cuppy startup command.'
	}

	Invoke-TestMsi '/x' $latest.Code 'uninstall'

	if ( Get-ItemProperty -LiteralPath $run -Name Cuppy -ErrorAction SilentlyContinue ) {
		throw 'Uninstall left the startup command.'
	}

	foreach ( $name in $taskNames ) {
		if ( Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue ) {
			throw "Uninstall left task $name."
		}
	}

	foreach ( $path in @($root, $marker, (Join-Path $menu 'Cuppy.lnk'), (Join-Path $menu 'Set up Cuppy.lnk')) ) {
		if ( Test-Path -LiteralPath $path ) { throw "Uninstall left $path." }
	}

	Write-Output "PASS Windows Installer lifecycle. Logs in $logs"
} finally {
	foreach ( $product in $products ) {
		if ( $installer.ProductState( $product.Code ) -eq 5 ) { Invoke-TestMsi '/x' $product.Code 'cleanup' }
	}
}
