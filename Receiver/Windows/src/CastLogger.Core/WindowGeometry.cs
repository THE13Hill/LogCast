//
//  WindowGeometry.cs
//  CastLogger.Core
//
//  Purpose: saves and restores window bounds per display, with DPI scaling and clamping
//  to the visible working area.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Text.Json;

namespace CastLogger.Core;

public readonly record struct WindowBounds(int X, int Y, int Width, int Height);
public sealed record WindowDisplay(string Id, WindowBounds WorkingArea, int Dpi = 96, bool IsPrimary = false);
public sealed record SavedWindowGeometry(WindowBounds Bounds, int Dpi, string DisplayId, WindowBounds WorkingArea);

/// <summary>Restores physical window bounds from a normal-window snapshot, independent of the UI framework.</summary>
public static class WindowGeometry
{
    public const int DefaultWidth = 1280;
    public const int DefaultHeight = 600;
    public const int MinimumWidth = 718;
    public const int MinimumHeight = 500;

    public static SavedWindowGeometry Restore(SavedWindowGeometry? saved, IReadOnlyList<WindowDisplay> displays, string? preferredDisplay = null)
    {
        WindowDisplay[] available = displays.Where(IsValidDisplay).ToArray();
        if (available.Length == 0) throw new ArgumentException("At least one valid display working area is required.", nameof(displays));
        WindowDisplay preferred = available.FirstOrDefault(display => display.Id == preferredDisplay) ??
            available.FirstOrDefault(display => display.IsPrimary) ?? available[0];
        bool validSaved = IsValid(saved);
        WindowDisplay? sameDisplay = validSaved ? available.FirstOrDefault(display => display.Id == saved!.DisplayId) : null;
        WindowDisplay target = sameDisplay ?? (validSaved ? LargestIntersection(saved!.Bounds, available) : null) ?? preferred;
        WindowBounds area = target.WorkingArea;
        int dpi = NormalizeDpi(target.Dpi);
        double ratio = validSaved ? (double)dpi / saved!.Dpi : (double)dpi / 96;
        long wantedWidth = Scale(validSaved ? saved!.Bounds.Width : DefaultWidth, ratio);
        long wantedHeight = Scale(validSaved ? saved!.Bounds.Height : DefaultHeight, ratio);
        int minimumWidth = Math.Min(area.Width, (int)Scale(MinimumWidth, (double)dpi / 96));
        int minimumHeight = Math.Min(area.Height, (int)Scale(MinimumHeight, (double)dpi / 96));
        int width = (int)Math.Clamp(wantedWidth, minimumWidth, area.Width);
        int height = (int)Math.Clamp(wantedHeight, minimumHeight, area.Height);
        long x;
        long y;
        if (validSaved && sameDisplay is not null)
        {
            x = (long)area.X + Scale((long)saved!.Bounds.X - saved.WorkingArea.X, ratio);
            y = (long)area.Y + Scale((long)saved.Bounds.Y - saved.WorkingArea.Y, ratio);
        }
        else if (validSaved && Intersection(saved!.Bounds, area) > 0)
        {
            x = saved.Bounds.X;
            y = saved.Bounds.Y;
        }
        else
        {
            x = (long)area.X + (area.Width - width) / 2;
            y = (long)area.Y + (area.Height - height) / 2;
        }
        x = Math.Clamp(x, area.X, (long)area.X + area.Width - width);
        y = Math.Clamp(y, area.Y, (long)area.Y + area.Height - height);
        return new SavedWindowGeometry(new WindowBounds((int)x, (int)y, width, height), dpi, target.Id, area);
    }

    public static SavedWindowGeometry Capture(WindowBounds normalBounds, IReadOnlyList<WindowDisplay> displays, int dpi)
    {
        WindowDisplay[] available = displays.Where(IsValidDisplay).ToArray();
        if (available.Length == 0) throw new ArgumentException("At least one valid display working area is required.", nameof(displays));
        WindowDisplay target = LargestIntersection(normalBounds, available) ?? available.FirstOrDefault(display => display.IsPrimary) ?? available[0];
        return new SavedWindowGeometry(normalBounds, NormalizeDpi(dpi), target.Id, target.WorkingArea);
    }

    internal static bool IsValid(SavedWindowGeometry? saved) => saved is not null &&
        saved.Bounds.Width > 0 && saved.Bounds.Height > 0 && saved.Dpi is >= 48 and <= 768 &&
        saved.DisplayId is not null && saved.DisplayId.Length <= 256 &&
        saved.WorkingArea.Width > 0 && saved.WorkingArea.Height > 0;

