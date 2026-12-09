# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$script:CaffeinatedRoot = Split-Path -Parent $PSScriptRoot
$script:monitoringReady = $null

function Import-CaffeinatedTypes {

	if ( -not ('Caffeinated.CupIcon' -as [type]) ) {
		Add-Type -Path (Join-Path $script:CaffeinatedRoot 'windows\Cuppy.Support.cs') -ReferencedAssemblies @('System.Drawing')
	}
	[Caffeinated.DisplayAwake]::Prepare()
	Add-Type -AssemblyName System.Drawing
	Add-Type -AssemblyName System.Windows.Forms

	if ( -not ('Caffeinated.BlockerWindow' -as [type]) ) {
		Add-Type -Path (Join-Path $script:CaffeinatedRoot 'windows\Cuppy.BlockerWindow.cs') -ReferencedAssemblies @(
			'System.Drawing', 'System.Windows.Forms'
		)
	}
}

function Get-CaffeinatedThemeMode {

	if ( [Windows.Forms.SystemInformation]::HighContrast ) {
		return 'HighContrast'
	}

	$preference = [Microsoft.Win32.Registry]::GetValue(
		'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize',
		'AppsUseLightTheme',
		1
	)

	if ( $null -ne $preference -and [int] $preference -eq 0 ) {
		return 'Dark'
	}

	return 'Light'
}

function Start-CaffeinatedPipeReader {
	param([string] $PipeName = ('Cuppy-' + [Security.Principal.WindowsIdentity]::GetCurrent().User.Value))

	$script:shared            = [hashtable]::Synchronized( @{ snapshot = $null } )
	$script:pipeHost          = [powershell]::Create()
	$script:pipeHost.Runspace = [runspacefactory]::CreateRunspace()
	$script:pipeHost.Runspace.Open()
	$script:pipeHost.Runspace.SessionStateProxy.SetVariable( 'shared', $script:shared )
	$script:pipeHost.Runspace.SessionStateProxy.SetVariable( 'pipeName', $PipeName )
	[void] $script:pipeHost.AddScript( {
		while ( $true ) {
			$pipe   = $null
			$reader = $null

			try {
				$pipe = [IO.Pipes.NamedPipeClientStream]::new( '.', $pipeName, 'In', 'None', 'Identification' )
				$pipe.Connect( 1000 )
				$reader = New-Object System.IO.StreamReader $pipe
				$text   = $reader.ReadToEnd()

				if ( $text ) {
					$shared.snapshot = $text | ConvertFrom-Json
				}
			} catch {
				# The reader may be starting or reconnecting. Retry on the next poll.
			} finally {
				if ( $reader ) { $reader.Dispose() }

				if ( $pipe ) { $pipe.Dispose() }
			}
			Start-Sleep -Milliseconds 700
		}
	} )
	$script:pipeHandle = $script:pipeHost.BeginInvoke()
}

function Get-CaffeinatedSectionItems {
	param($Snapshot, [string] $Name)

	if ( -not $Snapshot -or -not $Snapshot.sections ) { return }

	foreach ( $item in $Snapshot.sections.$Name ) {
		if ( $null -ne $item ) { $item }
	}
}

function Get-CuppySnapshotState {
	param($Snapshot)

	if ( $null -eq $Snapshot ) { return 'Waiting' }

	if ( -not $Snapshot.ok -or $null -eq $Snapshot.sections.DISPLAY ) { return 'Unavailable' }

	try {
		$age = [DateTimeOffset]::Now - [DateTimeOffset]$Snapshot.taken
	} catch {
		return 'Unavailable'
	}

	# The reader polls every two seconds. Allow a slow poll, then withdraw
	# the previous result if the reader disconnects or stops responding.
	if ( $age.TotalSeconds -gt 10 -or $age.TotalSeconds -lt -10 ) { return 'Unavailable' }

	return 'Current'
}

function Get-CaffeinatedBlankSchedule {
	param([uint32] $IdleMs, [datetime] $Now, [int] $MonitorSeconds, $SaverSeconds)

	$items = @()

	if ( $MonitorSeconds -gt 0 ) {
		$items += [pscustomobject]@{ Label = 'Monitor off'; Seconds = $MonitorSeconds }
	}

	if ( $null -ne $SaverSeconds -and [int] $SaverSeconds -gt 0 ) {
		$items += [pscustomobject]@{ Label = 'Screensaver'; Seconds = [int] $SaverSeconds }
	}

	if ( $items.Count -eq 0 ) {
		return [pscustomobject]@{
			Status = 'The monitor timeout and the screensaver are both off.'
			Tip    = 'The monitor timeout and the screensaver are both off.'
			Menu   = 'No screen timer is set'
		}
	}

	$status = New-Object System.Collections.Generic.List[string]

	foreach ( $item in @($items | Sort-Object Seconds) ) {
		$due = [int64] $item.Seconds * 1000

		if ( [int64] $IdleMs -ge $due ) {
			[void] $status.Add( $item.Label + ' is due now' )
			continue
		}

		$at    = $Now.AddMilliseconds( $due - [int64] $IdleMs )
		$clock = if ( $at.Date -eq $Now.Date ) { $at.ToString( 'HH:mm' ) } else { $at.ToString( 'ddd HH:mm' ) }
		[void] $status.Add( ('{0} at {1}' -f $item.Label, $clock) )
	}
	$sentence = ($status -join '. ') + '.'
	$hover    = $sentence

	if ( $hover.Length -gt 63 ) { $hover = $hover.Substring( 0, 63 ) }

	return [pscustomobject]@{
		Status = ($status -join '. ') + '.'
		Tip    = $hover
		Menu   = ($status -join '. ') + '.'
	}
}

