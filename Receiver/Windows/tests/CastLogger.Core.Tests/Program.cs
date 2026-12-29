//
//  Program.cs
//  CastLogger.Core.Tests
//
//  Purpose: the console test runner: discovers every case, runs it, and reports
//  failures with a non-zero exit code.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using CastLogger.Core;

// A dependency-free runner so the portable core can be checked on macOS/Linux
// even when Windows Desktop and third-party test packages are unavailable.
internal static class Program
{
    private static int Main(string[] args)
    {
        (string Name, Action Run)[] tests =
        [
            ("codec: exact original default/custom/Unicode vectors", CodecKnownVectors),
            ("codec: byte/index/key-step wrap and long key", CodecWrapVectors),
            ("codec: deterministic binary round trips and rejection", CodecRoundTrips),
            ("frame: little-endian bytes and UTF-8 identity", FrameEncoding),
            ("frame: strict length/flag/UTF-8 validation", FrameValidation),
            ("segments: delayed flush and first sender identity", SegmentFlush),
            ("segments: encrypted byte fragments spanning UTF-8", SegmentEncryption),
            ("segments: out-of-order abandonment and explicit reset", SegmentReset),
            ("segments: bounded count and bytes", SegmentCaps),
            ("sources: never-seen order and online promotion", SourceOrder),
            ("sources: strict offline boundary and latest address", SourceTimeout),
            ("sources: throughput steps and exact five-second window", SourceThroughput),
            ("presentation: canonical callbacks and pending display", PresentationFull),
            ("presentation: find ranges, wrapping, callback boundaries", PresentationFind),
            ("presentation: draft query and Return behavior", PresentationDraft),
            ("presentation: callback filter and live projection", PresentationFilter),
            ("presentation: paused capture and immutable export boundary", PresentationSnapshot),
            ("settings: fieldwise malformed fallback and version", SettingsFallback),
            ("settings: exact whitespace/Unicode key and validation", SettingsValidation),
            ("settings: atomic round trip and configuration-only schema", SettingsRoundTrip),
            ("export: canonical UTF-8 including filtered/pending entries", ExportCanonical),
            ("export: unique names and retained content", ExportUnique),
            ("export: failure retains source and cleans temporary file", ExportFailure),
            ("diagnostics: allowlist rejects producer data and secrets", DiagnosticsPrivacy),
            ("diagnostics: bounded rotation and snapshot archive", DiagnosticsRotation),
            ("watchdog: unproven quiet socket remains idle", WatchdogCold),
            ("watchdog: proof, strict deadlines, two attempts", WatchdogRecovery),
            ("watchdog: unavailable/manual/identity boundaries", WatchdogBoundaries),
        ];
        tests = tests.Concat(NetworkRecoveryTests.GetTests()).Concat(WindowGeometryTests.Cases)
            .Concat(StartupDiagnosticsTests.Cases).Concat(CastTestTests.Cases).ToArray();
        int failures = 0;
        foreach ((string name, Action test) in tests)
        {
            try { test(); Console.WriteLine($"PASS {name}"); }
            catch (Exception error) { failures++; Console.Error.WriteLine($"FAIL {name}: {error}"); }
        }
        if (args.Contains("--network", StringComparer.Ordinal))
        {
            try { LoopbackDatagram().GetAwaiter().GetResult(); Console.WriteLine("PASS network: real UDP loopback framing/decoding"); }
            catch (Exception error) { failures++; Console.Error.WriteLine($"FAIL network: {error}"); }
        }
        Console.WriteLine($"{tests.Length + (args.Contains("--network", StringComparer.Ordinal) ? 1 : 0)} tests, {failures} failure(s)");
        return failures == 0 ? 0 : 1;
    }

    private static void CodecKnownVectors()
    {
        // Ciphertexts are the fixture literals in CastRevControllerTests.m;
        // the Unicode vector translates the flipped UTF-8 pass in Utilities.mm.
        CheckVector("LogCast", "flipped-codec", "6b704b4c1c472b725569634a5b");
        CheckVector("CustomKey42", "flipped-codec", "6f606a05324c2c7954423d8b60");
        CheckVector("  密钥  ", "日志 payload", "bf774d24c890587ef066c480358d");
    }

    private static void CheckVector(string key, string text, string hex)
    {
        byte[] plaintext = Encoding.UTF8.GetBytes(text);
        byte[] cipher = Convert.FromHexString(hex);
        Bytes(cipher, ProtocolCodec.Encrypt(plaintext, key));
        Bytes(plaintext, ProtocolCodec.Decrypt(cipher, key));
    }

