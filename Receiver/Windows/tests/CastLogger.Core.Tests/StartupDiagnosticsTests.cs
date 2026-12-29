//
//  StartupDiagnosticsTests.cs
//  CastLogger.Core.Tests
//
//  Purpose: tests the startup phase journal and the trace file it writes.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Diagnostics;
using System.Runtime.CompilerServices;
using CastLogger.Windows;

internal static class StartupDiagnosticsTests
{
    internal static (string Name, Action Run)[] Cases =>
    [
        ("startup diagnostics: phases and nested failures persist synchronously", Persistence),
        ("startup diagnostics: exception messages, Data and source paths stay private", Privacy),
        ("startup diagnostics: a blocked destination cannot replace the startup failure", BlockedDestination),
        ("startup diagnostics: an invalid destination is harmless", InvalidDestination),
        ("startup diagnostics: bounded rotation preserves the most recent report", Rotation),
        ("startup diagnostics: launcher run directory receives managed evidence", LauncherDirectory),
    ];

    private const string SecretMessage = "PRODUCER_MESSAGE_DO_NOT_SAVE";
    private const string SecretInnerMessage = "PRODUCER_INNER_MESSAGE_DO_NOT_SAVE";
    private const string SecretDataKey = "PRODUCER_DATA_KEY_DO_NOT_SAVE";
    private const string SecretDataValue = "PRODUCER_DATA_VALUE_DO_NOT_SAVE";
    private const string SecretSourceFile = "CASTLOGGER_SECRET_SOURCE_PATH.cs";

    private static void Persistence()
    {
        InTemporaryDirectory(directory =>
        {
            StartupDiagnostics diagnostics = new(directory);
            diagnostics.Begin();
            string path = Path.Combine(directory, "startup-managed.log");
            Equal(path, diagnostics.ReportPath);
            string begin = File.ReadAllText(path);
            Contains(begin, "runtime=");
            Contains(begin, "architecture=");
            Contains(begin, $"pid={Environment.ProcessId}");

            diagnostics.RecordStage(StartupPhase.MainWindowConstruction);
            Equal(StartupPhase.MainWindowConstruction, diagnostics.Phase);
            Contains(File.ReadAllText(path), "phase=MainWindowConstruction");

            Exception failure = CaptureFailure();
            diagnostics.RecordFailure(failure);
            string report = File.ReadAllText(path);
            Contains(report, "failure_phase=MainWindowConstruction");
            Contains(report, $"exception[0]=System.InvalidOperationException hresult=0x{failure.HResult:X8}");
            Contains(report, $"exception[1]=System.IO.IOException hresult=0x{failure.InnerException!.HResult:X8}");
            Contains(report, nameof(ThrowNestedFailure));
            Contains(report, nameof(ThrowProducerFailure));
            Check(report.StartsWith(begin, StringComparison.Ordinal), "Failure recording must retain earlier startup evidence.");
        });
    }

    private static void Privacy()
    {
        InTemporaryDirectory(directory =>
        {
            Exception failure = CaptureFailure();
            // A synthetic PDB filename proves a source path exists in the original
            // stack, rather than passing only because the test has no source symbols.
            Check(new StackTrace(failure.InnerException!, true).GetFrames()!
                .Any(frame => frame.GetFileName()?.Contains(SecretSourceFile, StringComparison.Ordinal) == true),
                "The privacy fixture requires its portable PDB source filename.");

            StartupDiagnostics diagnostics = new(directory);
            diagnostics.RecordFailure(failure);
            string report = File.ReadAllText(diagnostics.ReportPath!);
            foreach (string secret in new[] { SecretMessage, SecretInnerMessage, SecretDataKey, SecretDataValue, SecretSourceFile })
                Check(!report.Contains(secret, StringComparison.Ordinal), $"Startup evidence exposed {secret}.");
            Contains(report, "System.InvalidOperationException");
            Contains(report, "System.IO.IOException");
            Contains(report, nameof(ThrowProducerFailure));
        });
    }

    private static void BlockedDestination()
    {
        InTemporaryDirectory(directory =>
        {
            string blocked = Path.Combine(directory, "existing-file");
            File.WriteAllText(blocked, "retain this file");
            StartupDiagnostics diagnostics = new(blocked);
            diagnostics.Begin();
            diagnostics.RecordStage(StartupPhase.MainWindowConstruction);
            diagnostics.RecordFailure(CaptureFailure());
            Check(diagnostics.ReportPath is null, "An unwritable destination must not claim a saved report.");
            Equal(StartupPhase.MainWindowConstruction, diagnostics.Phase);
            Equal("retain this file", File.ReadAllText(blocked));
            Equal(1, Directory.GetFiles(directory).Length);
        });
    }

