// SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;
using Microsoft.Win32.SafeHandles;

[assembly: AssemblyTitle( "Cuppy Setup" )]
[assembly: AssemblyProduct( "Cuppy" )]
[assembly: AssemblyCopyright( "Copyright (c) 2026 Sybre Waaijer, CyberWire B.V." )]

internal static class SetupLauncher {
	// Use a native dialog: Windows selects the font and icon resolution for
	// the current monitor, including when the window moves between displays.
	[DllImport( "comctl32.dll", CharSet = CharSet.Unicode, ExactSpelling = true )]
	private static extern int TaskDialog(
		IntPtr owner, IntPtr module, string title, string instruction,
		string content, uint buttons, IntPtr icon, out int result
	);

	private static DialogResult Prompt( string instruction, string content, MessageBoxButtons buttons ) {

		uint flags = buttons == MessageBoxButtons.YesNo ? 6u : buttons == MessageBoxButtons.OKCancel ? 9u : 1u;
		int result;
		IntPtr module = Marshal.GetHINSTANCE( typeof( SetupLauncher ).Module );

		// 32512 is the group icon produced by csc /win32icon.
		if ( TaskDialog(
			IntPtr.Zero, module, "Cuppy Setup", instruction, content,
			flags, new IntPtr( 32512 ), out result
		) >= 0 ) {
			return (DialogResult) result;
		}

		return MessageBox.Show( instruction + "\n\n" + content, "Cuppy Setup", buttons, MessageBoxIcon.Information );
	}

	private static bool ProtectedDirectory( string folder ) {
		try {
			if ( ( File.GetAttributes( folder ) & FileAttributes.ReparsePoint ) != 0 )
				return false;

			DirectorySecurity acl = Directory.GetAccessControl( folder );
			var trusted           = new HashSet<string> {
				"S-1-5-18",
				"S-1-5-32-544",
				"S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464"
			};

			if ( !trusted.Contains( acl.GetOwner( typeof( SecurityIdentifier ) ).Value ) )
				return false;

			foreach ( FileSystemAccessRule rule in acl.GetAccessRules( true, true, typeof( SecurityIdentifier ) ) ) {
				if ( rule.AccessControlType != AccessControlType.Allow
					|| ( rule.PropagationFlags & PropagationFlags.InheritOnly ) != 0 ) {
					continue;
				}

				if ( ( (int) rule.FileSystemRights & 0x500d0156 ) != 0
					&& !trusted.Contains( rule.IdentityReference.Value ) ) {
					return false;
				}
			}

			return true;
		} catch ( UnauthorizedAccessException ) {
			return false;
		} catch ( IOException ) {
			return false;
		}
	}

	private static string NewLogPath( Guid run ) {

		string folder = Path.Combine( Environment.GetFolderPath( Environment.SpecialFolder.Windows ), "Logs" );

		return ProtectedDirectory( folder )
			? Path.Combine( folder, "CuppySetup-" + run.ToString( "N" ) + ".log" )
			: null;
	}

	private static string FailureReason( string path ) {

		string action = null;

		if ( path == null )
			return null;

		try {
			foreach ( string line in File.ReadLines( path ) ) {
				int marker = line.IndexOf( "Product: Cuppy -- ", StringComparison.OrdinalIgnoreCase );

				if ( marker >= 0 ) {
					string reason = line.Substring( marker + "Product: Cuppy -- ".Length ).Trim();

					if ( reason.Length > 0
						&& !reason.StartsWith( "Installation failed", StringComparison.OrdinalIgnoreCase )
						&& !reason.StartsWith( "Installation operation failed", StringComparison.OrdinalIgnoreCase ) ) {
						return reason.Substring( 0, Math.Min( 400, reason.Length ) );
					}
				}

				if ( action == null ) {
					Match m = Regex.Match( line, @"Action ended [\d:]+: ([\w.]+)\. Return value 3\." );

					if ( m.Success )
						action = m.Groups[1].Value;
				}
			}
		} catch ( UnauthorizedAccessException ) { } catch ( IOException ) { }

		return action == null ? null : "Windows Installer stopped during " + action + ".";
	}

	private static void ShowFailure( int exitCode, string log ) {

		bool available = log != null && File.Exists( log );
		string details = FailureReason( log ) ?? new Win32Exception( exitCode ).Message;

		if ( available ) {
			details += "\n\nInstallation log\n" + log + "\n\nOpen the log now?";
		} else {
			details += "\n\nLook for the latest Cuppy entry from MsiInstaller in the Windows Application event log.";
		}

		if ( Prompt(
			"Cuppy could not be installed (error " + exitCode + ")", details,
			available ? MessageBoxButtons.YesNo : MessageBoxButtons.OK
		) == DialogResult.Yes ) {
			Process.Start( new ProcessStartInfo {
				FileName        = Path.Combine( Environment.SystemDirectory, "notepad.exe" ),
				Arguments       = "\"" + log + "\"",
				UseShellExecute = false
			} );
		}
	}