    private static void CodecWrapVectors()
    {
        byte[] input = Enumerable.Range(0, 768).Select(index => (byte)index).ToArray();
        string key = new(Enumerable.Range(0, 300).Select(index => (char)(33 + index % 90)).ToArray());
        Equal("E5CC2D3842186D5F070FA8FC63B6AF17CA2C4E353B7386DB80B4878192A05489",
            Convert.ToHexString(SHA256.HashData(ProtocolCodec.Encrypt(input, key))));
        Bytes(input, ProtocolCodec.Decrypt(ProtocolCodec.Encrypt(input, key), key));
    }

    private static void CodecRoundTrips()
    {
        Random random = new(781);
        foreach (int count in new[] { 0, 1, 2, 255, 256, 257, 4096, 65000 })
        {
            byte[] input = new byte[count]; random.NextBytes(input);
            byte[] cipher = ProtocolCodec.Encrypt(input, "🔑 exact key ");
            Equal(count, cipher.Length);
            Bytes(input, ProtocolCodec.Decrypt(cipher, "🔑 exact key "));
            if (count == 1) Bytes(input, cipher);
        }
        Throws<ArgumentException>(() => ProtocolCodec.Decrypt([1], ""));
        Throws<ArgumentException>(() => ProtocolCodec.Encrypt([], ""));
    }

    private static void FrameEncoding()
    {
        Bytes(Convert.FromHexString("0100010002010200414243"), ProtocolCodec.Encode("A", [66, 67], true, 258));
        DatagramDecoder decoder = PlainDecoder();
        DecodedLog item = Single(decoder.Decode(ProtocolCodec.Encode("源🔑", Encoding.UTF8.GetBytes("hello\n世界")), "192.0.2.4"));
        Equal(new DecodedLog("源🔑", "hello\n世界", "192.0.2.4"), item);
        Equal(0L, decoder.DecodeFailures);
        _ = ProtocolCodec.Encode(new string('x', 64), new byte[65507 - 8 - 64]);
        Throws<ArgumentException>(() => ProtocolCodec.Encode(new string('x', 65), []));
        Throws<ArgumentException>(() => ProtocolCodec.Encode("", []));
        Throws<ArgumentException>(() => ProtocolCodec.Encode("A", new byte[65499]));
    }

    private static void FrameValidation()
    {
        DatagramDecoder decoder = PlainDecoder();
        byte[] valid = ProtocolCodec.Encode("source", Encoding.UTF8.GetBytes("payload"));
        List<byte[]> malformed = [[], new byte[7], valid[..^1], [.. valid, 1]];
        foreach ((int offset, ushort value) in new[] { (0, (ushort)0), (0, (ushort)65), (2, (ushort)2), (6, (ushort)999) })
        {
            byte[] frame = (byte[])valid.Clone(); BinaryPrimitives.WriteUInt16LittleEndian(frame.AsSpan(offset, 2), value); malformed.Add(frame);
        }
        byte[] invalidId = ProtocolCodec.Encode("A", [1]); invalidId[8] = 255; malformed.Add(invalidId);
        malformed.Add(ProtocolCodec.Encode("A", [0xc0, 0xaf]));
        foreach (byte[] frame in malformed) Equal(0, decoder.Decode(frame, "sender").Count);
        Equal((long)malformed.Count, decoder.DecodeFailures);
        Equal("", Single(decoder.Decode(ProtocolCodec.Encode("A", []), "sender")).Payload);
        DatagramDecoder encrypted = new(new AppSettings());
        Equal(0, encrypted.Decode(ProtocolCodec.Encode("A", []), "sender").Count);
        Equal(1L, encrypted.DecodeFailures);
    }

    private static void SegmentFlush()
    {
        DatagramDecoder decoder = PlainDecoder();
        Equal(0, decoder.Decode(ProtocolCodec.Encode("first", Encoding.UTF8.GetBytes("abc"), true, 0), "first-address").Count);
        Equal(0, decoder.Decode(ProtocolCodec.Encode("changed", Encoding.UTF8.GetBytes("def"), true, 1), "changed-address").Count);
        Equal(6, decoder.BufferedBytes);
        IReadOnlyList<DecodedLog> flushed = decoder.Decode(ProtocolCodec.Encode("single", Encoding.UTF8.GetBytes("tail")), "single-address");
        Equal(2, flushed.Count);
        Equal(new DecodedLog("first", "abcdef", "first-address"), flushed[0]);
        Equal(new DecodedLog("single", "tail", "single-address"), flushed[1]);
        Equal(0, decoder.BufferedBytes);
        decoder.Decode(ProtocolCodec.Encode("old", [65], true, 0), "one");
        Equal(new DecodedLog("old", "A", "one"), Single(decoder.Decode(ProtocolCodec.Encode("new", [66], true, 0), "two")));
        Equal(new DecodedLog("new", "B", "two"), decoder.Decode(ProtocolCodec.Encode("end", []), "three")[0]);
    }