function Get-CaffeinatedScreenTimeouts {

	$now = Get-Date

	if ( $script:screenTimeouts -and (($now - $script:screenTimeouts.Read).TotalSeconds -lt 30) ) {
		return $script:screenTimeouts
	}
	$onBattery = $false

	try {
		$onBattery = [Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Offline'
	} catch { }
	$monitor = 0
	$raw     = try { [Caffeinated.PowerQueries]::DisplayTimeout() } catch { '' }
	$marker  = if ( $onBattery ) { 'Current DC Power Setting Index:' } else { 'Current AC Power Setting Index:' }

	foreach ( $line in ($raw -split '\r?\n') ) {
		if ( $line -match ($marker + '\s*0x([0-9a-fA-F]+)') ) {
			$monitor = [Convert]::ToInt32( $Matches[1], 16 )
		}
	}
	$saver = $null

	if ( [Caffeinated.ScreenTimers]::SaverActive() ) {
		$saver = [Caffeinated.ScreenTimers]::SaverSeconds()
	}
	$script:screenTimeouts = @{ Read = $now; Monitor = $monitor; Saver = $saver }

	return $script:screenTimeouts
}

function Set-CuppyWindowContent {
	param($Window, $Snapshot, [string] $State = (Get-CuppySnapshotState $Snapshot))

	$requests = @()
	$message  = switch ( $State ) {
		'Waiting'     { 'Waiting for the power reader.' }
		'Unavailable' { 'Display requests are unavailable. Check that the Cuppy reader is running.' }
		'Current' {
			$requests = @(Get-CaffeinatedSectionItems $Snapshot 'DISPLAY')

			if ( $requests.Count -eq 0 ) { 'No active display requests.' }
		}
	}

	# A poll normally returns the same requests. Keep the controls, keyboard
	# focus, text selection and scroll position until the displayed data changes.
	$key = if ( $requests.Count ) { ConvertTo-Json -InputObject $requests -Depth 4 -Compress } else { $message }

	if ( $Window.Tag -ceq $key ) { return }

	$blockers = foreach ( $item in $requests ) {
		$blocker          = [Caffeinated.DisplayBlocker]::new()
		$blocker.Kind     = $item.Kind
		$blocker.Image    = $item.Image
		$blocker.Reason   = $item.Reason
		$blocker.Commands = [string[]]@($item.Commands | Where-Object { $_ })
		$blocker
	}
	$Window.SetContent( [string] $message, [Caffeinated.DisplayBlocker[]]@($blockers | Where-Object { $_ }) )
	$Window.Tag = $key
}

function Set-CaffeinatedMenuTheme {
	param([string] $Mode)

	$menu = $script:tray.ContextMenuStrip

	if ( -not $menu ) { return }

	if ( $Mode -eq 'HighContrast' ) {
		$menu.RenderMode = 'System'
		$menu.BackColor  = [System.Drawing.SystemColors]::Control
		$menu.ForeColor  = [System.Drawing.SystemColors]::ControlText
	} elseif ( $Mode -eq 'Dark' ) {
		$menu.RenderMode = 'Professional'
		$menu.BackColor  = [System.Drawing.Color]::FromArgb( 32, 32, 32 )
		$menu.ForeColor  = [System.Drawing.Color]::FromArgb( 243, 243, 243 )
	} else {
		$menu.RenderMode = 'Professional'
		$menu.BackColor  = [System.Drawing.Color]::FromArgb( 255, 255, 255 )
		$menu.ForeColor  = [System.Drawing.Color]::FromArgb( 32, 33, 36 )
	}

	foreach ( $item in $menu.Items ) {
		$item.BackColor = $menu.BackColor
		$item.ForeColor = $menu.ForeColor
	}
}

function Update-CaffeinatedTheme {

	$mode = Get-CaffeinatedThemeMode

	if ( $mode -eq $script:themeMode ) { return }

	$script:themeMode = $mode
	$script:form.SetTheme( $mode )

	if ( $mode -eq 'HighContrast' ) {
		$script:form.Icon = [Caffeinated.CupIcon]::Get( 'Steaming', 0, $true )
	} else {
		$script:form.Icon = $script:appIcon
	}
	Set-CaffeinatedMenuTheme $mode
	$script:iconKey = $null
}

function Update-CaffeinatedMenu {

	$menu = $script:tray.ContextMenuStrip
	$menu.Items.Clear()
	$open = $menu.Items.Add( 'Open Cuppy' )
	$open.Add_Click( { Show-CaffeinatedWindow } )
	[void] $menu.Items.Add( [Windows.Forms.ToolStripSeparator]::new() )
	$readerState = Get-CuppySnapshotState $script:snapshot
	$display     = @(Get-CaffeinatedSectionItems $script:snapshot 'DISPLAY')

	if ( $readerState -ne 'Current' ) {
		$info         = $menu.Items.Add( 'Waiting for current display requests' )
		$info.Enabled = $false
	} elseif ( $display.Count -eq 0 ) {
		$timeouts = Get-CaffeinatedScreenTimeouts
		$schedule = Get-CaffeinatedBlankSchedule ([Caffeinated.IdleClock]::Milliseconds()) (Get-Date) $timeouts.Monitor $timeouts.Saver
		$label    = [string] $schedule.Menu

		if ( $label.Length -gt 70 ) { $label = $label.Substring( 0, 67 ) + '...' }

		$idle         = $menu.Items.Add( $label )
		$idle.Enabled = $false
	} else {
		foreach ( $holder in $display ) {
			$label = 'Display: ' + [IO.Path]::GetFileName( [string] $holder.Image )

			if ( $label.Length -gt 70 ) { $label = $label.Substring( 0, 67 ) + '...' }

			$item         = $menu.Items.Add( $label )
			$item.Enabled = $false
		}
	}
	$history = Read-CaffeinatedHistory

	if ( $history.lastStopped ) {
		$ended         = $menu.Items.Add( 'Steaming stopped ' + ([datetime] $history.lastStopped).ToString( 'g' ) )
		$ended.Enabled = $false
	}
	[void] $menu.Items.Add( [Windows.Forms.ToolStripSeparator]::new() )
	$exit      = $menu.Items.Add( 'Exit' )
	$exit.Name = 'ExitCaffeinated'
	$exit.Add_Click( { Stop-Caffeinated } )
	Set-CaffeinatedMenuTheme $script:themeMode
}

function Show-CaffeinatedWindow {

	Refresh-CaffeinatedView
	Set-CuppyWindowContent $script:form $script:snapshot

	if ( $script:form.WindowState -eq 'Minimized' ) { $script:form.WindowState = 'Normal' }

	$script:form.Show()
	$script:form.Activate()
}

function Refresh-CaffeinatedView {

	$script:snapshot = $script:shared.snapshot
	$now             = Get-Date
	$readerState     = Get-CuppySnapshotState $script:snapshot
	$display         = @(Get-CaffeinatedSectionItems $script:snapshot 'DISPLAY')
	$idle            = [Caffeinated.IdleClock]::Milliseconds()
	$steaming        = $display.Count -gt 0
	$warm            = (-not $steaming) -and ($idle -lt 10000)

	if ( $readerState -ne 'Current' ) {
		# A disconnected reader cannot establish when a recorded hold ended.
		$script:state = 'Cold'
		$tip = if ( $readerState -eq 'Waiting' ) {
			'Cuppy: Waiting for the power reader'
		} else {
			'Cuppy: Display requests unavailable'
		}
	} elseif ( $steaming ) {
		$history = Read-CaffeinatedHistory

		if ( -not $history.open ) {
			Start-CaffeinatedSteam $display
			$history = Read-CaffeinatedHistory
		}
		$started      = [datetime] $history.open.started
		$script:state = 'Steaming'
		$tip          = 'Cuppy: Steaming for ' + (Format-CaffeinatedDuration $started $now)
	} else {
		$history = Read-CaffeinatedHistory

		if ( $history.open ) {
			Stop-CaffeinatedSteam
		}

		$timeouts     = Get-CaffeinatedScreenTimeouts
		$schedule     = Get-CaffeinatedBlankSchedule $idle $now $timeouts.Monitor $timeouts.Saver
		$script:state = if ( $warm ) { 'Warm' } else { 'Cold' }
		$tip          = 'Cuppy: ' + $schedule.Status
	}

	if ( $script:form.Visible ) {
		Set-CuppyWindowContent $script:form $script:snapshot $readerState
	}

	# This Windows Forms build rejects a tray tip of 64 characters or more.
	if ( $tip.Length -gt 63 ) { $tip = $tip.Substring( 0, 63 ) }

	if ( $script:tray.Text -ne $tip ) { $script:tray.Text = $tip }

	$contrast = $script:themeMode -eq 'HighContrast'
	$key      = [Caffeinated.CupIcon]::PixelSize().ToString() + ':' + $script:state + ':' + $script:steamFrame + ':' + $contrast

	if ( $script:iconKey -ne $key ) {
		$script:tray.Icon = [Caffeinated.CupIcon]::Get( $script:state, $script:steamFrame, $contrast )
		$script:iconKey   = $key
	}

	if ( $script:monitoringReady ) {
		if ( $readerState -eq 'Current' -and $script:tray.Visible ) {
			[void] $script:monitoringReady.Set()
		} else {
			[void] $script:monitoringReady.Reset()
		}
	}
}

function Stop-Caffeinated {

	$script:quitting = $true

	if ( $script:monitoringReady ) { [void] $script:monitoringReady.Reset() }

	if ( $script:pipeHost ) {
		$script:pipeHost.Stop()
		$script:pipeHost.Dispose()
	}
	$script:tray.Visible = $false
	$script:tray.Dispose()
	$script:context.ExitThread()
}

function Start-Caffeinated {

	Import-CaffeinatedTypes
	[Windows.Forms.Application]::EnableVisualStyles()
	[Windows.Forms.Application]::SetCompatibleTextRenderingDefault( $false )

	$script:showWindow = [Threading.EventWaitHandle]::new( $false, [Threading.EventResetMode]::AutoReset, 'Local\Caffeinated-Show' )
	$script:mutex      = [Threading.Mutex]::new( $false, 'Local\Caffeinated' )
	$owns              = $false

	try {
		$owns = $script:mutex.WaitOne( 0 )
	} catch [Threading.AbandonedMutexException] {
		$owns = $true
	}

	if ( -not $owns ) {
		[void] $script:showWindow.Set()

		return
	}

	$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
	$script:monitoringReady = [Threading.EventWaitHandle]::new( $false, 'ManualReset', ('Local\Cuppy-Monitoring-' + $sid) )

	$script:quitting   = $false
	$script:themeMode  = $null
	$script:snapshot   = $null
	$script:state      = 'Cold'
	$script:steamFrame = 0
	$script:iconKey    = $null
	$script:form       = [Caffeinated.BlockerWindow]::new()

	# The window and Start share the multi-resolution app icon. Only the tray
	# changes state when display requests begin or end.
	$script:appIcon   = [Drawing.Icon]::new( (Join-Path $script:CaffeinatedRoot 'assets\Cuppy.ico') )
	$script:form.Icon = $script:appIcon
	$script:form.Add_FormClosing( {
		param($sender, $eventArgs)

		if ( $eventArgs.CloseReason -eq 'UserClosing' -and -not $script:quitting ) {
			$eventArgs.Cancel = $true
			$sender.Hide()
		}
	} )

	$script:tray         = New-Object Windows.Forms.NotifyIcon
	$script:tray.Icon    = [Caffeinated.CupIcon]::Get( 'Cold', 0, $false )
	$script:tray.Text    = 'Cuppy'
	$script:tray.Visible = $true

	$menu = New-Object Windows.Forms.ContextMenuStrip
	$script:tray.ContextMenuStrip = $menu
	$menu.Add_Opening( { Update-CaffeinatedMenu } )
	$script:tray.Add_DoubleClick( { Show-CaffeinatedWindow } )
	Start-CaffeinatedPipeReader
	Update-CaffeinatedTheme
	Update-CaffeinatedMenu
	Refresh-CaffeinatedView

	$script:clock          = New-Object Windows.Forms.Timer
	$script:clock.Interval = 1000
	$script:clock.Add_Tick( {
		Update-CaffeinatedTheme

		if ( $script:showWindow.WaitOne( 0 ) ) {
			Show-CaffeinatedWindow
		}
		Refresh-CaffeinatedView
	} )

	$script:steamTimer          = New-Object Windows.Forms.Timer
	$script:steamTimer.Interval = 160
	$script:steamTimer.Add_Tick( {
		if ( $script:state -ne 'Steaming' ) { return }

		$script:steamFrame = ($script:steamFrame + 1) % 8
		$contrast          = $script:themeMode -eq 'HighContrast'
		$script:tray.Icon  = [Caffeinated.CupIcon]::Get( 'Steaming', $script:steamFrame, $contrast )
		$script:iconKey    = 'Steaming:' + $script:steamFrame + ':' + $contrast
	} )

	$script:clock.Start()
	$script:steamTimer.Start()
	$script:context = New-Object Windows.Forms.ApplicationContext
	[Windows.Forms.Application]::Run( $script:context )
	$script:monitoringReady.Dispose()
	$script:monitoringReady = $null
	$script:form.Dispose()
	$script:appIcon.Dispose()
}
