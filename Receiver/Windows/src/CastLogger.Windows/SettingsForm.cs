//
//  SettingsForm.cs
//  CastLogger.Windows
//
//  Purpose: the settings dialog: group, port, key, interface, export directory, offline
//  timeout, and validation before anything is stored.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Globalization;
using CastLogger.Core;

namespace CastLogger.Windows;

public sealed class SettingsForm : CastLoggerForm
{
    private sealed record AdapterOption(string Label, string? Address)
    {
        public override string ToString() => Label;
    }

    private readonly AppSettings _original;
    private readonly SettingsStore _store;
    private readonly MulticastReceiver _receiver;
    private readonly TextBox _group = new() { Name = "multicastGroup", Dock = DockStyle.Fill };
    private readonly TextBox _port = new() { Name = "multicastPort", Dock = DockStyle.Fill };
    private readonly TextBox _offline = new() { Name = "sourceOfflineTimeout", Dock = DockStyle.Fill };
    private readonly ComboBox _adapter = new() { Name = "networkAdapter", DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Fill };
    private readonly CheckBox _encrypted = new() { Name = "encryptionEnabled", Text = "Receive encrypted logs", AutoSize = true };
    private readonly TextBox _newKey = new() { Name = "newEncryptionKey", UseSystemPasswordChar = true, Dock = DockStyle.Fill, PlaceholderText = "Leave blank to keep current key" };
    private readonly RadioButton _defaultOutput = new() { Name = "defaultExportFolder", Text = "Default: Downloads\\CastLogger", AutoSize = true };
    private readonly RadioButton _customOutput = new() { Name = "customExportFolder", Text = "Custom folder", AutoSize = true };
    private readonly TextBox _output = new() { Name = "exportFolder", Dock = DockStyle.Fill };
    private readonly Button _browse = new() { Name = "browseExportFolder", Text = "Browse…", AutoSize = true };
    private readonly Button _castTest = new() { Name = "castTest", Text = "Cast Test", AutoSize = true, MinimumSize = new Size(98, 0) };
    private readonly Button _save = new() { Name = "saveSettings", Text = "Save", AutoSize = true, MinimumSize = new Size(85, 0) };
    private readonly Button _cancel = new() { Name = "cancelSettings", Text = "Cancel", AutoSize = true, MinimumSize = new Size(85, 0), DialogResult = DialogResult.Cancel };
    private readonly Label _castTestResult;
    private readonly List<Control> _testLockedControls = [];
    private CancellationTokenSource? _castTestCancellation;
    private bool _castTestPending;
    private bool _resetKey;
    private string _customDirectoryDraft = "";

    public AppSettings? SavedSettings { get; private set; }

