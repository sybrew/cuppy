// SPDX-FileCopyrightText: 2026 Sybre Waaijer, CyberWire B.V.
// SPDX-License-Identifier: MIT

using System;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace Caffeinated {
	public sealed class DisplayBlocker {
		public string Kind, Image, Reason;
		public string[] Commands;
	}

	// The tray supplies snapshots. This window never queries processes directly.
	public sealed class BlockerWindow : Form {
		private static readonly Size DefaultClient = new Size( 1280, 640 );
		private readonly Label heading             = new Label();
		private readonly Label message             = new Label();
		private readonly Panel list                = new Panel();
		private readonly List<BlockerCard> cards   = new List<BlockerCard>();
		private readonly Font headingFont, titleFont, valueFont;
		private readonly Font pageFont;
		private Color surface, raised, ink, secondary, border;
		private string theme;
		private bool arranging;

		[DllImport( "dwmapi.dll" )]
		private static extern int DwmSetWindowAttribute( IntPtr window, int attribute, ref int value, int size );

		[DllImport( "uxtheme.dll", CharSet = CharSet.Unicode, ExactSpelling = true )]
		private static extern int SetWindowTheme( IntPtr window, string app, string classes );

		[DllImport( "user32.dll" )]
		private static extern uint GetDpiForWindow( IntPtr window );

		public BlockerWindow() {

			AutoScaleMode       = AutoScaleMode.Dpi;
			AutoScaleDimensions = new SizeF( 96, 96 );
			pageFont            = new Font( "Segoe UI", 9.5f );
			Font                = pageFont;

			headingFont = new Font( "Segoe UI Semibold", 16 );
			titleFont   = new Font( "Segoe UI Semibold", 11 );
			valueFont   = new Font( "Consolas", 9.5f );

			Text          = "Cuppy";
			StartPosition = FormStartPosition.CenterScreen;
			ClientSize    = DefaultClient;
			MinimumSize   = new Size( 340, 220 );
			ShowInTaskbar = true;
			Padding       = new Padding( 16, 12, 16, 12 );

			heading.Text        = "Display blockers";
			heading.Font        = headingFont;
			heading.AutoSize    = true;
			heading.Dock        = DockStyle.Top;
			heading.Padding     = new Padding( 0, 0, 0, 12 );
			heading.UseMnemonic = false;

			list.Dock           = DockStyle.Fill;
			list.AutoScroll     = true;
			list.AccessibleName = "Current display requests";

			list.ClientSizeChanged += delegate { ArrangeCards(); };
			Shown                  += delegate { ArrangeCards(); };
			list.HandleCreated     += delegate { ApplyNativeTheme(); };

			message.Dock        = DockStyle.Top;
			message.AutoSize    = true;
			message.UseMnemonic = false;
			message.Text        = "Waiting for the power reader.";

			list.Controls.Add( message );
			Controls.Add( list );
			Controls.Add( heading );
			SetTheme( "Light" );
		}

		public void SetTheme( string mode ) {

			theme     = mode;
			bool dark = mode == "Dark";
			bool high = mode == "HighContrast";

			// High contrast uses the Windows palette for the page and its cards.
			surface   = dark ? Color.FromArgb( 32, 32, 32 ) : high ? SystemColors.Window : SystemColors.Control;
			raised    = dark ? Color.FromArgb( 45, 45, 45 ) : SystemColors.Window;
			ink       = dark ? Color.FromArgb( 243, 243, 243 ) : SystemColors.WindowText;
			secondary = dark ? Color.FromArgb( 201, 201, 201 ) : high ? ink : Color.FromArgb( 74, 74, 74 );
			border    = dark ? Color.FromArgb( 96, 96, 96 ) : high ? ink : SystemColors.ControlDark;

			BackColor         = list.BackColor = surface;
			ForeColor         = heading.ForeColor = ink;
			message.ForeColor = secondary;

			foreach ( BlockerCard card in cards )
				card.SetColors( raised, ink, secondary, border );

			ApplyNativeTheme();
		}

		protected override void OnHandleCreated( EventArgs e ) {

			base.OnHandleCreated( e );
			ApplyNativeTheme();
		}

		// Form.Load runs on the first opening, after WinForms has scaled the
		// controls. Subsequent tray openings preserve the user's own bounds.
		protected override void OnLoad( EventArgs e ) {

			base.OnLoad( e );
			Rectangle work = Screen.FromPoint( Cursor.Position ).WorkingArea;

			// Get the real frame metrics and DPI on the monitor of the tray click.
			// The initial form handle may have been created on another monitor.
			Bounds  = CenterIn( work, Size );
			int dpi = (int) GetDpiForWindow( Handle );

			if ( dpi <= 0 )
				dpi = 96;

			Size frame        = new Size( Width - ClientSize.Width, Height - ClientSize.Height );
			Rectangle initial = InitialBounds( work, dpi, frame );
			MinimumSize = new Size(
				Math.Min( ScaleDip( 340, dpi ), initial.Width ),
				Math.Min( ScaleDip( 220, dpi ), initial.Height )
			);
			Bounds = initial;
		}

		private static int ScaleDip( int value, int dpi ) {
			return (int) Math.Round( value * dpi / 96.0, MidpointRounding.AwayFromZero );
		}

		private static Rectangle CenterIn( Rectangle work, Size preferred ) {

			int width  = Math.Min( preferred.Width, work.Width );
			int height = Math.Min( preferred.Height, work.Height );

			return new Rectangle(
				work.Left + ( work.Width - width ) / 2,
				work.Top + ( work.Height - height ) / 2,
				width, height
			);
		}

		private static Rectangle InitialBounds( Rectangle work, int dpi, Size frame ) {

			int margin     = ScaleDip( 12, dpi );
			Rectangle room = Rectangle.Inflate( work, -margin, -margin );

			if ( room.Width < 1 || room.Height < 1 )
				room = work;

			return CenterIn( room, new Size(
				ScaleDip( DefaultClient.Width, dpi ) + frame.Width,
				ScaleDip( DefaultClient.Height, dpi ) + frame.Height
			) );
		}

		private void ApplyNativeTheme() {

			int dark = theme == "Dark" ? 1 : 0;

			if ( IsHandleCreated )
				DwmSetWindowAttribute( Handle, 20, ref dark, sizeof( int ) );

			if ( list != null && list.IsHandleCreated )
				SetWindowTheme( list.Handle, dark == 1 ? "DarkMode_Explorer" : null, null );
		}

		public void SetContent( string status, DisplayBlocker[] requests ) {

			list.SuspendLayout();

			try {
				foreach ( BlockerCard card in cards )
					card.Dispose();

				cards.Clear();
				list.AutoScrollPosition = Point.Empty;
				message.Text            = status;
				message.Visible         = requests.Length == 0;

				foreach ( DisplayBlocker request in requests ) {
					BlockerCard card = new BlockerCard( request, titleFont, valueFont );
					card.SetColors( raised, ink, secondary, border );
					cards.Add( card );
					list.Controls.Add( card );
				}
			} finally {
				list.ResumeLayout();
			}

			ArrangeCards();
		}

		private void ArrangeCards() {

			if ( arranging ) return;

			arranging = true;
			list.SuspendLayout();

			try {
				int width  = Math.Max( 40, list.Width );
				int gap    = Math.Max( 5, Font.Height / 2 );
				int height = ArrangeCardsAtWidth( width, gap );

				if ( height > list.Height )
					height = ArrangeCardsAtWidth(
						Math.Max( 40, width - SystemInformation.VerticalScrollBarWidth ), gap
					);

				list.AutoScrollMinSize = new Size( 0, height );
			} finally {
				list.ResumeLayout();
				arranging = false;
			}
		}

		private int ArrangeCardsAtWidth( int width, int gap ) {

			int y = 0;

			foreach ( BlockerCard card in cards ) {
				int height    = card.Fit( width );
				card.Location = new Point( 0, y + list.AutoScrollPosition.Y );
				y += height + gap;
			}

			return Math.Max( 0, y - gap );
		}

		protected override void Dispose( bool disposing ) {

			base.Dispose( disposing );

			if ( disposing ) {
				headingFont.Dispose();
				titleFont.Dispose();
				valueFont.Dispose();
				pageFont.Dispose();
			}
		}

		private sealed class BlockerCard : Panel {
			private readonly Label name           = new Label(), kind = new Label();
			private readonly List<Label> labels   = new List<Label>();
			private readonly List<TextBox> values = new List<TextBox>();
			private Color edge;

			internal BlockerCard( DisplayBlocker item, Font titleFont, Font valueFont ) {

				// Windows normally preserves the existing panel pixels as it grows.
				// Our painted border moves, so erase and repaint the whole card.
				SetStyle(
					ControlStyles.UserPaint | ControlStyles.ResizeRedraw
						| ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint,
					true
				);

				string image    = item.Image ?? "";
				string category = ( item.Kind ?? "" ).ToUpperInvariant();
				string title    = image;

				if ( category == "PROCESS" ) {
					// Image can also be an NT device path. Display the reported
					// string verbatim even if it is not a valid filesystem path.
					int split = Math.Max( image.LastIndexOf( '\\' ), image.LastIndexOf( '/' ) );

					if ( split >= 0 && split + 1 < image.Length )
						title = image.Substring( split + 1 );
				}

				kind.Text = category == "PROCESS" ? "Process"
					: category == "DRIVER" ? "Driver"
					: category == "SERVICE" ? "Service" : "Request";

				name.Text        = title.Length > 0 ? title : "Unnamed display request";
				name.Font        = titleFont;
				name.UseMnemonic = kind.UseMnemonic = false;
				kind.TextAlign   = ContentAlignment.MiddleRight;
				AccessibleRole   = AccessibleRole.Grouping;
				AccessibleName   = name.Text;
				Controls.Add( name );
				Controls.Add( kind );

				AddField( "Reason", item.Reason, null );

				if ( category == "PROCESS" && image.Length > 0 )
					AddField( "Path", image, valueFont );

				if ( item.Commands != null && item.Commands.Length > 0 )
					AddField(
						item.Commands.Length == 1 ? "Command line" : "Command lines",
						string.Join( Environment.NewLine, item.Commands ), valueFont
					);
			}

			private void AddField( string caption, string text, Font font ) {

				if ( string.IsNullOrWhiteSpace( text ) ) return;

				Label label = new Label {
					Text        = caption,
					UseMnemonic = false
				};
				TextBox value = new TextBox {
					Text             = text,
					AccessibleName   = caption + " for " + name.Text,
					ReadOnly         = true,
					Multiline        = true,
					WordWrap         = true,
					BorderStyle      = BorderStyle.None,
					TabStop          = true,
					ShortcutsEnabled = true,
					TabIndex         = values.Count
				};

				if ( font != null )
					value.Font = font;

				labels.Add( label );
				values.Add( value );
				Controls.Add( label );
				Controls.Add( value );
			}

			internal void SetColors( Color fill, Color text, Color muted, Color line ) {

				BackColor      = fill;
				name.ForeColor = text;
				kind.ForeColor = muted;
				edge           = line;

				foreach ( Label label in labels )
					label.ForeColor = muted;

				foreach ( TextBox value in values ) {
					value.BackColor = fill;
					value.ForeColor = text;
				}

				Invalidate();
			}

			internal int Fit( int width ) {

				int pad       = Math.Max( 8, Font.Height * 3 / 4 );
				int inside    = Math.Max( 1, width - 2 * pad );
				int typeWidth = Math.Min( inside / 3, kind.PreferredWidth + pad );
				TextFormatFlags flags = TextFormatFlags.WordBreak
					| TextFormatFlags.NoPrefix | TextFormatFlags.TextBoxControl;

				int nameWidth = Math.Max( 1, inside - typeWidth );
				int top       = TextRenderer.MeasureText(
					name.Text, name.Font, new Size( nameWidth, int.MaxValue ), flags
				).Height;
				name.SetBounds( pad, pad, nameWidth, top );
				kind.SetBounds( width - pad - typeWidth, pad, typeWidth, top );

				int y          = pad + top;
				int labelWidth = TextRenderer.MeasureText( "Command lines", Font ).Width + pad;
				bool stacked   = inside < 3 * labelWidth;

				for ( int i = 0; i < values.Count; ++i ) {
					y += i == 0 ? pad : Math.Max( 4, pad / 2 );
					Label label   = labels[i];
					TextBox value = values[i];
					label.SetBounds( pad, y, stacked ? inside : labelWidth, Font.Height + 2 );

					if ( stacked )
						y += label.Height + 2;

					int fieldX = stacked ? pad : pad + labelWidth;

					// Keep the previous height while measuring the new wrap width.
					// Collapsing each native edit to one line first produces unnecessary
					// exposed strips during a live resize.
					value.SetBounds( fieldX, y, Math.Max( 1, width - pad - fieldX ), value.Height );

					// Count wrapped lines in the native edit control. This also
					// handles a long uninterrupted command or device path.
					if ( value.IsHandleCreated ) {
						int lines    = 1 + value.GetLineFromCharIndex( value.TextLength );
						value.Height = Math.Max( 1, lines ) * value.Font.Height + 3;
					} else {
						value.Height = TextRenderer.MeasureText(
							value.Text, value.Font, new Size( value.Width, int.MaxValue ), flags
						).Height + 3;
					}

					y += Math.Max( label.Height, value.Height );
				}

				Size = new Size( width, y + pad );

				return Height;
			}

			protected override void OnPaint( PaintEventArgs e ) {

				base.OnPaint( e );
				ControlPaint.DrawBorder( e.Graphics, ClientRectangle, edge, ButtonBorderStyle.Solid );
			}
		}
	}
}
