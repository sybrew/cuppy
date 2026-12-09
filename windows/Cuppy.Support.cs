// SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading.Tasks;

namespace Cuppy {
	public static class PowerQueries {
		[DllImport( "kernel32.dll" )]
		private static extern uint GetOEMCP();

		public static string DisplayRequests() {
			return Read( Query( "/requests" ), 8000 );
		}

		public static string DisplayTimeout() {
			return Read( Query( "/q SCHEME_CURRENT SUB_VIDEO VIDEOIDLE" ), 3000 );
		}

		private static ProcessStartInfo Query( string args ) {

			// A console executable started from the windowless tray or reader
			// would otherwise be allowed to create its own console window.
			Encoding encoding = Encoding.GetEncoding( (int) GetOEMCP() );

			return new ProcessStartInfo {
				FileName               = Path.Combine( Environment.SystemDirectory, "powercfg.exe" ),
				WorkingDirectory       = Environment.SystemDirectory,
				Arguments              = args,
				UseShellExecute        = false,
				CreateNoWindow         = true,
				RedirectStandardOutput = true,
				RedirectStandardError  = true,
				StandardOutputEncoding = encoding,
				StandardErrorEncoding  = encoding
			};
		}

		private static string Read( ProcessStartInfo info, int timeout ) {
			using ( var process = Process.Start( info ) )
			using ( var output = process.StandardOutput )
			using ( var error = process.StandardError ) {
				var clock               = Stopwatch.StartNew();
				Task<string> text       = output.ReadToEndAsync();
				Task<string> diagnostic = error.ReadToEndAsync();

				if ( !process.WaitForExit( timeout ) ) {
					try {
						process.Kill();
					} catch ( InvalidOperationException ) { }

					throw new TimeoutException( "Windows did not finish the power query in time." );
				}

				int remaining = Math.Max( 0, timeout - (int) clock.ElapsedMilliseconds );

				if ( !Task.WaitAll( new Task[] { text, diagnostic }, remaining ) )
					throw new TimeoutException( "Windows did not finish writing the power query output." );

				if ( process.ExitCode != 0 ) {
					string detail = string.IsNullOrWhiteSpace( diagnostic.Result ) ? text.Result : diagnostic.Result;
					throw new InvalidOperationException(
						"powercfg exited with code " + process.ExitCode + ". " + detail.Trim()
					);
				}

				return text.Result;
			}
		}
	}

	public static class DisplayAwake {
		[DllImport( "user32.dll" )]
		private static extern bool SetProcessDpiAwarenessContext( IntPtr value );

		[DllImport( "user32.dll" )]
		private static extern bool SetProcessDPIAware();

		public static void Prepare() {

			try {
				if ( SetProcessDpiAwarenessContext( new IntPtr( -4 ) ) ) return;
			} catch ( EntryPointNotFoundException ) {
				// Earlier Windows 10 builds only offer system DPI awareness.
			}

			SetProcessDPIAware();
		}
	}

	public static class IdleClock {
		[StructLayout( LayoutKind.Sequential )]
		private struct LastInputInfo {
			public uint Size;
			public uint Time;
		}

		[DllImport( "user32.dll" )]
		private static extern bool GetLastInputInfo( ref LastInputInfo info );

		public static uint Milliseconds() {

			var info  = new LastInputInfo();
			info.Size = (uint) Marshal.SizeOf( info );
			GetLastInputInfo( ref info );

			return unchecked( (uint) Environment.TickCount - info.Time );
		}
	}

	public static class ScreenTimers {
		private const int Active  = 0x0010;
		private const int Timeout = 0x000E;

		[DllImport( "user32.dll", SetLastError = true )]
		private static extern bool SystemParametersInfo( int action, int param, ref int value, int winIni );

		public static bool SaverActive() {

			int value = 0;

			if ( !SystemParametersInfo( Active, 0, ref value, 0 ) )
				return false;

			return value != 0;
		}

		public static int SaverSeconds() {

			int value = 0;

			if ( !SystemParametersInfo( Timeout, 0, ref value, 0 ) )
				return 0;

			return value;
		}
	}