    public SettingsForm(AppSettings settings, SettingsStore store, MulticastReceiver receiver)
    {
        ArgumentNullException.ThrowIfNull(settings);
        ArgumentNullException.ThrowIfNull(store);
        ArgumentNullException.ThrowIfNull(receiver);
        _original = settings;
        _store = store;
        _receiver = receiver;
        Text = "CastLogger Settings";
        Name = "settingsForm";
        StartPosition = FormStartPosition.CenterParent;
        ShowInTaskbar = false;
        MinimizeBox = false;
        MaximizeBox = false;
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(580, 650);
        MinimumSize = new Size(520, 530);

        TableLayoutPanel outer = new() { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, Padding = new Padding(18) };
        outer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        outer.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        outer.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        Controls.Add(outer);

        Panel scroll = new() { Dock = DockStyle.Fill, AutoScroll = true, Margin = Padding.Empty };
        TableLayoutPanel sections = new() { Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, ColumnCount = 1, Margin = Padding.Empty };
        sections.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        scroll.Controls.Add(sections);
        outer.Controls.Add(scroll, 0, 0);

        AddSectionTitle(sections, "Connection");
        TableLayoutPanel connection = CreateFields();
        AddField(connection, "Multicast group", _group);
        AddField(connection, "UDP port", _port);
        AddField(connection, "Network adapter", _adapter);
        AddField(connection, "Offline timeout (seconds)", _offline);
        sections.Controls.Add(connection);
        AddHint(sections, "Offline timeout accepts whole seconds from 1 through 86400. Automatic adapter selection follows available Ethernet or Wi-Fi connections.");

        AddSectionTitle(sections, "Cast self-test");
        AddHint(sections, "Uses saved connection settings. Starts listening if needed and checks multicast receipt on this computer.");
        FlowLayoutPanel testActions = new() { AutoSize = true, Dock = DockStyle.Fill, Margin = Padding.Empty };
        testActions.Controls.Add(_castTest);
        sections.Controls.Add(testActions);
        _castTestResult = AddWrappedText(sections, "", SystemColors.ControlText);
        _castTestResult.Name = "castTestResult";
        _castTestResult.AccessibleName = "Cast Test result";
        _castTest.Click += async (_, _) => await RunCastTestAsync();

        AddSectionTitle(sections, "Encryption");
        TableLayoutPanel encryption = CreateFields();
        AddField(encryption, "Encrypted logs", _encrypted);
        TableLayoutPanel keyRow = new() { AutoSize = true, Dock = DockStyle.Fill, ColumnCount = 2, Margin = Padding.Empty };
        keyRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        keyRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        keyRow.Controls.Add(_newKey, 0, 0);
        Button resetKey = new() { Name = "resetEncryptionKey", Text = "Reset to Default", AutoSize = true, Margin = new Padding(8, 0, 0, 0) };
        resetKey.Click += (_, _) =>
        {
            _newKey.Clear();
            _resetKey = true;
            _newKey.PlaceholderText = "Default key will be restored on Save";
        };
        keyRow.Controls.Add(resetKey, 1, 0);
        AddField(encryption, "New encryption key", keyRow);
        sections.Controls.Add(encryption);
        AddHint(sections, "Use the exact key configured in your log source. Leave the new key blank to keep the current key.");

        AddSectionTitle(sections, "Export");
        FlowLayoutPanel outputOptions = new() { AutoSize = true, Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, Margin = new Padding(0, 0, 0, 6) };
        outputOptions.Controls.Add(_defaultOutput);
        outputOptions.Controls.Add(_customOutput);
        sections.Controls.Add(outputOptions);
        TableLayoutPanel outputRow = new() { AutoSize = true, Dock = DockStyle.Fill, ColumnCount = 2, Margin = Padding.Empty };
        outputRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        outputRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        outputRow.Controls.Add(_output, 0, 0);
        _browse.Margin = new Padding(8, 0, 0, 0);
        outputRow.Controls.Add(_browse, 1, 0);
        sections.Controls.Add(outputRow);
        AddHint(sections, "The default folder is created when you export. A custom folder must already exist.");
        _testLockedControls.AddRange([connection, encryption, outputOptions, outputRow]);

        FlowLayoutPanel footer = new() { AutoSize = true, Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(0, 12, 0, 0), Margin = Padding.Empty };
        _save.Click += (_, _) => Save();
        footer.Controls.Add(_save);
        footer.Controls.Add(_cancel);
        outer.Controls.Add(footer, 0, 1);
        AcceptButton = _save;
        CancelButton = _cancel;
        FormClosing += (_, _) => _castTestCancellation?.Cancel();

        _group.Text = settings.Group;
        _port.Text = settings.Port.ToString(CultureInfo.InvariantCulture);
        _offline.Text = settings.OfflineTimeoutSeconds.ToString(CultureInfo.InvariantCulture);
        _encrypted.Checked = settings.Encrypted;
        _adapter.Items.Add(new AdapterOption("Automatic (Ethernet / Wi-Fi)", null));
        foreach (NetworkTarget target in MulticastReceiver.DiscoverInterfaces())
            _adapter.Items.Add(new AdapterOption($"{target.Name} — {target.Address}", target.Address));
        int selectedAdapter = 0;
        if (settings.InterfaceAddress is not null)
        {
            for (int index = 1; index < _adapter.Items.Count; index++)
                if (_adapter.Items[index] is AdapterOption option && option.Address == settings.InterfaceAddress) selectedAdapter = index;
            if (selectedAdapter == 0)
            {
                _adapter.Items.Add(new AdapterOption($"Unavailable adapter — {settings.InterfaceAddress}", settings.InterfaceAddress));
                selectedAdapter = _adapter.Items.Count - 1;
            }
        }
        _adapter.SelectedIndex = selectedAdapter;
        _customDirectoryDraft = settings.OutputDirectory ?? DefaultOutputDirectory;
        _output.Text = settings.OutputDirectory ?? DefaultOutputDirectory;
        _defaultOutput.Checked = settings.OutputDirectory is null;
        _customOutput.Checked = settings.OutputDirectory is not null;
        _defaultOutput.CheckedChanged += (_, _) => UpdateOutputControls();
        _customOutput.CheckedChanged += (_, _) => UpdateOutputControls();
        _browse.Click += (_, _) => Browse();
        _output.TextChanged += (_, _) => { if (_customOutput.Checked) _customDirectoryDraft = _output.Text; };
        _newKey.TextChanged += (_, _) =>
        {
            _resetKey = false;
            _newKey.PlaceholderText = "Leave blank to keep current key";
        };
        UpdateOutputControls();
    }