    private static void SegmentEncryption()
    {
        {
            AppSettings settings = new() { EncryptionKey = " 密钥 " };
            DatagramDecoder decoder = new(settings);
            byte[] text = Encoding.UTF8.GetBytes("日🔑志");
            for (int index = 0; index < text.Length; index++)
                Equal(0, decoder.Decode(ProtocolCodec.Encode("fragment", ProtocolCodec.Encrypt([text[index]], settings.EncryptionKey), true, (ushort)index), "address").Count);
            IReadOnlyList<DecodedLog> output = decoder.Decode(ProtocolCodec.Encode("end", ProtocolCodec.Encrypt([65], settings.EncryptionKey)), "address");
            Equal("日🔑志", output[0].Payload); Equal("A", output[1].Payload);
            Equal(0L, decoder.DecodeFailures);
        }
    }

    private static void SegmentReset()
    {
        DatagramDecoder decoder = PlainDecoder();
        decoder.Decode(ProtocolCodec.Encode("source", [65], true, 0), "one");
        Equal(0, decoder.Decode(ProtocolCodec.Encode("source", [66], true, 2), "two").Count);
        Equal(0, decoder.BufferedBytes); Equal(1L, decoder.SegmentOrderMismatches);
        decoder.Decode(ProtocolCodec.Encode("source", [67], true, 1), "two");
        Equal(2L, decoder.SegmentOrderMismatches);
        Equal(1, decoder.Decode(ProtocolCodec.Encode("single", [68]), "one").Count);
        decoder.Decode(ProtocolCodec.Encode("source", [65], true, 0), "one"); decoder.Reset();
        Equal(0, decoder.BufferedBytes);
        Equal("E", Single(decoder.Decode(ProtocolCodec.Encode("single", [69]), "one")).Payload);
        decoder.Decode(ProtocolCodec.Encode("source", [0xe6], true, 0), "one");
        Equal("F", Single(decoder.Decode(ProtocolCodec.Encode("single", [70]), "one")).Payload);
        Equal(1L, decoder.DecodeFailures);
    }

    private static void SegmentCaps()
    {
        DatagramDecoder countDecoder = PlainDecoder();
        for (int index = 0; index < DatagramDecoder.MaximumFragmentCount; index++)
            countDecoder.Decode(ProtocolCodec.Encode("source", [65], true, (ushort)index), "sender");
        Equal(DatagramDecoder.MaximumFragmentCount, countDecoder.BufferedBytes);
        countDecoder.Decode(ProtocolCodec.Encode("source", [65], true, (ushort)DatagramDecoder.MaximumFragmentCount), "sender");
        Equal(0, countDecoder.BufferedBytes); Equal(1L, countDecoder.DecodeFailures);
        DatagramDecoder bytesDecoder = PlainDecoder();
        int remaining = DatagramDecoder.MaximumFragmentBytes;
        ushort segment = 0;
        while (remaining > 0)
        {
            int chunk = Math.Min(65000, remaining);
            bytesDecoder.Decode(ProtocolCodec.Encode("source", Enumerable.Repeat((byte)65, chunk).ToArray(), true, segment++), "sender"); remaining -= chunk;
        }
        Equal(DatagramDecoder.MaximumFragmentBytes, bytesDecoder.BufferedBytes);
        bytesDecoder.Decode(ProtocolCodec.Encode("source", [65], true, segment), "sender");
        Equal(0, bytesDecoder.BufferedBytes); Equal(1L, bytesDecoder.DecodeFailures);
    }

