//
//  LoggerForm.cs
//  CastLogger.Windows
//
//  Purpose: one log window per source: text display, find and filter, pause,
//  tail-follow, and export.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Runtime.InteropServices;
using CastLogger.Core;

namespace CastLogger.Windows;

public sealed class LoggerForm : CastLoggerForm
{
    private readonly LogPresentation _model = new();
    private readonly Func<AppSettings> _settings;
    private readonly DiagnosticService _diagnostics;
    private readonly Action _flushPending;
    private readonly RichTextBox _text = new() { Dock = DockStyle.Fill, ReadOnly = true, WordWrap = true, ScrollBars = RichTextBoxScrollBars.Vertical, DetectUrls = false, BackColor = Color.FromArgb(32, 34, 38), ForeColor = Color.LightGray, Font = new Font("Consolas", 10), HideSelection = false };
    private readonly TextBox _query = new() { Width = 230, PlaceholderText = "Find or filter logs" };
    private readonly CheckBox _now = new() { Text = "Now", Checked = true, AutoSize = true };
    private readonly Button _pause = new() { Text = "Pause display", AutoSize = true };
    private readonly Button _previous = new() { Text = "Previous", AutoSize = true };
    private readonly Button _next = new() { Text = "Next", AutoSize = true };
    private readonly ToolStripStatusLabel _status = new() { Spring = true, TextAlign = ContentAlignment.MiddleLeft };
    private readonly System.Windows.Forms.Timer _timer = new() { Interval = 1000 };
    private bool _running = true;
    private bool _leaving;
    private int _renderedVersion = -1;
    private int _coloredEntries;
    private string _rendered = "";
    private PresentationMode _renderedMode;
    private string _activeFilter = "";
    private bool _hadFindResult;

    public string SourceId { get; }

