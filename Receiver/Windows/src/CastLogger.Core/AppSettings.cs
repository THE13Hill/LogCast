//
//  AppSettings.cs
//  CastLogger.Core
//
//  Purpose: the persisted receiver settings: group, port, key, interface, export
//  directory, offline timeout, and their defaults.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Net;
using System.Net.Sockets;
using System.Text.Json;

namespace CastLogger.Core;

public sealed record AppSettings
{
    public string Group { get; init; } = "238.2.3.8";
    public int Port { get; init; } = 2380;
    public bool Encrypted { get; init; } = true;
    public string EncryptionKey { get; init; } = "LogCast";
    public int OfflineTimeoutSeconds { get; init; } = 150;
    public string? OutputDirectory { get; init; }
    public string? InterfaceAddress { get; init; }

    public void Validate()
    {
        if (!IsMulticastGroup(Group)) throw new ArgumentException("The group must be an IPv4 multicast address (224.0.0.0 through 239.255.255.255).", nameof(Group));
        if (Port is < 1 or >= 65535) throw new ArgumentException("The port must be from 1 through 65534.", nameof(Port));
        if (string.IsNullOrEmpty(EncryptionKey)) throw new ArgumentException("The encryption key cannot be empty.", nameof(EncryptionKey));
        if (OfflineTimeoutSeconds is < 1 or > 86400) throw new ArgumentException("The source offline timeout must be a whole number from 1 through 86400 seconds.", nameof(OfflineTimeoutSeconds));
        if (OutputDirectory is not null && !IsAbsolutePath(OutputDirectory)) throw new ArgumentException("The export folder must be an absolute path.", nameof(OutputDirectory));
        if (InterfaceAddress is not null && !IsIPv4(InterfaceAddress)) throw new ArgumentException("The interface address must be an IPv4 address.", nameof(InterfaceAddress));
    }

    internal static bool IsIPv4(string? value) => !string.IsNullOrEmpty(value) &&
        IPAddress.TryParse(value, out IPAddress? address) && address.AddressFamily == AddressFamily.InterNetwork &&
        string.Equals(address.ToString(), value, StringComparison.Ordinal);

    internal static bool IsMulticastGroup(string? value) => IsIPv4(value) &&
        IPAddress.Parse(value!).GetAddressBytes()[0] is >= 224 and <= 239;

    internal static bool IsAbsolutePath(string? value)
    {
        if (string.IsNullOrEmpty(value) || value.IndexOf('\0') >= 0) return false;
        try { return Path.IsPathFullyQualified(value); }
        catch (ArgumentException) { return false; }
    }
}

/// <summary>Only configuration is persisted; logs, source presence and listening intent stay in memory.</summary>
public sealed class SettingsStore
{
    public string DirectoryPath { get; }
    private string FilePath => Path.Combine(DirectoryPath, "settings.json");

    public SettingsStore(string? directory = null)
    {
        string localData = Environment.GetEnvironmentVariable("LOCALAPPDATA") ??
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        if (string.IsNullOrEmpty(localData)) localData = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "share");
        DirectoryPath = Path.GetFullPath(directory ?? Path.Combine(localData, "CastLogger"));
    }

    public AppSettings Load()
    {
        AppSettings defaults = new();
        try
        {
            using FileStream stream = File.OpenRead(FilePath);
            using JsonDocument document = JsonDocument.Parse(stream);
            JsonElement root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return defaults;
            if (root.TryGetProperty("version", out JsonElement version) &&
                (version.ValueKind != JsonValueKind.Number || !version.TryGetInt32(out int versionValue) || versionValue != 1)) return defaults;

            string? group = ReadString(root, "group");
            int? port = ReadInteger(root, "port");
            string? key = ReadString(root, "encryptionKey");
            int? timeout = ReadInteger(root, "offlineTimeoutSeconds");
            string? output = ReadString(root, "outputDirectory");
            string? address = ReadString(root, "interfaceAddress");
            return defaults with
            {
                Group = AppSettings.IsMulticastGroup(group) ? group! : defaults.Group,
                Port = port is > 0 and < 65535 ? port.Value : defaults.Port,
                Encrypted = ReadBoolean(root, "encrypted") ?? defaults.Encrypted,
                EncryptionKey = !string.IsNullOrEmpty(key) ? key : defaults.EncryptionKey,
                OfflineTimeoutSeconds = timeout is >= 1 and <= 86400 ? timeout.Value : defaults.OfflineTimeoutSeconds,
                OutputDirectory = AppSettings.IsAbsolutePath(output) ? output : null,
                InterfaceAddress = AppSettings.IsIPv4(address) ? address : null,
            };
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            return defaults;
        }
    }

    public void Save(AppSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        settings.Validate();
        Directory.CreateDirectory(DirectoryPath);
        string temporary = Path.Combine(DirectoryPath, $".settings-{Guid.NewGuid():N}.tmp");
        try
        {
            using (FileStream stream = new(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, FileOptions.WriteThrough))
            {
                JsonSerializer.Serialize(stream, new
                {
                    version = 1, group = settings.Group, port = settings.Port, encrypted = settings.Encrypted,
                    encryptionKey = settings.EncryptionKey,
                    offlineTimeoutSeconds = settings.OfflineTimeoutSeconds, outputDirectory = settings.OutputDirectory,
                    interfaceAddress = settings.InterfaceAddress,
                }, new JsonSerializerOptions { WriteIndented = true });
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporary, FilePath, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }

    private static string? ReadString(JsonElement root, string name) => root.TryGetProperty(name, out JsonElement item) && item.ValueKind == JsonValueKind.String ? item.GetString() : null;
    private static int? ReadInteger(JsonElement root, string name) => root.TryGetProperty(name, out JsonElement item) && item.ValueKind == JsonValueKind.Number && item.TryGetInt32(out int value) ? value : null;
    private static bool? ReadBoolean(JsonElement root, string name) => root.TryGetProperty(name, out JsonElement item) && item.ValueKind is JsonValueKind.True or JsonValueKind.False ? item.GetBoolean() : null;
}