    private static void SourceOrder()
    {
        double now = 100; SourceRegistry sources = new(() => now);
        sources.Register("a"); sources.Register("b"); sources.Register("c"); sources.Register("a"); sources.Register("");
        Equal(3, sources.Count); Sequence(new[] { "a", "b", "c" }, sources.Snapshot(10).Select(item => item.Id));
        True(sources.Snapshot(10).All(item => !item.IsOnline && item.MeterPercent == 0));
        True(sources.Snapshot(10).All(item => item.Address == "-" && item.RecentLogCount == 0));
        sources.Record("c", "c-address"); sources.Record("a", "a-address");
        Sequence(new[] { "c", "a", "b" }, sources.Snapshot(10).Select(item => item.Id));
        now = 110; sources.Snapshot(10); sources.Record("b", "b-address");
        Sequence(new[] { "b", "c", "a" }, sources.Snapshot(10).Select(item => item.Id));
        sources.Record("a", "new"); Sequence(new[] { "b", "a", "c" }, sources.Snapshot(10).Select(item => item.Id));
    }

    private static void SourceTimeout()
    {
        double now = 0; SourceRegistry sources = new(() => now);
        sources.Record("id", "first"); now = 9.999; True(Single(sources.Snapshot(10)).IsOnline);
        now = 10; False(Single(sources.Snapshot(10)).IsOnline);
        now = 11; sources.Record("id", "newest"); now = 4; sources.Record("id", "stale");
        SourceStatus item = Single(sources.Snapshot(10)); Equal("newest", item.Address); True(item.IsOnline);
        now = 20.999; True(Single(sources.Snapshot(10)).IsOnline);
        now = 21; False(Single(sources.Snapshot(10)).IsOnline);
        now = 160; True(Single(sources.Snapshot(0)).IsOnline);
        now = 161; False(Single(sources.Snapshot(0)).IsOnline);
    }

    private static void SourceThroughput()
    {
        foreach ((int count, int meter) in new[] { (1, 25), (9, 25), (10, 50), (49, 50), (50, 75), (99, 75), (100, 100), (150, 100) })
        {
            double now = 10; SourceRegistry sources = new(() => now);
            for (int i = 0; i < count; i++) sources.Record("id", "address");
            Equal(meter, Single(sources.Snapshot(150)).MeterPercent);
            Equal(Math.Min(count, 100), Single(sources.Snapshot(150)).RecentLogCount);
            now = 14.999; Equal(meter, Single(sources.Snapshot(150)).MeterPercent);
            now = 15; Equal(0, Single(sources.Snapshot(150)).MeterPercent);
            Equal(0, Single(sources.Snapshot(150)).RecentLogCount);
        }
    }

    private static void PresentationFull()
    {
        LogPresentation view = new(); view.Append("first\nline"); view.Append(""); view.Append("third");
        Equal(3, view.EntryCount); Equal("", view.RenderedText); view.Reconcile();
        Equal("first\nline\n\nthird\n", view.RenderedText); int version = view.RenderedVersion;
        view.Reconcile(); Equal(version, view.RenderedVersion); view.UpdateQuery("draft"); view.Reconcile();
        Equal(PresentationMode.Full, view.Mode); Equal("first\nline\n\nthird\n", view.RenderedText);
        Throws<NotSupportedException>(() => ((IList<LogEntry>)view.Entries).Clear());
    }

    private static void PresentationFind()
    {
        LogPresentation view = new(); view.Append("Cat cAT\ncat"); view.Append("dog"); view.UpdateQuery("cat"); view.Find();
        Equal("Cat cAT\ncat\ndog\n", view.RenderedText); Sequence(new[] { new TextRange(0, 3), new TextRange(4, 3), new TextRange(8, 3) }, view.FindRanges);
        Equal("1 of 3", view.Status); view.Navigate(-1); Equal(2, view.CurrentFindIndex); view.Navigate(1); Equal(0, view.CurrentFindIndex);
        view.Append("CAT"); view.Reconcile(); Equal(4, view.FindRanges.Count); Equal(0, view.CurrentFindIndex);
        view.UpdateQuery("aaa"); view.Append("aaaaa"); view.Find(); Equal(1, view.FindRanges.Count);
        view.Clear(); view.Append("ab"); view.Append("cd"); view.UpdateQuery("b\nc"); view.Find();
        Equal(0, view.FindRanges.Count); Equal("No matches", view.Status);
        view.UpdateQuery("xy"); view.Find(); view.Append("XY"); view.Reconcile(); Equal("1 of 1", view.Status); Equal(0, view.CurrentFindIndex);
    }

