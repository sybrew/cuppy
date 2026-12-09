# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Install, upgrade, repair and remove the actual MSI on an empty test machine.
[CmdletBinding()]
param(
	[Parameter(Mandatory)][string] $MsiPath,
	[Parameter(Mandatory)][string] $SameVersionMsiPath,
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

foreach ( $path in @($OlderMsiPath, $SameVersionMsiPath, $MsiPath) ) {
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

	$summary = $db.SummaryInformation( 0 )

	try {
		$products += [pscustomobject]@{
			Path    = $file.FullName
			Code    = $fields.ProductCode
			Package = $summary.Property( 9 )
			Version = [version]$fields.ProductVersion
		}
	} finally {
		[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $summary )
		[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $db )
	}
}

$latest = $products[-1]

if ( $products[-2].Version -ne $latest.Version -or
	($OlderMsiPath -and $products[0].Version -ge $latest.Version) ) {
	throw 'Expected an optional older version and two builds of the release version.'
}

if ( @($products.Code | Select-Object -Unique).Count -ne $products.Count -or
	@($products.Package | Select-Object -Unique).Count -ne $products.Count ) {
	throw 'Each build must have distinct product and package codes.'
}

$logs = Join-Path ([IO.Path]::GetTempPath()) ('CuppyMsiTest-' + [guid]::NewGuid().ToString( 'N' ))
[void] [IO.Directory]::CreateDirectory( $logs )

function Assert-CuppyMsiSuccess {
	param([int] $Code, [string] $Step, [string] $Log)

	if ( $Code -eq 0 ) { return }

	# Keep the failing action and MSI error numbers in the job log without
	# publishing the machine paths and properties from a full installer log.
	if ( [IO.File]::Exists( $Log ) ) {
		$details = foreach ( $line in [IO.File]::ReadLines( $Log ) ) {
			if ( $line -match 'Action ended [\d:]+: [\w.]+\. Return value 3\.|\bError \d{3,5}\b|SECUREREPAIR: SecureRepair Failed|Note: 1: 1316' ) {
				$Matches[0]
			}
		}

		foreach ( $detail in ($details | Select-Object -Unique -First 10) ) { Write-Warning $detail }
	}

	throw "Windows Installer failed at $Step ($Code). See $Log."
}

function Invoke-TestMsi {
	param([string] $Action, [string] $Package, [string] $Step)

	$log      = Join-Path $logs "$Step.log"
	$argsText = "$Action `"$Package`" /qn /norestart /l*v `"$log`""
	$exe      = Join-Path ([Environment]::SystemDirectory) 'msiexec.exe'
	$p        = Start-Process -FilePath $exe -ArgumentList $argsText -WindowStyle Hidden -PassThru -Wait

	Assert-CuppyMsiSuccess $p.ExitCode $Step $log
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

		if ( $installer.ProductState( $product.Code ) -ne 5 -or
			$installer.ProductInfo( $product.Code, 'PackageCode' ) -ne $product.Package ) {
			throw 'Windows Installer did not register the expected product and package.'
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

	# Reinstall the exact download from a separate cache, as setup would
	# after a standalone MSI install. Require it to restore a missing file.
	$cached = Join-Path $logs ([IO.Path]::GetFileName( $latest.Path ))
	[IO.File]::Copy( $latest.Path, $cached )
	$log  = Join-Path $logs 'same-product.log'
	$icon = Join-Path $root 'assets\Cuppy.ico'
	$hash = (Get-FileHash -LiteralPath $icon).Hash
	Remove-Item -LiteralPath $icon
	$code = Invoke-CuppyMsiInstall $cached $log
	Assert-CuppyMsiSuccess $code 'same-product reinstall' $log

	if ( $installer.ProductInfo( $latest.Code, 'PackageCode' ) -ne $latest.Package -or
		(Get-FileHash -LiteralPath $icon).Hash -ne $hash ) {
		throw 'Reinstalling the same package did not restore the icon and retain the release package code.'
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
