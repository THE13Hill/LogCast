//
//  LogPresentation.cs
//  CastLogger.Core
//
//  Purpose: the buffered display model and its find and filter projection, independent
//  of any control so it stays testable.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Text;

namespace CastLogger.Core;

public enum PresentationMode { Full, Find, Filter }
public sealed record LogEntry(long Id, string Payload);
public readonly record struct TextRange(int Start, int Length);

/// <summary>An immutable export boundary, independent of the visible projection.</summary>
public sealed class LogExportSnapshot
{
    public IReadOnlyList<LogEntry> Entries { get; }
    public bool IsEmpty => Entries.Count == 0;

    internal LogExportSnapshot(IEnumerable<LogEntry> entries) => Entries = Array.AsReadOnly(entries.ToArray());
}

/// <summary>UI-thread-owned canonical callback entries and explicit Find/Filter projections.</summary>
public sealed class LogPresentation
{
    private readonly List<LogEntry> _entries = [];
    private readonly IReadOnlyList<LogEntry> _entryView;
    private readonly List<TextRange> _findRanges = [];
    private readonly IReadOnlyList<TextRange> _rangeView;
    private readonly StringBuilder _rendered = new();
    private long _nextId = 1;
    private int _processedCount;
    private string _activeFind = "";
    private string _activeFilter = "";

    public LogPresentation()
    {
        _entryView = _entries.AsReadOnly();
        _rangeView = _findRanges.AsReadOnly();
    }

    public IReadOnlyList<LogEntry> Entries => _entryView;
    public string RenderedText => _rendered.ToString();
    public string Query { get; private set; } = "";
    public string Status { get; private set; } = "";
    public PresentationMode Mode { get; private set; }
    public IReadOnlyList<TextRange> FindRanges => _rangeView;
    public int CurrentFindIndex { get; private set; } = -1;
    public bool IsFindNavigationEnabled => Mode == PresentationMode.Find && _findRanges.Count >= 2 && Query == _activeFind;
    public int EntryCount => _entries.Count;
    public int ProcessedEntryCount => _processedCount;
    public int RenderedVersion { get; private set; }

    public void Append(string payload)
    {
        ArgumentNullException.ThrowIfNull(payload);
        if (_nextId == long.MaxValue) throw new InvalidOperationException("Log entry identity exhausted.");
        _entries.Add(new LogEntry(_nextId++, payload));
    }

    public void UpdateQuery(string query)
    {
        ArgumentNullException.ThrowIfNull(query);
        Query = query;
    }

    public void Reconcile()
    {
        bool hadNoFindResult = _findRanges.Count == 0;
        int initialLength = _rendered.Length;
        int initialRangeCount = _findRanges.Count;
        for (int index = _processedCount; index < _entries.Count; index++)
        {
            string payload = _entries[index].Payload;
            if (Mode == PresentationMode.Filter && !Contains(payload, _activeFilter)) continue;
            if (Mode == PresentationMode.Find) AddRanges(payload, _activeFind, _rendered.Length);
            _rendered.Append(payload).Append('\n');
        }
        _processedCount = _entries.Count;
        if (Mode == PresentationMode.Find)
        {
            if (hadNoFindResult && _findRanges.Count > 0) CurrentFindIndex = 0;
            UpdateFindStatus();
        }
        if (_rendered.Length != initialLength || _findRanges.Count != initialRangeCount) RenderedVersion++;
    }

    public void Find(bool returnTrigger = false)
    {
        if (Query.Length == 0) { Reset(); return; }
        if (returnTrigger && Mode == PresentationMode.Find && Query == _activeFind)
        {
            Reconcile();
            if (_findRanges.Count >= 2) Navigate(1);
            return;
        }
        Mode = PresentationMode.Find;
        _activeFind = Query;
        _activeFilter = "";
        Rebuild();
        CurrentFindIndex = _findRanges.Count > 0 ? 0 : -1;
        UpdateFindStatus();
        RenderedVersion++;
    }

    public void Filter()
    {
        if (Query.Length == 0) { Reset(); return; }
        Mode = PresentationMode.Filter;
        _activeFilter = Query;
        _activeFind = "";
        CurrentFindIndex = -1;
        Status = "";
        Rebuild();
        RenderedVersion++;
    }

    public void Navigate(int offset)
    {
        if (!IsFindNavigationEnabled) return;
        int next = (CurrentFindIndex + offset % _findRanges.Count) % _findRanges.Count;
        if (next < 0) next += _findRanges.Count;
        if (next == CurrentFindIndex) return;
        CurrentFindIndex = next;
        UpdateFindStatus();
        RenderedVersion++;
    }

    public void Reset()
    {
        ClearQuery();
        Rebuild();
        RenderedVersion++;
    }

    public void Clear()
    {
        _entries.Clear();
        Reset();
    }

    public LogExportSnapshot CaptureExport() => new(_entries);

    public void RemoveExported(LogExportSnapshot snapshot)
    {
        ArgumentNullException.ThrowIfNull(snapshot);
        HashSet<long> exportedIds = snapshot.Entries.Select(entry => entry.Id).ToHashSet();
        _entries.RemoveAll(entry => exportedIds.Contains(entry.Id));
        Reset();
    }

    private void ClearQuery()
    {
        Mode = PresentationMode.Full;
        Query = _activeFind = _activeFilter = Status = "";
        CurrentFindIndex = -1;
    }

    private void Rebuild()
    {
        _rendered.Clear();
        _findRanges.Clear();
        foreach (LogEntry entry in _entries)
        {
            if (Mode == PresentationMode.Filter && !Contains(entry.Payload, _activeFilter)) continue;
            if (Mode == PresentationMode.Find) AddRanges(entry.Payload, _activeFind, _rendered.Length);
            _rendered.Append(entry.Payload).Append('\n');
        }
        _processedCount = _entries.Count;
    }

    private void AddRanges(string payload, string query, int globalOffset)
    {
        if (query.Length == 0) return;
        int cursor = 0;
        while (cursor < payload.Length)
        {
            int found = payload.IndexOf(query, cursor, StringComparison.OrdinalIgnoreCase);
            if (found < 0) break;
            _findRanges.Add(new TextRange(globalOffset + found, query.Length));
            cursor = found + query.Length;
        }
    }

    private static bool Contains(string payload, string query) => query.Length > 0 && payload.Contains(query, StringComparison.OrdinalIgnoreCase);
    private void UpdateFindStatus() => Status = _findRanges.Count == 0 ? "No matches" : $"{CurrentFindIndex + 1} of {_findRanges.Count}";
}
