//
//  NetworkRecoveryTests.cs
//  CastLogger.Core.Tests
//
//  Purpose: tests the recovery schedule: retry intervals, proof after recovery, and
//  standing down once traffic returns.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Collections.Concurrent;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Threading.Channels;
using CastLogger.Core;

internal static class NetworkRecoveryTests
{
    internal static (string Name, Action Run)[] GetTests() =>
    [
        ("network selection: carrier loss excludes stale Ethernet and manual stays exact", Selection),
        ("network recovery: all interface read errors hand over after cleanup", () => ReadLoss().GetAwaiter().GetResult()),
        ("network recovery: repeated read loss uses capped fresh-query backoff", () => Backoff().GetAwaiter().GetResult()),
        ("network recovery: same-address observation burst coalesces one membership", () => SameTargetRefresh().GetAwaiter().GetResult()),
        ("network recovery: missing target and pinned adapter wait for observations", () => MissingTarget().GetAwaiter().GetResult()),
        ("network recovery: Stop dominates held cleanup and pending retries", () => StopDominates().GetAwaiter().GetResult()),
        ("network recovery: permission and genuine read errors remain terminal", () => TerminalRead().GetAwaiter().GetResult()),
        ("network recovery: join interface loss retries but bind failure remains terminal", () => SetupLoss().GetAwaiter().GetResult()),
        ("network recovery: watchdog replacement rejects previous generation", () => WatchdogGeneration().GetAwaiter().GetResult()),
        ("network recovery: successful datagram wins watchdog cancellation and Stop still dominates", () => WatchdogReceiveRace().GetAwaiter().GetResult()),
    ];

    private static readonly NetworkCandidate Ethernet = new("Ethernet", "192.0.2.10", 7, true, false);
    private static readonly NetworkCandidate Wifi = new("Wi-Fi", "192.0.2.20", 4, true, false);
    private static AppSettings Settings => new() { Encrypted = false };

    private static void Selection()
    {
        Check(NetworkSelection.IsEligible(OperationalStatus.Up, true, NetworkInterfaceType.Ethernet), "wired link should qualify");
        Check(!NetworkSelection.IsEligible(OperationalStatus.Down, true, NetworkInterfaceType.Ethernet), "retained IPv4 on a down link must not qualify");
        Check(!NetworkSelection.IsEligible(OperationalStatus.Dormant, true, NetworkInterfaceType.Wireless80211), "dormant Wi-Fi must not qualify");
        Check(!NetworkSelection.IsEligible(OperationalStatus.Up, true, NetworkInterfaceType.Tunnel), "tunnel is not a producer LAN");
        Equal(Wifi, NetworkSelection.Select([Wifi], Settings, Ethernet));
        Equal<NetworkCandidate?>(null, NetworkSelection.Select([Wifi], Settings with { InterfaceAddress = Ethernet.Address }, Ethernet));
    }

    private static async Task ReadLoss()
    {
        foreach (SocketError error in new[] { SocketError.NetworkDown, SocketError.AddressNotAvailable,
            SocketError.NetworkUnreachable, SocketError.HostUnreachable, SocketError.NetworkReset })
        {
            using Fixture fixture = new();
            await fixture.Start();
            FakeSocket old = fixture.Factory.Last;
            old.HoldClose();
            old.Emit("existing", "before handover");
            await Until(() => fixture.Logs.Count == 1);
            long previousGeneration = fixture.Receiver.Status.Generation;
            fixture.Network.Set([Wifi]); // Interface loss can precede the observation callback.
            old.Fail(error);
            await Until(() => old.CloseStarted && fixture.Receiver.Status.State == ListenerState.Recovering);
            Check(fixture.Receiver.IsListening, "read loss must preserve intent");
            Check(fixture.Receiver.Status.Generation != previousGeneration, "queued old UI callbacks need a retired generation");
            Equal(1, fixture.Factory.Count);
            old.Emit("stale", "retired traffic");
            old.ReleaseClose();
            await fixture.Runtime.WaitForDelay(1);
            fixture.Runtime.Advance(1);
            await Until(() => fixture.Factory.Count == 2 && fixture.Receiver.Status.State == ListenerState.Ready);
            Equal(Wifi, fixture.Factory.Last.Target);
            fixture.Factory.Last.Emit("new", "Wi-Fi traffic");
            await Until(() => fixture.Logs.Count == 2);
            Equal(new[] { "existing", "new" }, fixture.Receiver.Registry.Snapshot(150).Select(item => item.Id).ToArray());
            Check(fixture.Logs.Last().Generation != previousGeneration, "new socket must deliver a distinct generation");
            Equal(1, fixture.Factory.MaximumActive);
            await fixture.Stop();
        }
    }

