// SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text.RegularExpressions;
using System.Threading;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;

// Called only on full MSI removal. Do not execute anything from the payload,
// load a user's profile, or follow a path supplied on the MSI command line.
internal static class MsiCleanup {
	private static bool Same( string a, string b ) {
		return string.Equals( a, b, StringComparison.OrdinalIgnoreCase );
	}

	private static string ToSid( string account ) {

		if ( string.IsNullOrEmpty( account ) )
			return "";

		try {
			return account.StartsWith( "S-", StringComparison.OrdinalIgnoreCase )
				? new SecurityIdentifier( account ).Value
				: ( (SecurityIdentifier) new NTAccount( account ).Translate( typeof( SecurityIdentifier ) ) ).Value;
		} catch ( IdentityNotMappedException ) {
			return "";
		} catch ( ArgumentException ) {
			return "";
		}
	}

	private static bool Owned( dynamic task, string root, string host ) {

		string name = (string) task.Name;
		var match   = Regex.Match( name, @"\ACuppy(Reader)?-(S-1-[0-9]+(?:-[0-9]+)+)\z" );

		if ( !match.Success )
			return false;

		bool reader        = match.Groups[1].Success;
		string sid         = match.Groups[2].Value;
		dynamic definition = task.Definition;

		if ( !Same( ToSid( (string) definition.Principal.UserId ), sid )
			|| (string) definition.RegistrationInfo.Description
				!= ( reader ? "Cuppy display-hold reader" : "Cuppy display-hold tray" )
			|| definition.Actions.Count != 1 ) {
			return false;
		}

		dynamic action = definition.Actions[1];

		if ( action.Type != 0 || !Same( (string) action.WorkingDirectory, root ) )
			return false;

		if ( Same( (string) action.Path, Path.Combine( root, "Cuppy.exe" ) ) )
			return Same( (string) action.Arguments, reader ? "--reader" : "--tray" );

		// Accounts that have not re-registered since 0.1.1 still use the old action.
		string script    = Path.Combine( root, reader ? "CuppyReader.ps1" : "Cuppy.ps1" );
		string arguments = "-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File \""
			+ script + "\"";

		return Same( (string) action.Path, host ) && Same( (string) action.Arguments, arguments );
	}

	private static bool Active( dynamic task ) {

		int state = task.State;

		return state == 2 || state == 4; // Queued or running.
	}

	[DllImport( "advapi32.dll", CharSet = CharSet.Unicode )]
	private static extern int RegOpenKeyEx(
		SafeRegistryHandle parent, string name, int options, int access, out SafeRegistryHandle key
	);

	[DllImport( "advapi32.dll", CharSet = CharSet.Unicode )]
	private static extern int RegQueryValueEx(
		SafeRegistryHandle key, string name, IntPtr reserved, IntPtr type, IntPtr data, ref int size
	);

	private static RegistryKey OpenRunKey( string sid ) {

		// The uninstall action runs as SYSTEM. Pin each component separately
		// and open registry links themselves so a user cannot redirect cleanup.
		const int openLink = 8, query = 1, set = 2, enumerate = 8, notFound = 2;
		var path = new[] { sid, "Software", "Microsoft", "Windows", "CurrentVersion", "Run" };
		var key  = RegistryKey.OpenBaseKey( RegistryHive.Users, RegistryView.Registry64 );

		try {
			foreach ( string part in path ) {
				int access = query | ( part == "Run" ? set : enumerate );
				SafeRegistryHandle handle;

				if ( RegOpenKeyEx( key.Handle, part, openLink, access, out handle ) != 0 )
					return null;

				key.Dispose();
				key = RegistryKey.FromHandle( handle );
				int size = 0;

				if ( RegQueryValueEx( handle, "SymbolicLinkValue", IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, ref size ) != notFound )
					return null;
			}

			var run = key;
			key = null;

			return run;
		} finally {
			if ( key != null )
				key.Dispose();
		}
	}

	private static void RemoveStartup( string sid, string root, Func<string, object> openRun ) {

		try {
			using ( dynamic key = openRun( sid ) ) {
				if ( key == null ) return;

				string expected = "\"" + Path.Combine( root, "Cuppy.exe" ) + "\" --startup";
				string command  = key.GetValue( "Cuppy", null, RegistryValueOptions.DoNotExpandEnvironmentNames ) as string;

				if ( command == expected && key.GetValueKind( "Cuppy" ) == RegistryValueKind.String )
					key.DeleteValue( "Cuppy", false );
			}
		} catch ( IOException ) {
			// A user can sign out or remove their value during commit.
		} catch ( UnauthorizedAccessException ) {
			// Respect the profile's permissions and finish removing the tasks.
		}
	}