    public LoggerForm(string source, Func<AppSettings> settings, Action<Form> showSettings, DiagnosticService diagnostics, Action flushPending)
    {
        SourceId = source; _settings = settings; _diagnostics = diagnostics; _flushPending = flushPending;
        Text = $"CastLogger · {source}";
        Size = new Size(1280, 600); MinimumSize = new Size(718, 500);
        StartPosition = FormStartPosition.Manual; AutoScaleDimensions = new SizeF(96, 96); AutoScaleMode = AutoScaleMode.Dpi; KeyPreview = true;
        var controls = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, Padding = new Padding(8), WrapContents = true };
        Button Make(string title, Action action)
        { var button = new Button { Text = title, AutoSize = true }; button.Click += (_, _) => action(); return button; }
        controls.Controls.AddRange([Make("Back", () => TryLeave()), _pause, _now, Make("Clear…", ClearLogs), Make("Export…", () => Export(true)), Make("Settings…", () => showSettings(this))]);
        var search = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, Padding = new Padding(8, 0, 8, 8), WrapContents = true };
        search.Controls.AddRange([_query, Make("Find", () => Find(false)), Make("Filter", Filter), _previous, _next, Make("Reset", () => { _model.Reset(); Render(true); })]);
        var strip = new StatusStrip(); strip.Items.Add(_status);
        Controls.Add(_text); Controls.Add(search); Controls.Add(controls); Controls.Add(strip);
        _pause.Click += (_, _) => { _running = !_running; _pause.Text = _running ? "Pause display" : "Resume display"; if (_running) { _flushPending(); _model.Reconcile(); Render(); } UpdateStatus(); };
        _now.CheckedChanged += (_, _) => { if (_now.Checked && _model.Mode != PresentationMode.Find) RevealTail(); };
        _query.TextChanged += (_, _) => { _model.UpdateQuery(_query.Text); UpdateStatus(); };
        _query.KeyDown += (_, e) => { if (e.KeyCode == Keys.Enter) { Find(true); e.SuppressKeyPress = true; } };
        _previous.Click += (_, _) => { _model.Navigate(-1); Render(revealFind: true); };
        _next.Click += (_, _) => { _model.Navigate(1); Render(revealFind: true); };
        KeyDown += (_, e) => { if (e.Control && e.KeyCode == Keys.F) { _query.Focus(); _query.SelectAll(); e.SuppressKeyPress = true; } };
        _timer.Tick += (_, _) => { if (_running) { _model.Reconcile(); Render(); } };
        _timer.Start();
        FormClosing += (_, e) =>
        {
            if (e.CloseReason is CloseReason.FormOwnerClosing or CloseReason.ApplicationExitCall or CloseReason.WindowsShutDown or CloseReason.TaskManagerClosing)
            { _leaving = true; return; }
            if (!_leaving) e.Cancel = !TryLeave(closeWindow: false);
        };
        FormClosed += (_, _) => { _timer.Stop(); _timer.Dispose(); };
        LoggerWindowGeometry.Attach(this);
        Render(true);
    }

    public void Receive(string payload) => _model.Append(payload);
    public void CloseForApplicationExit() { _leaving = true; Close(); }

    private void Find(bool fromReturn)
    {
        _flushPending();
        _model.Find(fromReturn);
        if (_model.Mode == PresentationMode.Find) _now.Checked = false;
        Render(true, revealFind: true);
        RecordAction("find");
    }
    private void Filter()
    {
        _flushPending();
        _model.Filter();
        _activeFilter = _model.Mode == PresentationMode.Filter ? _model.Query : "";
        Render(true);
        RecordAction("filter");
    }
    private void ClearLogs()
    {
        if (MessageBox.Show(this, "Clear all buffered logs for this source?", "Clear logs", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
        _flushPending(); _model.Clear(); Render(true);
        RecordAction("display_clear");
    }

    private bool Export(bool confirm)
    {
        _flushPending();
        LogExportSnapshot snapshot = _model.CaptureExport();
        if (snapshot.IsEmpty) { MessageBox.Show(this, "No logs to export.", "Export logs"); return false; }
        if (confirm && MessageBox.Show(this, "Export all buffered logs, including hidden and paused entries?\nExporting removes the entries included in this snapshot.", "Export logs", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return false;
        try
        {
            string path = LogExporter.Export(snapshot, _settings());
            _model.RemoveExported(snapshot); Render(true);
            RecordAction("producer_log_export");
            MessageBox.Show(this, path, "Log exported", MessageBoxButtons.OK, MessageBoxIcon.Information);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException)
        { MessageBox.Show(this, e.Message + "\nThe log remains in memory.", "Export failed", MessageBoxButtons.OK, MessageBoxIcon.Error); return false; }
    }

    public bool TryLeave(bool closeWindow = true)
    {
        bool running = _running; _running = false;
        DialogResult choice = LeaveDialog();
        if (choice == DialogResult.Cancel || (choice == DialogResult.Yes && !Export(false))) { _running = running; return false; }
        _leaving = true;
        if (closeWindow) Close();
        return true;
    }

    private DialogResult LeaveDialog()
    {
        using var dialog = new CastLoggerForm { Text = "Leave logger", Size = new Size(560, 185), FormBorderStyle = FormBorderStyle.FixedDialog, MinimizeBox = false, MaximizeBox = false, StartPosition = FormStartPosition.CenterParent, Padding = new Padding(16) };
        var label = new Label { Text = "Save logs before leaving this page?\nListening continues after you leave.", Dock = DockStyle.Top, AutoSize = true };
        var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 42, FlowDirection = FlowDirection.RightToLeft, WrapContents = false };
        var cancel = new Button { Text = "Cancel", DialogResult = DialogResult.Cancel, AutoSize = true };
        buttons.Controls.AddRange([cancel, new Button { Text = "Quit without saving", DialogResult = DialogResult.No, AutoSize = true }, new Button { Text = "Save log and quit", DialogResult = DialogResult.Yes, AutoSize = true }]);
        dialog.Controls.Add(label); dialog.Controls.Add(buttons); dialog.CancelButton = cancel;
        DialogResult result = dialog.ShowDialog(this);
        return result == DialogResult.Yes || result == DialogResult.No ? result : DialogResult.Cancel;
    }

    private void Render(bool force = false, bool revealFind = false)
    {
        if (_query.Text != _model.Query) _query.Text = _model.Query;
        UpdateStatus();
        if (!force && _renderedVersion == _model.RenderedVersion) return;
        string nextText = _model.RenderedText;
        int selectionStart = _text.SelectionStart, selectionLength = _text.SelectionLength;
        Point scroll = new();
        SendMessage(_text.Handle, 0x04DD, 0, ref scroll); // EM_GETSCROLLPOS preserves paused/find reading position.
        SendMessage(_text.Handle, 0x000B, 0, 0);
        try
        {
            bool append = !force && _renderedMode == _model.Mode && nextText.StartsWith(_rendered, StringComparison.Ordinal);
            if (!append)
            {
                _text.Text = DisplayText(nextText);
                _text.SelectAll(); _text.SelectionColor = Color.LightGray; _text.SelectionBackColor = _text.BackColor;
                _coloredEntries = 0;
            }
            else if (nextText.Length > _rendered.Length)
            {
                _text.Select(_text.TextLength, 0); _text.SelectionColor = Color.LightGray; _text.SelectionBackColor = _text.BackColor;
                _text.AppendText(DisplayText(nextText[_rendered.Length..]));
            }
            int offset = append ? DisplayText(_rendered).Length : 0;
            for (int i = _coloredEntries; i < _model.ProcessedEntryCount; i++)
            {
                string payload = _model.Entries[i].Payload;
                if (_model.Mode == PresentationMode.Filter && !payload.Contains(_activeFilter, StringComparison.OrdinalIgnoreCase)) continue;
                string display = DisplayText(payload + "\n");
                ColorEntry(display[..^1], offset); offset += display.Length;
            }
            _coloredEntries = _model.ProcessedEntryCount;
            if (_model.Mode == PresentationMode.Find)
            {
                foreach (TextRange match in _model.FindRanges) { SelectMatch(nextText, match); _text.SelectionBackColor = Color.FromArgb(105, 85, 20); }
                if (_model.CurrentFindIndex >= 0)
                {
                    TextRange current = _model.FindRanges[_model.CurrentFindIndex];
                    SelectMatch(nextText, current); _text.SelectionBackColor = Color.DarkOrange;
                    if (revealFind || !_hadFindResult) _text.ScrollToCaret();
                    else SendMessage(_text.Handle, 0x04DE, 0, ref scroll);
                }
            }
            else if (_now.Checked) RevealTail();
            else { _text.Select(Math.Min(selectionStart, _text.TextLength), Math.Min(selectionLength, Math.Max(0, _text.TextLength - selectionStart))); SendMessage(_text.Handle, 0x04DE, 0, ref scroll); }
            _rendered = nextText; _renderedVersion = _model.RenderedVersion; _renderedMode = _model.Mode;
            _hadFindResult = _model.Mode == PresentationMode.Find && _model.CurrentFindIndex >= 0;
        }
        finally { SendMessage(_text.Handle, 0x000B, 1, 0); _text.Invalidate(); }
    }

    private void ColorEntry(string payload, int offset)
    {
        (string Token, Color Color)[] whole = [("http://", Color.LimeGreen), ("https://", Color.LimeGreen), ("directlink", Color.Magenta), ("tcp newlink", Color.Orange), ("udp newlink", Color.Yellow), ("handshake", Color.Cyan), ("+++++", Color.White)];
        foreach (var entry in whole)
            if (payload.Contains(entry.Token, StringComparison.OrdinalIgnoreCase)) { _text.Select(offset, payload.Length); _text.SelectionColor = entry.Color; return; }
        (string Token, Color Color)[] tokens = [("true", Color.Cyan), ("success", Color.Cyan), ("udp", Color.Cyan), ("false", Color.Red), ("failed", Color.Red), ("l_info", Color.Yellow), ("l_dbg", Color.Orange), ("fake", Color.Orange), ("tcp", Color.Magenta), ("game_ip", Color.White), ("cnode_ip", Color.White), ("node:", Color.White), ("proxy: 1", Color.LimeGreen), ("proxy: 0", Color.Peru)];
        foreach (var token in tokens)
        { int start = payload.IndexOf(token.Token, StringComparison.OrdinalIgnoreCase); if (start >= 0) { _text.Select(offset + start, token.Token.Length); _text.SelectionColor = token.Color; } }
    }

    private void RevealTail() { _text.Select(_text.TextLength, 0); _text.ScrollToCaret(); }
    private static string DisplayText(string text) => text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
    private void SelectMatch(string original, TextRange range)
    {
        int start = DisplayOffset(original, range.Start);
        int end = DisplayOffset(original, range.Start + range.Length);
        _text.Select(start, end - start);
    }
    private static int DisplayOffset(string original, int offset)
    {
        int removed = 0;
        for (int i = 0; i + 1 < offset; i++) if (original[i] == '\r' && original[i + 1] == '\n') { removed++; i++; }
        return offset - removed;
    }
    private void RecordAction(string action) => _diagnostics.Record("user_action", new() { ["action"] = action, ["result"] = "succeeded" });
    private void UpdateStatus()
    {
        _previous.Enabled = _next.Enabled = _model.IsFindNavigationEnabled;
        _now.Enabled = _running && _model.Mode != PresentationMode.Find;
        _status.Text = $"{(_running ? "Live display" : "Display paused · reception continues")} · {_model.EntryCount:N0} buffered logs" + (_model.Status.Length == 0 ? "" : $" · {_model.Status}");
    }
    [DllImport("user32.dll")]
    private static extern nint SendMessage(nint window, int message, nint first, ref Point point);
    [DllImport("user32.dll")]
    private static extern nint SendMessage(nint window, int message, nint first, nint second);
}
