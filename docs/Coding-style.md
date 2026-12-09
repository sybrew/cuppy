# Coding style

Use the same conventions in Cuppy’s app, setup programs, build scripts and tests. The repository’s `.editorconfig` sets indentation and line endings. Keep examples and source embedded in other files consistent with the language that runs them.

## Layout

Use tabs displayed at four columns in PowerShell, C# and VBScript. Use four spaces in Python and two spaces in YAML and XML. End text files with a newline and trim trailing whitespace. Use LF except in Windows batch files, which use CRLF. Preserve fixture bytes, protocol data and literal strings. Keep the UTF-8 BOM on PowerShell files that need it for non-ASCII text in Windows PowerShell 5.1.

Leave a blank line between a statement and the next control structure at the same level. Place a comment about that structure directly above it, after the blank line. Keep related clauses such as `else`, `catch` and `finally` together. In a function with several statements, separate the body from the header or parameter block and leave a blank line before the final return.

Align related assignments and table entries in short groups. Split a group if a long name would leave a large gap. Wrap calls at argument boundaries.

## PowerShell

Use full command names and keep scripts compatible with Windows PowerShell 5.1. Put opening braces on the header line and keep `} elseif`, `} else`, `} catch` and `} finally` on one line. Keep braces around every control body. A short guard can fit on one line.

```powershell
if ( -not $requests ) { return }

foreach ( $request in $requests ) {
	$names.Add( $request.Image )
}
```

Pad control conditions and nonempty .NET argument lists. Keep calls such as `$stream.Dispose()`, array indexes and casts intact. Use PowerShell’s command syntax for cmdlets and functions. End a continued Boolean expression with its operator so Windows PowerShell can parse the next line.

## C#

Put namespace, type, member and control braces on the header line. Pad nonempty argument lists and conditions. Start continued conditions with their Boolean operator. These rules also apply to C# compiled by `Add-Type`.

Use braces for paired branches, multiline conditions, nested branches, declarations, multiple statements and `do … while` loops. For a simple unpaired control, indent the single statement on the next line. A short `break;`, `continue;` or `return;` may share the header. Put a return with a value on its own line.

```csharp
if ( requests.Count == 0 )
	return string.Empty;
```

Keep required blocks for exception handling and local lifetimes. Consecutive `using` statements may share a body.

## Python and automation

Use ordinary Python call syntax and one space around assignment operators. Separate a compound statement from the preceding sibling statement with a blank line. Keep `elif`, `else`, `except` and `finally` attached to their clauses.

In batch scripts, group commands with parentheses and keep `) else (` together. Use spaces throughout YAML, including script blocks. Apply the relevant shell’s spacing and control-flow conventions inside those blocks.

## Verification

Review indentation and line endings first, then spacing and alignment, then grouping and wrapping. Parse or compile each affected language and run its behavioral tests. After editing the launcher source, [rebuild the launcher and test the packages in a fresh directory](Windows.md#build-the-windows-downloads). Keep published downloads and their checksums together and unchanged.
