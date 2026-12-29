//
//  LogExporter.cs
//  CastLogger.Core
//
//  Purpose: writes a log buffer to UTF-8 with LF endings, choosing the output directory
//  from settings and de-duplicating file names.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Globalization;
using System.Text;

namespace CastLogger.Core;

public static class LogExporter
{
    public static string GetOutputDirectory(AppSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        settings.Validate();
        if (settings.OutputDirectory is not null)
        {
            string explicitPath = Path.GetFullPath(settings.OutputDirectory);
            if (!Directory.Exists(explicitPath)) throw new DirectoryNotFoundException("The configured export folder does not exist or is not a folder.");
            return explicitPath;
        }

        string profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        string directory = Path.Combine(profile, "Downloads", "CastLogger");
        Directory.CreateDirectory(directory);
        return directory;
    }

    public static string Export(LogExportSnapshot snapshot, AppSettings settings, DateTime? timestamp = null)
    {
        ArgumentNullException.ThrowIfNull(snapshot);
        if (snapshot.IsEmpty) throw new InvalidOperationException("No logs to export.");
        string directory = GetOutputDirectory(settings);
        string temporary = Path.Combine(directory, $".castlogger-{Guid.NewGuid():N}.tmp");
        try
        {
            using (FileStream stream = new(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, FileOptions.WriteThrough))
            {
                using (StreamWriter writer = new(stream, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true), 4096, leaveOpen: true))
                {
                    foreach (LogEntry entry in snapshot.Entries)
                    {
                        writer.Write(entry.Payload);
                        writer.Write('\n');
                    }
                    writer.Flush();
                }
                stream.Flush(flushToDisk: true);
            }
            string baseName = (timestamp ?? DateTime.Now).ToString("yyyy-MM-dd HH-mm-ss.fff", CultureInfo.InvariantCulture);
            for (int suffix = 0; ; suffix++)
            {
                string name = suffix == 0 ? $"{baseName}.log" : $"{baseName}-{suffix}.log";
                string destination = Path.Combine(directory, name);
                try
                {
                    File.Move(temporary, destination, overwrite: false);
                    return destination;
                }
                catch (IOException) when (File.Exists(destination)) { }
            }
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }
}
