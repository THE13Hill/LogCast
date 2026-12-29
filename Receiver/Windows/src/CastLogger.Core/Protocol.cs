//
//  Protocol.cs
//  CastLogger.Core
//
//  Purpose: byte codecs and little-endian framing: the 8-byte header, the UTF-8 source
//  identifier, segmentation, and the flipped indexed-XOR transform.
//
//  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
//  SPDX-License-Identifier: MIT
//

using System.Buffers.Binary;
using System.Text;

namespace CastLogger.Core;

/// <summary>The original CastLogger byte codecs and little-endian UDP framing.</summary>
public static class ProtocolCodec
{
    public const int HeaderLength = 8;
    public const int MaximumSourceIdBytes = 64;
    private static readonly UTF8Encoding Utf8 = new(false, true);

    public static byte[] Encode(string sourceId, byte[] payload, bool segmented = false, ushort segmentIndex = 0)
    {
        ArgumentNullException.ThrowIfNull(sourceId);
        ArgumentNullException.ThrowIfNull(payload);
        byte[] id = Utf8.GetBytes(sourceId);
        if (id.Length is < 1 or > MaximumSourceIdBytes)
            throw new ArgumentException("Source identifiers must contain 1–64 UTF-8 bytes.", nameof(sourceId));
        if (payload.Length > ushort.MaxValue || HeaderLength + id.Length + payload.Length > 65507)
            throw new ArgumentException("The frame exceeds the IPv4 UDP payload limit.", nameof(payload));
        byte[] frame = new byte[HeaderLength + id.Length + payload.Length];
        BinaryPrimitives.WriteUInt16LittleEndian(frame.AsSpan(0, 2), (ushort)id.Length);
        BinaryPrimitives.WriteUInt16LittleEndian(frame.AsSpan(2, 2), segmented ? (ushort)1 : (ushort)0);
        BinaryPrimitives.WriteUInt16LittleEndian(frame.AsSpan(4, 2), segmentIndex);
        BinaryPrimitives.WriteUInt16LittleEndian(frame.AsSpan(6, 2), (ushort)payload.Length);
        id.CopyTo(frame, HeaderLength);
        payload.CopyTo(frame, HeaderLength + id.Length);
        return frame;
    }

    public static byte[] Encrypt(byte[] input, string key)
    {
        ArgumentNullException.ThrowIfNull(input);
        byte[] keyBytes = GetKey(key);
        if (input.Length == 0) return [];
        return EncryptPass(EncryptPass(input, keyBytes, reverse: false), keyBytes, reverse: true);
    }

    public static byte[] Decrypt(byte[] input, string key)
    {
        ArgumentNullException.ThrowIfNull(input);
        byte[] keyBytes = GetKey(key);
        if (input.Length == 0) return [];
        return DecryptPass(DecryptPass(input, keyBytes, reverse: true), keyBytes, reverse: false);
    }

    private static byte[] GetKey(string key)
    {
        if (string.IsNullOrEmpty(key)) throw new ArgumentException("The encryption key cannot be empty.", nameof(key));
        return Utf8.GetBytes(key);
    }

    private static byte[] EncryptPass(byte[] input, byte[] key, bool reverse)
    {
        byte[] result = new byte[input.Length];
        byte previous = input[reverse ? input.Length - 1 : 0];
        result[0] = previous;
        byte keyStep = 0;
        for (int i = 1; i < input.Length; i++)
        {
            byte current = input[reverse ? input.Length - i - 1 : i];
            keyStep = unchecked((byte)(keyStep + previous));
            result[i] = unchecked((byte)(((current + i) & 255) ^ previous ^ key[keyStep % key.Length]));
            previous = current;
        }
        return result;
    }

    private static byte[] DecryptPass(byte[] input, byte[] key, bool reverse)
    {
        byte[] result = new byte[input.Length];
        byte previous = input[0];
        result[reverse ? input.Length - 1 : 0] = previous;
        byte keyStep = 0;
        for (int i = 1; i < input.Length; i++)
        {
            keyStep = unchecked((byte)(keyStep + previous));
            byte current = unchecked((byte)((input[i] ^ key[keyStep % key.Length] ^ previous) - i));
            result[reverse ? input.Length - i - 1 : i] = current;
            previous = current;
        }
        return result;
    }
}

public sealed record DecodedLog(string SourceId, string Payload, string Address);

