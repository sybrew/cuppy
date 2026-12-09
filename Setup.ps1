# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

[CmdletBinding()]
param(
	[switch] $Uninstall,
	[switch] $ReportErrors,
	[ValidatePattern('^S-1-[0-9-]+$')][string] $ExpectedUser,
	[ValidateSet('PortableInstall', 'PortableRemove', 'MsiInstall')][string] $UserRegistration
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

# Elevated setup and its scheduled tasks use Windows' own PowerShell modules.
$env:PSModulePath = "$PSHOME\Modules"

function Get-CuppyRuntimeFiles {

	@(
		'Cuppy.exe', 'Setup.ps1', 'Setup.cmd', 'LICENSE', 'Cuppy.ps1', 'CuppyReader.ps1', 'assets\Cuppy.ico',
		'app\Cuppy.Parser.ps1', 'app\Cuppy.History.ps1', 'app\Cuppy.LegacyTask.ps1', 'app\Cuppy.Ui.ps1',
		'windows\Cuppy.Support.cs', 'windows\Cuppy.BlockerWindow.cs'
	)
}

function Get-CuppyTaskSpec {
	param([string] $Root, [string] $Sid, [bool] $Reader)

	$base = if ( $Reader ) { 'CuppyReader' } else { 'Cuppy' }
	$role = if ( $Reader ) { 'reader' } else { 'tray' }

	@{
		Name        = "$base-$Sid"
		Level       = if ( $Reader ) { 'Highest' } else { 'Limited' }
		Description = "Cuppy display-hold $role"
		Arguments   = if ( $Reader ) { '--reader' } else { '--tray' }
		Execute     = Join-Path $Root 'Cuppy.exe'
		Directory   = $Root
	}
}

function ConvertTo-CuppySid {
	param([string] $Account)

	try {
		if ( $Account -match '^S-1-' ) {
			return ([Security.Principal.SecurityIdentifier]::new( $Account )).Value
		}

		return ([Security.Principal.NTAccount]::new( $Account )).Translate( [Security.Principal.SecurityIdentifier] ).Value
	} catch {
		return ''
	}
}

function Test-CuppyTaskMatch {
	param($Task, $Spec, [string] $Sid, [switch] $AllowLegacy)

	if ( -not $Task -or $Task.TaskPath -ne '\' -or $Task.TaskName -ne $Spec.Name -or
		$Task.Description -cne $Spec.Description -or @($Task.Actions).Count -ne 1 -or
		(ConvertTo-CuppySid $Task.Principal.UserId) -ne $Sid ) {
		return $false
	}

	$action = $Task.Actions[0]

	if ( $action.WorkingDirectory -ne $Spec.Directory ) { return $false }

	if ( $action.Execute -eq $Spec.Execute -and $action.Arguments -ceq $Spec.Arguments ) {
		return $true
	}

	if ( -not $AllowLegacy ) { return $false }

	# 0.1.x registered PowerShell itself for the same account and install root.
	$hostPath = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
	$file     = if ( $Spec.Arguments -ceq '--reader' ) { 'CuppyReader.ps1' } else { 'Cuppy.ps1' }
	$oldArgs  = '-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' +
		(Join-Path $Spec.Directory $file) + '"'

	return ($action.Execute -eq $hostPath -and $action.Arguments -eq $oldArgs)
}

function Stop-CuppyAccountTask {
	param($Spec, [string] $Sid)

	$task = Get-ScheduledTask -TaskPath '\' -TaskName $Spec.Name -ErrorAction SilentlyContinue

	if ( -not $task ) { return }

	if ( -not (Test-CuppyTaskMatch $task $Spec $Sid -AllowLegacy) ) {
		throw "Setup has preserved the unrecognized task $($Spec.Name)."
	}

	if ( $task.State -notin @('Running', 'Queued') ) { return }

	Stop-ScheduledTask -TaskPath '\' -TaskName $Spec.Name -ErrorAction Stop

	# Stopping a task is asynchronous. Let the old process release its
	# single-instance mutex before a repair starts the replacement.
	$clock = [Diagnostics.Stopwatch]::StartNew()

	do {
		$task = Get-ScheduledTask -TaskPath '\' -TaskName $Spec.Name -ErrorAction Stop

		if ( $task.State -notin @('Running', 'Queued') ) { return }

		Start-Sleep -Milliseconds 200
	} while ( $clock.Elapsed.TotalSeconds -lt 20 )

	throw "The previous $($Spec.Name) task is still stopping. Run Set up Cuppy again."
}

function Test-CuppyMonitoringSignal {
	param([string] $Sid)

	[Threading.EventWaitHandle] $signal = $null
	$name   = 'Local\Cuppy-Monitoring-' + $Sid
	$rights = [Security.AccessControl.EventWaitHandleRights]::Synchronize

	if ( -not [Threading.EventWaitHandle]::TryOpenExisting( $name, $rights, [ref] $signal ) ) {
		return $false
	}

	try {
		return $signal.WaitOne( 0 )
	} finally {
		$signal.Dispose()
	}
}

function Wait-CuppyMonitoring {
	param([object[]] $Specs, [string] $Sid, [int] $TimeoutMilliseconds = 45000)

	# The unelevated tray owns this session-local event. It is signaled only
	# after the tray has displayed a current reading, including an empty one.
	$clock = [Diagnostics.Stopwatch]::StartNew()

	do {
		$states = foreach ( $spec in $Specs ) {
			$task = Get-ScheduledTask -TaskPath '\' -TaskName $spec.Name -ErrorAction Stop

			if ( -not (Test-CuppyTaskMatch $task $spec $Sid) ) {
				throw "The registration for $($spec.Name) changed during startup."
			}

			[string] $task.State
		}

		if ( @($states | Where-Object { $_ -ne 'Running' }).Count -eq 0 -and (Test-CuppyMonitoringSignal $Sid) ) {
			return
		}

		if ( $clock.ElapsedMilliseconds -ge $TimeoutMilliseconds ) { break }

		Start-Sleep -Milliseconds 350
	} while ( $true )

	throw (
		"Cuppy has not confirmed a current display reading in this session. Tray: {0}. Reader: {1}. Check powercfg /requests in an administrator terminal, then run Set up Cuppy again." -f
		$states[0], $states[1]
	)
}

function Assert-CuppyProtectedPath {
	param([string] $Path)

	$item = Get-Item -LiteralPath $Path -Force

	if ( $item.Attributes -band [IO.FileAttributes]::ReparsePoint ) {
		throw "Setup cannot use a link or junction: $Path"
	}

	$acl     = Get-Acl -LiteralPath $Path
	$trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')

	if ( $acl.GetOwner( [Security.Principal.SecurityIdentifier] ).Value -notin $trusted ) {
		throw "The owner of $Path must be Administrators, SYSTEM or TrustedInstaller."
	}

	# Includes changing the ACL or owner, creating/replacing/deleting content
	# and GENERIC_WRITE / GENERIC_ALL. CREATOR OWNER templates are checked on
	# the actual child after creation, where Windows substitutes its owner.
	foreach ( $ace in $acl.GetAccessRules( $true, $true, [Security.Principal.SecurityIdentifier] ) ) {
		if ( $ace.AccessControlType -ne 'Allow' ) { continue }

		if ( $ace.IdentityReference.Value -eq 'S-1-3-0' -and
			($ace.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) ) {
			continue
		}

		if ( $ace.IdentityReference.Value -notin $trusted -and ([int64] $ace.FileSystemRights -band 0x500D0156) ) {
			throw "A non-administrator can modify $Path. Restore a protected Program Files location before continuing."
		}
	}
}

function Get-CuppyPortableMarker {
	param([string] $Sid)

	"Cuppy portable installation v1 $Sid"
}

function New-CuppyProtectedDirectory {
	param([string] $Path)

	$security = [Security.AccessControl.DirectorySecurity]::new()
	$security.SetSecurityDescriptorSddlForm( 'O:BAD:P(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)(A;OICI;0x1200a9;;;BU)' )
	[void] [IO.Directory]::CreateDirectory( $Path, $security )
	Assert-CuppyProtectedPath $Path
}

function Write-CuppyProtectedBytes {
	param([string] $Path, [byte[]] $Bytes)

	if ( [IO.File]::Exists( $Path ) ) {
		Assert-CuppyProtectedPath $Path
		$sha    = [Security.Cryptography.SHA256]::Create()
		$source = [IO.File]::OpenRead( $Path )

		try {
			# Repair may have been launched from an installed copy of Cuppy.exe.
			if ( [BitConverter]::ToString( $sha.ComputeHash( $source ) ) -ceq [BitConverter]::ToString( $sha.ComputeHash( $Bytes ) ) ) {
				return
			}
		} finally {
			$source.Dispose()
			$sha.Dispose()
		}
	}

	$security = [Security.AccessControl.FileSecurity]::new()
	$security.SetSecurityDescriptorSddlForm( 'O:BAD:P(A;;FA;;;BA)(A;;FA;;;SY)(A;;0x1200a9;;;BU)' )
	$stream = [IO.File]::Create( $Path, 4096, [IO.FileOptions]::None, $security )

	try {
		$stream.Write( $Bytes, 0, $Bytes.Length )
	} finally {
		$stream.Dispose()
	}
	Assert-CuppyProtectedPath $Path
}

function Initialize-CuppyProtectedRuntime {
	param(
		[string] $Source,
		[string] $Root,
		[string] $ProgramFiles,
		[string] $Sid,
		[bool] $Portable,
		[bool] $Remove
	)

	Assert-CuppyProtectedPath $ProgramFiles
	$paths  = if ( $Portable ) { @((Join-Path $ProgramFiles 'Cuppy Portable'), $Root) } else { @($Root) }
	$marker = Join-Path $Root 'portable.install'

	foreach ( $path in $paths ) {
		if ( -not [IO.Directory]::Exists( $path ) ) {
			if ( $Remove -or -not $Portable ) {
				throw "Installation directory does not exist: $path"
			}

			New-CuppyProtectedDirectory $path
		}

		Assert-CuppyProtectedPath $path
	}

	if ( $Portable ) {
		if ( Test-Path -LiteralPath $marker ) {
			Assert-CuppyProtectedPath $marker

			if ( [IO.File]::ReadAllText( $marker ) -cne (Get-CuppyPortableMarker $Sid) ) {
				throw "Unrecognized installation marker in $Root."
			}
		} elseif ( $Remove -or @([IO.Directory]::EnumerateFileSystemEntries( $Root )).Count -gt 0 ) {
			throw "Setup will not change an unrecognized folder: $Root"
		}
	}

	foreach ( $dir in 'app', 'windows', 'assets' ) {
		$path = Join-Path $Root $dir

		if ( [IO.Directory]::Exists( $path ) ) {
			Assert-CuppyProtectedPath $path
		} elseif ( -not $Remove -and $Portable ) {
			New-CuppyProtectedDirectory $path
		} elseif ( -not $Remove ) {
			throw "MSI payload is incomplete: $path"
		}
	}

	$payload = @{}

	foreach ( $name in Get-CuppyRuntimeFiles ) {
		$target = Join-Path $Root $name

		if ( Test-Path -LiteralPath $target ) {
			Assert-CuppyProtectedPath $target
		} elseif ( -not $Portable -and -not $Remove ) {
			throw "Repair Cuppy in Installed apps. Missing $name."
		}

		if ( $Portable -and -not $Remove -and $Source -ne $Root ) {
			$payload[$name] = [IO.File]::ReadAllBytes( (Join-Path $Source $name) )
		}
	}

	if ( $Portable -and -not $Remove ) {
		# Only allowlisted bytes cross into the install location. Never import
		# source ACLs or copy archive-provided subdirectories or links.
		Write-CuppyProtectedBytes $marker ([Text.Encoding]::ASCII.GetBytes( (Get-CuppyPortableMarker $Sid) ))

		foreach ( $name in $payload.Keys ) {
			$target = Join-Path $Root $name
			Write-CuppyProtectedBytes $target $payload[$name]
		}
	}
}

function Remove-CuppyPortableFiles {
	param([string] $Root, [string] $ProgramFiles, [string] $Sid)

	$expected = Join-Path (Join-Path $ProgramFiles 'Cuppy Portable') $Sid

	if ( [IO.Path]::GetFullPath( $Root ) -ne $expected -or
		[IO.File]::ReadAllText( (Join-Path $Root 'portable.install') ) -cne (Get-CuppyPortableMarker $Sid) ) {
		throw 'Portable cleanup requires the exact marked installation folder for this account.'
	}

	foreach ( $name in @((Get-CuppyRuntimeFiles)) + @('portable.install') ) {
		$file = Join-Path $expected $name

		if ( $name -eq 'Cuppy.exe' ) {
			# The GUI uninstall bootstrap exits as soon as it starts this
			# hidden worker. Allow its mapped executable to close.
			$clock = [Diagnostics.Stopwatch]::StartNew()

			do {
				try {
					[IO.File]::Delete( $file )
					break
				} catch [IO.IOException] {
					if ( $clock.Elapsed.TotalSeconds -ge 5 ) { throw }
					Start-Sleep -Milliseconds 150
				} catch [UnauthorizedAccessException] {
					if ( $clock.Elapsed.TotalSeconds -ge 5 ) { throw }
					Start-Sleep -Milliseconds 150
				}
			} while ( $true )
		} else {
			[IO.File]::Delete( $file )
		}
	}

	foreach ( $dir in @(
		(Join-Path $expected 'app'),
		(Join-Path $expected 'windows'),
		(Join-Path $expected 'assets'),
		$expected,
		(Split-Path -Parent $expected)
	) ) {
		if ( [IO.Directory]::Exists( $dir ) -and @([IO.Directory]::EnumerateFileSystemEntries( $dir )).Count -eq 0 ) {
			[IO.Directory]::Delete( $dir, $false )
		}
	}
}

function Set-CuppyStartup {
	param([string] $Mode, [string] $Launcher)

	# Explorer owns the Startup apps toggle. Leave its approval state alone,
	# including when repairing an installation the user disabled at sign-in.
	$key     = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
	$command = '"' + $Launcher + '" --startup'
	$entry   = Get-ItemProperty -LiteralPath $key -Name Cuppy -ErrorAction SilentlyContinue
	$current = if ( $entry ) { $entry.Cuppy }

	if ( $Mode -eq 'PortableRemove' ) {
		if ( $current -eq $command ) {
			Remove-ItemProperty -LiteralPath $key -Name Cuppy
		}

		return
	}

	if ( $current -eq $command ) { return }

	if ( $null -ne $current ) {
		# MSI removal cannot clear the Run entry of a signed-out account.
		# Reuse only that exact registration after the machine install is gone.
		$msiLauncher = Join-Path ([Environment]::GetFolderPath( 'ProgramFiles' )) 'Cuppy\Cuppy.exe'

		if ( $Mode -eq 'PortableInstall' -and $current -is [string] -and
			$current -ceq ('"' + $msiLauncher + '" --startup') -and
			(Get-Item -LiteralPath $key).GetValueKind( 'Cuppy' ) -eq [Microsoft.Win32.RegistryValueKind]::String -and
			-not (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Cuppy') -and -not (Test-Path -LiteralPath $msiLauncher) ) {
			Set-ItemProperty -LiteralPath $key -Name Cuppy -Value $command

			return
		}

		throw 'Another Startup apps entry already uses the name Cuppy.'
	}

	if ( -not (Test-Path -LiteralPath $key) ) {
		New-Item -Path $key | Out-Null
	}

	New-ItemProperty -LiteralPath $key -Name Cuppy -PropertyType String -Value $command | Out-Null
}

function Set-CuppyUserRegistration {
	param(
		[string] $Mode,
		[string] $Root,
		[string] $PowerShell,
		[string] $Programs = [Environment]::GetFolderPath( 'Programs' )
	)

	$shell        = New-Object -ComObject WScript.Shell
	$key          = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\CuppyPortable'
	$launcher     = Join-Path $Root 'Cuppy.exe'
	$oldArguments = '-NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' +
		(Join-Path $Root 'Cuppy.ps1') + '" -Open'
	$description  = 'Cuppy display-hold tray'
	$linkPath     = Join-Path $Programs 'Cuppy.lnk'
	Set-CuppyStartup $Mode $launcher

	# Remove only the original Cuppy shortcut that launched the VBScript.
	if ( [IO.File]::Exists( $linkPath ) ) {
		$old = $shell.CreateShortcut( $linkPath )

		if ( $old.Description -eq $description -and
			$old.TargetPath -eq (Join-Path ([Environment]::SystemDirectory) 'wscript.exe') -and $old.WorkingDirectory -and
			$old.Arguments -eq ('"' + (Join-Path $old.WorkingDirectory 'Cuppy.vbs') + '"') ) {
			[IO.File]::Delete( $linkPath )
		}
	}

	if ( $Mode -eq 'MsiInstall' ) { return }

	$link     = $shell.CreateShortcut( $linkPath )
	$exists   = [IO.File]::Exists( $linkPath )
	$ownsLink = $exists -and $link.Description -eq $description -and $link.WorkingDirectory -eq $Root -and (
		($link.TargetPath -eq $launcher -and -not $link.Arguments) -or
		($link.TargetPath -eq $PowerShell -and $link.Arguments -eq $oldArguments))

	if ( $Mode -eq 'PortableRemove' ) {
		if ( $ownsLink ) { [IO.File]::Delete( $linkPath ) }

		if ( (Get-ItemPropertyValue -LiteralPath $key -Name InstallLocation -ErrorAction SilentlyContinue) -eq $Root ) {
			Remove-Item -LiteralPath $key
		}

		return
	}

	if ( $exists -and -not $ownsLink ) {
		throw "Another Start shortcut already uses $linkPath."
	}

	$link.TargetPath       = $launcher
	$link.Arguments        = ''
	$link.WorkingDirectory = $Root
	$link.WindowStyle      = 1
	$link.IconLocation     = (Join-Path $Root 'assets\Cuppy.ico') + ',0'
	$link.Description      = $description
	$link.Save()

	if ( Test-Path -LiteralPath $key ) {
		if ( (Get-ItemPropertyValue -LiteralPath $key -Name InstallLocation -ErrorAction SilentlyContinue) -ne $Root ) {
			throw 'Another Apps registration uses CuppyPortable.'
		}
	} else {
		New-Item -Path $key -Force | Out-Null
	}

	$values = @{
		DisplayName     = 'Cuppy (portable setup)'
		Publisher       = 'Sybre Waaijer, CyberWire B.V.'
		InstallLocation = $Root
		DisplayIcon     = (Join-Path $Root 'assets\Cuppy.ico')
		DisplayVersion  = [Diagnostics.FileVersionInfo]::GetVersionInfo( $launcher ).ProductVersion
		UninstallString = '"' + $launcher + '" --uninstall'
	}

	foreach ( $k in $values.Keys ) {
		New-ItemProperty -LiteralPath $key -Name $k -Value $values[$k] -PropertyType String -Force | Out-Null
	}

	foreach ( $k in 'NoModify', 'NoRepair' ) {
		New-ItemProperty -LiteralPath $key -Name $k -Value 1 -PropertyType DWord -Force | Out-Null
	}
}

function Invoke-CuppyLimitedRegistration {
	param([string] $Mode, [string] $Root, [string] $PowerShell, [string] $Sid)

	# Never write an elevated shortcut or follow directory links in a user's profile.
	$name      = 'CuppySetup-' + [Guid]::NewGuid().ToString()
	$action    = New-ScheduledTaskAction -Execute (Join-Path $Root 'Cuppy.exe') `
		-Argument ("--profile " + $Mode) -WorkingDirectory $Root
	$principal = New-ScheduledTaskPrincipal -UserId $Sid -LogonType Interactive -RunLevel Limited
	$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
		-ExecutionTimeLimit ([TimeSpan]::FromMinutes( 2 ))
	Register-ScheduledTask -TaskPath '\' -TaskName $name -Action $action `
		-Principal $principal -Settings $settings | Out-Null

	try {
		Start-ScheduledTask -TaskPath '\' -TaskName $name
		$until = [DateTime]::UtcNow.AddSeconds( 35 )

		do {
			Start-Sleep -Milliseconds 250
			$info = Get-ScheduledTaskInfo -TaskPath '\' -TaskName $name
			$task = Get-ScheduledTask -TaskPath '\' -TaskName $name

			if ( $info.LastRunTime.Year -gt 2000 -and $task.State -notin @('Queued', 'Running') -and
				$info.LastTaskResult -ne 0x41303 ) {
				if ( $info.LastTaskResult -ne 0 ) {
					throw "Cuppy could not complete account registration or startup (exit $($info.LastTaskResult))."
				}

				return
			}
		} while ( [DateTime]::UtcNow -lt $until )

		throw 'Timed out configuring the signed-in user. Run setup in an interactive session.'
	} finally {
		Unregister-ScheduledTask -TaskPath '\' -TaskName $name -Confirm:$false
	}
}

function Remove-CuppyLegacyTasks {
	param([string] $Sid)

	$system     = [Environment]::SystemDirectory
	$powershell = Join-Path $system 'WindowsPowerShell\v1.0\powershell.exe'

	foreach ( $suffix in '', 'Reader' ) {
		$name = 'Cuppy' + $suffix
		$role = if ( $suffix ) { 'reader' } else { 'tray' }
		$task = Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction SilentlyContinue

		if ( -not $task -or $task.Description -cne "Cuppy display-hold $role" -or @($task.Actions).Count -ne 1 -or
			(ConvertTo-CuppySid $task.Principal.UserId) -ne $Sid ) {
			continue
		}

		$action = $task.Actions[0]

		if ( $action.Execute -ne (Join-Path $system 'wscript.exe') -or -not $action.WorkingDirectory -or
			$action.Arguments -ne ('"' + (Join-Path $action.WorkingDirectory "$name.vbs") + '"') ) {
			continue
		}

		if ( $task.State -in @('Queued', 'Running') ) {
			Stop-ScheduledTask -TaskPath '\' -TaskName $name
		}
		Unregister-ScheduledTask -TaskPath '\' -TaskName $name -Confirm:$false

		# The old WScript action detached a PowerShell process. Match the
		# entire legacy command and owning SID, never a path substring.
		$legacyTail = ' -NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $action.WorkingDirectory "$name.ps1") + '"'

		foreach ( $proc in Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" ) {
			if ( $proc.ExecutablePath -ne $powershell -or $proc.CommandLine -notin @(
				"powershell.exe$legacyTail",
				('"' + $powershell + '"' + $legacyTail),
				($powershell + $legacyTail)
			) ) {
				continue
			}

			if ( (Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid).Sid -eq $Sid ) {
				[void] (Invoke-CimMethod -InputObject $proc -MethodName Terminate)
			}
		}
	}
}

function Register-CuppyWorker {
	param($Spec, [string] $Sid, $Folder)

	# Only the per-user Run entry starts Cuppy at sign-in. Neither worker has
	# an independent trigger, so the Windows switch applies to both.
	$action    = New-ScheduledTaskAction -Execute $Spec.Execute -Argument $Spec.Arguments -WorkingDirectory $Spec.Directory
	$principal = New-ScheduledTaskPrincipal -UserId $Sid -LogonType Interactive -RunLevel $Spec.Level
	$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
		-ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
	Register-ScheduledTask -TaskPath '\' -TaskName $Spec.Name -Action $action -Description $Spec.Description `
		-Principal $principal -Settings $settings -Force | Out-Null

	# The limited launcher may read and run these fixed actions. Only SYSTEM
	# and administrators can change the tasks, including the elevated reader.
	$task = $Folder.GetTask( $Spec.Name )
	$task.SetSecurityDescriptor( "D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FRFX;;;$Sid)", 0x10 )

	if ( $task.Definition.Triggers.Count -ne 0 ) {
		throw "The $($Spec.Name) task must start only on demand."
	}
}

function Invoke-CuppySetup {

	$id         = [Security.Principal.WindowsIdentity]::GetCurrent()
	$sid        = $id.User.Value
	$admin      = ([Security.Principal.WindowsPrincipal]::new( $id )).IsInRole(
		[Security.Principal.WindowsBuiltInRole]::Administrator
	)
	$source     = [IO.Path]::GetFullPath( $PSScriptRoot ).TrimEnd( '\' )
	$powerShell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'

	if ( -not [Environment]::Is64BitProcess ) {
		throw 'Run Setup.cmd or use 64-bit Windows PowerShell.'
	}

	if ( $ExpectedUser -and $ExpectedUser -ne $sid ) {
		throw 'Use the same signed-in administrator account to approve setup. No registration was changed.'
	}

	if ( $UserRegistration ) {
		if ( $admin ) {
			throw 'The profile registration step requires the limited interactive account.'
		}

		Set-CuppyUserRegistration $UserRegistration $source $powerShell

		if ( $UserRegistration -ne 'PortableRemove' ) {
			# Exercise the exact sign-in command with the user's limited token.
			# Task Scheduler owns both workers after this short-lived process exits.
			$startup = [Diagnostics.Process]::Start( (Join-Path $source 'Cuppy.exe'), '--startup' )

			try {
				$startup.WaitForExit()

				if ( $startup.ExitCode -ne 0 ) { throw 'Cuppy could not start both tasks.' }
			} finally {
				$startup.Dispose()
			}
		}

		return
	}

	if ( -not $admin ) {
		$argsText = if ( $Uninstall ) { '--uninstall' } else { '--setup' }
		$proc     = Start-Process -FilePath (Join-Path $source 'Cuppy.exe') -Wait -PassThru -ArgumentList $argsText

		if ( $proc.ExitCode -ne 0 ) {
			throw "Cuppy setup did not finish (exit $($proc.ExitCode))."
		}

		return
	}

	$programFiles = [Environment]::GetFolderPath( 'ProgramFiles' )
	$msiRoot      = Join-Path $programFiles 'Cuppy'
	$portableRoot = Join-Path (Join-Path $programFiles 'Cuppy Portable') $sid
	$marker       = [string](Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\Cuppy' -Name PackageRoot -ErrorAction SilentlyContinue)
	$msi          = $marker.TrimEnd( '\' ) -eq $msiRoot -and $source -eq $msiRoot

	if ( $msi -and $Uninstall ) {
		throw 'Remove the Windows Installer package from Installed apps or through msiexec /x.'
	}

	if ( -not $msi -and -not $Uninstall -and $marker ) {
		throw 'The MSI is already installed. Choose Set up Cuppy from Start.'
	}

	if ( $msi -and (Test-Path -LiteralPath (Join-Path $portableRoot 'portable.install')) ) {
		throw 'Uninstall Cuppy (portable setup) from Installed apps for this account, then run Set up Cuppy again.'
	}

	$root  = if ( $msi ) { $msiRoot } else { $portableRoot }
	$specs = @((Get-CuppyTaskSpec $root $sid $false), (Get-CuppyTaskSpec $root $sid $true))

	foreach ( $spec in $specs ) {
		$existing = Get-ScheduledTask -TaskPath '\' -TaskName $spec.Name -ErrorAction SilentlyContinue

		if ( $existing -and -not (Test-CuppyTaskMatch $existing $spec $sid -AllowLegacy) ) {
			throw "Task $($spec.Name) belongs to another installation. Setup has preserved it."
		}
	}

	# Validate all source files before stopping a working installation.
	if ( -not $msi -and -not $Uninstall ) {
		foreach ( $name in Get-CuppyRuntimeFiles ) {
			if ( -not [IO.File]::Exists( (Join-Path $source $name) ) ) {
				throw "Missing $name in the extracted Cuppy project."
			}
		}
	}

	foreach ( $spec in $specs ) {
		Stop-CuppyAccountTask $spec $sid
	}

	Initialize-CuppyProtectedRuntime $source $root $programFiles $sid (-not $msi) ([bool] $Uninstall)

	if ( $Uninstall ) {
		Invoke-CuppyLimitedRegistration 'PortableRemove' $root $powerShell $sid

		foreach ( $spec in $specs ) {
			if ( Get-ScheduledTask -TaskPath '\' -TaskName $spec.Name -ErrorAction SilentlyContinue ) {
				Unregister-ScheduledTask -TaskPath '\' -TaskName $spec.Name -Confirm:$false
			}
		}

		Remove-CuppyPortableFiles $root $programFiles $sid
		Write-Output 'Cuppy was uninstalled for this account. Session history was kept.'

		return
	}

	Remove-CuppyLegacyTasks $sid
	$scheduler = New-Object -ComObject Schedule.Service
	$scheduler.Connect()
	$folder = $scheduler.GetFolder( '\' )

	foreach ( $spec in $specs ) {
		Register-CuppyWorker $spec $sid $folder
	}

	$mode = if ( $msi ) { 'MsiInstall' } else { 'PortableInstall' }
	Invoke-CuppyLimitedRegistration $mode $root $powerShell $sid
	Wait-CuppyMonitoring $specs $sid
	Write-Output 'Cuppy is running. Use Startup apps to control sign-in and double-click the cup to see display blockers.'
}

if ( $MyInvocation.InvocationName -ne '.' ) {
	try {
		Invoke-CuppySetup
	} catch {
		if ( -not $ReportErrors ) { throw }

		Add-Type -AssemblyName System.Windows.Forms
		[void] [Windows.Forms.MessageBox]::Show( $_.Exception.Message, 'Cuppy setup', 'OK', 'Error' )
		exit 1
	}
}