    private static async Task Backoff()
    {
        using Fixture fixture = new();
        await fixture.Start();
        for (int attempt = 0; attempt < 5; attempt++)
        {
            int expected = new[] { 1, 2, 4, 5, 5 }[attempt];
            int previousQueries = fixture.Network.QueryCount;
            NetworkCandidate next = attempt % 2 == 0 ? Wifi : Ethernet;
            fixture.Network.Set([next]);
            fixture.Factory.Last.Fail(SocketError.NetworkDown);
            await fixture.Runtime.WaitForDelay(expected);
            Equal(attempt + 1, fixture.Factory.Count);
            fixture.Runtime.Advance(expected - 0.001);
            Equal(attempt + 1, fixture.Factory.Count);
            fixture.Runtime.Advance(0.001);
            await Until(() => fixture.Factory.Count == attempt + 2 && fixture.Receiver.Status.State == ListenerState.Ready);
            Check(fixture.Network.QueryCount > previousQueries, "every retry must query current interfaces");
            Equal(next, fixture.Factory.Last.Target);
        }
        Equal(1, fixture.Factory.MaximumActive);
        await fixture.Stop();
    }

    private static async Task SameTargetRefresh()
    {
        using Fixture fixture = new();
        await fixture.Start();
        FakeSocket old = fixture.Factory.Last;
        old.HoldClose();
        long previousGeneration = fixture.Receiver.Status.Generation;
        for (int i = 0; i < 10; i++) fixture.Network.Notify();
        await Until(() => old.CloseStarted);
        await fixture.Runtime.WaitForDelay(0.25);
        fixture.Runtime.Advance(0.25);
        Equal(1, fixture.Factory.Count);
        Check(fixture.Receiver.Status.Generation != previousGeneration, "invalidation must reject queued delivery immediately");
        old.ReleaseClose();
        await Until(() => fixture.Factory.Count == 2 && fixture.Receiver.Status.State == ListenerState.Ready);
        Equal(Ethernet, fixture.Factory.Last.Target);
        Equal(1, fixture.Factory.MaximumActive);
        await fixture.Stop();
    }

    private static async Task MissingTarget()
    {
        using (Fixture fixture = new())
        {
            fixture.Network.Set([]);
            fixture.Receiver.Start(Settings);
            await Until(() => fixture.Receiver.Status.State == ListenerState.Recovering);
            Check(fixture.Receiver.IsListening, "no interface must keep intent");
            Equal(0, fixture.Factory.Count);
            fixture.Network.Set([Wifi]);
            fixture.Network.Notify();
            await fixture.Runtime.WaitForDelay(0.25);
            fixture.Runtime.Advance(0.25);
            await Until(() => fixture.Receiver.Status.State == ListenerState.Ready);
            Equal(Wifi, fixture.Factory.Last.Target);
            await fixture.Stop();
        }
        using (Fixture fixture = new())
        {
            fixture.Network.Set([Wifi]);
            fixture.Receiver.Start(Settings with { InterfaceAddress = Ethernet.Address });
            await Until(() => fixture.Receiver.Status.State == ListenerState.Recovering);
            Equal(0, fixture.Factory.Count);
            fixture.Network.Set([Ethernet, Wifi]);
            fixture.Network.Notify();
            await fixture.Runtime.WaitForDelay(0.25);
            fixture.Runtime.Advance(0.25);
            await Until(() => fixture.Receiver.Status.State == ListenerState.Ready);
            Equal(Ethernet, fixture.Factory.Last.Target);
            await fixture.Stop();
        }
    }