    private static void PresentationDraft()
    {
        LogPresentation view = new(); view.Append("old old new"); view.UpdateQuery("old"); view.Find();
        view.Find(returnTrigger: true); Equal(1, view.CurrentFindIndex);
        view.UpdateQuery("new"); False(view.IsFindNavigationEnabled); Equal(2, view.FindRanges.Count);
        view.Navigate(-1); Equal(1, view.CurrentFindIndex); view.Append("old new"); view.Reconcile(); Equal(3, view.FindRanges.Count);
        view.Find(returnTrigger: true); Equal(2, view.FindRanges.Count); Equal(0, view.CurrentFindIndex);
        view.Find(returnTrigger: true); Equal(1, view.CurrentFindIndex); view.UpdateQuery(""); view.Find(returnTrigger: true);
        Equal(PresentationMode.Full, view.Mode); Equal("", view.Query); Equal(0, view.FindRanges.Count);
    }

    private static void PresentationFilter()
    {
        LogPresentation view = new(); view.Append("keep\nwhole callback"); view.Append("discard"); view.Append("KEEP two");
        view.UpdateQuery("keep"); view.Filter(); Equal("keep\nwhole callback\nKEEP two\n", view.RenderedText); Equal(3, view.EntryCount);
        view.UpdateQuery("draft"); view.Append("keep live"); view.Append("draft only"); view.Reconcile();
        Equal("keep\nwhole callback\nKEEP two\nkeep live\n", view.RenderedText); view.Filter(); Equal("draft only\n", view.RenderedText);
        view.Reset(); Equal(PresentationMode.Full, view.Mode); Equal(5, view.EntryCount); True(view.RenderedText.Contains("discard\n", StringComparison.Ordinal));
    }

    private static void PresentationSnapshot()
    {
        LogPresentation view = new(); view.Append("displayed"); view.Reconcile(); view.Append("paused");
        Equal("displayed\n", view.RenderedText); LogExportSnapshot snapshot = view.CaptureExport(); Equal(2, snapshot.Entries.Count);
        view.Append("after boundary"); Equal(2, snapshot.Entries.Count); view.RemoveExported(snapshot);
        Equal("after boundary\n", view.RenderedText); Equal(1, view.EntryCount); Equal(PresentationMode.Full, view.Mode);
        view.Clear(); view.Append("later same text"); view.RemoveExported(snapshot); Equal(1, view.EntryCount);
        Throws<NotSupportedException>(() => ((IList<LogEntry>)snapshot.Entries).Clear());
    }

    private static void SettingsFallback()
    {
        using TemporaryDirectory temp = new(); SettingsStore store = new(temp.Path);
        Equal(new AppSettings(), store.Load()); string path = System.IO.Path.Combine(temp.Path, "settings.json");
        File.WriteAllText(path, "{\"group\":\"239.4.5.6\",\"port\":\"bad\",\"encrypted\":false,\"encryptionKey\":\" exact \",\"offlineTimeoutSeconds\":7,\"outputDirectory\":\"relative\",\"interfaceAddress\":\"192.0.2.8\"}");
        AppSettings loaded = store.Load(); Equal("239.4.5.6", loaded.Group); Equal(2380, loaded.Port); False(loaded.Encrypted);
        Equal(" exact ", loaded.EncryptionKey); Equal(7, loaded.OfflineTimeoutSeconds); Equal<string?>(null, loaded.OutputDirectory); Equal("192.0.2.8", loaded.InterfaceAddress);
        foreach (string invalid in new[] { "{broken", "[]", "null", "{\"version\":2,\"port\":3000}", "{\"version\":\"1\",\"port\":3000}", "{\"group\":\"1.2.3.4\",\"port\":65535,\"encryptionKey\":\"\",\"offlineTimeoutSeconds\":0}" })
        { File.WriteAllText(path, invalid); Equal(new AppSettings(), store.Load()); }
    }

    private static void SettingsValidation()
    {
        new AppSettings { EncryptionKey = "  密钥🔑  " }.Validate(); new AppSettings { EncryptionKey = " " }.Validate();
        foreach (AppSettings invalid in new[] {
            new AppSettings { Group = "238.02.3.8" }, new AppSettings { Group = "223.1.2.3" }, new AppSettings { Group = "ff02::1" },
            new AppSettings { Port = 0 }, new AppSettings { Port = 65535 },
            new AppSettings { EncryptionKey = "" }, new AppSettings { OfflineTimeoutSeconds = 86401 },
            new AppSettings { OutputDirectory = "relative" }, new AppSettings { InterfaceAddress = "host.local" } })
            Throws<ArgumentException>(invalid.Validate);
        new AppSettings { Group = "224.0.0.0", Port = 1, OfflineTimeoutSeconds = 1 }.Validate();
        new AppSettings { Group = "239.255.255.255", Port = 65534, OfflineTimeoutSeconds = 86400 }.Validate();
    }