/// <summary>
/// Decoder for one socket generation. Segment completion follows the original protocol:
/// a new segment zero or an unsegmented frame flushes the preceding sequence.
/// </summary>
public sealed class DatagramDecoder
{
    public const int MaximumFragmentBytes = 4 * 1024 * 1024;
    public const int MaximumFragmentCount = 4096;
    private static readonly UTF8Encoding Utf8 = new(false, true);
    private readonly bool _encrypted;
    private readonly string _key;
    private readonly List<byte[]> _fragments = [];
    private int _fragmentBytes;
    private int _expectedIndex;
    private string _sourceId = "";
    private string _address = "";

    public long DecodeFailures { get; private set; }
    public long SegmentOrderMismatches { get; private set; }
    public long SegmentsReceived { get; private set; }
    public int BufferedBytes => _fragmentBytes;

    public DatagramDecoder(AppSettings settings)
    {
        ArgumentNullException.ThrowIfNull(settings);
        settings.Validate();
        _encrypted = settings.Encrypted;
        _key = settings.EncryptionKey;
    }

    public IReadOnlyList<DecodedLog> Decode(byte[] datagram, string senderAddress)
    {
        ArgumentNullException.ThrowIfNull(datagram);
        List<DecodedLog> decoded = [];
        if (datagram.Length < ProtocolCodec.HeaderLength) return Reject(decoded);
        ReadOnlySpan<byte> frame = datagram;
        int idLength = BinaryPrimitives.ReadUInt16LittleEndian(frame[..2]);
        int segmented = BinaryPrimitives.ReadUInt16LittleEndian(frame.Slice(2, 2));
        int index = BinaryPrimitives.ReadUInt16LittleEndian(frame.Slice(4, 2));
        int payloadLength = BinaryPrimitives.ReadUInt16LittleEndian(frame.Slice(6, 2));
        if (idLength is < 1 or > ProtocolCodec.MaximumSourceIdBytes || segmented > 1 ||
            frame.Length != ProtocolCodec.HeaderLength + idLength + payloadLength)
            return Reject(decoded);
        string id;
        try { id = Utf8.GetString(frame.Slice(ProtocolCodec.HeaderLength, idLength)); }
        catch (DecoderFallbackException) { return Reject(decoded); }
        byte[] payload = frame.Slice(ProtocolCodec.HeaderLength + idLength, payloadLength).ToArray();

        if (segmented == 1)
        {
            SegmentsReceived++;
            if (index == 0)
            {
                Flush(decoded);
                _sourceId = id;
                _address = senderAddress;
            }
            else if (index != _expectedIndex || _fragments.Count == 0)
            {
                SegmentOrderMismatches++;
                Reset();
                return decoded;
            }
            byte[]? plain = DecodePayload(payload);
            if (plain is null || plain.Length > MaximumFragmentBytes - _fragmentBytes || _fragments.Count >= MaximumFragmentCount)
            {
                if (plain is not null) DecodeFailures++;
                Reset();
                return decoded;
            }
            _fragments.Add(plain);
            _fragmentBytes += plain.Length;
            _expectedIndex = index + 1;
            return decoded;
        }

        Flush(decoded);
        byte[]? single = DecodePayload(payload);
        if (single is not null)
        {
            try { decoded.Add(new DecodedLog(id, Utf8.GetString(single), senderAddress)); }
            catch (DecoderFallbackException) { DecodeFailures++; }
        }
        return decoded;
    }

    public void Reset()
    {
        _fragments.Clear();
        _fragmentBytes = 0;
        _expectedIndex = 0;
        _sourceId = "";
        _address = "";
    }

    private IReadOnlyList<DecodedLog> Reject(List<DecodedLog> decoded)
    {
        DecodeFailures++;
        return decoded;
    }

    private byte[]? DecodePayload(byte[] payload)
    {
        if (!_encrypted) return payload;
        if (payload.Length == 0) { DecodeFailures++; return null; }
        return ProtocolCodec.Decrypt(payload, _key);
    }

    private void Flush(List<DecodedLog> decoded)
    {
        if (_fragments.Count > 0)
        {
            byte[] joined = new byte[_fragmentBytes];
            int offset = 0;
            foreach (byte[] fragment in _fragments)
            {
                fragment.CopyTo(joined, offset);
                offset += fragment.Length;
            }
            try { decoded.Add(new DecodedLog(_sourceId, Utf8.GetString(joined), _address)); }
            catch (DecoderFallbackException) { DecodeFailures++; }
        }
        Reset();
    }
}
