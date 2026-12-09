# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'app\Cuppy.Ui.ps1')
Import-CuppyTypes

function Assert-WindowTest( $Condition, $Message ) {
	if ( -not $Condition ) { throw $Message }
}

$window = [Cuppy.BlockerWindow]::new()

try {
	$initial = $window.GetType().GetMethod( 'InitialBounds', [Reflection.BindingFlags]'Static,NonPublic' )
	$frame   = [Drawing.Size]::new( 16, 39 )
	$work    = [Drawing.Rectangle]::new( -3840, 0, 3840, 2100 )
	$at96    = $initial.Invoke( $null, @($work, 96, $frame) )
	Assert-WindowTest ($at96.Width -eq 1296 -and $at96.Height -eq 679) 'Unexpected default client size at 96 DPI.'
	$at144 = $initial.Invoke( $null, @($work, 144, $frame) )
	Assert-WindowTest ($at144.Width -eq 1936 -and $at144.Height -eq 999) 'Default size did not scale at 144 DPI.'
	$small   = [Drawing.Rectangle]::new( 1920, -180, 1280, 680 )
	$clamped = $initial.Invoke( $null, @($small, 192, $frame) )
	Assert-WindowTest (
		$small.Contains( $clamped ) -and $clamped.X -eq 1944 -and $clamped.Y -eq -156
	) 'The initial window overflows the monitor work area.'
	$list    = $window.Controls | Where-Object { $_ -is [Windows.Forms.Panel] }
	$message = $list.Controls | Where-Object { $_ -is [Windows.Forms.Label] }
	Set-CuppyWindowContent $window $null
	Assert-WindowTest ($message.Text -match 'Waiting') 'Missing data must show the pending state.'
	Assert-WindowTest (@(Get-CuppySectionItems $null 'DISPLAY').Count -eq 0) 'Missing data must contain zero requests.'

	$process = [pscustomobject]@{
		Kind     = 'PROCESS'
		Image    = 'C:\Tools\Display.exe'
		Reason   = 'Presentation'
		Commands = @('"C:\Tools\Display.exe" --present')
	}

	$driver  = [pscustomobject]@{ Kind = 'DRIVER'; Image = 'Video device'; Reason = ''; Commands = @() }
	$audio   = [pscustomobject]@{ Kind = 'DRIVER'; Image = 'USB audio'; Reason = 'Audio stream'; Commands = @() }
	$fixture = @{ ok = $true; taken = (Get-Date).ToString( 'o' ); sections = @{ DISPLAY = @($process, $driver); SYSTEM = @($audio) } }
	Set-CuppyWindowContent $window $fixture
	$cards = @($list.Controls | Where-Object { $_ -is [Windows.Forms.Panel] })
	Assert-WindowTest ($cards.Count -eq 2) 'Expected only the two display blockers.'
	Assert-WindowTest (
		$cards[0].AccessibleName -ceq 'Display.exe' -and $cards[1].AccessibleName -ceq 'Video device'
	) 'Unexpected blocker names.'
	$fields = @($cards[0].Controls | Where-Object { $_ -is [Windows.Forms.TextBox] })
	Assert-WindowTest ($fields.Count -eq 3) 'Expected reason, executable path and command line.'
	Assert-WindowTest (
		($fields.Text -ccontains $process.Image) -and ($fields.Text -ccontains $process.Commands[0])
	) 'Missing process details.'
	Assert-WindowTest (@($fields | Where-Object { -not $_.ReadOnly -or -not $_.TabStop }).Count -eq 0) 'Details must be selectable.'
	$fields[1].Select( 3, 5 )
	Set-CuppyWindowContent $window $fixture
	Assert-WindowTest (-not $cards[0].IsDisposed -and $fields[1].SelectionLength -eq 5) 'An unchanged poll lost text selection.'
	$getStyle = [Windows.Forms.Control].GetMethod( 'GetStyle', [Reflection.BindingFlags]'Instance,NonPublic' )
	Assert-WindowTest (
		$getStyle.Invoke( $cards[0], @([Windows.Forms.ControlStyles]::ResizeRedraw) )
	) 'The full card must repaint when its border moves.'

	foreach ( $width in @(430, 660, 750, 1280, 640, 380) ) {
		$window.ClientSize = [Drawing.Size]::new( $width, 360 )
		$window.PerformLayout()
		Assert-WindowTest ($cards[0].Width -le $list.Width) 'The card exceeded the viewport during resize.'
		Assert-WindowTest ($fields[1].SelectionLength -eq 5) 'Resizing lost text selection.'
	}

	$fixture.sections.DISPLAY = @()
	Set-CuppyWindowContent $window $fixture
	Assert-WindowTest (
		$message.Text -ceq 'No active display requests.' -and $list.Controls.Count -eq 1
	) 'Cleared and SYSTEM-only requests must disappear.'

	$fixture.sections.DISPLAY = @($process)
	$fixture.taken            = (Get-Date).AddSeconds( -30 ).ToString( 'o' )
	Set-CuppyWindowContent $window $fixture
	Assert-WindowTest ($message.Text -match 'unavailable' -and $list.Controls.Count -eq 1) 'Stale blockers must disappear.'

	$fixture.taken = (Get-Date).ToString( 'o' )
	$fixture.ok    = $false
	Set-CuppyWindowContent $window $fixture
	Assert-WindowTest (
		$message.Text -match 'unavailable' -and $list.Controls.Count -eq 1
	) 'Reader errors must preserve unknown status.'

	$fixture.ok = $true
	Set-CuppyWindowContent $window $fixture
	Assert-WindowTest ($list.Controls.Count -eq 2) 'A recovered reader must restore the live blocker.'

	foreach ( $theme in @('Light', 'Dark', 'HighContrast') ) {
		$window.SetTheme( $theme )
	}

	$window.ClientSize = [Drawing.Size]::new( 360, 240 )
	$window.PerformLayout()
	$card = $list.Controls | Where-Object { $_ -is [Windows.Forms.Panel] }
	Assert-WindowTest ($card.Width -le $list.Width) 'The blocker overflowed the narrow window.'

	# Use an unshown menu and a test history. Device names are not file paths.
	function Read-CuppyHistory { return @{ lastStopped = $null } }

	$driver.Image     = 'Display <USB> (USB\VID_1234&PID_5678\001)'
	$service          = @{ Kind = 'SERVICE'; Image = 'Video\Output' }
	$script:snapshot  = @{ ok = $true; taken = (Get-Date).ToString( 'o' ); sections = @{ DISPLAY = @($process, $driver, $service) } }
	$script:tray      = @{ ContextMenuStrip = [Windows.Forms.ContextMenuStrip]::new() }
	$script:themeMode = 'Light'

	try {
		Update-CuppyMenu
		$labels = $script:tray.ContextMenuStrip.Items.Text
		Assert-WindowTest ($labels -ccontains 'Display: Display.exe') 'The menu must shorten executable paths.'
		Assert-WindowTest ($labels -ccontains 'Display: Display <USB> (USB\VID_1234&&PID_5678\001)') 'Lost driver name or literal ampersand.'
		Assert-WindowTest ($labels -ccontains 'Display: Video\Output') 'The menu must preserve service names.'
	} finally {
		$script:tray.ContextMenuStrip.Dispose()
	}

	# Exercise the tray refresh path with no connection and with a stale hold.
	# Neither observation can start or end the user's recorded session.
	function Read-CuppyHistory { throw 'Unknown reader state touched session history.' }

	$script:form       = $window
	$script:tray       = [pscustomobject]@{ Icon = $null; Text = '' }
	$script:themeMode  = 'Light'
	$script:steamFrame = 0
	$script:shared     = @{ snapshot = $null }
	Refresh-CuppyView
	Assert-WindowTest (
		$script:state -eq 'Cold' -and $script:tray.Text -match 'Waiting'
	) 'Missing data produced an active tray state.'
	$fixture.taken          = (Get-Date).AddSeconds( -30 ).ToString( 'o' )
	$script:shared.snapshot = $fixture
	Refresh-CuppyView
	Assert-WindowTest (
		$script:state -eq 'Cold' -and $script:tray.Text -match 'unavailable'
	) 'Stale data produced an active tray state.'
} finally {
	$window.Dispose()
}

Write-Output 'PASS current display blockers, selection, empty, unavailable and recovery'