    private static async Task StopDominates()
    {
        using (Fixture fixture = new())
        {
            await fixture.Start();
            FakeSocket old = fixture.Factory.Last;
            old.HoldClose();
            old.Fail(SocketError.NetworkDown);
            await Until(() => old.CloseStarted);
            fixture.Receiver.Stop();
            fixture.Network.Set([Wifi]);
            fixture.Network.Notify();
            Equal(ListenerState.Stopping, fixture.Receiver.Status.State);
            old.ReleaseClose();
            await Until(() => fixture.Receiver.Status.State == ListenerState.Stopped);
            fixture.Runtime.Advance(100);
            Equal(1, fixture.Factory.Count);
            Check(!fixture.Receiver.IsListening, "Stop must cancel intent");
        }
        using (Fixture fixture = new())
        {
            await fixture.Start();
            fixture.Factory.Last.Fail(SocketError.NetworkDown);
            await fixture.Runtime.WaitForDelay(1);
            await fixture.Stop();
            fixture.Runtime.Advance(100);
            fixture.Network.Notify();
            Equal(1, fixture.Factory.Count);
            Equal(ListenerState.Stopped, fixture.Receiver.Status.State);
        }
    }

    private static async Task TerminalRead()
    {
        foreach (SocketError error in new[] { SocketError.AccessDenied, SocketError.NotSocket,
            SocketError.ConnectionReset, SocketError.Interrupted })
        {
            using Fixture fixture = new();
            await fixture.Start();
            fixture.Factory.Last.Fail(error);
            await Until(() => fixture.Receiver.Status.State == ListenerState.Stopped);
            Check(!fixture.Receiver.IsListening, "genuine read failures must stop");
            Check(fixture.Factory.Last.CloseFinished, "terminal state is published after socket cleanup");
            fixture.Network.Notify();
            fixture.Runtime.Advance(100);
            Equal(1, fixture.Factory.Count);
        }
    }

    private static async Task SetupLoss()
    {
        using (Fixture fixture = new())
        {
            fixture.Factory.OpenFailures.Enqueue(new ReceiverSocketException("join", new SocketException((int)SocketError.NetworkDown)));
            fixture.Receiver.Start(Settings);
            await fixture.Runtime.WaitForDelay(1);
            Check(fixture.Receiver.IsListening, "join loss preserves intent");
            fixture.Network.Set([Wifi]);
            fixture.Runtime.Advance(1);
            await Until(() => fixture.Receiver.Status.State == ListenerState.Ready);
            Equal(Wifi, fixture.Factory.Last.Target);
            await fixture.Stop();
        }
        using (Fixture fixture = new())
        {
            fixture.Factory.OpenFailures.Enqueue(new ReceiverSocketException("bind", new SocketException((int)SocketError.NetworkDown)));
            fixture.Receiver.Start(Settings);
            await Until(() => fixture.Receiver.Status.State == ListenerState.Stopped);
            Check(!fixture.Receiver.IsListening, "bind errors remain terminal");
            Equal(0, fixture.Factory.Count);
        }
    }

    private static async Task WatchdogGeneration()
    {
        using Fixture fixture = new();
        await fixture.Start();
        fixture.Factory.Last.Emit("proven", "proof");
        await Until(() => fixture.Logs.Count == 1);
        long oldGeneration = fixture.Logs.Single().Generation;
        await fixture.Runtime.WaitForDelay(90);
        fixture.Runtime.Advance(90);
        await Until(() => fixture.Factory.Count == 2 && fixture.Receiver.Status.State == ListenerState.Ready);
        Check(fixture.Receiver.Status.Generation != oldGeneration, "watchdog must retire old UI delivery generation");
        Equal(1, fixture.Factory.MaximumActive);
        await fixture.Stop();
    }

