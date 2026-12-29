# Portable core verification

Run with the .NET 8 SDK on macOS, Linux, or Windows:

```sh
dotnet run --project tests/CastLogger.Core.Tests/CastLogger.Core.Tests.csproj
```

No NuGet test packages or Windows Desktop runtime are required. The console
runner exits nonzero on any failed assertion and prints one result per case.
The default suite is offline and uses temporary folders and fake clocks; it
never reads or changes real CastLogger settings or producer logs.

The suite checks exact original codec fixtures, Unicode and byte wrapping,
strict datagram framing, fragment limits/reset/flush, source order and activity,
Find/Filter/draft/Return/live presentation, immutable export boundaries,
fieldwise settings fallback, configuration-only persistence, UTF-8 exports and
failure retention, diagnostic allowlists/rotation, and bounded recovery.

The added deterministic cases cover Ethernet/Wi-Fi selection and read-loss recovery, serial cleanup, retired deliveries, capped retry timing, same-address refresh, Stop, terminal error behavior, and logger placement across relaunch/monitor/DPI changes. Network cases use injected sockets and do not alter the machine's network.

Cast self-test cases check one bounded framed datagram with the saved group,
port, interface, encryption on/off, and exact Unicode/whitespace key. They pass
the frame through the normal receiver and decoder, including receive-before-send
completion, unrelated/malformed/truncated receipts, canceled attempts, repeated
clicks, timeout and late receipts, Stop/reconfiguration, interface and sender
failures, and successful retries. Self-test traffic cannot establish proof for
the external producer recovery watchdog. These cases use injected sockets,
sender, and clock; they never send to the real LAN.

Run the same suite against the legacy framework with a .NET 6 runtime installed:

```sh
dotnet run --project tests/CastLogger.Core.Tests/CastLogger.Core.Tests.Legacy.csproj -c Release
```

An optional local UDP test requires permission to bind a loopback socket:

```sh
dotnet run --project tests/CastLogger.Core.Tests/CastLogger.Core.Tests.csproj -- --network
```

That check sends an encrypted frame through a real UDP socket and validates
the decoded result. It does not validate multicast joining, Windows Firewall,
Windows Forms interaction, or suspend/resume on Windows. Those checks require
the Windows application and a real LAN; use `tools/send_fixture.py` as the
producer. The default sender group/key match the application's defaults:

```sh
python3 tools/send_fixture.py --source Fixture --text "Hello Windows"
python3 tools/send_fixture.py --source Fixture --text "日志" --segments 3
python3 tools/send_fixture.py --plain --text "Unencrypted fixture"
```

Use `--interface <local IPv4 address>` to choose a LAN adapter, `--count` to
repeat messages, and `--interval` to set seconds between complete messages.
