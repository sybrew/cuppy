# SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
# SPDX-License-Identifier: MIT

# Exercise the exact compiled ownership and cleanup code using a fixture
# scheduler. No task, process, registry value, or user profile is changed.
$ErrorActionPreference = 'Stop'

$cleanup = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\build\MsiCleanup.cs') -Raw
$fixture = @'
public static class CuppyCleanupFixture {
	public sealed class RunKey : IDisposable {
		public string Command;
		public RegistryValueKind Kind = RegistryValueKind.String;

		public object GetValue( string name, object fallback, RegistryValueOptions options ) {

			Assert( name == "Cuppy" && options == RegistryValueOptions.DoNotExpandEnvironmentNames );

			return Command;
		}

		public RegistryValueKind GetValueKind( string name ) {

			Assert( name == "Cuppy" );

			return Kind;
		}

		public void DeleteValue( string name, bool required ) {

			Assert( name == "Cuppy" );
			Command = null;
		}

		public void Dispose() {}
	}

	public sealed class Task {
		public string Name;
		public int State;
		public int Stops, Runs;
		public object Definition;

		public void Stop( int flags ) {

			Stops++;
			State = 3;
		}

		public void Run( object args ) {

			Runs++;
			State = 4;
		}
	}

	public sealed class Folder {
		public readonly Dictionary<string, Task> Tasks = new Dictionary<string, Task>();

		public IEnumerable<Task> GetTasks( int flags ) {
			return Tasks.Values;
		}

		public Task GetTask( string name ) {
			return Tasks[name];
		}

		public void DeleteTask( string name, int flags ) {
			Tasks.Remove( name );
		}
	}

	public sealed class Actions {
		public object Action;
		public int Count { get { return 1; } }

		public object this[int n] {
			get {

				if ( n != 1 )
					throw new Exception();

				return Action;
			}
		}
	}

	const string root = @"C:\Program Files\Cuppy";
	const string ps   = @"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe";

	static Task Add( Folder f, string sid, bool reader, string path, string arguments, int state ) {

		string name = ( reader ? "CuppyReader-" : "Cuppy-" ) + sid;
		var task    = new Task {
			Name       = name,
			State      = state,
			Definition = new {
				Principal        = new { UserId = sid },
				RegistrationInfo = new {
					Description = reader ? "Cuppy display-hold reader" : "Cuppy display-hold tray"
				},
				Actions = new Actions {
					Action = new {
						Type             = 0,
						Path             = path,
						Arguments        = arguments,
						WorkingDirectory = root
					}
				}
			}
		};
		f.Tasks.Add( name, task );

		return task;
	}

	static void Assert( bool ok ) {
		if ( !ok )
			throw new Exception( "MSI task cleanup regression." );
	}

	public static void Verify() {

		const string user = "S-1-5-21-1-2-3-1000", other = "S-1-5-21-1-2-3-1001", other2 = "S-1-5-21-1-2-3-1002";

		var f         = new Folder();
		var reader    = Add( f, user, true, Path.Combine( root, "Cuppy.exe" ), "--reader", 4 );
		var quitTray  = Add( f, user, false, Path.Combine( root, "Cuppy.exe" ), "--tray", 3 );
		var foreign   = Add( f, other, false, @"C:\Other\Cuppy.exe", "--tray", 4 );
		var wrongMode = Add( f, other, true, Path.Combine( root, "Cuppy.exe" ), "--open", 4 );
		var legacy    = Add(
			f, other2, false, ps,
			"-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File \""
				+ Path.Combine( root, "Cuppy.ps1" ) + "\"",
			2
		);
		var saved = new HashSet<string>();
		string command = "\"" + Path.Combine( root, "Cuppy.exe" ) + "\" --startup";
		var run        = new RunKey { Command = command };
		var portable   = new RunKey { Command = "\"C:\\Other\\Cuppy.exe\" --startup" };
		var visited    = new List<string>();
		Func<string, object> openRun = sid => {
			visited.Add( sid );

			return sid == user ? run : portable;
		};

		MsiCleanup.Apply(
			"stop", f, root, ps, new HashSet<string>(), state => { saved = new HashSet<string>( state ); }, openRun
		);
		Assert(
			saved.SetEquals( new[] { reader.Name, legacy.Name } )
			&& reader.Stops == 1 && quitTray.Stops == 0 && foreign.Stops == 0 && wrongMode.Stops == 0
		);

		// Even a forged or stale journal entry cannot activate a foreign task.
		saved.Add( foreign.Name );
		foreign.State = 3;
		MsiCleanup.Apply( "restore", f, root, ps, saved, null, openRun );
		Assert(
			reader.Runs == 1 && legacy.Runs == 1 && quitTray.Runs == 0 && foreign.Runs == 0
			&& f.Tasks.Count == 5 && visited.Count == 0
		);

		MsiCleanup.Apply( "unregister", f, root, ps, saved, null, openRun );
		Assert( f.Tasks.Count == 2 && f.Tasks.ContainsKey( foreign.Name ) && f.Tasks.ContainsKey( wrongMode.Name ) );
		Assert( visited.Count == 2 && visited.Contains( user ) && visited.Contains( other2 ) );
		Assert( run.Command == null && portable.Command == "\"C:\\Other\\Cuppy.exe\" --startup" );

		// A lookalike value of a different type and an unloaded hive must be safe.
		run.Command = command;
		run.Kind    = RegistryValueKind.ExpandString;
		Add( f, user, true, Path.Combine( root, "Cuppy.exe" ), "--reader", 3 );
		Add( f, other2, false, Path.Combine( root, "Cuppy.exe" ), "--tray", 3 );
		MsiCleanup.Apply( "unregister", f, root, ps, saved, null, sid => sid == user ? run : null );
		Assert( run.Command == command && f.Tasks.Count == 2 );
	}
}
'@

Add-Type -TypeDefinition ($cleanup + [Environment]::NewLine + $fixture) -ReferencedAssemblies 'System.Core', 'Microsoft.CSharp'
[CuppyCleanupFixture]::Verify()

Write-Output 'PASS MSI task rollback and per-account cleanup of owned tasks and startup entries'