    private static void SettingsRoundTrip()
    {
        using TemporaryDirectory temp = new(); SettingsStore store = new(temp.Path);
        AppSettings original = new() { Group = "239.12.34.56", Port = 3456, Encrypted = false, EncryptionKey = "  密钥🔑  ", OfflineTimeoutSeconds = 42, OutputDirectory = temp.Path, InterfaceAddress = "192.0.2.8" };
        store.Save(original); Equal(original, store.Load()); string path = System.IO.Path.Combine(temp.Path, "settings.json"); byte[] before = File.ReadAllBytes(path);
        Throws<ArgumentException>(() => store.Save(original with { Port = 0 })); Bytes(before, File.ReadAllBytes(path));
        store.Save(original with { Port = 1234 }); Equal(1234, store.Load().Port);
        using JsonDocument json = JsonDocument.Parse(File.ReadAllBytes(path));
        Sequence(new[] { "encrypted", "encryptionKey", "group", "interfaceAddress", "offlineTimeoutSeconds", "outputDirectory", "port", "version" }, json.RootElement.EnumerateObject().Select(field => field.Name).OrderBy(name => name, StringComparer.Ordinal));
        Equal(1, Directory.GetFiles(temp.Path).Length); False(File.ReadAllText(path).Contains("payload", StringComparison.Ordinal));
    }

    private static void ExportCanonical()
    {
        using TemporaryDirectory temp = new(); LogPresentation view = new();
        view.Append("日志 keep\nline"); view.Append("hidden"); view.UpdateQuery("keep"); view.Filter(); view.Append("pending 🔑");
        string path = LogExporter.Export(view.CaptureExport(), new AppSettings { OutputDirectory = temp.Path });
        Bytes(Encoding.UTF8.GetBytes("日志 keep\nline\nhidden\npending 🔑\n"), File.ReadAllBytes(path));
        Equal(3, view.EntryCount); Equal("日志 keep\nline\n", view.RenderedText); Equal(1, Directory.GetFiles(temp.Path).Length);
    }

    private static void ExportUnique()
    {
        using TemporaryDirectory temp = new(); LogPresentation view = new(); view.Append("first");
        DateTime timestamp = new(2026, 10, 9, 12, 34, 56, 789);
        string first = LogExporter.Export(view.CaptureExport(), new AppSettings { OutputDirectory = temp.Path }, timestamp);
        view.Clear(); view.Append("second"); string second = LogExporter.Export(view.CaptureExport(), new AppSettings { OutputDirectory = temp.Path }, timestamp);
        False(first == second); Equal("first\n", File.ReadAllText(first)); Equal("second\n", File.ReadAllText(second));
        Equal("2026-10-09 12-34-56.789-1.log", System.IO.Path.GetFileName(second));
    }

    private static void ExportFailure()
    {
        using TemporaryDirectory temp = new(); LogPresentation view = new(); view.Append("retained");
        Throws<DirectoryNotFoundException>(() => LogExporter.Export(view.CaptureExport(), new AppSettings { OutputDirectory = System.IO.Path.Combine(temp.Path, "missing") }));
        Equal(1, view.EntryCount); view.Append("\ud800");
        Throws<EncoderFallbackException>(() => LogExporter.Export(view.CaptureExport(), new AppSettings { OutputDirectory = temp.Path }));
        Equal(2, view.EntryCount); Equal(0, Directory.GetFiles(temp.Path).Length);
        view.Clear(); Throws<InvalidOperationException>(() => LogExporter.Export(view.CaptureExport(), new AppSettings { OutputDirectory = temp.Path }));
    }

