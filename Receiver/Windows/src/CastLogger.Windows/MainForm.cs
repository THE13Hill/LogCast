//
//  MainForm.cs
//  CastLogger.Windows
//
//  Purpose: the main window: source list, activity meters, selection, and the timers
//  that keep it current.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Collections.Concurrent;
using System.Diagnostics;
using CastLogger.Core;
using Microsoft.Win32;

namespace CastLogger.Windows;

public sealed class MainForm : CastLoggerForm
{
    private readonly SettingsStore _store = new();
    private readonly DiagnosticService _diagnostics = new();
    private readonly MulticastReceiver _receiver;
    private sealed record PendingLog(ReceivedLog Log, long Session);
    private readonly ConcurrentQueue<PendingLog> _incoming = new();
    private readonly System.Windows.Forms.Timer _timer = new() { Interval = 100 };
    private readonly ListView _sources = new() { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true, HideSelection = false, MultiSelect = false, ShowItemToolTips = true };
    // ImageList creates its native handle lazily when the ListView handle is created. Keep
    // this bitmap alive until the ImageList is disposed; disposing it immediately after
    // Images.Add leaves a dangling Image reference and crashes in ImageList.CreateBitmap.
    private readonly Bitmap _sourceRowSpacer = new(1, 28);
    private readonly Button _start = new() { Text = "Start listening", AutoSize = true };
    private readonly Button _stop = new() { Text = "Stop", AutoSize = true };
    private readonly Button _add = new() { Text = "Add source…", AutoSize = true };
    private readonly ToolStripStatusLabel _status = new() { Spring = true, TextAlign = ContentAlignment.MiddleLeft };
    private AppSettings _settings;
    private LoggerForm? _logger;
    private int _queued;
    private long _lastSourceRefresh;
    private long _loggerSession;
    private string? _selectedSource;
    private ContextMenuStrip? _sourceMenu;
    private string? _mouseDownSource;

