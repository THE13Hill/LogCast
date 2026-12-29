//
//  NetworkSelection.cs
//  CastLogger.Core
//
//  Purpose: picks the adapter to listen on: the preferred interface first, otherwise
//  gateway and link-local heuristics.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.CompilerServices;

[assembly: InternalsVisibleTo("CastLogger.Core.Tests")]
[assembly: InternalsVisibleTo("CastLogger.Core.Tests.Legacy")]

namespace CastLogger.Core;

internal sealed record NetworkCandidate(string Name, string Address, int Index, bool HasGateway, bool LinkLocal);

internal static class NetworkSelection
{
    internal static NetworkCandidate? Select(IReadOnlyList<NetworkCandidate> targets, AppSettings settings, NetworkCandidate? previous)
    {
        if (settings.InterfaceAddress is not null)
            return targets.FirstOrDefault(item => item.Address == settings.InterfaceAddress);
        NetworkCandidate? primary = targets.FirstOrDefault(item => item.HasGateway && !item.LinkLocal);
        if (primary is not null) return primary;
        NetworkCandidate? sticky = targets.FirstOrDefault(item => SameTarget(item, previous));
        if (sticky is not null && (!sticky.LinkLocal || targets.All(item => item.LinkLocal))) return sticky;
        return targets.FirstOrDefault();
    }

    internal static bool SameTarget(NetworkCandidate? left, NetworkCandidate? right) =>
        left?.Address == right?.Address && left?.Index == right?.Index;

    // Windows OperationalStatus comes from the interface's operational link state.
    // A retained IPv4 address alone must not qualify a disconnected Ethernet adapter.
    internal static bool IsEligible(OperationalStatus status, bool multicast, NetworkInterfaceType type) =>
        status == OperationalStatus.Up && multicast && type is NetworkInterfaceType.Ethernet or
            NetworkInterfaceType.Wireless80211 or NetworkInterfaceType.GigabitEthernet or
            NetworkInterfaceType.FastEthernetFx or NetworkInterfaceType.FastEthernetT;

    internal static IReadOnlyList<NetworkCandidate> Discover()
    {
        List<NetworkCandidate> targets = [];
        NetworkInterface[] adapters;
        try
        {
            adapters = NetworkInterface.GetAllNetworkInterfaces();
        }
        catch (NetworkInformationException) { return targets; }
        catch (System.ComponentModel.Win32Exception) { return targets; }
        foreach (NetworkInterface adapter in adapters)
        {
            try
            {
                if (!IsEligible(adapter.OperationalStatus, adapter.SupportsMulticast, adapter.NetworkInterfaceType)) continue;
                IPInterfaceProperties properties = adapter.GetIPProperties();
                int index = properties.GetIPv4Properties()?.Index ?? 0;
                if (index == 0) continue;
                bool gateway = properties.GatewayAddresses.Any(item => item.Address.AddressFamily == AddressFamily.InterNetwork &&
                    !item.Address.Equals(IPAddress.Any));
                foreach (UnicastIPAddressInformation unicast in properties.UnicastAddresses)
                {
                    IPAddress address = unicast.Address;
                    if (address.AddressFamily != AddressFamily.InterNetwork || !UsableAddress(address, unicast.IPv4Mask)) continue;
                    byte[] bytes = address.GetAddressBytes();
                    targets.Add(new NetworkCandidate(adapter.Name, address.ToString(), index, gateway, bytes[0] == 169 && bytes[1] == 254));
                }
            }
            catch (NetworkInformationException) { }
            catch (System.ComponentModel.Win32Exception) { }
            catch (InvalidOperationException) { }
        }
        return targets.DistinctBy(item => (item.Index, item.Address)).OrderBy(item => item.LinkLocal)
            .ThenByDescending(item => item.HasGateway).ThenBy(item => item.Name, StringComparer.Ordinal)
            .ThenBy(item => item.Index).ThenBy(item => AddressValue(item.Address)).ToArray();
    }

    private static bool UsableAddress(IPAddress address, IPAddress mask)
    {
        byte[] bytes = address.GetAddressBytes();
        if (bytes[0] is 0 or 127 || bytes[0] >= 224) return false;
        byte[] maskBytes = mask.GetAddressBytes();
        uint value = AddressValue(bytes), maskValue = AddressValue(maskBytes), hostBits = ~maskValue;
        bool broadcast = hostBits >= 3 && (hostBits & unchecked(hostBits + 1)) == 0 && (value | hostBits) == value;
        return !broadcast;
    }

    private static uint AddressValue(string address) => AddressValue(IPAddress.Parse(address).GetAddressBytes());
    private static uint AddressValue(byte[] bytes) =>
        ((uint)bytes[0] << 24) | ((uint)bytes[1] << 16) | ((uint)bytes[2] << 8) | bytes[3];
}

internal interface IReceiverNetwork : IDisposable
{
    event Action? Changed;
    IReadOnlyList<NetworkCandidate> Discover();
    void SetListening(bool listening);
}

