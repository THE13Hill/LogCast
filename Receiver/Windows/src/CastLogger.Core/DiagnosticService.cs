//
//  DiagnosticService.cs
//  CastLogger.Core
//
//  Purpose: the append-only JSONL diagnostic log: event vocabulary, counters, and
//  size-capped rotation.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Diagnostics;
using System.Text.Json;
using System.Threading.Channels;

namespace CastLogger.Core;

/// <summary>Bounded, asynchronous application metadata. Producer text and secrets are never accepted.</summary>
public sealed class DiagnosticService : IDisposable
{
    private const long MaximumFileBytes = 2 * 1024 * 1024;
    private const int ArchiveCount = 4;
    private const int MaximumRecordBytes = 4096;
    private sealed record WorkItem(byte[]? Data, string? ExportRoot = null, TaskCompletionSource<string>? Completion = null);
    private readonly object _gate = new();
    private readonly Channel<WorkItem> _queue = Channel.CreateBounded<WorkItem>(new BoundedChannelOptions(256)
    { SingleReader = true, SingleWriter = false, FullMode = BoundedChannelFullMode.Wait, AllowSynchronousContinuations = false });
    private readonly Dictionary<string, long> _counters = new(StringComparer.Ordinal);
    private readonly string _session = Guid.NewGuid().ToString();
    private readonly Task _writer;
    private readonly Timer _sampler;
    private FileStream? _stream;
    private long _sequence;
    private bool _disposed;
    private double _retryAfter;
    private double? _lastDatagram;
    private double? _lastAccepted;

    public string DirectoryPath { get; }

    private static readonly HashSet<string> Events = new(StringComparer.Ordinal)
    {
        "application_launch", "termination_requested", "application_end", "app_sleep", "app_wake", "app_active",
        "listener_start_requested", "listener_start_completed", "listener_stop_requested", "listener_stop_completed",
        "listener_status", "configuration_apply", "generation_created", "generation_started", "generation_start_failed",
        "generation_cancel_requested", "generation_cancelled", "generation_first_datagram", "terminal_error", "retry_scheduled",
        "membership_watchdog", "network_start", "network_observer_installed", "network_snapshot", "network_changed", "network_interface",
        "network_observation_summary", "network_path", "network_wake", "network_active", "network_cancel_requested", "network_cancelled",
        "socket_setup", "socket_failure", "socket_cancel_requested", "socket_cancelled", "page_changed", "display_started", "display_stopped",
        "user_action", "health", "queue_health", "writer_loss", "receiver_retry", "receiver_failure", "membership_refresh",
        "membership_exhausted", "receiver_callback_failure", "cast_test_confirmed", "cast_test_failed",
    };
    private static readonly HashSet<string> CounterNames = new(StringComparer.Ordinal)
    {
        "datagrams_received", "bytes_received", "datagrams_stale", "decode_failures", "segments_received", "segment_order_mismatches",
        "delivery_enqueued", "delivery_accepted", "delivery_stale", "delegate_invoked", "read_events", "read_yields", "read_interrupts",
        "ui_queue_dropped",
    };
    private static readonly HashSet<string> IntegerFields = new(CounterNames, StringComparer.Ordinal)
    {
        "epoch", "generation", "config_revision", "network_revision", "status_version", "port", "interface_index", "entries", "characters",
        "mode", "sources", "source_total", "source_online", "source_offline", "source_never_seen", "pending_deliveries", "pending_records",
        "records_dropped", "records_rejected", "writer_errors", "resident_bytes", "virtual_bytes", "error_code", "underlying_code",
        "generation_ingress_count", "watchdog_request", "watchdog_attempt", "attempt",
    };
    private static readonly HashSet<string> BooleanFields = new(StringComparer.Ordinal)
    {
        "intent", "selected", "encrypted", "display_running", "probe_pending", "snapshot_available", "generation_present",
        "permission_wait", "succeeded", "watchdog_armed", "watchdog_exhausted",
    };
    private static readonly HashSet<string> AgeFields = new(StringComparer.Ordinal)
    {
        "last_datagram_age", "last_accepted_age", "snapshot_age", "probe_age", "delay", "generation_last_ingress_age", "source_offline_timeout",
        "last_source_activity_age", "traffic_age", "watchdog_deadline_remaining", "uptime",
    };
    private static readonly Dictionary<string, HashSet<string>> StringFields = new(StringComparer.Ordinal)
    {
        ["state"] = ["stopped", "starting", "ready", "recovering", "stopping"],
        ["page"] = ["main", "logger", "settings", "none"],
        ["queue"] = ["main", "receiver"],
        ["reason"] = ["state_changed", "wake", "activation", "authorization", "membership_refresh", "unknown", "denied"],
        ["action"] = ["source_add", "source_open", "settings_open", "settings_save", "display_start", "display_stop", "display_now",
            "display_clear", "producer_log_export", "find", "filter", "query_reset", "find_previous", "find_next", "back",
            "diagnostics_folder_open", "application_logs_snapshot"],
        ["result"] = ["requested", "succeeded", "failed", "cancelled", "enabled", "disabled", "saved", "discarded"],
        ["architecture"] = ["arm64", "x86_64", "x64", "x86", "unknown"],
        ["error_domain"] = ["socket", "io", "settings", "receiver", "other"],
        ["stage"] = ["socket", "configure", "nonblocking", "scope", "bind", "multicast-address", "join", "read", "environment-create",
            "environment-start", "environment-query", "adapter-create", "adapter-start", "local-network-denied", "store", "path", "main", "close",
            "scope-interface", "port", "already-started", "wrong-queue", "receive-target", "transport", "watchdog", "callback", "target"],
        ["phase"] = ["armed", "fired", "waiting_transport", "replacement_started", "recovered", "exhausted", "cancelled"],
    };

