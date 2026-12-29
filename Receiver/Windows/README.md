# CastLogger for Windows

A Windows Forms port of the macOS receiver. It joins the same multicast group,
decodes the same v1 frames and the same two codec variants, and keeps the same
callback-level behaviour: one list of sources, one log window per source,
Find/Filter that never mutates the buffer, pause-without-stopping reception, and
export-then-clear.

## Build

Needs a .NET 8 SDK. Windows Forms can be cross-compiled from macOS or Linux with
the Windows targeting pack, so Windows and Visual Studio are not required to
compile; NuGet access is needed to restore Microsoft's runtime packages. There
are no third-party runtime dependencies.

```sh
dotnet run --project tests/CastLogger.Core.Tests/CastLogger.Core.Tests.csproj -c Release
dotnet build src/CastLogger.Windows/CastLogger.Windows.csproj -c Release
dotnet publish src/CastLogger.Windows/CastLogger.Windows.csproj -c Release \
  -r win-x64 --self-contained true -p:PublishSingleFile=true \
  -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true \
  -o artifacts/win-x64
```

Use `win-arm64` instead of `win-x64` for ARM64. `tools/publish.sh` wraps the
publish step on macOS/Linux.

The output is a single unsigned executable with the runtime bundled; native
libraries extract to .NET's temporary cache on first run. It is not code-signed,
so SmartScreen may warn on first launch.

## Windows 7

.NET 8 does not support Windows 7. `src/CastLogger.Windows/CastLogger.Windows.Legacy.csproj`
compiles the same sources against .NET 6 (the last release that supports
Windows 7 SP1) and is published the same way:

```sh
tools/publish-legacy.sh win-x64      # or win-x86
```

Windows 7 SP1 additionally needs Microsoft's Visual C++ 2015–2019
Redistributable of the matching architecture and KB3063858; `api-ms-win-crt-*.dll`
errors also mean the Universal CRT update KB2999226 is missing. `tools/Start-Legacy-With-Trace.cmd`
collects a launch trace, exit code, and crash events into `%LOCALAPPDATA%\CastLogger\Startup`
when the legacy build fails to start. .NET 6 is out of support, so the legacy
build exists for a fixed machine, not for general use.

## Run

1. Put the Windows computer and the sender on the same LAN segment, launch the
   executable, and click **Start listening**. Defaults are `238.2.3.8:2380`,
   encryption on, key `LogCast`.
2. If Windows Firewall prompts, allow the app on the private network. Multicast
   also has to survive the LAN or router; a managed switch or Wi-Fi AP that
   blocks multicast delivers nothing.
3. Double-click a source, or right-click → **Enter logs**, to open its window.

## Source list

A row exists for a source only after one of its datagrams has been received and
decoded; undecodable traffic is counted in the diagnostics but never becomes a
row. **Add source** registers a name before it has ever been heard from, and that
row stays gray with a zeroed meter until the first decoded message.

Rows are never removed. When a source has been silent for longer than the offline
timeout (150 s by default, 1–86 400 s in settings) its row turns gray
(`GrayText`), the tooltip reports `offline`, and the meter empties; the next
decoded message restores it. Active rows always sit above offline ones, each
block keeping a stable order, so a busy source does not make the others move.
Leaving the receiver listening overnight therefore keeps every source that ever
spoke in the list, with only the live ones at the top.

Settings and window placement are stored per user under
`%LOCALAPPDATA%\CastLogger` (`settings.json`, `logger-window.json`). Diagnostic
records live beside them under `Logs`, bounded to a 2 MiB current file plus four
archives, and exclude producer payloads, source IDs, queries, keys, and user
paths. A custom key field left blank keeps the saved key.

## Test with a producer fixture

Python 3's standard library is enough. Run it on this computer or another one on
the same LAN, while the receiver is listening:

```sh
python tools/send_fixture.py --source test-device --text "l_info success: hello"
python tools/send_fixture.py --source test-device --text "multiline" --segments 3 --key LogCast
```

Pass `--interface` when the default route is not the interface you want the
datagram to leave from. `--help` lists the encryption options.

## Tests

`tests/CastLogger.Core.Tests` is a dependency-free console harness that drives
the platform-independent core: codecs against known vectors, framing and segment
completion, source registry ordering and offline ageing, settings round-trips,
window placement clamping, diagnostics bounding and allowlisting, and the
recovery watchdog. It exits non-zero on failure:

```sh
dotnet run --project tests/CastLogger.Core.Tests/CastLogger.Core.Tests.csproj -c Release
dotnet run --project tests/CastLogger.Core.Tests/CastLogger.Core.Tests.Legacy.csproj -c Release
```

`--network` adds a real UDP loopback round trip when the machine allows it.

## Layout

| Path | Contents |
|---|---|
| `src/CastLogger.Core` | Protocol codecs, framing, multicast lifecycle, source registry, settings, export, diagnostics, window placement |
| `src/CastLogger.Windows` | Windows Forms UI, single-instance mutex, adapter selection, resume/session-unlock observers |
| `tests/CastLogger.Core.Tests` | Console test harness (modern and legacy project variants) |
| `tools` | Publish scripts, the Windows 7 trace launcher, the Python sender fixture |