    private static async Task WatchdogReceiveRace()
    {
        using (Fixture fixture = new())
        {
            await fixture.Start();
            FakeSocket socket = fixture.Factory.Last;
            socket.Emit("proven", "proof");
            await Until(() => fixture.Logs.Count == 1);
            long generation = fixture.Logs.Single().Generation;
            socket.EmitWhenCancelled("boundary", "completed concurrently with watchdog timeout");
            await Until(() => socket.AwaitingCancellation);
            await fixture.Runtime.WaitForDelay(90);
            fixture.Runtime.Advance(90);
            await Until(() => fixture.Logs.Count == 2);
            Equal(1, fixture.Factory.Count);
            Equal(generation, fixture.Receiver.Status.Generation);
            Equal("boundary", fixture.Logs.Last().SourceId);
            await fixture.Runtime.WaitForDelay(90);
            fixture.Runtime.Advance(89);
            Equal(1, fixture.Factory.Count);
            await fixture.Stop();
        }
        using (Fixture fixture = new())
        {
            await fixture.Start();
            FakeSocket socket = fixture.Factory.Last;
            socket.Emit("proven", "proof");
            await Until(() => fixture.Logs.Count == 1);
            socket.EmitWhenCancelled("late-after-stop", "completed concurrently with Stop");
            await Until(() => socket.AwaitingCancellation);
            await fixture.Stop();
            Equal(1, fixture.Logs.Count);
            Equal(new[] { "proven" }, fixture.Receiver.Registry.Snapshot(150).Select(item => item.Id).ToArray());
            fixture.Runtime.Advance(100);
            Equal(1, fixture.Factory.Count);
        }
    }

    private sealed class Fixture : IDisposable
    {
        private readonly string _directory = Path.Combine(Path.GetTempPath(), "CastLogger-network-" + Guid.NewGuid().ToString("N"));
        private readonly DiagnosticService _diagnostics;
        internal FakeNetwork Network { get; } = new();
        internal FakeFactory Factory { get; } = new();
        internal FakeRuntime Runtime { get; } = new();
        internal MulticastReceiver Receiver { get; }
        internal ConcurrentQueue<ReceivedLog> Logs { get; } = new();
        internal Fixture()
        {
            _diagnostics = new DiagnosticService(_directory);
            Receiver = new MulticastReceiver(_diagnostics, Network, Factory, Runtime);
            Receiver.MessageReceived += Logs.Enqueue;
        }
        internal async Task Start()
        {
            Receiver.Start(Settings);
            await Until(() => Receiver.Status.State == ListenerState.Ready);
        }
        internal async Task Stop()
        {
            Receiver.Stop();
            await Until(() => Receiver.Status.State == ListenerState.Stopped);
        }
        public void Dispose()
        {
            foreach (FakeSocket socket in Factory.Sockets) socket.ReleaseClose();
            Receiver.Dispose();
            _diagnostics.Dispose();
            if (Directory.Exists(_directory)) Directory.Delete(_directory, true);
        }
    }

    private sealed class FakeNetwork : IReceiverNetwork
    {
        private readonly object _gate = new();
        private IReadOnlyList<NetworkCandidate> _targets = [Ethernet];
        private int _queries;
        public event Action? Changed;
        internal int QueryCount => Volatile.Read(ref _queries);
        internal void Set(IReadOnlyList<NetworkCandidate> targets) { lock (_gate) _targets = targets; }
        internal void Notify() => Changed?.Invoke();
        public IReadOnlyList<NetworkCandidate> Discover() { Interlocked.Increment(ref _queries); lock (_gate) return _targets; }
        public void SetListening(bool listening) { }
        public void Dispose() { Changed = null; }
    }

    private sealed class FakeFactory : IReceiverSocketFactory
    {
        internal ConcurrentQueue<ReceiverSocketException> OpenFailures { get; } = new();
        internal ConcurrentQueue<FakeSocket> Sockets { get; } = new();
        private int _active, _maximum;
        internal int Count => Sockets.Count;
        internal int MaximumActive => Volatile.Read(ref _maximum);
        internal FakeSocket Last => Sockets.Last();
        public IReceiverSocket Open(AppSettings settings, NetworkCandidate target)
        {
            if (OpenFailures.TryDequeue(out ReceiverSocketException? error)) throw error;
            int active = Interlocked.Increment(ref _active);
            _maximum = Math.Max(_maximum, active);
            FakeSocket socket = new(target, () => Interlocked.Decrement(ref _active));
            Sockets.Enqueue(socket);
            return socket;
        }
    }