    public DiagnosticService(string? directory = null)
    {
        DirectoryPath = Path.GetFullPath(directory ?? Path.Combine(new SettingsStore().DirectoryPath, "Logs"));
        foreach (string counter in CounterNames) _counters[counter] = 0;
        _writer = Task.Run(WriteLoopAsync);
        _sampler = new Timer(_ => SampleHealth(), null, TimeSpan.FromSeconds(30), TimeSpan.FromSeconds(30));
    }

    public void Record(string eventName, Dictionary<string, object?>? fields = null)
    {
        lock (_gate)
        {
            if (_disposed) return;
            if (!Events.Contains(eventName)) { AddCounter("records_rejected", 1); return; }
            Dictionary<string, object?> record = Filter(fields);
            if (eventName == "user_action" && (!record.ContainsKey("action") || !record.ContainsKey("result")))
            { AddCounter("records_rejected", 1); return; }
            record["schema"] = 1;
            record["event"] = eventName;
            record["session"] = _session;
            record["sequence"] = ++_sequence;
            record["wall_time"] = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
            record["uptime"] = Now;
            record["records_dropped"] = _counters.GetValueOrDefault("records_dropped");
            record["writer_errors"] = _counters.GetValueOrDefault("writer_errors");
            byte[] data = JsonSerializer.SerializeToUtf8Bytes(record);
            if (data.Length + 1 > MaximumRecordBytes) { AddCounter("records_rejected", 1); return; }
            Array.Resize(ref data, data.Length + 1);
            data[^1] = (byte)'\n';
            if (!_queue.Writer.TryWrite(new WorkItem(data))) AddCounter("records_dropped", 1);
        }
    }

    public void Increment(string counter, long amount = 1)
    {
        if (amount <= 0 || !CounterNames.Contains(counter)) return;
        lock (_gate)
        {
            if (_disposed) return;
            AddCounter(counter, amount);
            if (counter == "datagrams_received") _lastDatagram = Now;
            if (counter == "delivery_accepted") _lastAccepted = Now;
        }
    }

    public string Export(string exportRoot)
    {
        if (!AppSettings.IsAbsolutePath(exportRoot) || !Directory.Exists(exportRoot)) throw new DirectoryNotFoundException("The application log export root must be an existing absolute folder.");
        TaskCompletionSource<string> completion = new(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_gate) { if (_disposed) throw new ObjectDisposedException(nameof(DiagnosticService)); }
        try { _queue.Writer.WriteAsync(new WorkItem(null, Path.GetFullPath(exportRoot), completion)).AsTask().GetAwaiter().GetResult(); }
        catch (ChannelClosedException) { throw new ObjectDisposedException(nameof(DiagnosticService)); }
        return completion.Task.GetAwaiter().GetResult();
    }

    public void Dispose()
    {
        lock (_gate)
        {
            if (_disposed) return;
            _disposed = true;
            _sampler.Dispose();
            _queue.Writer.TryComplete();
        }
        _writer.GetAwaiter().GetResult();
    }