    public MainForm()
    {
        Text = "CastLogger";
        MinimumSize = new Size(680, 440);
        Size = new Size(860, 620);
        StartPosition = FormStartPosition.CenterScreen;
        AutoScaleMode = AutoScaleMode.Dpi;
        _settings = _store.Load();
        _receiver = new MulticastReceiver(_diagnostics);
        var menu = new MenuStrip();
        var help = new ToolStripMenuItem("Help");
        help.DropDownItems.Add("Open diagnostics folder", null, (_, _) => OpenFolder(_diagnostics.DirectoryPath));
        help.DropDownItems.Add("Export application logs…", null, (_, _) => ExportDiagnostics());
        help.DropDownItems.Add("About CastLogger", null, (_, _) => MessageBox.Show(this, "CastLogger for Windows\nUDP multicast log receiver\n\nSettings and diagnostic logs are stored locally.", "About CastLogger"));
        menu.Items.Add(help);
        MainMenuStrip = menu;
        var toolbar = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, Padding = new Padding(12, 8, 12, 8), WrapContents = true };
        var settings = new Button { Text = "Settings…", AutoSize = true };
        toolbar.Controls.AddRange([_start, _stop, _add, settings]);
        var strip = new StatusStrip();
        strip.Items.Add(_status);
        _sources.Columns.Add("Source", 350);
        _sources.Columns.Add("IPv4 address", 140);
        _sources.Columns.Add("Activity", 64);
        _sources.SmallImageList = new ImageList { ImageSize = new Size(1, 28), ColorDepth = ColorDepth.Depth32Bit };
        _sources.SmallImageList.Images.Add(_sourceRowSpacer);
        _sources.OwnerDraw = true;
        _sources.DrawColumnHeader += (_, e) => e.DrawDefault = true;
        _sources.DrawSubItem += DrawSource;
        _sources.Resize += (_, _) => ResizeSourceColumns();
        _sources.MouseDown += (_, e) =>
        {
            if (e.Button == MouseButtons.Left && e.Clicks == 1)
                _mouseDownSource = (_sources.HitTest(e.Location).Item?.Tag as SourceStatus)?.Id;
        };
        _sources.MouseDoubleClick += (_, e) =>
        {
            ListViewHitTestInfo hit = _sources.HitTest(e.Location);
            if (e.Button == MouseButtons.Left && hit.Item?.Tag is SourceStatus source && source.Id == _mouseDownSource)
                OpenLogger(source.Id);
        };
        _sources.MouseUp += (_, e) =>
        {
            if (e.Button != MouseButtons.Right) return;
            ListViewHitTestInfo hit = _sources.HitTest(e.Location);
            if (hit.Item?.Tag is not SourceStatus source) return;
            hit.Item.Selected = true;
            _sourceMenu?.Dispose();
            _sourceMenu = new ContextMenuStrip();
            _sourceMenu.Items.Add("Enter logs", null, (_, _) => OpenLogger(source.Id));
            _sourceMenu.Show(_sources, e.Location);
        };
        _sources.KeyDown += (_, e) => { if (e.KeyCode == Keys.Enter) { OpenSelected(); e.Handled = true; } };
        Controls.Add(_sources);
        Controls.Add(toolbar);
        Controls.Add(menu);
        Controls.Add(strip);
        _start.Click += (_, _) => { _receiver.Start(_settings); UpdateStatus(); };
        _stop.Click += (_, _) => { _receiver.Stop(); UpdateStatus(); };
        _add.Click += (_, _) => AddSource();
        settings.Click += (_, _) => ShowSettings(this);
        _receiver.MessageReceived += log =>
        {
            long session = Interlocked.Read(ref _loggerSession);
            if (Volatile.Read(ref _selectedSource) != log.SourceId) return;
            if (Interlocked.Increment(ref _queued) > 32768)
            {
                Interlocked.Decrement(ref _queued);
                _diagnostics.Increment("ui_queue_dropped");
                return;
            }
            _incoming.Enqueue(new PendingLog(log, session));
        };
        _timer.Tick += (_, _) => Pump();
        _timer.Start();
        SystemEvents.PowerModeChanged += PowerChanged;
        SystemEvents.SessionSwitch += SessionChanged;
        FormClosing += (_, _) =>
        {
            Volatile.Write(ref _selectedSource, null);
            Interlocked.Increment(ref _loggerSession);
            _logger?.CloseForApplicationExit();
        };
        FormClosed += (_, _) =>
        {
            _timer.Stop();
            SystemEvents.PowerModeChanged -= PowerChanged;
            SystemEvents.SessionSwitch -= SessionChanged;
            _receiver.Dispose();
            _diagnostics.Dispose();
            _timer.Dispose();
            _sourceMenu?.Dispose();
            _sources.SmallImageList?.Dispose();
            _sourceRowSpacer.Dispose();
        };
        UpdateStatus();
        _diagnostics.Record("application_launch");
    }

    private void Pump()
    {
        DrainIncoming(2000);
        UpdateStatus();
        long now = Environment.TickCount64;
        if (now - _lastSourceRefresh >= 1000) { _lastSourceRefresh = now; RefreshSources(); }
    }

    private void DrainIncoming(int maximum = int.MaxValue)
    {
        maximum = Math.Min(maximum, _incoming.Count);
        int batch = 0;
        while (batch++ < maximum && _incoming.TryDequeue(out PendingLog? pending))
        {
            Interlocked.Decrement(ref _queued);
            ReceivedLog log = pending.Log;
            if (pending.Session == _loggerSession && log.Generation == _receiver.Status.Generation && _receiver.IsListening && _logger?.SourceId == log.SourceId)
                _logger.Receive(log.Payload);
        }
    }

    private void UpdateStatus()
    {
        ReceiverStatus state = _receiver.Status;
        _start.Enabled = state.State == ListenerState.Stopped;
        _stop.Enabled = state.State is ListenerState.Starting or ListenerState.Ready or ListenerState.Recovering;
        _add.Enabled = state.State == ListenerState.Ready;
        _status.Text = $"{state.State} · {state.Detail} · {_settings.Group}:{_settings.Port}";
    }

    private void RefreshSources()
    {
        string? selected = _sources.SelectedItems.Count == 0 ? null : _sources.SelectedItems[0].Text;
        IReadOnlyList<SourceStatus> snapshot = _receiver.Registry.Snapshot(_settings.OfflineTimeoutSeconds);
        bool structureChanged = _sources.Items.Count != snapshot.Count ||
            snapshot.Where((source, index) => _sources.Items[index].Text != source.Id).Any();
        _sources.BeginUpdate();
        if (structureChanged) _sources.Items.Clear();
        for (int index = 0; index < snapshot.Count; index++)
        {
            SourceStatus source = snapshot[index];
            ListViewItem item;
            if (structureChanged)
            {
                item = new ListViewItem(source.Id) { ImageIndex = 0 };
                item.SubItems.Add("");
                item.SubItems.Add("");
                _sources.Items.Add(item);
            }
            else item = _sources.Items[index];
            item.Text = source.Id;
            item.Tag = source;
            item.SubItems[1].Text = source.Address;
            item.SubItems[2].Text = $"{(source.IsOnline ? "active" : "offline")}, {source.RecentLogCount} logs in 5 seconds, {source.MeterPercent}% throughput";
            item.ForeColor = source.IsOnline ? SystemColors.WindowText : SystemColors.GrayText;
            item.ToolTipText = $"{source.Id}, {(source.IsOnline ? "active" : "offline")}, IP {source.Address}, {source.RecentLogCount} logs in 5 seconds, {source.MeterPercent}% throughput";
            if (source.Id == selected) item.Selected = true;
        }
        _sources.Invalidate();
        _sources.EndUpdate();
    }

    private void ResizeSourceColumns()
    {
        int ipWidth = (int)Math.Round(140 * DeviceDpi / 96.0);
        int meterWidth = (int)Math.Round(64 * DeviceDpi / 96.0);
        int width = Math.Max(1, _sources.ClientSize.Width - SystemInformation.VerticalScrollBarWidth);
        _sources.Columns[0].Width = Math.Max(1, width - ipWidth - meterWidth);
        _sources.Columns[1].Width = ipWidth;
        _sources.Columns[2].Width = meterWidth;
    }

    private static void DrawSource(object? sender, DrawListViewSubItemEventArgs e)
    {
        if (e.Item is null || e.SubItem is null) return;
        bool selected = e.Item.Selected;
        Color background = selected ? SystemColors.Highlight : SystemColors.Window;
        using var brush = new SolidBrush(background);
        e.Graphics.FillRectangle(brush, e.Bounds);
        if (e.ColumnIndex == 2 && e.Item.Tag is SourceStatus source)
        {
            Color[] colors = [Color.FromArgb(229, 121, 103), Color.FromArgb(216, 180, 90), Color.FromArgb(157, 190, 106), Color.FromArgb(88, 173, 187)];
            int filled = source.IsOnline ? source.MeterPercent / 25 : 0;
            float scale = e.Graphics.DpiX / 96f;
            int blockWidth = Math.Max(1, (int)Math.Round(9 * scale));
            int blockHeight = Math.Max(1, (int)Math.Round(8 * scale));
            int meterX = e.Bounds.Right - (int)Math.Round(6 * scale) - 4 * blockWidth;
            for (int index = 0; index < 4; index++)
            {
                Rectangle rectangle = new(meterX + index * blockWidth, e.Bounds.Top + Math.Max(1, (e.Bounds.Height - blockHeight) / 2), blockWidth, blockHeight);
                if (index >= 4 - filled)
                {
                    using var block = new SolidBrush(colors[index]);
                    e.Graphics.FillRectangle(block, rectangle);
                }
                using var outline = new Pen(Color.FromArgb(184, 184, 184), 1);
                e.Graphics.DrawRectangle(outline, rectangle);
            }
        }
        else TextRenderer.DrawText(e.Graphics, e.SubItem.Text, e.Item.Font, e.Bounds, selected ? SystemColors.HighlightText : e.Item.ForeColor, TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
    }

    private void AddSource()
    {
        using var dialog = new CastLoggerForm { Text = "Add source", Width = 450, Height = 170, StartPosition = FormStartPosition.CenterParent, FormBorderStyle = FormBorderStyle.FixedDialog, MinimizeBox = false, MaximizeBox = false };
        var input = new TextBox { Dock = DockStyle.Top, Margin = new Padding(12) };
        var label = new Label { Text = "Exact source identifier (case and spaces are preserved)", Dock = DockStyle.Top, Height = 32 };
        var ok = new Button { Text = "Open", DialogResult = DialogResult.OK, AutoSize = true };
        var cancel = new Button { Text = "Cancel", DialogResult = DialogResult.Cancel, AutoSize = true };
        var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 40, FlowDirection = FlowDirection.RightToLeft };
        buttons.Controls.AddRange([cancel, ok]);
        dialog.Padding = new Padding(12);
        dialog.Controls.Add(input); dialog.Controls.Add(label); dialog.Controls.Add(buttons);
        dialog.AcceptButton = ok; dialog.CancelButton = cancel;
        if (dialog.ShowDialog(this) != DialogResult.OK || input.Text.Length == 0) return;
        _receiver.Registry.Register(input.Text);
        RefreshSources();
        OpenLogger(input.Text);
    }

    private void OpenSelected()
    {
        if (_sources.SelectedItems.Count > 0) OpenLogger(_sources.SelectedItems[0].Text);
    }

    private void OpenLogger(string source)
    {
        if (_logger is not null)
        {
            if (_logger.SourceId == source) { _logger.Activate(); return; }
            if (!_logger.TryLeave()) return;
        }
        Interlocked.Increment(ref _loggerSession);
        _logger = new LoggerForm(source, () => _settings, ShowSettings, _diagnostics, () => DrainIncoming());
        _logger.FormClosed += (sender, _) =>
        {
            if (!ReferenceEquals(sender, _logger)) return;
            Volatile.Write(ref _selectedSource, null);
            Interlocked.Increment(ref _loggerSession);
            _logger = null;
        };
        if (source == CastTestService.SourceId && _receiver.LastCastTestLog is { } testLog)
            _logger.Receive(testLog);
        Volatile.Write(ref _selectedSource, source);
        _logger.Show(this);
    }

    private void ShowSettings(Form owner)
    {
        using var dialog = new SettingsForm(_settings, _store, _receiver);
        if (dialog.ShowDialog(owner) == DialogResult.OK && dialog.SavedSettings is { } saved)
        {
            _settings = saved;
            _receiver.Reconfigure(saved);
            RefreshSources();
        }
    }

    private void PowerChanged(object sender, PowerModeChangedEventArgs e)
    { if (e.Mode == PowerModes.Resume) _receiver.RefreshNetwork(); }
    private void SessionChanged(object sender, SessionSwitchEventArgs e)
    { if (e.Reason == SessionSwitchReason.SessionUnlock) _receiver.RefreshNetwork(); }

    private void ExportDiagnostics()
    {
        try { string directory = _diagnostics.Export(LogExporter.GetOutputDirectory(_settings)); OpenFolder(directory); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException)
        { MessageBox.Show(this, e.Message, "Application log export failed", MessageBoxButtons.OK, MessageBoxIcon.Error); }
    }

    private void OpenFolder(string directory)
    {
        try { Directory.CreateDirectory(directory); Process.Start(new ProcessStartInfo(directory) { UseShellExecute = true }); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception)
        { MessageBox.Show(this, e.Message, "Could not open folder", MessageBoxButtons.OK, MessageBoxIcon.Error); }
    }
}
