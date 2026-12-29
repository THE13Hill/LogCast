//
//  Program.cs
//  CastLogger.Windows
//
//  Purpose: process entry: single-instance check, DPI configuration, startup
//  diagnostics, and the message loop.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Runtime.InteropServices;
using System.Runtime.CompilerServices;

namespace CastLogger.Windows;

internal static class Program
{
    [STAThread]
    private static int Main()
    {
        StartupDiagnostics diagnostics = new();
        diagnostics.Begin();
        diagnostics.RecordStage(StartupPhase.ManagedEntry);
        AppDomain.CurrentDomain.UnhandledException += (_, e) =>
        {
            if (e.ExceptionObject is Exception error) diagnostics.RecordFailure(error);
        };
        try { return RunWindowsApplication(diagnostics); }
        catch (Exception error)
        {
            diagnostics.RecordFailure(error);
            ShowFailure(diagnostics, error);
            return 1;
        }
    }

    // Enter the portable reporting path before the JIT resolves WinForms types.
    [MethodImpl(MethodImplOptions.NoInlining)]
    private static int RunWindowsApplication(StartupDiagnostics diagnostics)
    {
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
        Application.ThreadException += (_, e) =>
        {
            diagnostics.RecordFailure(e.Exception);
            ShowFailure(diagnostics, e.Exception);
            Environment.Exit(1);
        };
        diagnostics.RecordStage(StartupPhase.InstanceCheck);
        using var mutex = new Mutex(true, @"Local\CastLogger.Windows", out bool first);
        if (!first)
        {
            nint window = FindWindow(null, "CastLogger");
            if (window != 0) { ShowWindow(window, 9); SetForegroundWindow(window); }
            return 0;
        }
        diagnostics.RecordStage(StartupPhase.UiConfiguration);
        ApplicationConfiguration.Initialize();
        diagnostics.RecordStage(StartupPhase.MainWindowConstruction);
        using var main = new MainForm();
        main.Shown += (_, _) => diagnostics.RecordStage(StartupPhase.MainWindowShown);
        diagnostics.RecordStage(StartupPhase.MessageLoop);
        Application.Run(main);
        GC.KeepAlive(mutex);
        diagnostics.RecordStage(StartupPhase.Shutdown);
        return 0;
    }

    private static void ShowFailure(StartupDiagnostics diagnostics, Exception error)
    {
        string evidence = diagnostics.ReportPath is { } path ? $"Startup report: {path}" : "A startup report could not be written.";
        try
        {
            // The native dialog still works when initializing WinForms itself fails.
            MessageBoxW(0, $"CastLogger stopped during {diagnostics.Phase}.\n" +
                $"{error.GetType().Name} (0x{error.HResult:X8})\n\n{evidence}\n" +
                "Run Start-Legacy-With-Trace.cmd to collect Windows startup evidence.", "CastLogger startup failure", 0x10);
        }
        catch { }
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int MessageBoxW(nint window, string text, string caption, uint type);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern nint FindWindow(string? className, string? windowName);
    [DllImport("user32.dll")]
    private static extern bool ShowWindow(nint window, int command);
    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(nint window);
}
