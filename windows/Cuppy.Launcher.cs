// SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
// SPDX-License-Identifier: MIT

using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyTitle( "Cuppy" )]
[assembly: System.Reflection.AssemblyProduct( "Cuppy" )]
[assembly: System.Reflection.AssemblyCopyright( "Copyright (c) 2026 Sybre Waaijer, CyberWire B.V." )]

internal static class CuppyLauncher {
	private static readonly string Root = AppDomain.CurrentDomain.BaseDirectory.TrimEnd( Path.DirectorySeparatorChar );
	private static readonly string PowerShell = Path.Combine(
		Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"
	);
	private const uint CreateNoWindow = 0x08000000, CreateSuspended = 4;

	[StructLayout( LayoutKind.Sequential, CharSet = CharSet.Unicode )]
	private struct Startup {
		internal int cb;
		internal string reserved, desktop, title;
		internal int x, y, width, height, cols, rows, fill, flags;
		internal short show, reserved2;
		internal IntPtr data, stdin, stdout, stderr;
	}

	[StructLayout( LayoutKind.Sequential )]
	private struct Child {
		internal IntPtr process, thread;
		internal uint pid, tid;
	}

	[StructLayout( LayoutKind.Sequential )]
	private struct JobLimits {
		internal long perProcessTime, perJobTime;
		internal uint flags;
		internal UIntPtr minWorking, maxWorking;
		internal uint activeProcesses;
		internal UIntPtr affinity;
		internal uint priority, scheduling;
	}

	[StructLayout( LayoutKind.Sequential )]
	private struct JobInfo {
		internal JobLimits basic;
		internal ulong readOps, writeOps, otherOps, readBytes, writeBytes, otherBytes;
		internal UIntPtr processMemory, jobMemory, peakProcessMemory, peakJobMemory;
	}