    private static void DiagnosticsPrivacy()
    {
        using TemporaryDirectory temp = new(); string diagnosticPath = System.IO.Path.Combine(temp.Path, "diagnostics");
        using (DiagnosticService diagnostics = new(diagnosticPath))
        {
            diagnostics.Record("producer-secret-event", new() { ["payload"] = "DO_NOT_SAVE" });
            diagnostics.Record("user_action", new() { ["action"] = "not-a-real-action", ["result"] = "succeeded" });
            diagnostics.Record("application_launch", new() {
                ["payload"] = "DO_NOT_SAVE", ["source_id"] = "DO_NOT_SAVE", ["key"] = "DO_NOT_SAVE", ["path"] = "DO_NOT_SAVE",
                ["state"] = "DO_NOT_SAVE", ["reason"] = "DO_NOT_SAVE", ["version"] = "1.2.DO_NOT_SAVE", ["group"] = "239.1.2.3",
                ["generation"] = 12, ["entries"] = "DO_NOT_SAVE", ["encrypted"] = true, ["traffic_age"] = double.NaN,
            });
            diagnostics.Record("user_action", new() { ["action"] = "find", ["result"] = "succeeded", ["entries"] = 3 });
            diagnostics.Record("cast_test_confirmed", new() { ["generation"] = 12, ["payload"] = "DO_NOT_SAVE", ["key"] = "DO_NOT_SAVE" });
            diagnostics.Record("cast_test_failed", new() { ["generation"] = 13, ["source_id"] = "DO_NOT_SAVE" });
            diagnostics.Increment("unknown_counter"); diagnostics.Increment("datagrams_received", -1);
            string snapshot = diagnostics.Export(temp.Path);
            string content = File.ReadAllText(System.IO.Path.Combine(snapshot, "diagnostics.jsonl")); False(content.Contains("DO_NOT_SAVE", StringComparison.Ordinal));
            using JsonDocument record = JsonDocument.Parse(File.ReadLines(System.IO.Path.Combine(snapshot, "diagnostics.jsonl")).First());
            Equal("application_launch", record.RootElement.GetProperty("event").GetString()); Equal(12, record.RootElement.GetProperty("generation").GetInt32());
            Equal("239.1.2.3", record.RootElement.GetProperty("group").GetString()); False(record.RootElement.TryGetProperty("traffic_age", out _)); False(record.RootElement.TryGetProperty("payload", out _));
            Equal(4, File.ReadLines(System.IO.Path.Combine(snapshot, "diagnostics.jsonl")).Count());
            True(content.Contains("cast_test_confirmed", StringComparison.Ordinal));
            True(content.Contains("cast_test_failed", StringComparison.Ordinal));
        }
    }

    private static void DiagnosticsRotation()
    {
        using TemporaryDirectory temp = new(); string logs = System.IO.Path.Combine(temp.Path, "logs"); Directory.CreateDirectory(logs);
        string active = System.IO.Path.Combine(logs, "diagnostics.jsonl");
        // Preload a full archive so a single queued record deterministically rotates.
        File.WriteAllBytes(active, new byte[2 * 1024 * 1024]);
        for (int index = 1; index <= 4; index++) File.WriteAllText(System.IO.Path.Combine(logs, $"diagnostics.{index}.jsonl"), $"archive-{index}\n");
        using DiagnosticService diagnostics = new(logs); diagnostics.Record("application_launch");
        string first = diagnostics.Export(temp.Path);
        Equal(5, Directory.GetFiles(logs).Length); Equal(2L * 1024 * 1024, new FileInfo(System.IO.Path.Combine(logs, "diagnostics.1.jsonl")).Length);
        Equal("archive-3\n", File.ReadAllText(System.IO.Path.Combine(logs, "diagnostics.4.jsonl")));
        Equal(1, File.ReadLines(System.IO.Path.Combine(first, "diagnostics.jsonl")).Count());
        diagnostics.Record("application_end"); string second = diagnostics.Export(temp.Path); False(first == second);
        Equal(1, File.ReadLines(System.IO.Path.Combine(first, "diagnostics.jsonl")).Count()); Equal(2, File.ReadLines(System.IO.Path.Combine(second, "diagnostics.jsonl")).Count());
        Equal(5, Directory.GetFiles(first).Length); diagnostics.Dispose();
        Throws<ObjectDisposedException>(() => diagnostics.Export(temp.Path));
    }

    private static void WatchdogCold()
    {
        RecoveryWatchdog watchdog = new(); watchdog.Ready("target", 0);
        False(watchdog.HasProof); Equal<double?>(null, watchdog.NextDeadline); False(watchdog.Poll(100000)); Equal(0, watchdog.Attempt);
    }

    private static void WatchdogRecovery()
    {
        RecoveryWatchdog watchdog = new(); watchdog.RecordTraffic("target", 100);
        True(watchdog.HasProof); Equal<double?>(190, watchdog.NextDeadline); False(watchdog.Poll(189.999)); True(watchdog.Poll(190));
        Equal(1, watchdog.Attempt); Equal<double?>(240, watchdog.NextDeadline); watchdog.Ready("target", 191); Equal<double?>(206, watchdog.NextDeadline);
        False(watchdog.Poll(205.999)); True(watchdog.Poll(206)); Equal(2, watchdog.Attempt);
        watchdog.Ready("target", 207); Equal<double?>(222, watchdog.NextDeadline); False(watchdog.Poll(222)); True(watchdog.IsExhausted); Equal<double?>(null, watchdog.NextDeadline);
        False(watchdog.Poll(10000)); watchdog.RecordTraffic("target", 300); False(watchdog.IsExhausted); Equal(0, watchdog.Attempt); Equal<double?>(390, watchdog.NextDeadline);
    }

