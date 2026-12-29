//
//  CastLoggerForm.cs
//  CastLogger.Windows
//
//  Purpose: the shared form base: icon, DPI awareness, and the common look every
//  receiver window starts from.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.ComponentModel;
using System.Runtime.InteropServices;

namespace CastLogger.Windows;

/// <summary>Supply a native icon before any window handle can load WinForms' default icon resource.</summary>
public class CastLoggerForm : Form
{
    private static readonly Lazy<Icon> NativeIcon = new(CreateNativeIcon);

    public CastLoggerForm() => Icon = NativeIcon.Value;

    private static Icon CreateNativeIcon()
    {
        // IDI_APPLICATION is provided by every supported Windows version. LoadIcon
        // returns a shared OS handle; FromHandle bypasses Icon.Initialize's resource
        // decoder, which fails on the reported Windows 7 machine. Never DestroyIcon
        // a shared handle, and retain the managed wrapper for the process lifetime.
        nint handle = LoadIconW(0, (nint)32512);
        if (handle == 0) throw new Win32Exception(Marshal.GetLastWin32Error());
        return System.Drawing.Icon.FromHandle(handle);
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern nint LoadIconW(nint instance, nint resource);
}
