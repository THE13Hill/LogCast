//
//  WindowGeometryTests.cs
//  CastLogger.Core.Tests
//
//  Purpose: tests window geometry persistence: per-display bounds, DPI scaling, and
//  clamping.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Text.Json;
using CastLogger.Core;

internal static class WindowGeometryTests
{
    public static (string Name, Action Run)[] Cases => new (string Name, Action Run)[]
    {
        ("geometry: first default and selected display", DefaultWindow),
        ("geometry: normal bounds survive storage and relaunch", RoundTrip),
        ("geometry: malformed snapshots fall back without mutation", InvalidStorage),
        ("geometry: tiny overlap and huge frames remain accessible", ClampUnreachable),
        ("geometry: negative monitor coordinates and removed display", MultiMonitor),
        ("geometry: DPI scaling preserves logical size and relative position", DpiChange),
        ("geometry: minimum size respects a small working area", SmallDisplay),
        ("geometry: failed optional writes preserve prior snapshot", SafeFailure),
    };

    private static readonly WindowDisplay Primary = new("primary", new WindowBounds(0, 0, 1920, 1080), IsPrimary: true);
    private static readonly WindowDisplay Left = new("left", new WindowBounds(-1920, 40, 1920, 1040));

    private static void DefaultWindow()
    {
        SavedWindowGeometry result = WindowGeometry.Restore(null, new[] { Primary });
        Equal(new WindowBounds(320, 240, 1280, 600), result.Bounds);
        Equal("primary", result.DisplayId);
        SavedWindowGeometry onLeft = WindowGeometry.Restore(null, new[] { Primary, Left }, "left");
        Equal(new WindowBounds(-1600, 260, 1280, 600), onLeft.Bounds);
    }

    private static void RoundTrip()
    {
        InTemporaryDirectory(directory =>
        {
            string file = Path.Combine(directory, "logger-window.json");
            WindowGeometryStore store = new(file);
            SavedWindowGeometry saved = WindowGeometry.Capture(new WindowBounds(112, 147, 1300, 720), new[] { Primary }, 96);
            Check(store.TrySave(saved));
            Equal(saved, new WindowGeometryStore(file).Read());
            Equal(saved.Bounds, new WindowGeometryStore(file).Restore(new[] { Primary }).Bounds);
            SavedWindowGeometry resized = saved with { Bounds = new WindowBounds(200, 100, 1024, 640) };
            Check(store.TrySave(resized));
            Equal(resized, store.Read());
            Equal(1, Directory.GetFiles(directory).Length);
            using JsonDocument json = JsonDocument.Parse(File.ReadAllText(file));
            Equal("bounds,displayId,dpi,version,workingArea", string.Join(",", json.RootElement.EnumerateObject().Select(property => property.Name).OrderBy(name => name, StringComparer.Ordinal)));
        });
    }

    private static void InvalidStorage()
    {
        InTemporaryDirectory(directory =>
        {
            string file = Path.Combine(directory, "logger-window.json");
            WindowGeometryStore store = new(file);
            foreach (string invalid in new[]
            {
                "null", "[]", "{", "{}", "{\"version\":true}",
                SnapshotJson(width: 0), SnapshotJson(dpi: 0), SnapshotJson(version: 2),
                SnapshotJson().Replace("\"height\":700", "\"height\":700.25", StringComparison.Ordinal),
                new string(' ', 17000),
            })
            {
                File.WriteAllText(file, invalid);
                Check(store.Read() is null);
                Equal(new WindowBounds(320, 240, 1280, 600), store.Restore(new[] { Primary }).Bounds);
                Equal(invalid, File.ReadAllText(file));
            }
        });
    }

    private static void ClampUnreachable()
    {
        SavedWindowGeometry sliver = new(new WindowBounds(1919, 1079, 1280, 600), 96, "primary", Primary.WorkingArea);
        Equal(new WindowBounds(640, 480, 1280, 600), WindowGeometry.Restore(sliver, new[] { Primary }).Bounds);
        SavedWindowGeometry enormous = sliver with { Bounds = new WindowBounds(int.MinValue, int.MaxValue, int.MaxValue, int.MaxValue) };
        Equal(Primary.WorkingArea, WindowGeometry.Restore(enormous, new[] { Primary }).Bounds);
        SavedWindowGeometry small = sliver with { Bounds = new WindowBounds(100, 100, 10, 20) };
        Equal(new WindowBounds(100, 100, 718, 500), WindowGeometry.Restore(small, new[] { Primary }).Bounds);
    }

