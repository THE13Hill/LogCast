//
//  StartupDiagnostics.cs
//  CastLogger.Windows
//
//  Purpose: records which startup phase the process reached, so a silent failure on an
//  older Windows still leaves evidence behind.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace CastLogger.Windows;

internal enum StartupPhase { ManagedEntry, InstanceCheck, UiConfiguration, MainWindowConstruction, MessageLoop, MainWindowShown, Shutdown }

/// <summary>Synchronous startup evidence, independent of WinForms and the background log writer.</summary>
internal sealed class StartupDiagnostics
{
    private const long MaximumBytes = 256 * 1024;
    private readonly object _gate = new();
    private readonly string[] _directories;
    internal StartupPhase Phase { get; private set; } = StartupPhase.ManagedEntry;
    internal string? ReportPath { get; private set; }

    internal StartupDiagnostics(string? directory = null)
    {
        if (directory is not null) { _directories = [directory]; return; }
        List<string> directories = [];
        try
        {
            if (Environment.GetEnvironmentVariable("CASTLOGGER_STARTUP_DIRECTORY") is { Length: > 0 } runDirectory &&
                Path.IsPathFullyQualified(runDirectory)) directories.Add(runDirectory);
        }
        catch { }
        try
        {
            string localData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (localData.Length > 0) directories.Add(Path.Combine(localData, "CastLogger", "Startup"));
        }
        catch { }
        try { directories.Add(Path.Combine(Path.GetTempPath(), "CastLogger", "Startup")); }
        catch { }
        _directories = directories.ToArray();
    }

    internal void Begin()
    {
        try
        {
            Write($"build={typeof(StartupDiagnostics).Assembly.GetName().Version} " +
                $"runtime={RuntimeInformation.FrameworkDescription} architecture={RuntimeInformation.ProcessArchitecture} os={Environment.OSVersion.Version}");
        }
        catch { }
    }

    internal void RecordStage(StartupPhase phase)
    {
        Phase = phase;
        Write($"phase={phase}");
    }

    internal void RecordFailure(Exception error)
    {
        try { Write($"failure_phase={Phase}\n{DescribeFailure(error)}"); }
        catch { Write($"failure_phase={Phase} exception_metadata_unavailable"); }
    }

    internal static string DescribeFailure(Exception error)
    {
        // Exception messages, Data, arguments, and source-file paths can contain producer
        // identifiers, keys or log text. Capture only types, codes and method symbols.
        StringBuilder report = new();
        for (int depth = 0; depth < 8 && error is not null; depth++)
        {
            report.AppendLine($"exception[{depth}]={error.GetType().FullName} hresult=0x{error.HResult:X8}");
            foreach (StackFrame frame in (new StackTrace(error, false).GetFrames() ?? []).Take(32))
            {
                var method = frame.GetMethod();
                if (method is not null) report.AppendLine($"  at {method.DeclaringType?.FullName}.{method.Name}");
            }
            error = error.InnerException!;
        }
        return report.ToString();
    }

    private void Write(string text)
    {
        lock (_gate)
        {
            foreach (string directory in _directories)
            {
                try
                {
                    Directory.CreateDirectory(directory);
                    string path = Path.Combine(directory, "startup-managed.log");
                    if (File.Exists(path) && new FileInfo(path).Length > MaximumBytes)
                        File.Move(path, Path.Combine(directory, "startup-managed.previous.log"), overwrite: true);
                    File.AppendAllText(path, $"{DateTimeOffset.UtcNow:O} pid={Environment.ProcessId} {text}\n", Encoding.UTF8);
                    ReportPath = path;
                    return;
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or
                    NotSupportedException or System.Security.SecurityException) { }
            }
        }
    }
}