    private static string DefaultOutputDirectory => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads", "CastLogger");

    private async Task RunCastTestAsync()
    {
        if (_castTestPending) return;
        _castTestPending = true;
        using CancellationTokenSource cancellation = new();
        _castTestCancellation = cancellation;
        SetTestControlsEnabled(false);
        _castTestResult.Text = "Sending and waiting for the test message…";
        try
        {
            CastTestResult result = await _receiver.PerformCastTestAsync(_original, cancellation.Token);
            if (!IsDisposed && !Disposing) _castTestResult.Text = result.Detail;
        }
        catch (OperationCanceledException)
        {
            if (!IsDisposed && !Disposing) _castTestResult.Text = "Cast Test was cancelled.";
        }
        catch (Exception error) when (error is ArgumentException or InvalidOperationException or System.Net.Sockets.SocketException)
        {
            if (!IsDisposed && !Disposing)
                _castTestResult.Text = "Cast Test could not run. Check the saved connection settings and retry.";
        }
        finally
        {
            _castTestCancellation = null;
            _castTestPending = false;
            if (!IsDisposed && !Disposing) SetTestControlsEnabled(true);
        }
    }

    private void SetTestControlsEnabled(bool enabled)
    {
        _castTest.Enabled = enabled;
        _save.Enabled = enabled;
        _cancel.Enabled = enabled;
        foreach (Control control in _testLockedControls) control.Enabled = enabled;
    }

    private void UpdateOutputControls()
    {
        bool custom = _customOutput.Checked;
        _output.Text = custom ? _customDirectoryDraft : DefaultOutputDirectory;
        _output.Enabled = custom;
        _browse.Enabled = custom;
    }

    private void Browse()
    {
        using FolderBrowserDialog picker = new()
        {
            Description = "Choose the folder for exported CastLogger logs",
            UseDescriptionForTitle = true,
            SelectedPath = Directory.Exists(_output.Text) ? _output.Text : Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            ShowNewFolderButton = true,
        };
        if (picker.ShowDialog(this) == DialogResult.OK) _output.Text = picker.SelectedPath;
    }

