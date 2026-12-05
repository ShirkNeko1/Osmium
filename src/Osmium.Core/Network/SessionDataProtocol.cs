using System.Buffers.Binary;
using System.Text;

namespace Osmium.Core.Network;

/// <summary>
/// Shared wire format for the session data lanes that ride the auxiliary (KCP) pipe next to
/// clipboard and file drop traffic.
///
/// Every auxiliary packet starts with a single kind byte, so the client and the host demux
/// by kind before parsing the rest of the frame:
///   0x01-0x0F  clipboard / file drop (see AuxTransferChannel)
///   0x60-0x6F  port forwarding tunnel
///   0x70-0x7F  remote file browser
///
/// A frame is never larger than <see cref="MaxFrameBytes"/>; the native lane drops anything
/// bigger and the receiver keeps a small packet queue, so senders stay well below the limit
/// and pace long bursts.
/// </summary>
public static class SessionDataProtocol
{
    public const int MaxFrameBytes = 1240;

    /// <summary>Payload carried by one data frame (header included in the lane limit).</summary>
    public const int MaxPayloadBytes = 1100;

    /// <summary>Bytes a stream may have in flight before the sender has to wait for a window.</summary>
    public const int InitialCredit = 32 * 1024;

    /// <summary>Bytes the receiver buffers before it reports consumption back to the sender.</summary>
    public const int WindowUpdateThreshold = 8 * 1024;

    public const byte KindTunnelOpen = 0x60;
    public const byte KindTunnelOpenAck = 0x61;
    public const byte KindTunnelData = 0x62;
    public const byte KindTunnelWindow = 0x63;
    public const byte KindTunnelClose = 0x64;
    public const byte KindTunnelListen = 0x65;
    public const byte KindTunnelListenAck = 0x66;
    public const byte KindTunnelIncoming = 0x67;
    public const byte KindTunnelDatagram = 0x68;

    public const byte KindFileRequest = 0x70;
    public const byte KindFileResponse = 0x71;
    public const byte KindFileChunk = 0x72;
    public const byte KindFileChunkAck = 0x73;

    public static bool IsTunnelKind(byte kind) => kind is >= KindTunnelOpen and <= KindTunnelDatagram;

    public static bool IsFileKind(byte kind) => kind is >= KindFileRequest and <= KindFileChunkAck;

    /// <summary>Writes a length-prefixed UTF-8 string and returns the number of bytes used.</summary>
    public static int WriteString(Span<byte> buffer, string value)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(value ?? string.Empty);
        int length = Math.Min(bytes.Length, Math.Min(ushort.MaxValue, buffer.Length - 2));
        BinaryPrimitives.WriteUInt16LittleEndian(buffer, (ushort)length);
        bytes.AsSpan(0, length).CopyTo(buffer[2..]);
        return 2 + length;
    }

    /// <summary>Reads a length-prefixed UTF-8 string.</summary>
    public static string ReadString(ReadOnlySpan<byte> buffer, out int consumed)
    {
        if (buffer.Length < 2)
        {
            consumed = 0;
            return string.Empty;
        }

        int length = BinaryPrimitives.ReadUInt16LittleEndian(buffer);
        if (length > buffer.Length - 2)
        {
            length = buffer.Length - 2;
        }

        consumed = 2 + length;
        return Encoding.UTF8.GetString(buffer.Slice(2, length));
    }
}
