//
//  CastTestTests.cs
//  CastLogger.Core.Tests
//
//  Purpose: tests the self-test message end to end against a fake network.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Net.Sockets;
using System.Text;
using System.Threading.Channels;
using CastLogger.Core;

internal static class CastTestTests
{
    internal static (string Name, Action Run)[] Cases =>
    [
        ("cast test: real bounded frame uses saved plain/encrypted mode and exact Unicode key", () => Framing().GetAwaiter().GetResult()),
        ("cast test: starts stopped listener on pinned interface and leaves it active", () => StartsListener().GetAwaiter().GetResult()),
        ("cast test: receive before send completion waits for send result", () => ReceiveBeforeSend().GetAwaiter().GetResult()),
        ("cast test: unrelated, malformed and wrong-interface receipts cannot confirm", () => RejectsUnrelated().GetAwaiter().GetResult()),
        ("cast test: one click at a time and cancellation permits retry", () => RepeatedAndCancelled().GetAwaiter().GetResult()),
        ("cast test: timeout rejects late receipt and fresh nonce permits retry", () => TimeoutAndLateReceipt().GetAwaiter().GetResult()),
        ("cast test: deadline rejects late receive/send before timeout continuation runs", () => DeadlineRace().GetAwaiter().GetResult()),
        ("cast test: Stop and reconfiguration retire in-flight confirmation", () => RetiredGeneration().GetAwaiter().GetResult()),
        ("cast test: unavailable interface and send failure report failure and permit retry", () => Failures().GetAwaiter().GetResult()),
        ("cast test: self traffic cannot prove external multicast watchdog", () => WatchdogProof().GetAwaiter().GetResult()),
    ];

    private static readonly NetworkCandidate Ethernet = new("Ethernet", "192.0.2.10", 7, true, false);
    private static readonly NetworkCandidate Wifi = new("Wi-Fi", "192.0.2.20", 4, true, false);
    private static AppSettings Plain => new() { Encrypted = false, Group = "239.12.34.56", Port = 43210 };

    private static async Task Framing()
    {
        foreach (bool encrypted in new[] { false, true })
        {
            using Fixture fixture = new();
            AppSettings saved = Plain with { Encrypted = encrypted, EncryptionKey = "  密钥 🔑\t  " };
            await fixture.Start(saved);
            long generation = fixture.Receiver.Status.Generation;
            Task<CastTestResult> run = fixture.Receiver.PerformCastTestAsync(saved, CancellationToken.None);
            SentDatagram sent = await fixture.Sender.WaitForSend(1);
            Equal(saved, sent.Settings);
            Equal(Ethernet, sent.Target);
            Check(sent.Frame.Length is > ProtocolCodec.HeaderLength and < 4096, "one self-test frame must remain bounded");
            Equal((ushort)0, BinaryPrimitives.ReadUInt16LittleEndian(sent.Frame.AsSpan(2, 2)));
            Equal((ushort)0, BinaryPrimitives.ReadUInt16LittleEndian(sent.Frame.AsSpan(4, 2)));
            DecodedLog expected = Decode(sent.Frame, saved);
            Equal(CastTestService.SourceId, expected.SourceId);
            Check(expected.Payload.Length > 0, "self-test payload must identify its nonce");
            if (encrypted)
                Check(!new DatagramDecoder(saved with { EncryptionKey = saved.EncryptionKey.Trim() })
                    .Decode(sent.Frame, Ethernet.Address).Any(log => log.Payload == expected.Payload),
                    "trimming whitespace from the saved key must change self-test decoding");
            Check(!run.IsCompleted, "send completion alone must not confirm reception");
            await fixture.Factory.Last.EmitAndDrain(sent.Frame);
            CastTestResult result = await Finish(run);
            Check(result.Success, result.Detail);
            Check(result.Detail.Contains(Ethernet.Address, StringComparison.Ordinal) &&
                result.Detail.Contains($"{saved.Group}:{saved.Port}", StringComparison.Ordinal),
                "success must identify the actual local interface and saved multicast endpoint");
            Equal(expected.Payload, result.ConfirmedLog!.Payload);
            Equal(generation, result.ConfirmedLog.Generation);
            Equal(expected.Payload, fixture.Receiver.LastCastTestLog);
            Equal(1, fixture.Sender.Count);
            Equal(1, fixture.Logs.Count);
            Equal(CastTestService.SourceId, fixture.Receiver.Registry.Snapshot(150).Single().Id);
            Check(fixture.Receiver.IsListening, "successful test must leave listening active");
            await fixture.Stop();
        }
    }

