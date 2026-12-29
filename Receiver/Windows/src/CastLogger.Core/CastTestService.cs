//
//  CastTestService.cs
//  CastLogger.Core
//
//  Purpose: the one-shot self-test: sends the standard datagram and confirms it came
//  back through the receiver.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Net;
using System.Net.Sockets;
using System.Text;

namespace CastLogger.Core;

public sealed record CastTestResult(bool Success, string Detail, ReceivedLog? ConfirmedLog = null);

/// <summary>One small multicast frame; only the receiver can confirm its return.</summary>
public static class CastTestService
{
    public const string SourceId = "CastLogger Test";
    public const string MessagePrefix = "CastLogger cast testing message";
    public const double TimeoutSeconds = 3;
    private const int MaximumPayloadBytes = 768;

    internal static string CreateMessage() => $"{MessagePrefix} — {Guid.NewGuid():D}\n";

    internal static byte[] CreateDatagram(string message, AppSettings settings)
    {
        byte[] payload = Encoding.UTF8.GetBytes(message);
        if (payload.Length is < 1 or > MaximumPayloadBytes)
            throw new ArgumentException("Cast Test messages must contain 1–768 UTF-8 bytes.", nameof(message));
        if (settings.Encrypted)
            payload = ProtocolCodec.Encrypt(payload, settings.EncryptionKey);
        return ProtocolCodec.Encode(SourceId, payload);
    }
}

internal interface ICastTestSender
{
    Task SendAsync(AppSettings settings, NetworkCandidate target, byte[] frame, CancellationToken cancellationToken);
}

internal sealed class SystemCastTestSender : ICastTestSender
{
    public async Task SendAsync(AppSettings settings, NetworkCandidate target, byte[] frame, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        IPAddress localAddress = IPAddress.Parse(target.Address);
        using Socket socket = new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        socket.Bind(new IPEndPoint(localAddress, 0));
        socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, localAddress.GetAddressBytes());
        socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 1);
        socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastLoopback, true);
        int sent = await socket.SendToAsync(frame.AsMemory(), SocketFlags.None,
            new IPEndPoint(IPAddress.Parse(settings.Group), settings.Port), cancellationToken).ConfigureAwait(false);
        if (sent != frame.Length) throw new SocketException((int)SocketError.MessageSize);
    }
}
