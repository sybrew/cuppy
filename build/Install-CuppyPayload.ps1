# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# These functions are embedded in the EXE. The launcher appends one call with
# its verified MSI path, the launching user's SID, and an optional log path.
function Test-CuppyBootstrapPath {
	param([string] $Path)

	$item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop

	if ( $item.Attributes -band [IO.FileAttributes]::ReparsePoint ) { return $false }

	$acl     = Get-Acl -LiteralPath $Path -ErrorAction Stop
	$trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')

	if ( $acl.GetOwner( [Security.Principal.SecurityIdentifier] ).Value -notin $trusted ) {
		return $false
	}

	foreach ( $rule in $acl.GetAccessRules( $true, $true, [Security.Principal.SecurityIdentifier] ) ) {
		if ( $rule.AccessControlType -ne 'Allow' -or
			($rule.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) ) {
			continue
		}

		if ( ([int64] $rule.FileSystemRights -band 0x500d0156) -and $rule.IdentityReference.Value -notin $trusted ) {
			return $false
		}
	}

	return $true
}

function Write-CuppyActivationError {
	param([string] $Log, [string] $Message)

	if ( -not $Log -or -not [IO.File]::Exists( $Log ) ) { return }

	try {
		$reader = [IO.StreamReader]::new( $Log, $true )

		try {
			[void] $reader.Peek()
			$encoding = $reader.CurrentEncoding
		} finally {
			$reader.Dispose()
		}

		$detail = ($Message -replace '[\r\n]+', ' ').Trim()
		[IO.File]::AppendAllText(
			$Log,
			[Environment]::NewLine + 'Cuppy account setup: ' + $detail + [Environment]::NewLine,
			$encoding
		)
	} catch { }
}

function Get-CuppyMsiArguments {
	param([string] $Package, [string] $Log)

	# Only an identical build uses repair mode. A rebuild has a new ProductCode
	# and replaces the previous installation through the MSI upgrade table.
	$arguments = '/i "' + $Package + '" /passive /norestart'
	$installer = New-Object -ComObject WindowsInstaller.Installer
	$database  = $installer.OpenDatabase( $Package, 0 )

	try {
		$view = $database.OpenView( "SELECT ``Value`` FROM ``Property`` WHERE ``Property``='ProductCode'" )

		try {
			[void] $view.Execute()
			$product = $view.Fetch().StringData( 1 )
		} finally {
			[void] $view.Close()
			[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $view )
		}

		if ( $installer.ProductState( $product ) -eq 5 ) {
			$arguments += ' REINSTALL=ALL REINSTALLMODE=vamus'
		}
	} finally {
		[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $database )
		[void] [Runtime.InteropServices.Marshal]::FinalReleaseComObject( $installer )
	}

	if ( $Log ) { $arguments += ' /Liwear "' + $Log + '"' }

	return $arguments
}

function Invoke-CuppyMsiInstall {
	param([string] $Package, [string] $Log)

	$start                  = [Diagnostics.ProcessStartInfo]::new()
	$start.FileName         = [IO.Path]::Combine( [Environment]::SystemDirectory, 'msiexec.exe' )
	$start.WorkingDirectory = [Environment]::SystemDirectory
	$start.UseShellExecute  = $false
	$start.CreateNoWindow   = $true
	$start.Arguments        = Get-CuppyMsiArguments $Package $Log

	$msi = [Diagnostics.Process]::Start( $start )

	try {
		$msi.WaitForExit()

		return $msi.ExitCode
	} finally {
		$msi.Dispose()
	}
}

function Start-CuppyInstalledAccount {
	param([string] $Sid)

	$programFiles = [Environment]::GetFolderPath( 'ProgramFiles' )
	$root         = [IO.Path]::Combine( $programFiles, 'Cuppy' )
	$script       = [IO.Path]::Combine( $root, 'Setup.ps1' )
	$registered   = [Microsoft.Win32.Registry]::GetValue( 'HKEY_LOCAL_MACHINE\SOFTWARE\Cuppy', 'PackageRoot', '' )

	if ( -not $registered -or $registered.TrimEnd( '\' ) -ne $root ) {
		throw 'Windows Installer did not register the Cuppy installation folder.'
	}

	foreach ( $path in @($programFiles, $root, $script) ) {
		if ( -not (Test-CuppyBootstrapPath $path) ) {
			throw "Cuppy setup requires protected installed files at $path."
		}
	}

	# Setup throws on a failed registration or an unconfirmed first reading.
	& $script -ExpectedUser $Sid | Out-Null
}

function Get-CuppyBootstrapPrincipal {

	$identity = [Security.Principal.WindowsIdentity]::GetCurrent()

	return @{
		Sid      = $identity.User.Value
		Elevated = ([Security.Principal.WindowsPrincipal]::new( $identity )).IsInRole(
			[Security.Principal.WindowsBuiltInRole]::Administrator
		)
	}
}

function Invoke-CuppyInteractiveInstall {
	param([string] $Package, [string] $ExpectedUser, [string] $Log)

	$ErrorActionPreference = 'Stop'
	$principal             = Get-CuppyBootstrapPrincipal

	if ( $principal.Sid -ne $ExpectedUser ) { return 60001 }

	if ( -not $principal.Elevated ) { return 740 }

	$code = Invoke-CuppyMsiInstall $Package $Log

	if ( $code -notin 0, 3010 ) { return $code }

	try {
		Start-CuppyInstalledAccount $ExpectedUser
	} catch {
		Write-CuppyActivationError $Log $_.Exception.Message

		if ( $code -eq 3010 ) { return 60003 }

		return 60002
	}

	return $code
}