    private sealed class FakeSocket(NetworkCandidate target, Action closed) : IReceiverSocket
    {
        private sealed record CompleteOnCancellation(ReceiverDatagram Datagram);
        private readonly Channel<object> _input = Channel.CreateUnbounded<object>();
        private TaskCompletionSource<bool>? _close;
        private int _closeStarted, _closeFinished;
        private int _awaitingCancellation;
        internal NetworkCandidate Target { get; } = target;
        internal bool CloseStarted => Volatile.Read(ref _closeStarted) != 0;
        internal bool CloseFinished => Volatile.Read(ref _closeFinished) != 0;
        internal bool AwaitingCancellation => Volatile.Read(ref _awaitingCancellation) != 0;
        internal void HoldClose() => _close = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal void ReleaseClose() => _close?.TrySetResult(true);
        internal void Fail(SocketError error) => _input.Writer.TryWrite(new SocketException((int)error));
        internal void Emit(string source, string payload) => _input.Writer.TryWrite(
            new ReceiverDatagram(ProtocolCodec.Encode(source, Encoding.UTF8.GetBytes(payload)), "192.0.2.30", Target.Index));
        internal void EmitWhenCancelled(string source, string payload) => _input.Writer.TryWrite(new CompleteOnCancellation(
            new ReceiverDatagram(ProtocolCodec.Encode(source, Encoding.UTF8.GetBytes(payload)), "192.0.2.30", Target.Index)));
        public async Task<ReceiverDatagram> ReceiveAsync(CancellationToken cancellationToken)
        {
            object item = await _input.Reader.ReadAsync(cancellationToken);
            if (item is Exception error) throw error;
            if (item is CompleteOnCancellation race)
            {
                TaskCompletionSource<ReceiverDatagram> completion = new(TaskCreationOptions.RunContinuationsAsynchronously);
                using CancellationTokenRegistration registration = cancellationToken.Register(() => completion.TrySetResult(race.Datagram));
                Interlocked.Exchange(ref _awaitingCancellation, 1);
                try { return await completion.Task; }
                finally { Interlocked.Exchange(ref _awaitingCancellation, 0); }
            }
            return (ReceiverDatagram)item;
        }
        public void Cancel() { }
        public async Task CloseAsync()
        {
            Interlocked.Exchange(ref _closeStarted, 1);
            if (_close is not null) await _close.Task;
            if (Interlocked.Exchange(ref _closeFinished, 1) == 0) closed();
        }
    }

    private sealed class FakeRuntime : IReceiverRuntime
    {
        private sealed record Waiter(double Due, double Seconds, TaskCompletionSource<bool> Completion);
        private readonly object _gate = new();
        private readonly List<Waiter> _waiters = [];
        private double _now;
        public double Now { get { lock (_gate) return _now; } }
        public Task Delay(double seconds, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            TaskCompletionSource<bool> completion = new(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (_gate) _waiters.Add(new Waiter(seconds < 0 ? double.PositiveInfinity : _now + seconds, seconds, completion));
            cancellationToken.Register(() => completion.TrySetCanceled(cancellationToken));
            return completion.Task;
        }
        internal void Advance(double seconds)
        {
            List<Waiter> due;
            lock (_gate)
            {
                _now += seconds;
                due = _waiters.Where(item => item.Due <= _now + 1e-9).ToList();
                _waiters.RemoveAll(item => item.Completion.Task.IsCompleted || item.Due <= _now + 1e-9);
            }
            foreach (Waiter waiter in due) waiter.Completion.TrySetResult(true);
        }
        internal Task WaitForDelay(double seconds) => Until(() =>
        {
            lock (_gate) return _waiters.Any(item => !item.Completion.Task.IsCompleted && Math.Abs(item.Seconds - seconds) < 1e-6);
        });
    }

    private static async Task Until(Func<bool> condition)
    {
        using CancellationTokenSource timeout = new(TimeSpan.FromSeconds(3));
        while (!condition()) await Task.Delay(1, timeout.Token);
    }
    private static void Check(bool value, string message) { if (!value) throw new InvalidOperationException(message); }
    private static void Equal<T>(T expected, T actual)
    {
        if (expected is Array left && actual is Array right)
        {
            if (left.Cast<object>().SequenceEqual(right.Cast<object>())) return;
        }
        else if (EqualityComparer<T>.Default.Equals(expected, actual)) return;
        throw new InvalidOperationException($"Expected {expected}; actual {actual}.");
    }
}
