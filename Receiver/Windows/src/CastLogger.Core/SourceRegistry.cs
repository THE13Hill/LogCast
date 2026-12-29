//
//  SourceRegistry.cs
//  CastLogger.Core
//
//  Purpose: tracks sources by identifier: activity meter, recent-log counts, and the
//  quiet period after which a source goes offline.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Diagnostics;

namespace CastLogger.Core;

public sealed record SourceStatus(string Id, string Address, bool IsOnline, int MeterPercent, int RecentLogCount);

/// <summary>Session-only source activity, measured with a monotonic clock.</summary>
public sealed class SourceRegistry
{
    private sealed class Source
    {
        public string Id { get; init; } = "";
        public string Address { get; set; } = "";
        public bool Seen { get; set; }
        public double LastSeen { get; set; }
        public List<double> Recent { get; } = [];
    }

    private readonly object _gate = new();
    private readonly Func<double> _clock;
    private readonly Dictionary<string, Source> _sources = new(StringComparer.Ordinal);
    private readonly List<string> _order = [];
    private int _timeoutSeconds = 150;

    public SourceRegistry(Func<double>? clock = null) =>
        _clock = clock ?? (() => (double)Stopwatch.GetTimestamp() / Stopwatch.Frequency);

    public int Count { get { lock (_gate) return _sources.Count; } }

    public void Register(string id)
    {
        if (string.IsNullOrEmpty(id)) return;
        lock (_gate) Add(id);
    }

    public void Record(string id, string address)
    {
        if (string.IsNullOrEmpty(id)) return;
        double now = _clock();
        lock (_gate)
        {
            Source source = Add(id);
            bool promote = !Online(source, now, _timeoutSeconds);
            if (promote)
            {
                Partition(now, _timeoutSeconds);
                _order.Remove(id);
                int onlineCount = _order.TakeWhile(key => Online(_sources[key], now, _timeoutSeconds)).Count();
                _order.Insert(onlineCount, id);
            }
            bool latest = !source.Seen || now >= source.LastSeen;
            if (!source.Seen || now > source.LastSeen) source.LastSeen = now;
            if (latest && !string.IsNullOrEmpty(address)) source.Address = address;
            source.Seen = true;
            int insertion = source.Recent.BinarySearch(now);
            source.Recent.Insert(insertion < 0 ? ~insertion : insertion, now);
            if (source.Recent.Count > 100) source.Recent.RemoveRange(0, source.Recent.Count - 100);
        }
    }

    public IReadOnlyList<SourceStatus> Snapshot(int timeoutSeconds)
    {
        if (timeoutSeconds is < 1 or > 86400) timeoutSeconds = 150;
        double now = _clock();
        lock (_gate)
        {
            _timeoutSeconds = timeoutSeconds;
            Partition(now, timeoutSeconds);
            return _order.Select(id =>
            {
                Source source = _sources[id];
                bool online = Online(source, now, timeoutSeconds);
                double cutoff = Math.Max(now, source.LastSeen) - 5;
                source.Recent.RemoveAll(time => time <= cutoff);
                int count = source.Recent.Count;
                int meter = !online || count == 0 ? 0 : count < 10 ? 25 : count < 50 ? 50 : count < 100 ? 75 : 100;
                return new SourceStatus(source.Id, string.IsNullOrEmpty(source.Address) ? "-" : source.Address, online, meter, count);
            }).ToArray();
        }
    }

    private Source Add(string id)
    {
        if (_sources.TryGetValue(id, out Source? source)) return source;
        source = new Source { Id = id };
        _sources.Add(id, source);
        _order.Add(id);
        return source;
    }

    private static bool Online(Source source, double now, int timeout) =>
        source.Seen && Math.Max(0, now - source.LastSeen) < timeout;

    private void Partition(double now, int timeout)
    {
        string[] ordered = _order.Where(id => Online(_sources[id], now, timeout))
            .Concat(_order.Where(id => !Online(_sources[id], now, timeout))).ToArray();
        _order.Clear();
        _order.AddRange(ordered);
    }
}
