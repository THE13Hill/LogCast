//
//  RecoveryWatchdog.cs
//  CastLogger.Core
//
//  Purpose: decides when a quiet receiver should be rebuilt: inactivity and proof
//  windows after an interface change.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

namespace CastLogger.Core;

/// <summary>
/// Bounded multicast recovery. A quiet listener is left alone until reception has
/// been proven; a silence episode can request at most two replacement sockets.
/// Call on the receiver worker with monotonic seconds.
/// </summary>
public sealed class RecoveryWatchdog
{
    public const double InactivitySeconds = 90;
    public const double ProofSeconds = 15;
    public const double AutonomousWindowSeconds = 140;
    public const double ManualWindowSeconds = 50;
    private string? _identity;
    private double _lastTraffic;
    private bool _episode;
    private bool _candidateReady;
    private double _absoluteDeadline;

    public bool HasProof { get; private set; }
    public bool IsExhausted { get; private set; }
    public int Attempt { get; private set; }
    public double? NextDeadline { get; private set; }

    public void Reset(bool retainProof = false)
    {
        _episode = false;
        _candidateReady = false;
        _absoluteDeadline = 0;
        Attempt = 0;
        IsExhausted = false;
        NextDeadline = null;
        if (!retainProof) { HasProof = false; _identity = null; _lastTraffic = 0; }
    }

    public void Ready(string identity, double now, bool newIntent = false)
    {
        if (!HasProof) return;
        if (!string.Equals(identity, _identity, StringComparison.Ordinal)) { Reset(); return; }
        if (_episode)
        {
            if (now >= _absoluteDeadline) { Exhaust(); return; }
            _candidateReady = true;
            NextDeadline = Math.Min(now + ProofSeconds, _absoluteDeadline);
            return;
        }
        if (IsExhausted) return;
        if (newIntent && now - _lastTraffic >= InactivitySeconds)
        {
            _episode = true;
            Attempt = 1; // The manually requested socket is the first replacement.
            double retainedDeadline = _lastTraffic + AutonomousWindowSeconds;
            _absoluteDeadline = retainedDeadline > now ? retainedDeadline : now + ManualWindowSeconds;
            _candidateReady = true;
            NextDeadline = Math.Min(now + ProofSeconds, _absoluteDeadline);
        }
        else NextDeadline = _lastTraffic + InactivitySeconds;
    }

    public void RecordTraffic(string identity, double now)
    {
        HasProof = true;
        _identity = identity;
        _lastTraffic = now;
        _episode = false;
        _candidateReady = false;
        _absoluteDeadline = 0;
        Attempt = 0;
        IsExhausted = false;
        NextDeadline = now + InactivitySeconds;
    }

    public void Unavailable(double now)
    {
        _candidateReady = false;
        if (!_episode) return;
        if (now >= _absoluteDeadline) Exhaust();
        else NextDeadline = _absoluteDeadline;
    }

    public bool Poll(double now)
    {
        if (!HasProof || IsExhausted || NextDeadline is not double deadline || now < deadline) return false;
        if (!_episode)
        {
            _episode = true;
            _absoluteDeadline = _lastTraffic + AutonomousWindowSeconds;
        }
        if (now >= _absoluteDeadline || Attempt >= 2) { Exhaust(); return false; }
        // While setup is pending, wait for Ready() or the absolute episode limit.
        if (Attempt > 0 && !_candidateReady) { NextDeadline = _absoluteDeadline; return false; }
        Attempt++;
        _candidateReady = false;
        NextDeadline = _absoluteDeadline;
        return true;
    }

    private void Exhaust()
    {
        _episode = false;
        _candidateReady = false;
        IsExhausted = true;
        NextDeadline = null;
    }
}
