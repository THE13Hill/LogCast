//
//  MulticastReceiver.cs
//  CastLogger.Core
//
//  Purpose: the receive loop: socket lifecycle, datagram decoding, source routing, and
//  the states the windows render.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Net.Sockets;

namespace CastLogger.Core;

public enum ListenerState { Stopped, Starting, Ready, Recovering, Stopping }
public sealed record ReceivedLog(string SourceId, string Payload, string Address, long Generation);
public sealed record ReceiverStatus(ListenerState State, string Detail, long Generation);
public sealed record NetworkTarget(string Name, string Address);

/// <summary>
/// One listening intent owns one deliverable IPv4 multicast socket. Commands
/// invalidate delivery immediately; the worker waits for socket cleanup before
/// creating its replacement. Subscribers must marshal without blocking the worker.
/// </summary>
public sealed class MulticastReceiver : IDisposable
{
    private readonly object _gate = new();
    private readonly SemaphoreSlim _lifecycle = new(1, 1);
    private readonly DiagnosticService _diagnostics;
    private readonly IReceiverNetwork _network;
    private readonly IReceiverSocketFactory _socketFactory;
    private readonly IReceiverRuntime _runtime;
    private readonly ICastTestSender _castTestSender;
    private readonly RecoveryWatchdog _watchdog = new();
    private AppSettings? _settings;
    private CancellationTokenSource? _runCancellation;
    private IReceiverSocket? _socket;
    private NetworkCandidate? _previousTarget;
    private long _request;
    private long _generation;
    private int _retryAttempt;
    private bool _listening;
    private bool _disposed;
    private bool _refreshPending;
    private double _refreshBurstStart;
    private ReceiverStatus _status = new(ListenerState.Stopped, "Stopped", 0);
    private PendingCastTest? _castTest;
    private string? _lastCastTestLog;

