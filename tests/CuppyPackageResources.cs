// SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
// SPDX-License-Identifier: MIT

using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;

public static class CuppySetupResources {
	[DllImport( "kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true )]
	static extern IntPtr LoadLibraryEx( string name, IntPtr file, uint flags );

	[DllImport( "kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true )]
	static extern IntPtr FindResource( IntPtr module, IntPtr name, IntPtr type );

	[DllImport( "kernel32.dll" )]
	static extern IntPtr LoadResource( IntPtr module, IntPtr resource );

	[DllImport( "kernel32.dll" )]
	static extern IntPtr LockResource( IntPtr resource );

	[DllImport( "kernel32.dll" )]
	static extern uint SizeofResource( IntPtr module, IntPtr resource );

	[DllImport( "kernel32.dll" )]
	static extern bool FreeLibrary( IntPtr module );

	public static byte[] Read( string file, int type, int name ) {

		IntPtr module = LoadLibraryEx( file, IntPtr.Zero, 34 );

		if ( module == IntPtr.Zero )
			throw new Win32Exception();

		try {
			IntPtr resource = FindResource( module, (IntPtr) name, (IntPtr) type );

			if ( resource == IntPtr.Zero )
				throw new Win32Exception();

			byte[] bytes = new byte[SizeofResource( module, resource )];
			Marshal.Copy( LockResource( LoadResource( module, resource ) ), bytes, 0, bytes.Length );

			return bytes;
		} finally {
			FreeLibrary( module );
		}
	}
}

public static class CuppyMsiStream {
	[DllImport( "msi.dll", CharSet = CharSet.Unicode )]
	static extern uint MsiOpenDatabase( string name, IntPtr mode, out uint db );

	[DllImport( "msi.dll", CharSet = CharSet.Unicode )]
	static extern uint MsiDatabaseOpenView( uint db, string sql, out uint view );

	[DllImport( "msi.dll" )]
	static extern uint MsiViewExecute( uint view, uint arguments );

	[DllImport( "msi.dll" )]
	static extern uint MsiViewFetch( uint view, out uint record );

	[DllImport( "msi.dll" )]
	static extern uint MsiRecordReadStream( uint record, uint field, [Out] byte[] bytes, ref uint count );

	[DllImport( "msi.dll" )]
	static extern uint MsiCloseHandle( uint handle );

	static void Check( uint status ) {
		if ( status != 0 )
			throw new InvalidDataException( "Windows Installer error " + status );
	}

	public static void Extract( string package, string query, string destination ) {

		uint db = 0, view = 0, record = 0;

		try {
			Check( MsiOpenDatabase( package, IntPtr.Zero, out db ) );
			Check( MsiDatabaseOpenView( db, query, out view ) );
			Check( MsiViewExecute( view, 0 ) );
			Check( MsiViewFetch( view, out record ) );

			using ( var output = new FileStream( destination, FileMode.CreateNew ) ) {
				byte[] buf = new byte[32768];
				uint count;

				do {
					count = (uint) buf.Length;
					Check( MsiRecordReadStream( record, 1, buf, ref count ) );
					output.Write( buf, 0, (int) count );
				} while ( count == buf.Length );
			}
		} finally {
			if ( record != 0 )
				MsiCloseHandle( record );

			if ( view != 0 )
				MsiCloseHandle( view );

			if ( db != 0 )
				MsiCloseHandle( db );
		}
	}
}