    private async Task WriteLoopAsync()
    {
        try
        {
            await foreach (WorkItem item in _queue.Reader.ReadAllAsync())
            {
                if (item.Completion is not null)
                {
                    try { item.Completion.TrySetResult(CopySnapshot(item.ExportRoot!)); }
                    catch (Exception error) { item.Completion.TrySetException(error); }
                    continue;
                }
                try
                {
                    if (Now < _retryAfter) { lock (_gate) AddCounter("records_dropped", 1); continue; }
                    OpenWriter();
                    if (_stream!.Length + item.Data!.Length > MaximumFileBytes) Rotate();
                    _stream!.Write(item.Data!);
                    _stream.Flush();
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                {
                    CloseWriter();
                    _retryAfter = Now + 30;
                    lock (_gate) { AddCounter("writer_errors", 1); AddCounter("records_dropped", 1); }
                }
            }
        }
        finally { CloseWriter(); }
    }

    private void OpenWriter()
    {
        if (_stream is not null) return;
        Directory.CreateDirectory(DirectoryPath);
        string path = Path.Combine(DirectoryPath, "diagnostics.jsonl");
        _stream = new FileStream(path, FileMode.Append, FileAccess.Write, FileShare.Read, 4096);
    }

    private void Rotate()
    {
        CloseWriter();
        string oldest = ArchivePath(ArchiveCount);
        if (File.Exists(oldest)) File.Delete(oldest);
        for (int index = ArchiveCount - 1; index >= 0; index--)
        {
            string source = ArchivePath(index);
            if (File.Exists(source)) File.Move(source, ArchivePath(index + 1), overwrite: true);
        }
        OpenWriter();
    }

    private void CloseWriter()
    {
        FileStream? stream = _stream;
        _stream = null;
        if (stream is null) return;
        try { stream.Flush(flushToDisk: true); }
        catch (IOException) { }
        try { stream.Dispose(); }
        catch (IOException) { }
    }

    private string CopySnapshot(string root)
    {
        OpenWriter();
        _stream!.Flush(flushToDisk: true);
        string container = Path.Combine(root, "Application Logs");
        Directory.CreateDirectory(container);
        string destination = Path.Combine(container, $"{DateTime.UtcNow:yyyy-MM-dd_HH-mm-ss.fff}-{Guid.NewGuid():N}");
        Directory.CreateDirectory(destination);
        try
        {
            for (int index = 0; index <= ArchiveCount; index++)
            {
                string source = ArchivePath(index);
                if (File.Exists(source)) File.Copy(source, Path.Combine(destination, Path.GetFileName(source)), overwrite: false);
            }
            return destination;
        }
        catch
        {
            Directory.Delete(destination, recursive: true);
            throw;
        }
    }

    private string ArchivePath(int index) => Path.Combine(DirectoryPath, index == 0 ? "diagnostics.jsonl" : $"diagnostics.{index}.jsonl");
    private void AddCounter(string name, long amount) => _counters[name] = Math.Min(long.MaxValue - amount, _counters.GetValueOrDefault(name)) + amount;
    private static double Now => (double)Stopwatch.GetTimestamp() / Stopwatch.Frequency;

    private void SampleHealth()
    {
        Dictionary<string, object?> fields;
        lock (_gate)
        {
            if (_disposed) return;
            fields = _counters.ToDictionary(pair => pair.Key, pair => (object?)pair.Value, StringComparer.Ordinal);
            fields["pending_records"] = _queue.Reader.Count;
            fields["last_datagram_age"] = _lastDatagram is double datagram ? Math.Max(0, Now - datagram) : null;
            fields["last_accepted_age"] = _lastAccepted is double accepted ? Math.Max(0, Now - accepted) : null;
        }
        try
        {
            using Process process = Process.GetCurrentProcess();
            fields["resident_bytes"] = process.WorkingSet64;
            fields["virtual_bytes"] = process.VirtualMemorySize64;
        }
        catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception or NotSupportedException) { }
        Record("health", fields);
    }

    private static Dictionary<string, object?> Filter(Dictionary<string, object?>? fields)
    {
        Dictionary<string, object?> result = new(StringComparer.Ordinal);
        if (fields is null) return result;
        foreach ((string name, object? value) in fields)
        {
            if (IntegerFields.Contains(name) && TryInteger(value, out long number) &&
                (number >= 0 || name is "error_code" or "underlying_code")) result[name] = number;
            else if (BooleanFields.Contains(name) && value is bool boolean) result[name] = boolean;
            else if (AgeFields.Contains(name) && (value is null || TryNonnegativeNumber(value, out _))) result[name] = value;
            else if (StringFields.TryGetValue(name, out HashSet<string>? allowed) && value is string text && allowed.Contains(text)) result[name] = text;
            else if (name is "group" or "ipv4" && value is string address && AppSettings.IsIPv4(address)) result[name] = address;
            else if (name is "version" or "build" or "os_version" && value is string version && version.Length is > 0 and <= 64 &&
                version.All(character => (character >= '0' && character <= '9') || character == '.') && version.Split('.').All(part => part.Length > 0)) result[name] = version;
        }
        return result;
    }

    private static bool TryInteger(object? value, out long number)
    {
        switch (value)
        {
            case byte item: number = item; return true;
            case sbyte item: number = item; return true;
            case short item: number = item; return true;
            case ushort item: number = item; return true;
            case int item: number = item; return true;
            case uint item: number = item; return true;
            case long item: number = item; return true;
            case ulong item when item <= long.MaxValue: number = (long)item; return true;
            default: number = 0; return false;
        }
    }

    private static bool TryNonnegativeNumber(object value, out double number)
    {
        if (TryInteger(value, out long integer)) number = integer;
        else if (value is double doubleValue) number = doubleValue;
        else if (value is float floatValue) number = floatValue;
        else if (value is decimal decimalValue) number = (double)decimalValue;
        else { number = 0; return false; }
        return double.IsFinite(number) && number >= 0;
    }
}