    private sealed class PendingCastTest(AppSettings settings, long request, long generation, double startedAt)
    {
        internal AppSettings Settings { get; } = settings;
        internal long Request { get; } = request;
        internal long Generation { get; } = generation;
        internal double Deadline { get; } = startedAt + CastTestService.TimeoutSeconds;
        internal string Message { get; } = CastTestService.CreateMessage();
        internal CancellationTokenSource Cancellation { get; } = new();
        internal TaskCompletionSource<NetworkCandidate> Ready { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal TaskCompletionSource<CastTestResult> Completion { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal bool SendCompleted { get; set; }
        internal ReceivedLog? Receipt { get; set; }
    }

    public event Action<ReceivedLog>? MessageReceived;
    public event Action<ReceiverStatus>? StatusChanged;
    public SourceRegistry Registry { get; }
    public ReceiverStatus Status { get { lock (_gate) return _status; } }
    public bool IsListening { get { lock (_gate) return _listening; } }
    public string? LastCastTestLog { get { lock (_gate) return _lastCastTestLog; } }

    public MulticastReceiver(DiagnosticService diagnostics) :
        this(diagnostics, new SystemReceiverNetwork(), new SystemReceiverSocketFactory(), new SystemReceiverRuntime()) { }

    internal MulticastReceiver(DiagnosticService diagnostics, IReceiverNetwork network,
        IReceiverSocketFactory socketFactory, IReceiverRuntime runtime) :
        this(diagnostics, network, socketFactory, runtime, new SystemCastTestSender()) { }

    internal MulticastReceiver(DiagnosticService diagnostics, IReceiverNetwork network,
        IReceiverSocketFactory socketFactory, IReceiverRuntime runtime, ICastTestSender castTestSender)
    {
        _diagnostics = diagnostics ?? throw new ArgumentNullException(nameof(diagnostics));
        _network = network;
        _socketFactory = socketFactory;
        _runtime = runtime;
        _castTestSender = castTestSender;
        Registry = new SourceRegistry(() => _runtime.Now);
        _network.Changed += OnNetworkChanged;
    }

    public static IReadOnlyList<NetworkTarget> DiscoverInterfaces() =>
        NetworkSelection.Discover().Select(item => new NetworkTarget(item.Name, item.Address)).ToArray();

    /// <summary>
    /// Sends one protocol frame using the saved settings and current listening
    /// interface. Success requires that exact message to return through the same
    /// receiver generation. Starting a stopped listener leaves it running.
    /// </summary>
    public Task<CastTestResult> PerformCastTestAsync(AppSettings settings, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(settings);
        settings.Validate();
        lock (_gate)
        {
            if (_disposed) return Task.FromResult(new CastTestResult(false, "Cast Test cannot run because the receiver is closed."));
            if (_castTest is not null) return Task.FromResult(new CastTestResult(false, "A Cast Test is already running."));
            if (cancellationToken.IsCancellationRequested) return Task.FromResult(new CastTestResult(false, "Cast Test was cancelled."));
            if (!_listening) Start(settings);
            else Reconfigure(settings);
            PendingCastTest test = new(settings, _request, _generation, _runtime.Now);
            _castTest = test;
            if (_status.State == ListenerState.Ready && _socket is not null && _previousTarget is not null)
                test.Ready.TrySetResult(_previousTarget);
            _ = Task.Run(() => RunCastTestAsync(test, cancellationToken));
            return test.Completion.Task;
        }
    }

    private async Task RunCastTestAsync(PendingCastTest test, CancellationToken cancellationToken)
    {
        using CancellationTokenSource lifetime = test.Cancellation;
        using CancellationTokenRegistration registration = cancellationToken.Register(() =>
            FinishCastTest(test, new CastTestResult(false, "Cast Test was cancelled.")));
        Task? send = null;
        try
        {
            Task timeout = _runtime.Delay(Math.Max(0.001, test.Deadline - _runtime.Now), lifetime.Token);
            Task ready = test.Ready.Task;
            await Task.WhenAny(ready, test.Completion.Task, timeout).ConfigureAwait(false);
            if (test.Completion.Task.IsCompleted) return;
            if (timeout.IsCompleted) { FinishCastTestTimeout(test); return; }
            NetworkCandidate target = await test.Ready.Task.ConfigureAwait(false);
            lifetime.Token.ThrowIfCancellationRequested();
            send = _castTestSender.SendAsync(test.Settings, target,
                CastTestService.CreateDatagram(test.Message, test.Settings), lifetime.Token);
            await Task.WhenAny(send, test.Completion.Task, timeout).ConfigureAwait(false);
            if (test.Completion.Task.IsCompleted) return;
            if (timeout.IsCompleted) { FinishCastTestTimeout(test); return; }
            await send.ConfigureAwait(false);
            lock (_gate)
            {
                if (!ReferenceEquals(_castTest, test)) return;
                if (_runtime.Now >= test.Deadline) { FinishCastTestTimeout(test); return; }
                test.SendCompleted = true;
                if (test.Receipt is not null) ConfirmCastTestLocked(test);
            }
            await Task.WhenAny(test.Completion.Task, timeout).ConfigureAwait(false);
            if (!test.Completion.Task.IsCompleted) FinishCastTestTimeout(test);
        }
        catch (OperationCanceledException) when (lifetime.IsCancellationRequested)
        { FinishCastTest(test, new CastTestResult(false, "Cast Test was cancelled.")); }
        catch (Exception error)
        {
            string detail = error is SocketException socketError
                ? $"Cast Test could not send: {socketError.SocketErrorCode}. Check the selected interface and Windows Firewall."
                : "Cast Test could not send on the selected interface. Check the saved settings and connection, then retry.";
            FinishCastTest(test, new CastTestResult(false, detail));
        }
        finally
        {
            lifetime.Cancel();
            // A sender that fails after Stop/timeout must still have its exception
            // observed, without delaying the user's completed result.
            if (send is not null) _ = ObserveCastTestSendAsync(send);
        }
    }

    private static async Task ObserveCastTestSendAsync(Task send)
    {
        try { await send.ConfigureAwait(false); }
        catch { }
    }

    private void FinishCastTestTimeout(PendingCastTest test) => FinishCastTest(test, new CastTestResult(false,
        "No test message received within 3 seconds. Check the selected interface, multicast settings and Windows Firewall."));

    private void FinishCastTest(PendingCastTest test, CastTestResult result)
    {
        lock (_gate) FinishCastTestLocked(test, result);
    }

    private void FinishCastTestLocked(PendingCastTest test, CastTestResult result)
    {
        if (!ReferenceEquals(_castTest, test)) return;
        _castTest = null;
        if (result.Success) _lastCastTestLog = result.ConfirmedLog!.Payload;
        _diagnostics.Record(result.Success ? "cast_test_confirmed" : "cast_test_failed",
            new() { ["generation"] = test.Generation });
        test.Cancellation.Cancel();
        // Cancel before publishing completion: its continuation owns disposal of
        // this CTS and may run immediately on another worker thread.
        test.Completion.TrySetResult(result);
    }

    private void ConfirmCastTestLocked(PendingCastTest test)
    {
        NetworkCandidate target = test.Ready.Task.GetAwaiter().GetResult();
        FinishCastTestLocked(test, new CastTestResult(true,
            $"Cast Test succeeded: local multicast received on {target.Name} ({target.Address}) at {test.Settings.Group}:{test.Settings.Port}. " +
            "Open CastLogger Test from the source list to view the message.", test.Receipt));
    }

    private void CancelCastTestLocked(string detail)
    {
        if (_castTest is PendingCastTest test) FinishCastTestLocked(test, new CastTestResult(false, detail));
    }

    public void Start(AppSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        settings.Validate();
        lock (_gate)
        {
            if (_disposed) throw new ObjectDisposedException(nameof(MulticastReceiver));
            _settings = settings;
            Registry.Snapshot(settings.OfflineTimeoutSeconds);
            _listening = true;
            _network.SetListening(true);
            _refreshPending = false;
            RequestRunLocked(settings, newIntent: true, delaySeconds: 0, ListenerState.Starting);
            _diagnostics.Record("listener_start_requested", new() { ["generation"] = _generation });
        }
    }

    public void Reconfigure(AppSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        settings.Validate();
        lock (_gate)
        {
            if (_disposed) throw new ObjectDisposedException(nameof(MulticastReceiver));
            AppSettings? previous = _settings;
            _settings = settings;
            Registry.Snapshot(settings.OfflineTimeoutSeconds);
            if (!_listening || TransportEqual(previous, settings)) return;
            _refreshPending = false;
            RequestRunLocked(settings, newIntent: false, delaySeconds: 0, ListenerState.Recovering);
        }
    }

    public void Stop()
    {
        lock (_gate)
        {
            if (_disposed || (!_listening && _status.State == ListenerState.Stopped)) return;
            _listening = false;
            _network.SetListening(false);
            _refreshPending = false;
            long request = ++_request, generation = ++_generation;
            CancelCastTestLocked("Cast Test was cancelled because listening stopped.");
            CancelRunLocked();
            _status = new ReceiverStatus(ListenerState.Stopping, "Stopping", generation);
            _diagnostics.Record("listener_stop_requested", new() { ["generation"] = generation });
            _ = Task.Run(() => CompleteStopAsync(request, generation));
        }
    }

    /// <summary>Rejoin after wake/unlock even when the local IPv4 is unchanged.</summary>
    public void RefreshNetwork() => RequestRefresh();

    public void Dispose()
    {
        Stop();
        lock (_gate)
        {
            if (_disposed) return;
            _disposed = true;
            _listening = false;
            ++_request;
            ++_generation;
            CancelCastTestLocked("Cast Test was cancelled because the receiver closed.");
            CancelRunLocked();
            _status = new ReceiverStatus(ListenerState.Stopped, "Stopped", _generation);
        }
        _network.Changed -= OnNetworkChanged;
        _network.Dispose();
    }

    private void OnNetworkChanged() => RequestRefresh();

    private void RequestRefresh()
    {
        lock (_gate)
        {
            if (_disposed || !_listening || _settings is null) return;
            // Address/link invalidations can require a fresh membership even when
            // discovery returns the same IPv4. Collapse a burst into one new socket.
            double now = _runtime.Now;
            if (!_refreshPending) _refreshBurstStart = now;
            _refreshPending = true;
            double delay = Math.Max(0, Math.Min(0.25, _refreshBurstStart + 1 - now));
            RequestRunLocked(_settings, newIntent: false, delaySeconds: delay, ListenerState.Recovering);
        }
    }

    private void RequestRunLocked(AppSettings settings, bool newIntent, double delaySeconds, ListenerState initialState)
    {
        long request = ++_request, generation = ++_generation;
        CancelCastTestLocked("Cast Test was cancelled because the listening interface or settings changed. Retry when the listener is ready.");
        CancelRunLocked();
        CancellationTokenSource cancellation = new();
        _runCancellation = cancellation;
        _status = new ReceiverStatus(initialState, initialState == ListenerState.Starting ? "Starting" : "Refreshing network", generation);
        _ = Task.Run(() => RunAsync(settings, request, generation, cancellation, newIntent, delaySeconds));
    }

    private void CancelRunLocked()
    {
        _runCancellation?.Cancel();
        _socket?.Cancel();
    }

    private async Task CompleteStopAsync(long request, long generation)
    {
        Publish(ListenerState.Stopping, "Stopping", request, generation);
        await _lifecycle.WaitAsync().ConfigureAwait(false);
        try
        {
            lock (_gate) { if (_disposed || _request != request || _listening) return; }
            _watchdog.Reset(retainProof: true);
            Publish(ListenerState.Stopped, "Stopped", request, generation);
        }
        finally { _lifecycle.Release(); }
    }

    private async Task RunAsync(AppSettings settings, long request, long generation,
        CancellationTokenSource cancellation, bool newIntent, double delaySeconds)
    {
        CancellationToken token = cancellation.Token;
        bool acquired = false;
        try
        {
            if (delaySeconds > 0) await _runtime.Delay(delaySeconds, token).ConfigureAwait(false);
            await _lifecycle.WaitAsync(token).ConfigureAwait(false);
            acquired = true;
            lock (_gate)
            {
                if (!Current(request, token)) return;
                _refreshPending = false;
            }
            _retryAttempt = 0;
            if (newIntent) _watchdog.Reset(retainProof: true);
            else _watchdog.Unavailable(_runtime.Now);
            Publish(newIntent ? ListenerState.Starting : ListenerState.Recovering,
                newIntent ? "Starting" : "Refreshing network", request, generation);
            bool firstReady = true;
            while (CurrentSafely(request, token))
            {
                NetworkCandidate? target = NetworkSelection.Select(_network.Discover(), settings, _previousTarget);
                if (target is null)
                {
                    lock (_gate)
                    {
                        if (Current(request, token)) CancelCastTestLocked(
                            "No ready interface. Check the saved interface and connection, then retry Cast Test.");
                    }
                    _watchdog.Unavailable(_runtime.Now);
                    Publish(ListenerState.Recovering, settings.InterfaceAddress is null
                        ? "Waiting for an active IPv4 LAN interface"
                        : "The selected network interface is unavailable", request, generation);
                    await WaitWithoutSocketAsync(token).ConfigureAwait(false);
                    continue;
                }
                string identity = Identity(settings, target);
                IReceiverSocket? socket = null;
                SocketError? recoverableError = null;
                string failedStage = "join";
                bool watchdogReplacement = false;
                try
                {
                    socket = _socketFactory.Open(settings, target);
                    lock (_gate)
                    {
                        if (!Current(request, token)) return;
                        _socket = socket;
                        _previousTarget = target;
                    }
                    _watchdog.Ready(identity, _runtime.Now, newIntent && firstReady);
                    firstReady = false;
                    Publish(ListenerState.Ready, $"Listening on {target.Name} ({target.Address})", request, generation);
                    try
                    {
                        watchdogReplacement = await ReceiveAsync(socket, target, new DatagramDecoder(settings), identity,
                            request, generation, token).ConfigureAwait(false);
                    }
                    catch (SocketException error) when (IsTransient(error.SocketErrorCode) && !token.IsCancellationRequested)
                    { recoverableError = error.SocketErrorCode; failedStage = "read"; }
                    if (watchdogReplacement || recoverableError is not null)
                    {
                        generation = RetireGeneration(request, token, recoverableError is null
                            ? "Refreshing multicast membership" : "Network interface lost; recovering");
                        _watchdog.Unavailable(_runtime.Now);
                    }
                }
                catch (ReceiverSocketException error) when (error.Stage == "join" && IsTransient(error.Error) && !token.IsCancellationRequested)
                {
                    recoverableError = error.Error;
                    generation = RetireGeneration(request, token, "Network unavailable; recovering");
                    _watchdog.Unavailable(_runtime.Now);
                }
                finally
                {
                    if (socket is not null)
                    {
                        socket.Cancel();
                        await socket.CloseAsync().ConfigureAwait(false);
                        lock (_gate) { if (ReferenceEquals(_socket, socket)) _socket = null; }
                    }
                }
                token.ThrowIfCancellationRequested();
                if (recoverableError is not null)
                {
                    int[] delays = [1, 2, 4, 5];
                    int delay = delays[Math.Min(_retryAttempt++, delays.Length - 1)];
                    Publish(ListenerState.Recovering, $"Network unavailable; retrying in {delay} seconds", request, generation);
                    Report("receiver_retry", failedStage, recoverableError, generation);
                    await DelayServicingWatchdogAsync(delay, token).ConfigureAwait(false);
                }
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (ObjectDisposedException) when (token.IsCancellationRequested) { }
        catch (SocketException error) when (token.IsCancellationRequested &&
            error.SocketErrorCode is SocketError.OperationAborted or SocketError.Interrupted) { }
        catch (Exception error)
        {
            if (!token.IsCancellationRequested)
            {
                _watchdog.Reset();
                SocketError? code = error is SocketException socketError ? socketError.SocketErrorCode :
                    error is ReceiverSocketException openingError ? openingError.Error : null;
                Report("receiver_failure", error is ReceiverSocketException setup ? setup.Stage : "read", code, generation);
                lock (_gate)
                {
                    if (Current(request, token)) { _listening = false; _network.SetListening(false); }
                }
                string detail = code is SocketError failure
                    ? $"Reception stopped: {failure}. Check the interface and Windows Firewall."
                    : "Reception stopped because the network could not be opened.";
                Publish(ListenerState.Stopped, detail, request, generation);
            }
        }
        finally
        {
            if (acquired) _lifecycle.Release();
            lock (_gate) { if (ReferenceEquals(_runCancellation, cancellation)) _runCancellation = null; }
            cancellation.Dispose();
        }
    }

    private long RetireGeneration(long request, CancellationToken token, string detail)
    {
        lock (_gate)
        {
            if (!Current(request, token)) token.ThrowIfCancellationRequested();
            if (_request != request) throw new OperationCanceledException(token);
            long generation = ++_generation;
            CancelCastTestLocked("Cast Test was cancelled because the listening interface changed. Retry when the listener is ready.");
            Publish(ListenerState.Recovering, detail, request, generation);
            return generation;
        }
    }

    private async Task<bool> ReceiveAsync(IReceiverSocket socket, NetworkCandidate target, DatagramDecoder decoder,
        string identity, long request, long generation, CancellationToken token)
    {
        while (CurrentSafely(request, token))
        {
            using CancellationTokenSource receiveCancellation = CancellationTokenSource.CreateLinkedTokenSource(token);
            Task<ReceiverDatagram> receive = socket.ReceiveAsync(receiveCancellation.Token);
            ReceiverDatagram result;
            bool watchdogTimeout = false;
            try
            {
                if (_watchdog.NextDeadline is double deadline)
                {
                    Task timeout = _runtime.Delay(Math.Max(0.001, deadline - _runtime.Now), receiveCancellation.Token);
                    if (await Task.WhenAny(receive, timeout).ConfigureAwait(false) == timeout)
                    {
                        watchdogTimeout = true;
                        receiveCancellation.Cancel();
                    }
                }
                // Cancellation and a datagram can finish together. A successful
                // receive still belongs to this generation and must be decoded;
                // only an actually cancelled receive permits the watchdog to fire.
                result = await receive.ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (watchdogTimeout && !token.IsCancellationRequested)
            {
                token.ThrowIfCancellationRequested();
                bool wasExhausted = _watchdog.IsExhausted;
                if (_watchdog.Poll(_runtime.Now))
                { Report("membership_refresh", "watchdog", null, generation); return true; }
                if (!wasExhausted && _watchdog.IsExhausted) Report("membership_exhausted", "watchdog", null, generation);
                continue;
            }
            finally { receiveCancellation.Cancel(); }
            token.ThrowIfCancellationRequested();
            if (result.InterfaceIndex > 0 && target.Index > 0 && result.InterfaceIndex != target.Index) continue;
            if (result.Truncated) continue;
            long failures = decoder.DecodeFailures, mismatches = decoder.SegmentOrderMismatches, segments = decoder.SegmentsReceived;
            IReadOnlyList<DecodedLog> logs = decoder.Decode(result.Data, result.Address);
            Increment("datagrams_received");
            Increment("bytes_received", result.Data.Length);
            Increment("decode_failures", decoder.DecodeFailures - failures);
            Increment("segment_order_mismatches", decoder.SegmentOrderMismatches - mismatches);
            Increment("segments_received", decoder.SegmentsReceived - segments);
            foreach (DecodedLog log in logs)
            {
                lock (_gate)
                {
                    if (!Current(request, token) || _generation != generation) return false;
                    Registry.Record(log.SourceId, log.Address);
                    if (log.Payload.Length > 0 && log.SourceId != CastTestService.SourceId)
                        _watchdog.RecordTraffic(identity, _runtime.Now);
                    _retryAttempt = 0;
                    Increment("delivery_accepted");
                    ReceivedLog received = new(log.SourceId, log.Payload, log.Address, generation);
                    if (_castTest is PendingCastTest test && test.Request == request && test.Generation == generation &&
                        log.SourceId == CastTestService.SourceId && log.Payload == test.Message)
                    {
                        if (_runtime.Now >= test.Deadline) FinishCastTestTimeout(test);
                        else
                        {
                            test.Receipt = received;
                            if (test.SendCompleted) ConfirmCastTestLocked(test);
                        }
                    }
                    Invoke(MessageReceived, received, generation);
                    if (MessageReceived is not null) Increment("delegate_invoked");
                }
            }
        }
        return false;
    }

    private async Task WaitWithoutSocketAsync(CancellationToken token)
    {
        if (_watchdog.NextDeadline is not double deadline)
        { await _runtime.Delay(-1, token).ConfigureAwait(false); return; }
        await _runtime.Delay(Math.Max(0.001, deadline - _runtime.Now), token).ConfigureAwait(false);
        _watchdog.Poll(_runtime.Now);
    }

    private async Task DelayServicingWatchdogAsync(int seconds, CancellationToken token)
    {
        double end = _runtime.Now + seconds;
        while (_runtime.Now < end)
        {
            double due = _watchdog.NextDeadline is double watchdogDue ? Math.Min(end, watchdogDue) : end;
            await _runtime.Delay(Math.Max(0.001, due - _runtime.Now), token).ConfigureAwait(false);
            _watchdog.Poll(_runtime.Now);
        }
    }

    private bool Current(long request, CancellationToken token) =>
        !_disposed && _listening && _request == request && !token.IsCancellationRequested;
    private bool CurrentSafely(long request, CancellationToken token) { lock (_gate) return Current(request, token); }

    private void Publish(ListenerState state, string detail, long request, long generation)
    {
        lock (_gate)
        {
            if (_disposed || _request != request || _generation != generation) return;
            _status = new ReceiverStatus(state, detail, generation);
            if (_castTest is PendingCastTest test && test.Request == request && test.Generation == generation)
            {
                if (state == ListenerState.Ready && _previousTarget is not null) test.Ready.TrySetResult(_previousTarget);
                else if (state == ListenerState.Stopped) CancelCastTestLocked("Cast Test failed because reception stopped. Check the saved interface and settings.");
            }
            _diagnostics.Record("listener_status", new() { ["generation"] = generation, ["state"] = state.ToString().ToLowerInvariant() });
            Invoke(StatusChanged, _status, generation);
        }
    }

    private void Invoke<T>(Action<T>? subscribers, T value, long generation)
    {
        if (subscribers is null) return;
        foreach (Action<T> callback in subscribers.GetInvocationList())
        {
            if (_disposed || _generation != generation) return;
            try { callback(value); }
            catch { Report("receiver_callback_failure", "callback", null, _generation); }
        }
    }

    private void Increment(string name, long amount = 1) { if (amount > 0) _diagnostics.Increment(name, amount); }
    private void Report(string name, string stage, SocketError? error, long generation) =>
        _diagnostics.Record(name, new Dictionary<string, object?>
        { ["stage"] = stage, ["generation"] = generation, ["error_code"] = error is SocketError code ? (int)code : null });

    private static bool IsTransient(SocketError code) => code is SocketError.AddressNotAvailable or
        SocketError.NetworkDown or SocketError.NetworkUnreachable or SocketError.HostUnreachable or SocketError.NetworkReset;

    private static bool TransportEqual(AppSettings? left, AppSettings right) => left is not null &&
        left.Group == right.Group && left.Port == right.Port && left.Encrypted == right.Encrypted &&
        left.InterfaceAddress == right.InterfaceAddress && (!right.Encrypted ||
        left.EncryptionKey == right.EncryptionKey);
    private static string Identity(AppSettings settings, NetworkCandidate target) =>
        $"{settings.Group}/{settings.Port}/{settings.Encrypted}/{settings.EncryptionKey.Length}:{settings.EncryptionKey}/{target.Index}/{target.Address}";
}
