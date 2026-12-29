//
//  LoggerWindowGeometry.cs
//  CastLogger.Windows
//
//  Purpose: hooks a log window to the saved-geometry helper so each source remembers
//  its own bounds.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Runtime.InteropServices;
using CastLogger.Core;

namespace CastLogger.Windows;

internal static class LoggerWindowGeometry
{
    public static void Attach(Form logger) => _ = new Persistence(logger);

    private sealed class Persistence
    {
        private readonly Form _logger;
        private readonly WindowGeometryStore _store;
        private readonly System.Windows.Forms.Timer _autosave = new() { Interval = 400 };
        private Rectangle _normalBounds;
        private int _normalDpi = 96;
        private bool _ready;
        private bool _closed;

        public Persistence(Form logger)
        {
            _logger = logger;
            _store = new WindowGeometryStore(Path.Combine(new SettingsStore().DirectoryPath, "logger-window.json"));
            logger.Load += Restore;
            logger.LocationChanged += NormalGeometryChanged;
            logger.SizeChanged += NormalGeometryChanged;
            logger.DpiChanged += (_, _) =>
            {
                if (!_ready || _closed || !logger.IsHandleCreated || logger.WindowState != FormWindowState.Normal) return;
                logger.BeginInvoke((Action)(() =>
                {
                    if (_closed || logger.IsDisposed) return;
                    WindowDisplay[] displays = Displays(logger.DeviceDpi);
                    SavedWindowGeometry current = WindowGeometry.Capture(ToBounds(logger.Bounds), displays, logger.DeviceDpi);
                    Apply(WindowGeometry.Restore(current, displays));
                    NormalGeometryChanged(logger, EventArgs.Empty);
                }));
            };
            logger.FormClosed += (_, _) =>
            {
                _closed = true;
                _autosave.Stop();
                if (_ready) Save();
                _autosave.Dispose();
            };
            _autosave.Tick += (_, _) => { _autosave.Stop(); Save(); };
        }

        private void Restore(object? sender, EventArgs args)
        {
            WindowDisplay[] displays = Displays(_logger.DeviceDpi);
            string preferred = Screen.FromControl(_logger.Owner ?? _logger).DeviceName;
            Apply(_store.Restore(displays, preferred));
            _ready = true;
        }

        private void Apply(SavedWindowGeometry geometry)
        {
            int minimumWidth = Math.Min(geometry.WorkingArea.Width, (int)Math.Round(WindowGeometry.MinimumWidth * geometry.Dpi / 96.0));
            int minimumHeight = Math.Min(geometry.WorkingArea.Height, (int)Math.Round(WindowGeometry.MinimumHeight * geometry.Dpi / 96.0));
            _logger.MinimumSize = new Size(minimumWidth, minimumHeight);
            _logger.Bounds = new Rectangle(geometry.Bounds.X, geometry.Bounds.Y, geometry.Bounds.Width, geometry.Bounds.Height);
            _normalBounds = _logger.Bounds;
            _normalDpi = _logger.DeviceDpi;
        }

        private void NormalGeometryChanged(object? sender, EventArgs args)
        {
            if (!_ready || _closed || _logger.WindowState != FormWindowState.Normal || _logger.Bounds.Width <= 0 || _logger.Bounds.Height <= 0) return;
            _normalBounds = _logger.Bounds;
            _normalDpi = _logger.DeviceDpi;
            _autosave.Stop();
            _autosave.Start();
        }

        private void Save()
        {
            // The last normal rectangle is retained during maximize/minimize. Settings owns a separate form.
            Rectangle normal = _logger.WindowState == FormWindowState.Normal ? _normalBounds : _logger.RestoreBounds;
            if (normal.Width <= 0 || normal.Height <= 0) normal = _normalBounds;
            WindowDisplay[] displays = Displays(_normalDpi);
            _store.TrySave(WindowGeometry.Capture(ToBounds(normal), displays, _normalDpi));
        }
    }

    private static WindowBounds ToBounds(Rectangle bounds) => new(bounds.X, bounds.Y, bounds.Width, bounds.Height);
    private static WindowDisplay[] Displays(int fallbackDpi) => Screen.AllScreens.Select(screen =>
        new WindowDisplay(screen.DeviceName, ToBounds(screen.WorkingArea), MonitorDpi(screen, fallbackDpi), screen.Primary)).ToArray();

    private static int MonitorDpi(Screen screen, int fallbackDpi)
    {
        try
        {
            Rectangle area = screen.WorkingArea;
            Point center = new(area.X + area.Width / 2, area.Y + area.Height / 2);
            nint monitor = MonitorFromPoint(center, 2);
            if (monitor != 0 && GetDpiForMonitor(monitor, 0, out uint dpiX, out _) == 0 && dpiX is >= 48 and <= 768) return (int)dpiX;
        }
        catch (Exception error) when (error is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException) { }
        return fallbackDpi is >= 48 and <= 768 ? fallbackDpi : 96;
    }

    [DllImport("user32.dll")]
    private static extern nint MonitorFromPoint(Point point, uint flags);
    [DllImport("shcore.dll")]
    private static extern int GetDpiForMonitor(nint monitor, int dpiType, out uint dpiX, out uint dpiY);
}