    private static async Task StartsListener()
    {
        using Fixture fixture = new();
        fixture.Network.Set([Ethernet, Wifi]);
        AppSettings saved = Plain with { InterfaceAddress = Wifi.Address };
        Task<CastTestResult> run = fixture.Receiver.PerformCastTestAsync(saved, CancellationToken.None);
        SentDatagram sent = await fixture.Sender.WaitForSend(1);
        Equal(Wifi, sent.Target);
        Equal(Wifi, fixture.Factory.Last.Target);
        await fixture.Factory.Last.EmitAndDrain(sent.Frame);
        Check((await Finish(run)).Success, "stopped-listener test should receive through new membership");
        Check(fixture.Receiver.IsListening, "self-test must preserve started listener");
        Equal(ListenerState.Ready, fixture.Receiver.Status.State);
        Equal(1, fixture.Factory.Count);
        await fixture.Stop();
    }

    private static async Task ReceiveBeforeSend()
    {
        foreach (bool failSend in new[] { false, true })
        {
            using Fixture fixture = new();
            await fixture.Start(Plain);
            fixture.Sender.HoldNextSend();
            Task<CastTestResult> run = fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None);
            SentDatagram sent = await fixture.Sender.WaitForSend(1);
            await fixture.Factory.Last.EmitAndDrain(sent.Frame);
            Check(!run.IsCompleted, "a received datagram must wait for outstanding sender completion");
            sent.Complete(failSend ? new SocketException((int)SocketError.AccessDenied) : null);
            CastTestResult result = await Finish(run);
            Equal(!failSend, result.Success);
            if (failSend) Equal<ReceivedLog?>(null, result.ConfirmedLog);
            Equal(1, fixture.Sender.Count);
            await fixture.Stop();
        }
    }

    private static async Task RejectsUnrelated()
    {
        using Fixture fixture = new();
        await fixture.Start(Plain);
        Task<CastTestResult> run = fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None);
        SentDatagram sent = await fixture.Sender.WaitForSend(1);
        DecodedLog expected = Decode(sent.Frame, Plain);
        FakeSocket socket = fixture.Factory.Last;
        foreach (byte[] unrelated in new[]
        {
            ProtocolCodec.Encode("other producer", Encoding.UTF8.GetBytes(expected.Payload)),
            ProtocolCodec.Encode(CastTestService.SourceId, Encoding.UTF8.GetBytes(expected.Payload + "-different")),
            ProtocolCodec.Encode(CastTestService.SourceId, []),
            sent.Frame[..^1],
        })
        {
            await socket.EmitAndDrain(unrelated);
            Check(!run.IsCompleted, "unrelated/undecodable payload must not confirm self-test");
        }
        await socket.EmitAndDrain(sent.Frame, interfaceIndex: Wifi.Index);
        Check(!run.IsCompleted, "same nonce arriving on an unrelated interface must not confirm");
        await socket.EmitAndDrain(sent.Frame, truncated: true);
        Check(!run.IsCompleted, "truncated packet must not confirm");
        await socket.EmitAndDrain(sent.Frame);
        CastTestResult result = await Finish(run);
        Check(result.Success, result.Detail);
        Equal(expected.Payload, result.ConfirmedLog!.Payload);
        await fixture.Stop();
    }

    private static async Task RepeatedAndCancelled()
    {
        using Fixture fixture = new();
        await fixture.Start(Plain);
        using CancellationTokenSource cancellation = new();
        fixture.Sender.HoldNextSend();
        Task<CastTestResult> first = fixture.Receiver.PerformCastTestAsync(Plain, cancellation.Token);
        _ = await fixture.Sender.WaitForSend(1);
        CastTestResult repeated = await Finish(fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None));
        Check(!repeated.Success, "repeated invocation while pending must be rejected");
        Equal(1, fixture.Sender.Count);
        cancellation.Cancel();
        Check(!(await Finish(first)).Success, "explicit cancellation must not report success");
        Task<CastTestResult> retry = fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None);
        SentDatagram sent = await fixture.Sender.WaitForSend(2);
        await fixture.Factory.Last.EmitAndDrain(sent.Frame);
        Check((await Finish(retry)).Success, "cancelled attempt must release the next click");
        await fixture.Stop();
    }

    private static async Task TimeoutAndLateReceipt()
    {
        using Fixture fixture = new();
        await fixture.Start(Plain);
        Task<CastTestResult> first = fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None);
        SentDatagram expired = await fixture.Sender.WaitForSend(1);
        await fixture.Runtime.WaitForDelay(CastTestService.TimeoutSeconds);
        fixture.Runtime.Advance(CastTestService.TimeoutSeconds);
        CastTestResult timedOut = await Finish(first);
        Check(!timedOut.Success, "silent listener must timeout");
        Equal<ReceivedLog?>(null, timedOut.ConfirmedLog);
        string? beforeLate = fixture.Receiver.LastCastTestLog;
        await fixture.Factory.Last.EmitAndDrain(expired.Frame);
        Equal(beforeLate, fixture.Receiver.LastCastTestLog);
        Task<CastTestResult> retry = fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None);
        SentDatagram fresh = await fixture.Sender.WaitForSend(2);
        Check(!expired.Frame.SequenceEqual(fresh.Frame), "each attempt needs a fresh correlation nonce");
        await fixture.Factory.Last.EmitAndDrain(expired.Frame);
        Check(!retry.IsCompleted, "previous attempt's exact frame cannot confirm retry");
        await fixture.Factory.Last.EmitAndDrain(fresh.Frame);
        Check((await Finish(retry)).Success, "timeout must permit retry");
        await fixture.Stop();
    }

    private static async Task RetiredGeneration()
    {
        foreach (bool reconfigure in new[] { false, true })
        {
            using Fixture fixture = new();
            await fixture.Start(Plain);
            Task<CastTestResult> first = fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None);
            SentDatagram stale = await fixture.Sender.WaitForSend(1);
            FakeSocket old = fixture.Factory.Last;
            old.EmitWhenCancelled(stale.Frame);
            await Until(() => old.AwaitingCancellation);
            AppSettings next = reconfigure ? Plain with { Port = Plain.Port + 1 } : Plain;
            if (reconfigure) fixture.Receiver.Reconfigure(next);
            else fixture.Receiver.Stop();
            Check(!(await Finish(first)).Success, "invalidated generation must not complete a pending test successfully");
            if (reconfigure) await Until(() => fixture.Factory.Count == 2 && fixture.Receiver.Status.State == ListenerState.Ready);
            else await Until(() => fixture.Receiver.Status.State == ListenerState.Stopped);
            Equal(0, fixture.Logs.Count);
            Task<CastTestResult> retry = fixture.Receiver.PerformCastTestAsync(next, CancellationToken.None);
            SentDatagram fresh = await fixture.Sender.WaitForSend(2);
            await fixture.Factory.Last.EmitAndDrain(stale.Frame);
            Check(!retry.IsCompleted, "old frame on the new generation cannot confirm a new attempt");
            await fixture.Factory.Last.EmitAndDrain(fresh.Frame);
            Check((await Finish(retry)).Success, "Stop/reconfigure must permit a fresh attempt");
            await fixture.Stop();
        }
    }

    private static async Task DeadlineRace()
    {
        foreach (bool lateReceive in new[] { true, false })
        {
            using Fixture fixture = new();
            await fixture.Start(Plain);
            if (!lateReceive) fixture.Sender.HoldNextSend();
            Task<CastTestResult> run = fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None);
            SentDatagram sent = await fixture.Sender.WaitForSend(1);
            if (!lateReceive) await fixture.Factory.Last.EmitAndDrain(sent.Frame);
            await fixture.Runtime.WaitForDelay(CastTestService.TimeoutSeconds);
            // Advance the monotonic clock without releasing the timeout task.
            // A real timer continuation may be delayed behind datagram or send work.
            fixture.Runtime.Advance(CastTestService.TimeoutSeconds, completeDelays: false);
            if (lateReceive) await fixture.Factory.Last.EmitAndDrain(sent.Frame);
            else sent.Complete();
            CastTestResult result = await Finish(run);
            Check(!result.Success, "elapsed deadline must dominate a delayed timeout continuation");
            Equal<ReceivedLog?>(null, result.ConfirmedLog);
            Equal<string?>(null, fixture.Receiver.LastCastTestLog);
            await fixture.Stop();
        }
    }

    private static async Task Failures()
    {
        foreach (string? pinned in new string?[] { null, Ethernet.Address })
        {
            using Fixture fixture = new();
            fixture.Network.Set(pinned is null ? [] : [Wifi]);
            AppSettings saved = Plain with { InterfaceAddress = pinned };
            Task<CastTestResult> run = fixture.Receiver.PerformCastTestAsync(saved, CancellationToken.None);
            await Until(() => run.IsCompleted || fixture.Receiver.Status.State == ListenerState.Recovering);
            if (!run.IsCompleted)
            {
                await fixture.Runtime.WaitForDelay(CastTestService.TimeoutSeconds);
                fixture.Runtime.Advance(CastTestService.TimeoutSeconds);
            }
            Check(!(await Finish(run)).Success, "missing/pinned unavailable interface must fail");
            Equal(0, fixture.Sender.Count);
            fixture.Network.Set([Ethernet]);
            fixture.Network.Notify();
            await fixture.Runtime.WaitForDelay(0.25);
            fixture.Runtime.Advance(0.25);
            await Until(() => fixture.Receiver.Status.State == ListenerState.Ready);
            Task<CastTestResult> retry = fixture.Receiver.PerformCastTestAsync(saved, CancellationToken.None);
            SentDatagram fresh = await fixture.Sender.WaitForSend(1);
            await fixture.Factory.Last.EmitAndDrain(fresh.Frame);
            Check((await Finish(retry)).Success, "available interface must permit retry");
            await fixture.Stop();
        }
        using (Fixture fixture = new())
        {
            await fixture.Start(Plain);
            fixture.Sender.FailNextSend(new SocketException((int)SocketError.AccessDenied));
            CastTestResult failed = await Finish(fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None));
            Check(!failed.Success, "sender error must report failure");
            Equal<ReceivedLog?>(null, failed.ConfirmedLog);
            Task<CastTestResult> retry = fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None);
            SentDatagram fresh = await fixture.Sender.WaitForSend(2);
            await fixture.Factory.Last.EmitAndDrain(fresh.Frame);
            Check((await Finish(retry)).Success, "sender failure must permit retry");
            await fixture.Stop();
        }
    }

    private static async Task WatchdogProof()
    {
        using Fixture fixture = new();
        await fixture.Start(Plain);
        Task<CastTestResult> run = fixture.Receiver.PerformCastTestAsync(Plain, CancellationToken.None);
        SentDatagram sent = await fixture.Sender.WaitForSend(1);
        await fixture.Factory.Last.EmitAndDrain(sent.Frame);
        Check((await Finish(run)).Success, "self-test needs to succeed before watchdog check");
        fixture.Runtime.Advance(500);
        await fixture.Factory.Last.EmitAndDrain(ProtocolCodec.Encode(CastTestService.SourceId, Encoding.UTF8.GetBytes("another self test")));
        Equal(1, fixture.Factory.Count);
        await fixture.Factory.Last.EmitAndDrain(ProtocolCodec.Encode("External producer", Encoding.UTF8.GetBytes("real traffic")));
        await fixture.Runtime.WaitForDelay(90);
        fixture.Runtime.Advance(90);
        await Until(() => fixture.Factory.Count == 2 && fixture.Receiver.Status.State == ListenerState.Ready);
        await fixture.Stop();
    }

    private static DecodedLog Decode(byte[] frame, AppSettings settings) => new DatagramDecoder(settings).Decode(frame, "192.0.2.10").Single();
    private static async Task<CastTestResult> Finish(Task<CastTestResult> task)
    {
        using CancellationTokenSource timeout = new(TimeSpan.FromSeconds(3));
        return await task.WaitAsync(timeout.Token);
    }

    private sealed class Fixture : IDisposable
    {
        private readonly string _directory = Path.Combine(Path.GetTempPath(), "CastLogger-casttest-" + Guid.NewGuid().ToString("N"));
        private readonly DiagnosticService _diagnostics;
        internal FakeNetwork Network { get; } = new();
        internal FakeFactory Factory { get; } = new();
        internal FakeRuntime Runtime { get; } = new();
        internal FakeSender Sender { get; } = new();
        internal MulticastReceiver Receiver { get; }
        internal ConcurrentQueue<ReceivedLog> Logs { get; } = new();
        internal Fixture()
        {
            _diagnostics = new DiagnosticService(_directory);
            Receiver = new MulticastReceiver(_diagnostics, Network, Factory, Runtime, Sender);
            Receiver.MessageReceived += Logs.Enqueue;
        }
        internal async Task Start(AppSettings settings)
        {
            Receiver.Start(settings);
            await Until(() => Receiver.Status.State == ListenerState.Ready);
        }
        internal async Task Stop()
        {
            Receiver.Stop();
            await Until(() => Receiver.Status.State == ListenerState.Stopped);
        }
        public void Dispose()
        {
            Receiver.Dispose();
            _diagnostics.Dispose();
            if (Directory.Exists(_directory)) Directory.Delete(_directory, true);
        }
    }

    private sealed class FakeNetwork : IReceiverNetwork
    {
        private readonly object _gate = new();
        private IReadOnlyList<NetworkCandidate> _targets = [Ethernet];
        public event Action? Changed;
        internal void Set(IReadOnlyList<NetworkCandidate> targets) { lock (_gate) _targets = targets; }
        internal void Notify() => Changed?.Invoke();
        public IReadOnlyList<NetworkCandidate> Discover() { lock (_gate) return _targets; }
        public void SetListening(bool listening) { }
        public void Dispose() { Changed = null; }
    }

    private sealed class FakeFactory : IReceiverSocketFactory
    {
        internal ConcurrentQueue<FakeSocket> Sockets { get; } = new();
        internal int Count => Sockets.Count;
        internal FakeSocket Last => Sockets.Last();
        public IReceiverSocket Open(AppSettings settings, NetworkCandidate target)
        {
            FakeSocket socket = new(target);
            Sockets.Enqueue(socket);
            return socket;
        }
    }

    private sealed class FakeSocket(NetworkCandidate target) : IReceiverSocket
    {
        private sealed record CompleteOnCancellation(ReceiverDatagram Datagram);
        private readonly Channel<object> _input = Channel.CreateUnbounded<object>();
        private int _receives, _awaitingCancellation;
        internal NetworkCandidate Target { get; } = target;
        internal bool AwaitingCancellation => Volatile.Read(ref _awaitingCancellation) != 0;
        internal async Task EmitAndDrain(byte[] frame, int? interfaceIndex = null, bool truncated = false)
        {
            await Until(() => Volatile.Read(ref _receives) > 0);
            int before = Volatile.Read(ref _receives);
            _input.Writer.TryWrite(new ReceiverDatagram(frame, Target.Address, interfaceIndex ?? Target.Index, truncated));
            await Until(() => Volatile.Read(ref _receives) > before);
        }
        internal void EmitWhenCancelled(byte[] frame) => _input.Writer.TryWrite(new CompleteOnCancellation(
            new ReceiverDatagram(frame, Target.Address, Target.Index)));
        public async Task<ReceiverDatagram> ReceiveAsync(CancellationToken cancellationToken)
        {
            Interlocked.Increment(ref _receives);
            object item = await _input.Reader.ReadAsync(cancellationToken);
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
        public Task CloseAsync() => Task.CompletedTask;
    }

    private sealed class SentDatagram(AppSettings settings, NetworkCandidate target, byte[] frame)
    {
        internal AppSettings Settings { get; } = settings;
        internal NetworkCandidate Target { get; } = target;
        internal byte[] Frame { get; } = (byte[])frame.Clone();
        internal TaskCompletionSource<bool> Completion { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal void Complete(Exception? error = null)
        {
            if (error is null) Completion.TrySetResult(true);
            else Completion.TrySetException(error);
        }
    }

    private sealed class FakeSender : ICastTestSender
    {
        private readonly ConcurrentQueue<SentDatagram> _sent = new();
        private bool _hold;
        private Exception? _failure;
        internal int Count => _sent.Count;
        internal void HoldNextSend() => _hold = true;
        internal void FailNextSend(Exception error) => _failure = error;
        internal async Task<SentDatagram> WaitForSend(int count)
        {
            await Until(() => _sent.Count >= count);
            return _sent.ElementAt(count - 1);
        }
        public async Task SendAsync(AppSettings settings, NetworkCandidate target, byte[] frame, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            SentDatagram sent = new(settings, target, frame);
            bool held = _hold; _hold = false;
            Exception? failure = _failure; _failure = null;
            _sent.Enqueue(sent);
            if (!held) sent.Complete(failure);
            using CancellationTokenRegistration registration = cancellationToken.Register(() => sent.Completion.TrySetCanceled(cancellationToken));
            await sent.Completion.Task;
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
        internal void Advance(double seconds, bool completeDelays = true)
        {
            List<Waiter> due;
            lock (_gate)
            {
                _now += seconds;
                if (!completeDelays) return;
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
        if (!EqualityComparer<T>.Default.Equals(expected, actual))
            throw new InvalidOperationException($"Expected {expected}; actual {actual}.");
    }
}