    private static bool IsValidDisplay(WindowDisplay display) => display is not null &&
        !string.IsNullOrEmpty(display.Id) && display.WorkingArea.Width > 0 && display.WorkingArea.Height > 0;
    private static int NormalizeDpi(int dpi) => dpi is >= 48 and <= 768 ? dpi : 96;
    private static long Scale(long value, double ratio) => (long)Math.Round(value * ratio, MidpointRounding.AwayFromZero);
    private static WindowDisplay? LargestIntersection(WindowBounds bounds, IEnumerable<WindowDisplay> displays) =>
        displays.Select(display => (Display: display, Area: Intersection(bounds, display.WorkingArea)))
            .Where(item => item.Area > 0).OrderByDescending(item => item.Area).ThenByDescending(item => item.Display.IsPrimary)
            .Select(item => item.Display).FirstOrDefault();
    private static long Intersection(WindowBounds first, WindowBounds second)
    {
        long width = Math.Max(0, Math.Min((long)first.X + first.Width, (long)second.X + second.Width) - Math.Max((long)first.X, second.X));
        long height = Math.Max(0, Math.Min((long)first.Y + first.Height, (long)second.Y + second.Height) - Math.Max((long)first.Y, second.Y));
        return width * height;
    }
}

/// <summary>Optional geometry persistence. Read/write failures leave application operation unaffected.</summary>
public sealed class WindowGeometryStore
{
    public string FilePath { get; }

    public WindowGeometryStore(string filePath)
    {
        ArgumentNullException.ThrowIfNull(filePath);
        FilePath = Path.GetFullPath(filePath);
    }

    public SavedWindowGeometry Restore(IReadOnlyList<WindowDisplay> displays, string? preferredDisplay = null) =>
        WindowGeometry.Restore(Read(), displays, preferredDisplay);

    public SavedWindowGeometry? Read()
    {
        try
        {
            using FileStream stream = File.OpenRead(FilePath);
            if (stream.Length > 16384) return null;
            using JsonDocument document = JsonDocument.Parse(stream);
            JsonElement root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object || !Integer(root, "version", out int version) || version != 1 ||
                !root.TryGetProperty("bounds", out JsonElement boundsElement) || !Bounds(boundsElement, out WindowBounds bounds) ||
                !root.TryGetProperty("workingArea", out JsonElement areaElement) || !Bounds(areaElement, out WindowBounds area) ||
                !Integer(root, "dpi", out int dpi) || !root.TryGetProperty("displayId", out JsonElement id) || id.ValueKind != JsonValueKind.String) return null;
            SavedWindowGeometry saved = new(bounds, dpi, id.GetString() ?? "", area);
            return WindowGeometry.IsValid(saved) ? saved : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or System.Security.SecurityException)
        { return null; }
    }

    public bool TrySave(SavedWindowGeometry saved)
    {
        if (!WindowGeometry.IsValid(saved)) return false;
        string? directory = Path.GetDirectoryName(FilePath);
        if (directory is null) return false;
        string temporary = Path.Combine(directory, $".logger-window-{Guid.NewGuid():N}.tmp");
        try
        {
            Directory.CreateDirectory(directory);
            using (FileStream stream = new(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, FileOptions.WriteThrough))
            {
                JsonSerializer.Serialize(stream, new
                {
                    version = 1, bounds = new { x = saved.Bounds.X, y = saved.Bounds.Y, width = saved.Bounds.Width, height = saved.Bounds.Height },
                    dpi = saved.Dpi, displayId = saved.DisplayId,
                    workingArea = new { x = saved.WorkingArea.X, y = saved.WorkingArea.Y, width = saved.WorkingArea.Width, height = saved.WorkingArea.Height },
                });
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporary, FilePath, overwrite: true);
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException or System.Security.SecurityException)
        { return false; }
        finally
        {
            try { if (File.Exists(temporary)) File.Delete(temporary); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Security.SecurityException) { }
        }
    }

    private static bool Bounds(JsonElement value, out WindowBounds bounds)
    {
        bounds = default;
        if (value.ValueKind != JsonValueKind.Object || !Integer(value, "x", out int x) || !Integer(value, "y", out int y) ||
            !Integer(value, "width", out int width) || !Integer(value, "height", out int height)) return false;
        bounds = new WindowBounds(x, y, width, height);
        return true;
    }

    private static bool Integer(JsonElement value, string name, out int number)
    {
        number = 0;
        return value.TryGetProperty(name, out JsonElement item) && item.ValueKind == JsonValueKind.Number && item.TryGetInt32(out number);
    }
}