	public static class DevicePaths {
		[DllImport( "kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true )]
		private static extern uint QueryDosDevice( string name, StringBuilder path, int capacity );

		public static string ToDosPath( string image ) {

			if ( string.IsNullOrEmpty( image )
				|| !image.StartsWith( @"\Device\", StringComparison.OrdinalIgnoreCase ) ) {
				return image;
			}

			foreach ( var drive in Environment.GetLogicalDrives() ) {
				var letter = drive.TrimEnd( '\\' );
				var device = new StringBuilder( 512 );

				if ( QueryDosDevice( letter, device, device.Capacity ) == 0 ) continue;

				var prefix = device.ToString();

				if ( !image.Equals( prefix, StringComparison.OrdinalIgnoreCase )
					&& !image.StartsWith( prefix + @"\", StringComparison.OrdinalIgnoreCase ) ) {
					continue;
				}

				return letter + image.Substring( prefix.Length );
			}

			return image;
		}
	}

	public static class CupIcon {
		private const float ArtworkScale = 0.864f;
		private static readonly Dictionary<string, Icon> Cache = new Dictionary<string, Icon>();

		[DllImport( "user32.dll" )]
		private static extern int GetSystemMetrics( int index );

		public static int PixelSize() {

			int small = GetSystemMetrics( 49 );
			int large = GetSystemMetrics( 11 );
			int size  = Math.Max( large, small * 2 );

			if ( size < 32 )
				size = 32;

			if ( size > 256 )
				size = 256;

			return size;
		}

		public static Icon Get( string state, int frame, bool contrast ) {
			return GetCached( state, frame, contrast, false );
		}

		public static Icon GetTray( string state, int frame, bool contrast ) {
			return GetCached( state, frame, contrast, true );
		}

		private static Icon GetCached( string state, int frame, bool contrast, bool tray ) {

			var waves = state == "Steaming" ? 3 : state == "Warm" ? 1 : 0;
			var shown = waves == 3 ? frame % 8 : 0;
			int size  = PixelSize();
			var key   = size + ":" + waves + ":" + shown + ":" + contrast + ":" + tray;
			Icon icon;

			if ( Cache.TryGetValue( key, out icon ) )
				return icon;

			// Only the notification area uses the full drawing. Keep the margins
			// on the window icon, including its high-contrast variant.
			using ( var bitmap = Draw( size, waves, shown, contrast, tray ? 1f : ArtworkScale ) ) {
				icon = IconFrom( bitmap );
			}

			Cache[key] = icon;

			return icon;
		}

		public static Bitmap Draw( int size, int waves, int frame, bool contrast ) {
			return Draw( size, waves, frame, contrast, ArtworkScale );
		}

		private static Bitmap Draw( int size, int waves, int frame, bool contrast, float scale ) {

			var bitmap = new Bitmap( size, size );

			using ( var g = Graphics.FromImage( bitmap ) ) {
				g.SmoothingMode   = SmoothingMode.AntiAlias;
				g.PixelOffsetMode = PixelOffsetMode.HighQuality;
				g.Clear( Color.Transparent );
				Paint( g, size, waves, frame, contrast, scale );
			}

			return bitmap;
		}

		private static readonly Color Ink = Color.FromArgb( 86, 88, 88 );
		private static readonly Color Red = Color.FromArgb( 207, 32, 45 );

		private static void Paint( Graphics g, int size, int waves, int frame, bool contrast, float scale ) {

			// Center the bounds of the cup, handle and all eight steam frames.
			// Keep the same transform when the steam changes or disappears.
			const float centerX = 32.15625f;
			const float centerY = 31.125f;
			float unit          = size / 64f;
			float offsetX       = 32f - scale * centerX;
			float offsetY       = 32f - scale * centerY;

			using ( var transform = new Matrix(
				unit * scale, 0, 0, unit * scale, unit * offsetX, unit * offsetY
			) ) {
				g.Transform = transform;
			}

			Color ink     = contrast ? SystemColors.WindowText : Ink;
			Color mark    = waves == 0 ? ink : ( contrast ? SystemColors.Highlight : Red );
			float outline = Math.Max( 1.55f, 0.72f * 64f / size );

			using ( var cup = new GraphicsPath( FillMode.Alternate ) )
			using ( var line = new Pen( ink, outline ) )
			using ( var badge = new SolidBrush( mark ) ) {
				cup.AddBezier( 1.6f, 21.9f, 1.3f, 34.6f, 4.3f, 47.1f, 11.1f, 55.8f );
				cup.AddBezier( 11.1f, 55.8f, 12.5f, 57.9f, 14f, 59.4f, 17.1f, 59.7f );
				cup.AddBezier( 17.1f, 59.7f, 21.6f, 60.2f, 30f, 60.2f, 34.8f, 59.7f );
				cup.AddBezier( 34.8f, 59.7f, 37.6f, 59.4f, 39.5f, 57.8f, 41.3f, 54.8f );
				cup.AddBezier( 41.3f, 54.8f, 43.8f, 50.9f, 45.5f, 46.7f, 46.6f, 44.1f );
				cup.AddBezier( 46.6f, 44.1f, 47.2f, 42.8f, 48f, 42.9f, 49.4f, 43.5f );
				cup.AddBezier( 49.4f, 43.5f, 50.7f, 44.1f, 52.1f, 44.3f, 53.4f, 44.3f );
				cup.AddBezier( 53.4f, 44.3f, 58.6f, 44.3f, 62.7f, 40f, 62.7f, 34.7f );
				cup.AddBezier( 62.7f, 34.7f, 62.7f, 29.4f, 58.6f, 25.1f, 53.4f, 25.1f );
				cup.AddBezier( 53.4f, 25.1f, 52.4f, 25.1f, 51.6f, 25.3f, 50.9f, 25.4f );
				cup.AddBezier( 50.9f, 25.4f, 50.1f, 25.7f, 50.2f, 23.8f, 50.2f, 21.9f );
				cup.CloseFigure();
				cup.AddEllipse( 49.7f, 30.7f, 8.0f, 8.0f );

				using ( var glaze = new LinearGradientBrush(
					new RectangleF( 0, 0, 64, 64 ), Color.White, Color.White, LinearGradientMode.Horizontal
				) ) {
					if ( contrast ) {
						g.FillPath( SystemBrushes.Window, cup );
					} else {
						glaze.InterpolationColors = new ColorBlend {
							Positions = new float[] { 0f, 0.15f, 0.44f, 0.68f, 0.77f, 0.93f, 1f },
							Colors = new Color[] {
								Color.FromArgb( 227, 227, 223 ),
								Color.FromArgb( 252, 252, 249 ),
								Color.FromArgb( 246, 246, 242 ),
								Color.FromArgb( 231, 231, 227 ),
								Color.FromArgb( 207, 207, 202 ),
								Color.FromArgb( 247, 247, 243 ),
								Color.FromArgb( 221, 221, 217 )
							}
						};
						g.FillPath( glaze, cup );
					}
				}

				line.LineJoin = LineJoin.Round;
				g.DrawPath( line, cup );

				var rim = new RectangleF( 1.6f, 19.7f, 48.6f, 4.5f );

				using ( var lip = new SolidBrush(
					contrast ? SystemColors.Window : Color.FromArgb( 248, 248, 245 )
				) )
				using ( var well = new SolidBrush(
					contrast ? SystemColors.WindowText : Color.FromArgb( 200, 201, 197 )
				) ) {
					g.FillEllipse( lip, rim );
					g.DrawEllipse( line, rim );
					g.FillEllipse( well, 5.3f, 21.34f, 41.2f, 1.26f );
				}

				// Center the enamel on the bowl, slightly above the middle of its face.
				using ( var square = new GraphicsPath() ) {
					const float side = 13f, d = 3.8f;
					float x = rim.X + ( rim.Width - side ) / 2f;
					float y = 38.5f - side / 2f;

					square.AddArc( x, y, d, d, 180, 90 );
					square.AddArc( x + side - d, y, d, d, 270, 90 );
					square.AddArc( x + side - d, y + side - d, d, d, 0, 90 );
					square.AddArc( x, y + side - d, d, d, 90, 90 );
					square.CloseFigure();
					g.FillPath( badge, square );
				}
			}

			if ( waves > 0 )
				DrawSteam( g, size, waves, frame, contrast );
		}

		private static void DrawSteam( Graphics g, int size, int waves, int frame, bool contrast ) {

			bool hot = waves >= 3;

			// The fine edge keeps light steam readable on a light taskbar.
			int edgeAlpha = size <= 48 ? 215 : 144;
			Color edge = contrast
				? SystemColors.Window
				: Color.FromArgb( hot ? edgeAlpha : edgeAlpha - 24, 98, 100, 99 );
			Color light = contrast
				? SystemColors.WindowText
				: Color.FromArgb( hot ? 248 : 226, 255, 255, 255 );

			using ( var halo = new Pen( edge, Math.Max( 2.9f, 1.55f * 64f / size ) ) )
			using ( var core = new Pen( light, Math.Max( 1.7f, 0.65f * 64f / size ) ) ) {
				halo.StartCap = halo.EndCap = core.StartCap = core.EndCap = LineCap.Round;

				for ( int i = 0; i < ( hot ? 3 : 1 ); i++ ) {
					float x      = hot ? ( 14.2f + i * 11.8f ) : 26f;
					float height = !hot ? 11.3f : ( i == 1 ? 15.1f : ( i == 0 ? 13.2f : 12.6f ) );
					var points   = new PointF[12];

					for ( int step = 0; step < points.Length; step++ ) {
						double t     = (double) step / ( points.Length - 1 );
						double phase = ( 0.92 * t - ( frame % 8 ) / 8.0 ) * 2 * Math.PI + i * 0.59;
						double bend  = Math.Sin( phase ) * ( 1.0 + 0.7 * Math.Sin( Math.PI * t ) );
						points[step] = new PointF( x + (float) bend, 17.9f - (float) t * height );
					}

					g.DrawCurve( halo, points );
					g.DrawCurve( core, points );
				}
			}
		}

		private static Icon IconFrom( Bitmap bitmap ) {

			byte[] image;

			using ( var png = new MemoryStream() ) {
				bitmap.Save( png, ImageFormat.Png );
				image = png.ToArray();
			}

			using ( var ico = new MemoryStream() ) {
				using ( var writer = new BinaryWriter( ico, Encoding.UTF8, true ) ) {
					writer.Write( (ushort) 0 );
					writer.Write( (ushort) 1 );
					writer.Write( (ushort) 1 );
					byte side = bitmap.Width >= 256 ? (byte) 0 : (byte) bitmap.Width;
					writer.Write( side );
					writer.Write( side );
					writer.Write( (byte) 0 );
					writer.Write( (byte) 0 );
					writer.Write( (ushort) 1 );
					writer.Write( (ushort) 32 );
					writer.Write( image.Length );
					writer.Write( 22 );
					writer.Write( image );
					writer.Flush();
				}

				ico.Position = 0;

				using ( var loaded = new Icon( ico ) )
					return new Icon( loaded, loaded.Width, loaded.Height );
			}
		}
	}
}
