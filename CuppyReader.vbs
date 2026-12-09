' SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
' SPDX-License-Identifier: MIT

Set shell = CreateObject( "Wscript.Shell" )
Set files = CreateObject( "Scripting.FileSystemObject" )
root      = files.GetParentFolderName( WScript.ScriptFullName )

shell.Run """" & root & "\Cuppy.exe"" --reader", 0, False