	// msiexec reopens the verified MSI by name after the UAC prompt. Keep the
	// directory names and the file pinned until it exits; reject redirected paths.
	private sealed class SourceDirectories : IDisposable {
		private readonly List<SafeFileHandle> handles = new List<SafeFileHandle>();

		[DllImport( "kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true )]
		private static extern SafeFileHandle CreateFile(
			string path, uint access, uint share, IntPtr security,
			uint creation, uint flags, IntPtr template
		);

		internal SourceDirectories( string path ) {
			try {
				var parents = new Stack<string>();

				for ( DirectoryInfo d = new DirectoryInfo( path ); d != null; d = d.Parent )
					parents.Push( d.FullName );

				foreach ( string parent in parents ) {
					// FILE_READ_ATTRIBUTES, share read/write without delete, OPEN_EXISTING,
					// FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS.
					var handle = CreateFile( parent, 128, 3, IntPtr.Zero, 3, 0x02200000, IntPtr.Zero );
					handles.Add( handle );

					if ( handle.IsInvalid
						|| ( File.GetAttributes( parent ) & FileAttributes.ReparsePoint ) != 0 ) {
						throw new IOException( "Cannot lock the installer cache. Use the separate MSI download." );
					}
				}
			} catch {
				Dispose();
				throw;
			}
		}

		public void Dispose() {

			foreach ( SafeFileHandle handle in handles )
				handle.Dispose();

			handles.Clear();
		}
	}

	private static string DataArgument( string value ) {
		// Treat paths as data even when a profile name contains shell punctuation.
		return "([Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('"
			+ Convert.ToBase64String( Encoding.Unicode.GetBytes( value ?? "" ) ) + "')))";
	}

	private static ProcessStartInfo Bootstrap( string package, string sid, string log ) {

		string script;

		using ( var resource = Assembly.GetExecutingAssembly().GetManifestResourceStream( "Install-CuppyPayload.ps1" ) )
		using ( var reader = new StreamReader( resource ) )
			script = reader.ReadToEnd();

		script = "$env:PSModulePath = $PSHOME + '\\Modules'\n$ErrorActionPreference = 'Stop'\n"
			+ script
			+ "\nexit (Invoke-CuppyInteractiveInstall "
			+ DataArgument( package ) + " " + DataArgument( sid ) + " " + DataArgument( log ) + ")\n";

		return new ProcessStartInfo {
			FileName         = Path.Combine( Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe" ),
			WorkingDirectory = Environment.SystemDirectory,
			UseShellExecute  = false,
			CreateNoWindow   = true,
			Arguments        = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand "
				+ Convert.ToBase64String( Encoding.Unicode.GetBytes( script ) )
		};
	}

	private static int Run( ProcessStartInfo start ) {
		using ( var p = Process.Start( start ) ) {
			p.WaitForExit();

			return p.ExitCode;
		}
	}

	private static bool IsAdmin() {
		return new WindowsPrincipal( WindowsIdentity.GetCurrent() ).IsInRole( WindowsBuiltInRole.Administrator );
	}

	private static string GetPackageName() {
		// Windows Installer requires the original MSI filename for a same-product update.
		return Array.Find(
			Assembly.GetExecutingAssembly().GetManifestResourceNames(),
			name => name.EndsWith( ".msi", StringComparison.OrdinalIgnoreCase )
		);
	}

	private static int WithPackage( bool prepare, bool machineCache, string expectedSid, Guid run ) {

		string name = GetPackageName();

		using ( var installer = Assembly.GetExecutingAssembly().GetManifestResourceStream( name ) )
		using ( var sha256 = SHA256.Create() ) {
			string digest  = BitConverter.ToString( sha256.ComputeHash( installer ) ).Replace( "-", "" );
			string parent  = machineCache
				? Environment.GetFolderPath( Environment.SpecialFolder.ProgramFiles )
				: Environment.GetFolderPath( Environment.SpecialFolder.LocalApplicationData );
			string folder  = Path.Combine( parent, machineCache ? "Cuppy Installer Cache" : @"Cuppy\InstallerCache" );
			string cache   = Path.Combine( folder, digest );
			string package = Path.Combine( cache, name );

			if ( prepare ) {
				if ( machineCache ) {
					EnsureProtectedCache( parent, folder );
					EnsureProtectedCache( folder, cache );
				} else {
					Directory.CreateDirectory( cache );
				}

				if ( !File.Exists( package ) ) {
					string pending = Path.Combine( cache, Guid.NewGuid().ToString( "N" ) + ".tmp" );

					try {
						installer.Position = 0;

						using ( var output = new FileStream(
							pending, FileMode.CreateNew, FileAccess.Write, FileShare.None
						) )
							installer.CopyTo( output );

						try {
							File.Move( pending, package );
						} catch ( IOException ) {
							if ( !File.Exists( package ) )
								throw;
						}
					} finally {
						File.Delete( pending );
					}
				}
			}

			// The elevated worker rechecks the EXE's embedded digest and pins cache
			// directories itself. It never writes to the original user's profile.
			using ( var directories = new SourceDirectories( cache ) )
			using ( var source = File.OpenRead( package ) ) {
				if ( ( File.GetAttributes( package ) & FileAttributes.ReparsePoint ) != 0
					|| BitConverter.ToString( sha256.ComputeHash( source ) ).Replace( "-", "" ) != digest ) {
					throw new InvalidDataException(
						"The cached installer is damaged. Run the separate MSI to repair Cuppy."
					);
				}

				if ( !prepare || machineCache )
					return Run( Bootstrap( package, expectedSid, NewLogPath( run ) ) );

				return Run( new ProcessStartInfo {
					FileName         = Assembly.GetExecutingAssembly().Location,
					WorkingDirectory = Environment.SystemDirectory,
					Arguments        = "--install-for-account " + expectedSid + " " + run.ToString( "N" ),
					UseShellExecute  = true,
					Verb             = "runas"
				} );
			}
		}
	}

	private static void EnsureProtectedCache( string parent, string folder ) {

		if ( !ProtectedDirectory( parent ) )
			throw new IOException( "The installer cache requires a protected Program Files directory." );

		if ( !Directory.Exists( folder ) ) {
			var acl = new DirectorySecurity();
			acl.SetSecurityDescriptorSddlForm( "O:BAD:P(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)(A;OICI;0x1200a9;;;BU)" );
			Directory.CreateDirectory( folder, acl );
		}

		if ( !ProtectedDirectory( folder ) )
			throw new IOException( "The installer cache folder is not protected." );
	}

	private static string ActivationFailure( string log ) {

		if ( log != null && File.Exists( log ) ) {
			try {
				foreach ( string line in File.ReadLines( log ) ) {
					if ( line.StartsWith( "Cuppy account setup: ", StringComparison.Ordinal ) ) {
						string message = line.Substring( "Cuppy account setup: ".Length );

						return message.Substring( 0, Math.Min( message.Length, 500 ) ) + "\n\n";
					}
				}
			} catch ( IOException ) { } catch ( UnauthorizedAccessException ) { }
		}

		return "";
	}

	[STAThread]
	private static int Main( string[] args ) {

		Guid run    = Guid.NewGuid();
		bool worker = args.Length != 0;

		try {
			string sid = WindowsIdentity.GetCurrent().User.Value;

			if ( worker ) {
				if ( args.Length != 3 || args[0] != "--install-for-account"
					|| !Guid.TryParseExact( args[2], "N", out run ) || !IsAdmin() ) {
					return 87;
				}

				if ( sid != args[1] )
					return 60001;

				return WithPackage( false, false, sid, run );
			}

			if ( Prompt(
				"Install Cuppy on this PC?",
				"Setup installs Cuppy and starts monitoring display blockers for this Windows account. Approve with this same administrator account.",
				MessageBoxButtons.OKCancel
			) != DialogResult.OK ) {
				return 1602;
			}

			int code   = WithPackage( true, IsAdmin(), sid, run );
			string log = NewLogPath( run );

			switch ( code ) {
				case 0:
					Prompt(
						"Cuppy is monitoring display blockers",
						"Double-click the cup near the clock to see what is keeping your display on. Windows may put the cup in the tray overflow.",
						MessageBoxButtons.OK
					);
					break;
				case 3010:
					Prompt(
						"Cuppy is monitoring display blockers",
						"Restart Windows to finish updating the installed files.",
						MessageBoxButtons.OK
					);
					break;
				case 60001:
					Prompt(
						"Cuppy was not installed",
						"Run setup from the administrator account that will use Cuppy and approve with the same account.",
						MessageBoxButtons.OK
					);
					break;
				case 60002:
				case 60003:
					Prompt(
						"Cuppy is installed, but monitoring could not start",
						ActivationFailure( log )
							+ ( code == 60003
								? "Restart Windows, then open Set up Cuppy from Start."
								: "Open Set up Cuppy from Start to repair this account." )
							+ ( log != null && File.Exists( log ) ? "\n\nInstallation log\n" + log : "" ),
						MessageBoxButtons.OK
					);
					break;
				case 1641:
					Prompt(
						"Windows is restarting",
						"After signing in, use Set up Cuppy from Start if the cup is missing.",
						MessageBoxButtons.OK
					);
					break;
				case 1602:
					break;
				default:
					ShowFailure( code, log );
					break;
			}

			return code;
		} catch ( Win32Exception error ) {
			if ( error.NativeErrorCode == 1223 )
				return 1602;

			if ( !worker )
				Prompt( "Cuppy Setup could not finish", error.Message, MessageBoxButtons.OK );

			return 1;
		} catch ( Exception error ) {
			if ( !worker )
				Prompt( "Cuppy Setup could not finish", error.Message, MessageBoxButtons.OK );

			return 1;
		}
	}
}