    private static void InvalidDestination()
    {
        InTemporaryDirectory(directory =>
        {
            StartupDiagnostics diagnostics = new(Path.Combine(directory, "invalid\0directory"));
            diagnostics.Begin();
            diagnostics.RecordStage(StartupPhase.UiConfiguration);
            diagnostics.RecordFailure(CaptureFailure());
            Check(diagnostics.ReportPath is null, "An invalid destination must not claim a saved report.");
            Equal(StartupPhase.UiConfiguration, diagnostics.Phase);
            Equal(0, Directory.GetFileSystemEntries(directory).Length);
        });
    }

    private static void Rotation()
    {
        InTemporaryDirectory(directory =>
        {
            string active = Path.Combine(directory, "startup-managed.log");
            string previous = Path.Combine(directory, "startup-managed.previous.log");
            string oversized = new string('x', 512 * 1024) + "most recent startup evidence\n";
            File.WriteAllText(active, oversized);
            File.WriteAllText(previous, "older report");

            StartupDiagnostics diagnostics = new(directory);
            diagnostics.Begin();
            Equal(active, diagnostics.ReportPath);
            Equal(oversized, File.ReadAllText(previous));
            string fresh = File.ReadAllText(active);
            Contains(fresh, "runtime=");
            Check(new FileInfo(active).Length < 4096, "The active report must start small after rotation.");
            diagnostics.RecordStage(StartupPhase.InstanceCheck);
            Equal(oversized, File.ReadAllText(previous));
            Check(File.ReadAllText(active).StartsWith(fresh, StringComparison.Ordinal), "A small report must append without rotating again.");
            Equal(2, Directory.GetFiles(directory).Length);
        });
    }

    private static void LauncherDirectory()
    {
        InTemporaryDirectory(directory =>
        {
            const string variable = "CASTLOGGER_STARTUP_DIRECTORY";
            string? original = Environment.GetEnvironmentVariable(variable);
            try
            {
                string runDirectory = Path.Combine(directory, "launcher-run");
                Environment.SetEnvironmentVariable(variable, runDirectory);
                StartupDiagnostics diagnostics = new();
                diagnostics.Begin();
                diagnostics.RecordStage(StartupPhase.MessageLoop);
                Equal(Path.Combine(runDirectory, "startup-managed.log"), diagnostics.ReportPath);
                Contains(File.ReadAllText(diagnostics.ReportPath!), "phase=MessageLoop");
            }
            finally { Environment.SetEnvironmentVariable(variable, original); }
        });
    }

    private static Exception CaptureFailure()
    {
        try { ThrowNestedFailure(); }
        catch (InvalidOperationException failure) { return failure; }
        throw new InvalidOperationException("The exception fixture did not throw.");
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static void ThrowNestedFailure()
    {
        try { ThrowProducerFailure(); }
        catch (IOException inner)
        {
            inner.Data[SecretDataKey] = SecretDataValue;
            InvalidOperationException failure = new(SecretMessage, inner);
            failure.Data[SecretDataKey] = SecretDataValue;
            throw failure;
        }
    }

    [MethodImpl(MethodImplOptions.NoInlining)]
    private static void ThrowProducerFailure()
    {
#line 700 "/producer-private/CASTLOGGER_SECRET_SOURCE_PATH.cs"
        throw new IOException(SecretInnerMessage);
#line default
    }

    private static void InTemporaryDirectory(Action<string> action)
    {
        string directory = Path.Combine(Path.GetTempPath(), "castlogger-startup-tests-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try { action(directory); }
        finally { Directory.Delete(directory, recursive: true); }
    }

    private static void Contains(string content, string value) =>
        Check(content.Contains(value, StringComparison.Ordinal), $"Expected startup evidence to contain {value}.");

    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
    }

    private static void Equal<T>(T expected, T actual)
    {
        if (!EqualityComparer<T>.Default.Equals(expected, actual))
            throw new InvalidOperationException($"Expected <{expected}>; got <{actual}>.");
    }
}