    private static void WatchdogBoundaries()
    {
        RecoveryWatchdog watchdog = new(); watchdog.RecordTraffic("target", 0); True(watchdog.Poll(90)); watchdog.Unavailable(92);
        Equal<double?>(140, watchdog.NextDeadline); False(watchdog.Poll(139)); False(watchdog.Poll(140)); True(watchdog.IsExhausted);
        watchdog.Reset(retainProof: true); True(watchdog.HasProof); watchdog.Ready("target", 200, newIntent: true);
        Equal(1, watchdog.Attempt); Equal<double?>(215, watchdog.NextDeadline); True(watchdog.Poll(215)); watchdog.Ready("target", 240);
        Equal<double?>(250, watchdog.NextDeadline); False(watchdog.Poll(250)); True(watchdog.IsExhausted);
        watchdog.Reset(retainProof: true); watchdog.Ready("different", 300); False(watchdog.HasProof); Equal<double?>(null, watchdog.NextDeadline);
        watchdog.RecordTraffic("target", 400); watchdog.Reset(); False(watchdog.HasProof); False(watchdog.Poll(10000));
    }

    private static async Task LoopbackDatagram()
    {
        using Socket receiver = new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        receiver.Bind(new IPEndPoint(IPAddress.Loopback, 0)); using Socket sender = new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        byte[] frame = ProtocolCodec.Encode("loopback", ProtocolCodec.Encrypt(Encoding.UTF8.GetBytes("real UDP 日志"), "LogCast"));
        byte[] buffer = new byte[65535]; using CancellationTokenSource timeout = new(TimeSpan.FromSeconds(3));
        Task<SocketReceiveFromResult> receive = receiver.ReceiveFromAsync(buffer.AsMemory(), SocketFlags.None, new IPEndPoint(IPAddress.Any, 0), timeout.Token).AsTask();
        await sender.SendToAsync(frame.AsMemory(), SocketFlags.None, receiver.LocalEndPoint!, timeout.Token);
        SocketReceiveFromResult received = await receive; DecodedLog decoded = Single(new DatagramDecoder(new AppSettings()).Decode(buffer[..received.ReceivedBytes], "127.0.0.1"));
        Equal(new DecodedLog("loopback", "real UDP 日志", "127.0.0.1"), decoded);
    }

    private static DatagramDecoder PlainDecoder() => new(new AppSettings { Encrypted = false });
    private static T Single<T>(IReadOnlyList<T> items) { Equal(1, items.Count); return items[0]; }
    private static void True(bool condition) { if (!condition) throw new InvalidOperationException("Expected true."); }
    private static void False(bool condition) => True(!condition);
    private static void Equal<T>(T expected, T actual)
    {
        if (!EqualityComparer<T>.Default.Equals(expected, actual)) throw new InvalidOperationException($"Expected <{expected}>; got <{actual}>.");
    }
    private static void Bytes(byte[] expected, byte[] actual)
    {
        if (!expected.AsSpan().SequenceEqual(actual)) throw new InvalidOperationException($"Byte mismatch (expected {Convert.ToHexString(expected.AsSpan(0, Math.Min(40, expected.Length)))}; got {Convert.ToHexString(actual.AsSpan(0, Math.Min(40, actual.Length)))}).");
    }
    private static void Sequence<T>(IEnumerable<T> expected, IEnumerable<T> actual)
    {
        T[] left = expected.ToArray(); T[] right = actual.ToArray();
        if (!left.SequenceEqual(right)) throw new InvalidOperationException($"Expected [{string.Join(", ", left)}]; got [{string.Join(", ", right)}].");
    }
    private static void Throws<T>(Action action) where T : Exception
    {
        try { action(); } catch (T) { return; }
        throw new InvalidOperationException($"Expected {typeof(T).Name}.");
    }
    private sealed class TemporaryDirectory : IDisposable
    {
        public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "castlogger-tests-" + Guid.NewGuid().ToString("N"));
        public TemporaryDirectory() => Directory.CreateDirectory(Path);
        public void Dispose() => Directory.Delete(Path, recursive: true);
    }
}