    private static void MultiMonitor()
    {
        SavedWindowGeometry negative = WindowGeometry.Capture(new WindowBounds(-1650, 140, 1000, 700), new[] { Primary, Left }, 96);
        Equal("left", negative.DisplayId);
        Equal(negative.Bounds, WindowGeometry.Restore(negative, new[] { Primary, Left }).Bounds);
        SavedWindowGeometry reconnected = WindowGeometry.Restore(negative, new[] { Primary });
        Equal(new WindowBounds(460, 190, 1000, 700), reconnected.Bounds);
        Equal("primary", reconnected.DisplayId);
        SavedWindowGeometry unnamedSliver = negative with { DisplayId = "removed", Bounds = new WindowBounds(-5, 50, 1000, 700) };
        Equal("primary", WindowGeometry.Restore(unnamedSliver, new[] { Primary, Left }).DisplayId);
    }

    private static void DpiChange()
    {
        WindowDisplay old = new("primary", new WindowBounds(0, 0, 1920, 1080), 96, true);
        SavedWindowGeometry saved = WindowGeometry.Capture(new WindowBounds(100, 120, 800, 500), new[] { old }, 96);
        WindowDisplay scaled = new("primary", new WindowBounds(1920, 20, 2880, 1620), 144, true);
        SavedWindowGeometry result = WindowGeometry.Restore(saved, new[] { scaled });
        Equal(new WindowBounds(2070, 200, 1200, 750), result.Bounds);
        Equal(144, result.Dpi);
        Equal(saved.Bounds, WindowGeometry.Restore(result, new[] { old }).Bounds);
    }

    private static void SmallDisplay()
    {
        WindowDisplay small = new("small", new WindowBounds(30, 45, 640, 400), 192, true);
        Equal(small.WorkingArea, WindowGeometry.Restore(null, new[] { small }).Bounds);
        SavedWindowGeometry saved = new(new WindowBounds(50000, -50000, 1000, 700), 96, "small", small.WorkingArea);
        Equal(small.WorkingArea, WindowGeometry.Restore(saved, new[] { small }).Bounds);
    }

    private static void SafeFailure()
    {
        InTemporaryDirectory(directory =>
        {
            string file = Path.Combine(directory, "logger-window.json");
            WindowGeometryStore store = new(file);
            SavedWindowGeometry original = WindowGeometry.Restore(null, new[] { Primary });
            Check(store.TrySave(original));
            string before = File.ReadAllText(file);
            Check(!store.TrySave(original with { Bounds = new WindowBounds(0, 0, -1, 500) }));
            Equal(before, File.ReadAllText(file));
            string obstruction = Path.Combine(directory, "not-a-folder");
            File.WriteAllText(obstruction, "keep");
            WindowGeometryStore obstructed = new(Path.Combine(obstruction, "logger-window.json"));
            Check(!obstructed.TrySave(original));
            Check(obstructed.Read() is null);
            Equal("keep", File.ReadAllText(obstruction));
            Equal(0, Directory.GetFiles(directory, "*.tmp").Length);
        });
    }

    private static string SnapshotJson(int width = 1000, int dpi = 96, int version = 1) =>
        $"{{\"version\":{version},\"bounds\":{{\"x\":100,\"y\":100,\"width\":{width},\"height\":700}},\"dpi\":{dpi},\"displayId\":\"primary\",\"workingArea\":{{\"x\":0,\"y\":0,\"width\":1920,\"height\":1080}}}}";
    private static void InTemporaryDirectory(Action<string> test)
    {
        string directory = Path.Combine(Path.GetTempPath(), $"castlogger-geometry-{Guid.NewGuid():N}");
        Directory.CreateDirectory(directory);
        try { test(directory); }
        finally { Directory.Delete(directory, recursive: true); }
    }
    private static void Check(bool condition) { if (!condition) throw new InvalidOperationException("Expected condition was false."); }
    private static void Equal<T>(T expected, T actual)
    {
        if (!EqualityComparer<T>.Default.Equals(expected, actual)) throw new InvalidOperationException($"Expected {expected}, actual {actual}.");
    }
}