internal sealed class SystemReceiverNetwork : IReceiverNetwork
{
    private readonly object _gate = new();
    private readonly Timer _linkSampler;
    private string _signature = "";
    private bool _listening;
    private bool _disposed;
    public event Action? Changed;
    public SystemReceiverNetwork()
    {
        NetworkChange.NetworkAddressChanged += AddressChanged;
        NetworkChange.NetworkAvailabilityChanged += AvailabilityChanged;
        _linkSampler = new Timer(_ => PollLinks(), null, Timeout.InfiniteTimeSpan, Timeout.InfiniteTimeSpan);
    }
    public IReadOnlyList<NetworkCandidate> Discover() => NetworkSelection.Discover();
    private void AddressChanged(object? sender, EventArgs args) => Changed?.Invoke();
    private void AvailabilityChanged(object? sender, NetworkAvailabilityEventArgs args) => Changed?.Invoke();
    public void SetListening(bool listening)
    {
        lock (_gate)
        {
            if (_disposed || _listening == listening) return;
            _listening = listening;
            if (listening) _signature = Signature(Discover());
            _linkSampler.Change(listening ? TimeSpan.FromSeconds(2) : Timeout.InfiniteTimeSpan,
                listening ? TimeSpan.FromSeconds(2) : Timeout.InfiniteTimeSpan);
        }
    }
    private void PollLinks()
    {
        // Global availability can stay true after Ethernet loss when Wi-Fi remains
        // connected, and a manually assigned IPv4 can survive the unplug. Sample
        // operational link state without rejoining an unchanged membership.
        string signature = Signature(Discover());
        bool changed;
        lock (_gate)
        {
            if (_disposed || !_listening) return;
            changed = signature != _signature;
            _signature = signature;
        }
        if (changed) Changed?.Invoke();
    }
    private static string Signature(IReadOnlyList<NetworkCandidate> candidates) =>
        string.Join(";", candidates.Select(item => $"{item.Index}/{item.Address}/{item.HasGateway}/{item.LinkLocal}"));
    public void Dispose()
    {
        lock (_gate)
        {
            if (_disposed) return;
            _disposed = true;
            _listening = false;
            _linkSampler.Dispose();
        }
        NetworkChange.NetworkAddressChanged -= AddressChanged;
        NetworkChange.NetworkAvailabilityChanged -= AvailabilityChanged;
    }
}

internal sealed record ReceiverDatagram(byte[] Data, string Address, int InterfaceIndex, bool Truncated = false);

internal interface IReceiverSocket
{
    Task<ReceiverDatagram> ReceiveAsync(CancellationToken cancellationToken);
    void Cancel();
    Task CloseAsync();
}

internal interface IReceiverSocketFactory
{
    IReceiverSocket Open(AppSettings settings, NetworkCandidate target);
}

internal sealed class ReceiverSocketException(string stage, SocketException cause) : Exception(cause.Message, cause)
{
    internal string Stage { get; } = stage;
    internal SocketError Error { get; } = cause.SocketErrorCode;
}

internal sealed class SystemReceiverSocketFactory : IReceiverSocketFactory
{
    public IReceiverSocket Open(AppSettings settings, NetworkCandidate target)
    {
        Socket? socket = null;
        string stage = "socket";
        try
        {
            socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            socket.ExclusiveAddressUse = false;
            socket.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.PacketInformation, true);
            stage = "bind";
            socket.Bind(new IPEndPoint(IPAddress.Any, settings.Port));
            stage = "join";
            socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.AddMembership,
                new MulticastOption(IPAddress.Parse(settings.Group), IPAddress.Parse(target.Address)));
            return new SystemReceiverSocket(socket);
        }
        catch (SocketException error)
        {
            socket?.Dispose();
            throw new ReceiverSocketException(stage, error);
        }
        catch { socket?.Dispose(); throw; }
    }
}

internal sealed class SystemReceiverSocket(Socket socket) : IReceiverSocket
{
    private readonly byte[] _buffer = new byte[65535];
    public async Task<ReceiverDatagram> ReceiveAsync(CancellationToken cancellationToken)
    {
        SocketReceiveMessageFromResult result = await socket.ReceiveMessageFromAsync(_buffer.AsMemory(), SocketFlags.None,
            new IPEndPoint(IPAddress.Any, 0), cancellationToken).ConfigureAwait(false);
        return new ReceiverDatagram(_buffer.AsSpan(0, result.ReceivedBytes).ToArray(),
            (result.RemoteEndPoint as IPEndPoint)?.Address.ToString() ?? "", result.PacketInformation.Interface,
            (result.SocketFlags & SocketFlags.Truncated) != 0);
    }
    public void Cancel() => socket.Dispose();
    public Task CloseAsync() { socket.Dispose(); return Task.CompletedTask; }
}

internal interface IReceiverRuntime
{
    double Now { get; }
    Task Delay(double seconds, CancellationToken cancellationToken);
}

internal sealed class SystemReceiverRuntime : IReceiverRuntime
{
    public double Now => (double)Stopwatch.GetTimestamp() / Stopwatch.Frequency;
    public Task Delay(double seconds, CancellationToken cancellationToken) =>
        Task.Delay(seconds < 0 ? Timeout.InfiniteTimeSpan : TimeSpan.FromSeconds(Math.Max(0.001, seconds)), cancellationToken);
}