	private static void Stop( dynamic task ) {

		if ( !Active( task ) ) return;

		try {
			task.Stop( 0 );
		} catch ( System.Runtime.InteropServices.COMException ) {
			if ( Active( task ) )
				throw;
		}

		var wait = Stopwatch.StartNew();

		while ( Active( task ) ) {
			if ( wait.ElapsedMilliseconds > 10000 )
				throw new TimeoutException( "The Cuppy task did not stop: " + task.Name );

			Thread.Sleep( 75 );
		}
	}

	internal static void Apply(
		string mode, dynamic folder, string root, string host,
		HashSet<string> stopped, Action<string[]> save, Func<string, object> openRun
	) {

		var names = new List<string>();
		var users = new HashSet<string>();

		foreach ( dynamic task in folder.GetTasks( 1 ) ) {
			if ( Owned( task, root, host ) )
				names.Add( (string) task.Name );
		}

		foreach ( string name in names ) {
			dynamic task = folder.GetTask( name );

			if ( !Owned( task, root, host ) ) continue;

			if ( mode == "stop" ) {
				if ( !Active( task ) ) continue;

				// Record before changing state so even a partial stop can roll back.
				stopped.Add( name );
				var snapshot = new string[stopped.Count];
				stopped.CopyTo( snapshot );
				save( snapshot );
				Stop( task );
			} else if ( mode == "restore" ) {
				if ( stopped.Contains( name ) && task.State == 3 ) {
					try {
						task.Run( null );
					} catch ( System.Runtime.InteropServices.COMException error ) {
						// An interactive user may have signed out during removal.
						// The account's startup entry is still registered.
						if ( error.ErrorCode != unchecked( (int) 0x80041320 ) )
							throw;
					}
				}
			} else if ( mode == "unregister" ) {
				Stop( task );
				folder.DeleteTask( name, 0 );
				users.Add( name.Substring( name.IndexOf( '-' ) + 1 ) );
			}
		}

		foreach ( string sid in users )
			RemoveStartup( sid, root, openRun );
	}

	[STAThread]
	private static int Main( string[] args ) {

		Guid product;

		if ( args.Length != 2
			|| ( args[0] != "stop" && args[0] != "restore" && args[0] != "unregister" )
			|| !Guid.TryParseExact( args[1], "B", out product ) ) {
			return 87;
		}

		try {
			string root = Path.Combine( Environment.GetFolderPath( Environment.SpecialFolder.ProgramFiles ), "Cuppy" );
			string host = Path.Combine( Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe" );

			dynamic scheduler = Activator.CreateInstance( Type.GetTypeFromProgID( "Schedule.Service", true ) );
			scheduler.Connect();
			dynamic folder = scheduler.GetFolder( @"\" );

			// A fixed per-product key outside the MSI-owned payload survives
			// RemoveRegistryValues and RemoveFiles. Never trust names from it
			// without rechecking the complete current task definition.
			string journal = @"SOFTWARE\Cuppy.Uninstall." + product.ToString( "D" );
			bool empty;

			using ( var key = Registry.LocalMachine.CreateSubKey( journal ) ) {
				var stopped = new HashSet<string>( StringComparer.OrdinalIgnoreCase );

				if ( args[0] == "stop" ) {
					key.DeleteValue( "Stopped", false );
				} else {
					stopped.UnionWith( key.GetValue( "Stopped" ) as string[] ?? new string[0] );
				}

				Apply(
					args[0], (object) folder, root, host, stopped,
					names => key.SetValue( "Stopped", names, RegistryValueKind.MultiString ), OpenRunKey
				);

				if ( args[0] != "stop" )
					key.DeleteValue( "Stopped", false );

				empty = key.ValueCount == 0 && key.SubKeyCount == 0;
			}

			if ( empty )
				Registry.LocalMachine.DeleteSubKey( journal, false );

			return 0;
		} catch ( Exception error ) {
			Console.Error.WriteLine( error.Message );

			return 1;
		}
	}
}