    private void Save()
    {
        if (_castTestPending) return;
        try
        {
            if (!int.TryParse(_port.Text, NumberStyles.Integer, CultureInfo.InvariantCulture, out int port))
                throw new ArgumentException("The UDP port must be a whole number from 1 through 65534.");
            if (!int.TryParse(_offline.Text, NumberStyles.Integer, CultureInfo.InvariantCulture, out int offline))
                throw new ArgumentException("The source offline timeout must be a whole number from 1 through 86400 seconds.");
            string key = _newKey.Text.Length > 0 ? _newKey.Text : _resetKey ? new AppSettings().EncryptionKey : _original.EncryptionKey;
            AppSettings candidate = _original with
            {
                Group = _group.Text.Trim(), Port = port, OfflineTimeoutSeconds = offline, Encrypted = _encrypted.Checked,
                EncryptionKey = key,
                OutputDirectory = _defaultOutput.Checked ? null : _output.Text,
                InterfaceAddress = (_adapter.SelectedItem as AdapterOption)?.Address,
            };
            candidate.Validate();
            if (candidate.OutputDirectory is not null && !Directory.Exists(candidate.OutputDirectory))
                throw new DirectoryNotFoundException("The custom export folder does not exist or is not a folder. Choose an existing folder with Browse.");
            if (!string.Equals(key, _original.EncryptionKey, StringComparison.Ordinal) && !ConfirmKeyChange()) return;
            _store.Save(candidate);
            SavedSettings = candidate;
            _newKey.Clear();
            DialogResult = DialogResult.OK;
            Close();
        }
        catch (Exception error) when (error is ArgumentException or IOException or UnauthorizedAccessException or NotSupportedException or System.Security.SecurityException)
        {
            MessageBox.Show(this, error.Message, "Unable to save Settings", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    private bool ConfirmKeyChange()
    {
        const string warning = "Log source keys are predefined and cannot be changed from CastLogger. A mismatched key makes encrypted logs unreadable. Continue only if the log source already uses this exact key.";
        if (_resetKey && _newKey.Text.Length == 0)
            return MessageBox.Show(this, warning, "Reset the encryption key to Default?", MessageBoxButtons.OKCancel, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) == DialogResult.OK;

        using Form confirmation = new CastLoggerForm()
        {
            Text = "Change the encryption key?", StartPosition = FormStartPosition.CenterParent, ShowInTaskbar = false,
            FormBorderStyle = FormBorderStyle.FixedDialog, MinimizeBox = false, MaximizeBox = false,
            AutoScaleMode = AutoScaleMode.Dpi, AutoScaleDimensions = new SizeF(96, 96),
            AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, ClientSize = new Size(490, 230),
        };
        TableLayoutPanel layout = new() { AutoSize = true, Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(18), Width = 490 };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        Label description = new() { Text = warning, AutoSize = true, MaximumSize = new Size(450, 0), Margin = new Padding(0, 0, 0, 14) };
        layout.Controls.Add(description);
        layout.Controls.Add(new Label { Text = "Current encryption key", AutoSize = true, Margin = new Padding(0, 0, 0, 6) });
        TextBox currentKey = new() { Name = "currentEncryptionKey", UseSystemPasswordChar = true, Dock = DockStyle.Fill };
        layout.Controls.Add(currentKey);
        FlowLayoutPanel buttons = new() { AutoSize = true, Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(0, 12, 0, 0) };
        Button change = new() { Text = "Change Key", AutoSize = true, DialogResult = DialogResult.OK };
        Button cancel = new() { Text = "Cancel", AutoSize = true, DialogResult = DialogResult.Cancel };
        buttons.Controls.Add(cancel);
        buttons.Controls.Add(change);
        layout.Controls.Add(buttons);
        confirmation.Controls.Add(layout);
        confirmation.AcceptButton = change;
        confirmation.CancelButton = cancel;
        confirmation.Shown += (_, _) => currentKey.Focus();
        DialogResult result = confirmation.ShowDialog(this);
        bool matches = string.Equals(currentKey.Text, _original.EncryptionKey, StringComparison.Ordinal);
        currentKey.Clear();
        if (result != DialogResult.OK) return false;
        if (matches) return true;
        MessageBox.Show(this, "The current encryption key is incorrect. The key was not changed.", "Unable to save Settings", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        return false;
    }

    private static TableLayoutPanel CreateFields()
    {
        TableLayoutPanel fields = new() { AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, ColumnCount = 2, Dock = DockStyle.Fill, Margin = Padding.Empty };
        fields.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        fields.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        return fields;
    }

    private static void AddField(TableLayoutPanel fields, string label, Control control)
    {
        int row = fields.RowCount++;
        fields.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        Label caption = new() { Text = label, AutoSize = true, Anchor = AnchorStyles.Left, Margin = new Padding(0, 5, 16, 7) };
        control.Margin = new Padding(0, 2, 0, 7);
        fields.Controls.Add(caption, 0, row);
        fields.Controls.Add(control, 1, row);
    }

    private static void AddSectionTitle(TableLayoutPanel sections, string text)
    {
        Label title = new() { Text = text, AutoSize = true, Font = new Font(SystemFonts.MessageBoxFont ?? SystemFonts.DefaultFont, FontStyle.Bold), Margin = new Padding(0, sections.Controls.Count == 0 ? 0 : 14, 0, 10) };
        sections.Controls.Add(title);
    }

    private static void AddHint(TableLayoutPanel sections, string text) => AddWrappedText(sections, text, SystemColors.GrayText);

    private static Label AddWrappedText(TableLayoutPanel sections, string text, Color color)
    {
        Label label = new()
        {
            Text = text, AutoSize = true, Dock = DockStyle.Fill, ForeColor = color,
            MaximumSize = new Size(520, 0), Margin = new Padding(0, 1, 0, 4),
        };
        sections.Layout += (_, _) =>
        {
            int width = Math.Max(1, sections.ClientSize.Width - label.Margin.Horizontal);
            if (label.MaximumSize.Width != width) label.MaximumSize = new Size(width, 0);
        };
        sections.Controls.Add(label);
        return label;
    }
}