	[DllImport( "kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true )]
	private static extern bool CreateProcess(
		string app, StringBuilder cmd, IntPtr ps, IntPtr ts, bool inherit, uint flags,
		IntPtr env, string cwd, ref Startup startup, out Child child
	);

	[DllImport( "kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true )]
	private static extern IntPtr CreateJobObject( IntPtr attributes, string name );

	[DllImport( "kernel32.dll", SetLastError = true )]
	private static extern bool SetInformationJobObject( IntPtr h, int c, ref JobInfo info, int bytes );

	[DllImport( "kernel32.dll", SetLastError = true )]
	private static extern bool AssignProcessToJobObject( IntPtr h, IntPtr proc );

	[DllImport( "kernel32.dll", SetLastError = true )]
	private static extern uint ResumeThread( IntPtr thread );

	[DllImport( "kernel32.dll", SetLastError = true )]
	private static extern uint WaitForSingleObject( IntPtr h, uint ms );

	[DllImport( "kernel32.dll", SetLastError = true )]
	private static extern bool GetExitCodeProcess( IntPtr h, out uint exit );

	[DllImport( "kernel32.dll" )]
	private static extern bool TerminateProcess( IntPtr h, uint status );

	[DllImport( "kernel32.dll" )]
	private static extern bool CloseHandle( IntPtr h );

	private static void Check( bool success ) {
		if ( !success )
			throw new Win32Exception( Marshal.GetLastWin32Error() );
	}

	// Run PowerShell without creating a console window.
	// For scheduled tasks, also make the worker's lifetime match Task Scheduler's
	// launcher. Assign the still-suspended child before it can create any children.
	private static int RunWorker( string script, string args ) {

		string command = "\"" + PowerShell
			+ "\" -NoLogo -NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File \""
			+ Path.Combine( Root, script ) + "\"" + args;
		IntPtr job = CreateJobObject( IntPtr.Zero, null );
		Check( job != IntPtr.Zero );
		Child child = new Child();

		try {
			JobInfo info     = new JobInfo();
			info.basic.flags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
			Check( SetInformationJobObject( job, 9, ref info, Marshal.SizeOf( typeof( JobInfo ) ) ) );
			Startup startup = new Startup { cb = Marshal.SizeOf( typeof( Startup ) ) };
			Check( CreateProcess(
				PowerShell, new StringBuilder( command ), IntPtr.Zero, IntPtr.Zero, false,
				CreateNoWindow | CreateSuspended, IntPtr.Zero, Root, ref startup, out child
			) );

			if ( !AssignProcessToJobObject( job, child.process ) ) {
				int error = Marshal.GetLastWin32Error();
				TerminateProcess( child.process, 1 );
				throw new Win32Exception( error );
			}

			Check( ResumeThread( child.thread ) != uint.MaxValue );
			Check( WaitForSingleObject( child.process, uint.MaxValue ) == 0 );
			uint status;
			Check( GetExitCodeProcess( child.process, out status ) );

			return unchecked( (int) status );
		} finally {
			if ( child.thread != IntPtr.Zero )
				CloseHandle( child.thread );

			if ( child.process != IntPtr.Zero )
				CloseHandle( child.process );

			CloseHandle( job );
		}
	}

	private static bool InstalledRoot( string sid ) {

		string programFiles = Environment.GetFolderPath( Environment.SpecialFolder.ProgramFiles );

		return string.Equals( Root, Path.Combine( programFiles, "Cuppy" ), StringComparison.OrdinalIgnoreCase )
			|| string.Equals( Root, Path.Combine( programFiles, @"Cuppy Portable", sid ), StringComparison.OrdinalIgnoreCase );
	}

	private static int Configure( bool remove, string sid, bool admin ) {

		if ( !admin ) {
			var start = new ProcessStartInfo {
				FileName         = Application.ExecutablePath,
				WorkingDirectory = Environment.SystemDirectory,
				UseShellExecute  = true,
				Verb             = "runas",
				Arguments        = ( remove ? "--uninstall-as " : "--setup-as " ) + sid
			};

			using ( var worker = Process.Start( start ) ) {
				if ( remove )
					return 0; // Release the portable executable before deleting it.

				worker.WaitForExit();

				return worker.ExitCode;
			}
		}

		if ( remove ) {
			var start = new ProcessStartInfo {
				FileName         = PowerShell,
				WorkingDirectory = Environment.SystemDirectory,
				UseShellExecute  = false,
				CreateNoWindow   = true,
				Arguments        = "-NoLogo -NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File \""
					+ Path.Combine( Root, "Setup.ps1" ) + "\" -Uninstall -ExpectedUser " + sid + " -ReportErrors"
			};

			using ( Process p = Process.Start( start ) ) {
				return 0;
			}
		}

		return RunWorker( "Setup.ps1", " -ExpectedUser " + sid + " -ReportErrors" );
	}

	[STAThread]
	private static int Main( string[] args ) {

		string mode     = args.Length == 0 ? "" : args[0];
		bool background = mode == "--startup" || mode == "--tray" || mode == "--reader" || mode == "--profile";

		try {
			var identity = WindowsIdentity.GetCurrent();
			string sid   = identity.User.Value;
			bool admin   = new WindowsPrincipal( identity ).IsInRole( WindowsBuiltInRole.Administrator );

			if ( args.Length == 0 )
				return InstalledRoot( sid )
					? RunWorker( "Cuppy.ps1", " -CuppyWorker -Open" )
					: Configure( false, sid, admin );

			if ( args.Length == 1 ) {
				if ( mode == "--setup-interactive-msi" ) {
					using ( var current = Process.GetCurrentProcess() ) {
						if ( !Environment.UserInteractive || current.SessionId == 0 )
							return 0;
					}

					return Configure( false, sid, admin );
				}

				if ( mode == "--open" )
					return RunWorker( "Cuppy.ps1", " -CuppyWorker -Open" );

				if ( mode == "--startup" )
					return RunWorker( "Cuppy.ps1", " -CuppyWorker -Startup" );

				if ( mode == "--tray" )
					return RunWorker( "Cuppy.ps1", " -CuppyWorker" );

				if ( mode == "--reader" )
					return RunWorker( "CuppyReader.ps1", " -CuppyWorker" );

				if ( mode == "--setup" || mode == "--uninstall" )
					return Configure( mode == "--uninstall", sid, admin );
			}

			if ( args.Length == 2 ) {
				if ( mode == "--profile"
					&& ( args[1] == "MsiInstall" || args[1] == "PortableInstall" || args[1] == "PortableRemove" ) ) {
					return RunWorker( "Setup.ps1", " -UserRegistration " + args[1] );
				}

				if ( mode == "--setup-as" || mode == "--uninstall-as" ) {
					if ( !admin || args[1] != sid )
						throw new InvalidOperationException(
							"Approve setup with the Windows account that uses Cuppy."
						);

					return Configure( mode == "--uninstall-as", sid, true );
				}
			}

			return 87;
		} catch ( Exception ex ) {
			var native = ex as Win32Exception;

			if ( native != null && native.NativeErrorCode == 1223 )
				return 1602;

			if ( !background )
				MessageBox.Show( ex.Message, "Cuppy", MessageBoxButtons.OK, MessageBoxIcon.Error );

			return 1;
		}
	}
}
