using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading.Channels;
using Osmium.Core.Models;
using Osmium.Core.Services;

namespace Osmium.Core.Network;

/// <summary>
/// Port forwarding plus the SOCKS5 / HTTP proxy front end.
///
/// Both peers own an instance. The controller side opens local listeners for LocalToRemote
/// rules, asks the host to open listeners for RemoteToLocal rules and serves the SOCKS5 / HTTP
/// entry points; the host side connects out to the addresses the controller asked for. All
/// traffic is multiplexed into the session auxiliary lane, so the existing NAT punch / relay
/// path is reused and no new port has to be exposed.
///
/// Flow control is a credit window in both directions: a stream may have
/// <see cref="SessionDataProtocol.InitialCredit"/> bytes in flight and the receiver reports the
/// bytes it consumed, so a fast sender cannot grow unbounded queues.
/// </summary>
public sealed class PortForwardChannel : IDisposable
{
    private const int ConnectTimeoutMs = 8000;
    private const int UdpIdleTimeoutMs = 60000;
    private const int UdpSweepIntervalMs = 10000;

    private readonly bool _isController;
    private readonly Func<byte[], int, bool> _sendRaw;
    private readonly LoggingService? _log;
    private readonly Func<bool>? _hostAllowsForward;

    private readonly ConcurrentDictionary<uint, TunnelStream> _streams = new();
    private readonly ConcurrentDictionary<uint, PendingOpen> _pendingOpens = new();
    private readonly ConcurrentDictionary<uint, PortForwardRule> _remoteRules = new();
    private readonly ConcurrentDictionary<uint, OrphanBuffer> _orphanDatagrams = new();
    private readonly ConcurrentDictionary<uint, RemoteListenHost> _hostListeners = new();
    private readonly ConcurrentDictionary<string, PortForwardEndpointStatus> _statuses = new();
    private readonly List<LocalForwardEndpoint> _localEndpoints = new();
    private readonly List<RemoteListenRequest> _remoteListeners = new();
    private readonly object _endpointLock = new();

    private ProxyListener? _socksProxy;
    private ProxyListener? _httpProxy;
    private Timer? _udpSweepTimer;
    private int _nextStreamId = 1;
    private int _nextListenId = 1;
    private volatile bool _disposed;

    public PortForwardChannel(
        bool isController,
        Func<byte[], int, bool> sendRaw,
        LoggingService? log = null,
        Func<bool>? hostAllowsForward = null)
    {
        _isController = isController;
        _sendRaw = sendRaw;
        _log = log;
        _hostAllowsForward = hostAllowsForward;

        _udpSweepTimer = new Timer(_ => SweepIdleUdpStreams(), null, UdpSweepIntervalMs, UdpSweepIntervalMs);
    }

    /// <summary>Raised when a listener state or a connection count changes.</summary>
    public event Action? StatusChanged;

    public bool IsController => _isController;

    public int ActiveConnectionCount => _streams.Count;

    public IReadOnlyList<PortForwardEndpointStatus> GetStatuses()
    {
        lock (_endpointLock)
        {
            var statuses = _statuses.Values.ToList();
            statuses.Sort((a, b) => string.CompareOrdinal(a.Key, b.Key));
            return statuses;
        }
    }

    // ------------------------------------------------------------------
    // Controller side API
    // ------------------------------------------------------------------

    /// <summary>Starts the listeners for these rules, replacing whatever was running before.</summary>
    public void ApplyRules(IReadOnlyList<PortForwardRule>? rules)
    {
        if (_disposed || !_isController) return;

        StopLocalEndpoints();
        ReleaseRemoteListeners();

        var remoteRules = new List<PortForwardRule>();
        foreach (PortForwardRule rule in rules ?? Array.Empty<PortForwardRule>())
        {
            if (rule is null || !rule.Enabled) continue;
            if (rule.ListenPort is <= 0 or > 65535) continue;

            if (rule.Direction == PortForwardDirection.LocalToRemote)
            {
                StartLocalEndpoint(rule);
            }
            else
            {
                remoteRules.Add(rule);
            }
        }

        RequestRemoteListeners(remoteRules);
        RaiseStatusChanged();
    }

    /// <summary>Starts (or stops) the SOCKS5 / HTTP proxy front ends on the controller side.</summary>
    public void ApplyProxy(bool socksEnabled, int socksPort, bool httpEnabled, int httpPort)
    {
        if (_disposed || !_isController) return;

        _socksProxy?.Dispose();
        _socksProxy = null;
        _httpProxy?.Dispose();
        _httpProxy = null;

        if (socksEnabled && socksPort is > 0 and <= 65535)
        {
            _socksProxy = new ProxyListener(this, ProxyKind.Socks5, socksPort);
            _socksProxy.Start();
        }

        if (httpEnabled && httpPort is > 0 and <= 65535)
        {
            _httpProxy = new ProxyListener(this, ProxyKind.Http, httpPort);
            _httpProxy.Start();
        }

        RaiseStatusChanged();
    }

    // ------------------------------------------------------------------
    // Frame entry point
    // ------------------------------------------------------------------

    /// <summary>Handles one auxiliary packet. Returns true when the packet belongs to the tunnel lane.</summary>
    public bool HandleIncomingPacket(ReadOnlySpan<byte> data)
    {
        if (data.Length < 1 || _disposed) return false;

        byte kind = data[0];
        if (!SessionDataProtocol.IsTunnelKind(kind)) return false;

        try
        {
            switch (kind)
            {
                case SessionDataProtocol.KindTunnelOpen:
                    HandleOpen(data);
                    break;
                case SessionDataProtocol.KindTunnelOpenAck:
                    HandleOpenAck(data);
                    break;
                case SessionDataProtocol.KindTunnelData:
                case SessionDataProtocol.KindTunnelDatagram:
                    HandleData(data);
                    break;
                case SessionDataProtocol.KindTunnelWindow:
                    HandleWindow(data);
                    break;
                case SessionDataProtocol.KindTunnelClose:
                    HandleClose(data);
                    break;
                case SessionDataProtocol.KindTunnelListen:
                    HandleListen(data);
                    break;
                case SessionDataProtocol.KindTunnelListenAck:
                    HandleListenAck(data);
                    break;
                case SessionDataProtocol.KindTunnelIncoming:
                    HandleIncoming(data);
                    break;
            }
        }
        catch (Exception ex)
        {
            _log?.Warn($"Port forward frame 0x{kind:X2} failed: {ex.Message}");
        }

        return true;
    }

    // ------------------------------------------------------------------
    // Frame handlers
    // ------------------------------------------------------------------

    private void HandleOpen(ReadOnlySpan<byte> data)
    {
        if (data.Length < 6) return;

        uint streamId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        bool isUdp = (data[5] & 1) != 0;
        string host = SessionDataProtocol.ReadString(data[6..], out int used);
        int offset = 6 + used;
        if (data.Length < offset + 2)
        {
            SendOpenAck(streamId, 1);
            return;
        }

        int port = BinaryPrimitives.ReadUInt16LittleEndian(data[offset..]);

        if (_isController || _hostAllowsForward?.Invoke() == false)
        {
            SendOpenAck(streamId, 2);
            return;
        }

        _ = Task.Run(() => OpenTargetAsync(streamId, host, port, isUdp));
    }

    private async Task OpenTargetAsync(uint streamId, string host, int port, bool isUdp)
    {
        try
        {
            if (isUdp)
            {
                var udp = new UdpClient();
                udp.Connect(await ResolveAsync(host).ConfigureAwait(false), port);
                SendOpenAck(streamId, 0);
                AttachStream(streamId, new ConnectedUdpTransport(udp));
                return;
            }

            using var cts = new CancellationTokenSource(ConnectTimeoutMs);
            var socket = new Socket(SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
            await socket.ConnectAsync(host, port, cts.Token).ConfigureAwait(false);
            SendOpenAck(streamId, 0);
            AttachStream(streamId, new TcpTunnelTransport(socket));
        }
        catch (Exception ex)
        {
            _log?.Warn($"Port forward connect {host}:{port} failed: {ex.Message}");
            SendOpenAck(streamId, 1);
        }
    }

    private void HandleOpenAck(ReadOnlySpan<byte> data)
    {
        if (data.Length < 6) return;

        uint streamId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        byte status = data[5];

        if (_pendingOpens.TryRemove(streamId, out PendingOpen? pending))
        {
            pending.Complete(status == 0);
            return;
        }

        if (status != 0 && _streams.TryRemove(streamId, out TunnelStream? failed))
        {
            failed.Close(notifyPeer: false);
        }
    }

    private void HandleData(ReadOnlySpan<byte> data)
    {
        if (data.Length < 5) return;

        uint streamId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        if (_streams.TryGetValue(streamId, out TunnelStream? stream))
        {
            stream.OnIncomingPayload(data[5..].ToArray());
            return;
        }

        // Reverse UDP can start delivering before the controller finished connecting the target.
        if (data[0] == SessionDataProtocol.KindTunnelDatagram)
        {
            OrphanBuffer buffer = _orphanDatagrams.GetOrAdd(streamId, _ => new OrphanBuffer());
            lock (buffer)
            {
                if (buffer.Items.Count < 32)
                {
                    buffer.Items.Add(data[5..].ToArray());
                }
            }
        }
    }

    private void HandleWindow(ReadOnlySpan<byte> data)
    {
        if (data.Length < 9) return;

        uint streamId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        uint credit = BinaryPrimitives.ReadUInt32LittleEndian(data[5..]);
        if (_streams.TryGetValue(streamId, out TunnelStream? stream))
        {
            stream.OnWindow(credit);
        }
    }

    private void HandleClose(ReadOnlySpan<byte> data)
    {
        if (data.Length < 5) return;

        uint streamId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        if (_pendingOpens.TryRemove(streamId, out PendingOpen? pending))
        {
            pending.Complete(false);
            return;
        }

        if (_streams.TryRemove(streamId, out TunnelStream? stream))
        {
            stream.Close(notifyPeer: false);
        }
    }

    private void HandleListen(ReadOnlySpan<byte> data)
    {
        if (_isController || data.Length < 8) return;

        uint listenId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        bool isUdp = (data[5] & 1) != 0;
        int bindPort = BinaryPrimitives.ReadUInt16LittleEndian(data[6..]);

        if (bindPort == 0)
        {
            // Drop request from the controller: tear the listener down if we have it.
            if (_hostListeners.TryRemove(listenId, out RemoteListenHost? removed))
            {
                removed.Dispose();
                lock (_endpointLock)
                {
                    _statuses.TryRemove($"listen:{listenId}", out _);
                }

                RaiseStatusChanged();
            }

            return;
        }

        if (data.Length < 10) return;

        string targetHost = SessionDataProtocol.ReadString(data[8..], out int used);
        int offset = 8 + used;
        if (data.Length < offset + 2)
        {
            SendListenAck(listenId, 1);
            return;
        }

        int targetPort = BinaryPrimitives.ReadUInt16LittleEndian(data[offset..]);

        if (_hostAllowsForward?.Invoke() == false)
        {
            SendListenAck(listenId, 2);
            return;
        }

        var listener = new RemoteListenHost(this, listenId, bindPort, isUdp);
        if (!listener.Start())
        {
            SendListenAck(listenId, 1);
            listener.Dispose();
            return;
        }

        _hostListeners[listenId] = listener;

        lock (_endpointLock)
        {
            _statuses[$"listen:{listenId}"] = new PortForwardEndpointStatus(
                $"listen:{listenId}", $"远端 :{bindPort}", PortForwardRuleState.Listening, 0, null);
        }

        SendListenAck(listenId, 0);
        RaiseStatusChanged();

        _ = Task.Run(async () =>
        {
            try
            {
                await listener.RunAsync().ConfigureAwait(false);
            }
            finally
            {
                if (_hostListeners.TryRemove(listenId, out _))
                {
                    listener.Dispose();
                    lock (_endpointLock)
                    {
                        _statuses.TryRemove($"listen:{listenId}", out _);
                    }

                    RaiseStatusChanged();
                }
            }
        });
    }

    private void HandleListenAck(ReadOnlySpan<byte> data)
    {
        if (!_isController || data.Length < 6) return;

        uint listenId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        byte status = data[5];
        string key = $"remote:{listenId}";

        lock (_endpointLock)
        {
            _statuses.TryGetValue(key, out PortForwardEndpointStatus? existing);
            string label = existing?.Label ?? $"远端监听 {listenId}";
            _statuses[key] = status == 0
                ? new PortForwardEndpointStatus(key, label, PortForwardRuleState.Listening, 0, null)
                : new PortForwardEndpointStatus(key, label, PortForwardRuleState.Failed, 0,
                    status == 2 ? "被控端已禁止端口转发" : "远端监听端口失败");
        }

        RaiseStatusChanged();
    }

    private void HandleIncoming(ReadOnlySpan<byte> data)
    {
        if (!_isController || data.Length < 9) return;

        uint listenId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        uint streamId = BinaryPrimitives.ReadUInt32LittleEndian(data[5..]);

        if (!_remoteRules.TryGetValue(listenId, out PortForwardRule? rule))
        {
            SendOpenAck(streamId, 2);
            return;
        }

        _ = Task.Run(() => ConnectReverseTargetAsync(streamId, rule));
    }

    private async Task ConnectReverseTargetAsync(uint streamId, PortForwardRule rule)
    {
        try
        {
            if (rule.Protocol == PortForwardProtocol.Udp)
            {
                var udp = new UdpClient();
                udp.Connect(await ResolveAsync(rule.TargetHost).ConfigureAwait(false), rule.TargetPort);
                SendOpenAck(streamId, 0);
                AttachStream(streamId, new ConnectedUdpTransport(udp));
                return;
            }

            using var cts = new CancellationTokenSource(ConnectTimeoutMs);
            var socket = new Socket(SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
            await socket.ConnectAsync(rule.TargetHost, rule.TargetPort, cts.Token).ConfigureAwait(false);
            SendOpenAck(streamId, 0);
            AttachStream(streamId, new TcpTunnelTransport(socket));
        }
        catch (Exception ex)
        {
            _log?.Warn($"Reverse forward connect {rule.TargetHost}:{rule.TargetPort} failed: {ex.Message}");
            SendOpenAck(streamId, 1);
        }
    }

    // ------------------------------------------------------------------
    // Stream plumbing
    // ------------------------------------------------------------------

    internal uint AllocateStreamId()
    {
        while (true)
        {
            int next = Interlocked.Increment(ref _nextStreamId);
            if (next <= 0)
            {
                Interlocked.Exchange(ref _nextStreamId, 1);
                continue;
            }

            uint id = (uint)next;
            if (!_streams.ContainsKey(id) && !_pendingOpens.ContainsKey(id))
            {
                return id;
            }
        }
    }

    private void AttachStream(uint streamId, ITunnelTransport transport)
    {
        if (_disposed)
        {
            transport.Dispose();
            return;
        }

        var stream = new TunnelStream(this, streamId, transport);
        if (!_streams.TryAdd(streamId, stream))
        {
            stream.Close(notifyPeer: true);
            return;
        }

        if (_orphanDatagrams.TryRemove(streamId, out OrphanBuffer? orphans))
        {
            lock (orphans)
            {
                foreach (byte[] pending in orphans.Items)
                {
                    stream.OnIncomingPayload(pending);
                }

                orphans.Items.Clear();
            }
        }

        stream.Start();
        RaiseStatusChanged();
    }

    /// <summary>Opens a tunnel for an already accepted socket and pumps it once the peer acks.</summary>
    internal void BeginOutgoing(PortForwardRule rule, Socket socket)
    {
        if (_disposed || !_isController)
        {
            socket.Dispose();
            return;
        }

        _ = OpenTunnelAsync(rule.TargetHost, rule.TargetPort, isUdp: false, socket, null, null);
    }

    internal Task OpenTunnelAsync(string host, int port, bool isUdp, Socket? tcpSocket, UdpClient? boundUdp,
        IPEndPoint? udpRemote)
    {
        uint streamId = AllocateStreamId();
        var pending = new PendingOpen();
        _pendingOpens[streamId] = pending;

        byte[] frame = BuildOpenFrame(streamId, host, port, isUdp);
        if (!_sendRaw(frame, frame.Length))
        {
            _pendingOpens.TryRemove(streamId, out _);
            tcpSocket?.Dispose();
            return Task.CompletedTask;
        }

        return Task.Run(async () =>
        {
            bool ok;
            try
            {
                ok = await pending.WaitAsync(ConnectTimeoutMs).ConfigureAwait(false);
            }
            catch
            {
                ok = false;
            }
            finally
            {
                _pendingOpens.TryRemove(streamId, out _);
            }

            if (!ok || _disposed)
            {
                tcpSocket?.Dispose();
                return;
            }

            ITunnelTransport transport = isUdp
                ? new BoundUdpTransport(boundUdp!, udpRemote!)
                : new TcpTunnelTransport(tcpSocket!);
            AttachStream(streamId, transport);
        });
    }

    private byte[] BuildOpenFrame(uint streamId, string host, int port, bool isUdp)
    {
        var buffer = new byte[SessionDataProtocol.MaxFrameBytes];
        buffer[0] = SessionDataProtocol.KindTunnelOpen;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), streamId);
        buffer[5] = isUdp ? (byte)1 : (byte)0;
        int written = SessionDataProtocol.WriteString(buffer.AsSpan(6), host);
        int offset = 6 + written;
        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(offset, 2), (ushort)Math.Clamp(port, 0, 65535));
        return buffer[..(offset + 2)];
    }

    internal void SendDataFrame(uint streamId, ReadOnlySpan<byte> payload, bool isUdp)
    {
        if (payload.Length > SessionDataProtocol.MaxPayloadBytes)
        {
            payload = payload[..SessionDataProtocol.MaxPayloadBytes];
        }

        var buffer = new byte[5 + payload.Length];
        buffer[0] = isUdp ? SessionDataProtocol.KindTunnelDatagram : SessionDataProtocol.KindTunnelData;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), streamId);
        payload.CopyTo(buffer.AsSpan(5));
        _sendRaw(buffer, buffer.Length);
    }

    private void SendOpenAck(uint streamId, byte status)
    {
        var buffer = new byte[6];
        buffer[0] = SessionDataProtocol.KindTunnelOpenAck;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), streamId);
        buffer[5] = status;
        _sendRaw(buffer, buffer.Length);
    }

    internal void SendWindow(uint streamId, int credit)
    {
        if (credit <= 0) return;

        var buffer = new byte[9];
        buffer[0] = SessionDataProtocol.KindTunnelWindow;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), streamId);
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(5, 4), (uint)credit);
        _sendRaw(buffer, buffer.Length);
    }

    private void SendClose(uint streamId)
    {
        var buffer = new byte[5];
        buffer[0] = SessionDataProtocol.KindTunnelClose;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), streamId);
        _sendRaw(buffer, buffer.Length);
    }

    private void SendListenAck(uint listenId, byte status)
    {
        var buffer = new byte[6];
        buffer[0] = SessionDataProtocol.KindTunnelListenAck;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), listenId);
        buffer[5] = status;
        _sendRaw(buffer, buffer.Length);
    }

    internal void SendIncoming(uint listenId, uint streamId)
    {
        var buffer = new byte[9];
        buffer[0] = SessionDataProtocol.KindTunnelIncoming;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), listenId);
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(5, 4), streamId);
        _sendRaw(buffer, buffer.Length);
    }

    internal void OnStreamClosed(uint streamId, bool notifyPeer)
    {
        _streams.TryRemove(streamId, out _);
        if (notifyPeer)
        {
            SendClose(streamId);
        }

        RaiseStatusChanged();
    }

    internal static async Task<IPAddress> ResolveAsync(string host)
    {
        if (IPAddress.TryParse(host, out IPAddress? literal))
        {
            return literal;
        }

        IPAddress[] addresses = await Dns.GetHostAddressesAsync(host).ConfigureAwait(false);
        if (addresses.Length == 0)
        {
            throw new SocketException((int)SocketError.HostNotFound);
        }

        return addresses.FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork) ?? addresses[0];
    }

    private void SweepIdleUdpStreams()
    {
        long cutoff = Environment.TickCount64 - UdpIdleTimeoutMs;
        foreach (var pair in _streams)
        {
            if (pair.Value.IsDatagram && pair.Value.LastActivity < cutoff)
            {
                pair.Value.Close(notifyPeer: true);
            }
        }
    }

    // ------------------------------------------------------------------
    // Local listeners (LocalToRemote rules)
    // ------------------------------------------------------------------

    private void StartLocalEndpoint(PortForwardRule rule)
    {
        var endpoint = new LocalForwardEndpoint(this, rule);
        if (!endpoint.Start())
        {
            lock (_endpointLock)
            {
                _statuses[rule.Id] = new PortForwardEndpointStatus(
                    rule.Id, string.IsNullOrWhiteSpace(rule.Name) ? $"本机 :{rule.ListenPort}" : rule.Name,
                    PortForwardRuleState.Failed, 0, endpoint.LastError);
            }

            endpoint.Dispose();
            return;
        }

        lock (_endpointLock)
        {
            _localEndpoints.Add(endpoint);
            _statuses[rule.Id] = new PortForwardEndpointStatus(
                rule.Id, string.IsNullOrWhiteSpace(rule.Name) ? $"本机 :{rule.ListenPort}" : rule.Name,
                PortForwardRuleState.Listening, 0, null);
        }
    }

    private void StopLocalEndpoints()
    {
        List<LocalForwardEndpoint> endpoints;
        lock (_endpointLock)
        {
            endpoints = _localEndpoints.ToList();
            _localEndpoints.Clear();
            foreach (LocalForwardEndpoint endpoint in endpoints)
            {
                _statuses.TryRemove(endpoint.Rule.Id, out _);
            }
        }

        foreach (LocalForwardEndpoint endpoint in endpoints)
        {
            endpoint.Dispose();
        }
    }

    // ------------------------------------------------------------------
    // Remote listeners (RemoteToLocal rules)
    // ------------------------------------------------------------------

    private void ReleaseRemoteListeners()
    {
        List<RemoteListenRequest> previous;
        lock (_endpointLock)
        {
            previous = _remoteListeners.ToList();
            _remoteListeners.Clear();
            foreach (RemoteListenRequest request in previous)
            {
                _statuses.TryRemove($"remote:{request.ListenId}", out _);
            }
        }

        foreach (RemoteListenRequest request in previous)
        {
            _remoteRules.TryRemove(request.ListenId, out _);

            // A zero port asks the host to drop whatever it bound for this request.
            SendListenDrop(request.ListenId);
        }
    }

    private void RequestRemoteListeners(IReadOnlyList<PortForwardRule> rules)
    {
        foreach (PortForwardRule rule in rules)
        {
            uint listenId = (uint)Interlocked.Increment(ref _nextListenId);
            _remoteRules[listenId] = rule;

            var buffer = new byte[SessionDataProtocol.MaxFrameBytes];
            buffer[0] = SessionDataProtocol.KindTunnelListen;
            BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), listenId);
            buffer[5] = rule.Protocol == PortForwardProtocol.Udp ? (byte)1 : (byte)0;
            BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(6, 2),
                (ushort)Math.Clamp(rule.ListenPort, 0, 65535));
            int written = SessionDataProtocol.WriteString(buffer.AsSpan(8), rule.TargetHost);
            int offset = 8 + written;
            BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(offset, 2),
                (ushort)Math.Clamp(rule.TargetPort, 0, 65535));
            offset += 2;

            if (!_sendRaw(buffer[..offset], offset))
            {
                _remoteRules.TryRemove(listenId, out _);
                continue;
            }

            lock (_endpointLock)
            {
                _remoteListeners.Add(new RemoteListenRequest(listenId, rule));
                _statuses[$"remote:{listenId}"] = new PortForwardEndpointStatus(
                    $"remote:{listenId}",
                    string.IsNullOrWhiteSpace(rule.Name) ? $"远端 :{rule.ListenPort}" : rule.Name,
                    PortForwardRuleState.Listening, 0, null);
            }
        }
    }

    private void SendListenDrop(uint listenId)
    {
        var buffer = new byte[16];
        buffer[0] = SessionDataProtocol.KindTunnelListen;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), listenId);
        buffer[5] = 0;
        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(6, 2), 0);
        int written = SessionDataProtocol.WriteString(buffer.AsSpan(8), string.Empty);
        int offset = 8 + written;
        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(offset, 2), 0);
        _sendRaw(buffer[..(offset + 2)], offset + 2);
    }

    private void RaiseStatusChanged()
    {
        try
        {
            StatusChanged?.Invoke();
        }
        catch (Exception ex)
        {
            _log?.Warn($"Port forward status handler failed: {ex.Message}");
        }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;

        _udpSweepTimer?.Dispose();
        _udpSweepTimer = null;

        _socksProxy?.Dispose();
        _socksProxy = null;
        _httpProxy?.Dispose();
        _httpProxy = null;

        StopLocalEndpoints();

        foreach (RemoteListenHost listener in _hostListeners.Values)
        {
            listener.Dispose();
        }

        _hostListeners.Clear();

        foreach (TunnelStream stream in _streams.Values)
        {
            stream.Close(notifyPeer: false);
        }

        _streams.Clear();

        _orphanDatagrams.Clear();

        foreach (PendingOpen pending in _pendingOpens.Values)
        {
            pending.Complete(false);
        }

        _pendingOpens.Clear();
        _remoteRules.Clear();

        lock (_endpointLock)
        {
            _remoteListeners.Clear();
            _statuses.Clear();
        }
    }

    private sealed record RemoteListenRequest(uint ListenId, PortForwardRule Rule);

    private sealed class OrphanBuffer
    {
        public List<byte[]> Items { get; } = new();
    }

    private sealed class PendingOpen
    {
        private readonly TaskCompletionSource<bool> _tcs =
            new(TaskCreationOptions.RunContinuationsAsynchronously);

        public bool Complete(bool ok) => _tcs.TrySetResult(ok);

        public Task<bool> WaitAsync(int timeoutMs) => _tcs.Task.WaitAsync(TimeSpan.FromMilliseconds(timeoutMs));
    }

    // ------------------------------------------------------------------
    // Tunnel stream
    // ------------------------------------------------------------------

    private sealed class TunnelStream
    {
        private readonly PortForwardChannel _owner;
        private readonly uint _id;
        private readonly ITunnelTransport _transport;
        private readonly CancellationTokenSource _cts = new();
        private readonly SemaphoreSlim _sendGate = new(1, 1);
        private readonly SemaphoreSlim _creditSignal = new(0, 1);
        private readonly Channel<byte[]> _inbound = Channel.CreateBounded<byte[]>(
            new BoundedChannelOptions(256) { SingleReader = true, FullMode = BoundedChannelFullMode.Wait });

        private int _credit = SessionDataProtocol.InitialCredit;
        private int _unreportedBytes;
        private long _lastActivity = Environment.TickCount64;
        private int _closed;

        public TunnelStream(PortForwardChannel owner, uint id, ITunnelTransport transport)
        {
            _owner = owner;
            _id = id;
            _transport = transport;
        }

        public bool IsDatagram => _transport.IsDatagram;

        public long LastActivity => Volatile.Read(ref _lastActivity);

        public void Start()
        {
            if (_transport.SupportsReceive)
            {
                _ = Task.Run(ReadLocalLoopAsync);
            }

            _ = Task.Run(WriteLocalLoopAsync);
        }

        private async Task ReadLocalLoopAsync()
        {
            var buffer = new byte[SessionDataProtocol.MaxPayloadBytes];
            try
            {
                while (!_cts.IsCancellationRequested)
                {
                    int read = await _transport.ReceiveAsync(buffer, _cts.Token).ConfigureAwait(false);
                    if (read <= 0) break;

                    Volatile.Write(ref _lastActivity, Environment.TickCount64);
                    await SendPayloadAsync(buffer.AsMemory(0, read)).ConfigureAwait(false);
                }
            }
            catch (Exception ex) when (ex is not OperationCanceledException and not ObjectDisposedException)
            {
                _owner._log?.Warn($"Tunnel stream {_id} read failed: {ex.Message}");
            }
            finally
            {
                Close(notifyPeer: true);
            }
        }

        private async Task SendPayloadAsync(ReadOnlyMemory<byte> payload)
        {
            while (payload.Length > 0 && !_cts.IsCancellationRequested)
            {
                int sent = 0;
                await _sendGate.WaitAsync(_cts.Token).ConfigureAwait(false);
                try
                {
                    if (_transport.IsDatagram)
                    {
                        _owner.SendDataFrame(_id, payload.Span, isUdp: true);
                        return;
                    }

                    sent = Math.Min(payload.Length, Math.Max(0, _credit));
                    if (sent > 0)
                    {
                        _credit -= sent;
                        _owner.SendDataFrame(_id, payload.Span[..sent], isUdp: false);
                    }
                }
                finally
                {
                    _sendGate.Release();
                }

                payload = payload[sent..];
                if (payload.Length == 0) return;

                await _creditSignal.WaitAsync(100, _cts.Token).ConfigureAwait(false);
            }
        }

        private async Task WriteLocalLoopAsync()
        {
            try
            {
                await foreach (byte[] payload in _inbound.Reader.ReadAllAsync(_cts.Token).ConfigureAwait(false))
                {
                    Volatile.Write(ref _lastActivity, Environment.TickCount64);
                    await _transport.SendAsync(payload, payload.Length, _cts.Token).ConfigureAwait(false);

                    _unreportedBytes += payload.Length;
                    if (!_transport.IsDatagram && _unreportedBytes >= SessionDataProtocol.WindowUpdateThreshold)
                    {
                        ReportConsumed();
                    }
                }
            }
            catch (Exception ex) when (ex is not OperationCanceledException and not ObjectDisposedException)
            {
                _owner._log?.Warn($"Tunnel stream {_id} write failed: {ex.Message}");
            }
            finally
            {
                Close(notifyPeer: true);
            }
        }

        private void ReportConsumed()
        {
            int credit = _unreportedBytes;
            if (credit <= 0) return;

            _unreportedBytes = 0;
            _owner.SendWindow(_id, credit);
        }

        public void OnIncomingPayload(byte[] payload)
        {
            if (_cts.IsCancellationRequested) return;

            if (!_inbound.Writer.TryWrite(payload))
            {
                _owner._log?.Warn($"Tunnel stream {_id} inbound queue overflow");
                Close(notifyPeer: true);
            }
        }

        /// <summary>Sends a datagram or block that was produced by a listener rather than read from a socket.</summary>
        public void PushLocal(byte[] payload)
        {
            if (_cts.IsCancellationRequested) return;

            Volatile.Write(ref _lastActivity, Environment.TickCount64);
            _ = SendPayloadAsync(payload);
        }

        public void OnWindow(uint credit)
        {
            if (credit == 0) return;

            _credit += (int)Math.Min(int.MaxValue - _credit, credit);
            if (_creditSignal.CurrentCount == 0)
            {
                try
                {
                    _creditSignal.Release();
                }
                catch (SemaphoreFullException)
                {
                }
            }
        }

        public void Close(bool notifyPeer)
        {
            if (Interlocked.Exchange(ref _closed, 1) != 0) return;

            try
            {
                _cts.Cancel();
            }
            catch
            {
            }

            _inbound.Writer.TryComplete();
            try
            {
                _transport.Dispose();
            }
            catch
            {
            }

            _owner.OnStreamClosed(_id, notifyPeer);
        }
    }

    // ------------------------------------------------------------------
    // Transports
    // ------------------------------------------------------------------

    private interface ITunnelTransport : IDisposable
    {
        bool IsDatagram { get; }

        /// <summary>False for transports whose data is pushed by a listener instead of polled.</summary>
        bool SupportsReceive { get; }

        Task<int> ReceiveAsync(byte[] buffer, CancellationToken ct);

        Task SendAsync(byte[] data, int length, CancellationToken ct);
    }

    private sealed class TcpTunnelTransport : ITunnelTransport
    {
        private readonly Socket _socket;

        public TcpTunnelTransport(Socket socket) => _socket = socket;

        public bool IsDatagram => false;

        public bool SupportsReceive => true;

        public Task<int> ReceiveAsync(byte[] buffer, CancellationToken ct) =>
            _socket.ReceiveAsync(buffer, SocketFlags.None, ct).AsTask();

        public Task SendAsync(byte[] data, int length, CancellationToken ct) =>
            _socket.SendAsync(data.AsMemory(0, length), SocketFlags.None, ct).AsTask();

        public void Dispose()
        {
            try
            {
                _socket.Shutdown(SocketShutdown.Both);
            }
            catch
            {
            }

            _socket.Dispose();
        }
    }

    /// <summary>UDP socket connected to the peer target (both directions).</summary>
    private sealed class ConnectedUdpTransport : ITunnelTransport
    {
        private readonly UdpClient _udp;

        public ConnectedUdpTransport(UdpClient udp) => _udp = udp;

        public bool IsDatagram => true;

        public bool SupportsReceive => true;

        public async Task<int> ReceiveAsync(byte[] buffer, CancellationToken ct)
        {
            UdpReceiveResult result = await _udp.ReceiveAsync(ct).ConfigureAwait(false);
            int length = Math.Min(result.Buffer.Length, buffer.Length);
            result.Buffer.AsSpan(0, length).CopyTo(buffer);
            return length;
        }

        public Task SendAsync(byte[] data, int length, CancellationToken ct) =>
            Task.Run(() => _udp.Send(data, length), ct);

        public void Dispose() => _udp.Dispose();
    }

    /// <summary>UDP socket bound to a listen port; replies go back to the datagram source.</summary>
    private sealed class BoundUdpTransport : ITunnelTransport
    {
        private readonly UdpClient _udp;
        private readonly IPEndPoint _remote;

        public BoundUdpTransport(UdpClient udp, IPEndPoint remote)
        {
            _udp = udp;
            _remote = remote;
        }

        public bool IsDatagram => true;

        public bool SupportsReceive => false;

        public Task<int> ReceiveAsync(byte[] buffer, CancellationToken ct) =>
            throw new NotSupportedException("Bound UDP transports are driven by their listener.");

        public Task SendAsync(byte[] data, int length, CancellationToken ct) =>
            Task.Run(() => _udp.Send(data, length, _remote), ct);

        public void Dispose()
        {
            // The bound socket is owned by the listener that created it.
        }
    }

    // ------------------------------------------------------------------
    // Local listener endpoints (controller side, LocalToRemote)
    // ------------------------------------------------------------------

    private sealed class LocalForwardEndpoint : IDisposable
    {
        private readonly PortForwardChannel _owner;
        private readonly CancellationTokenSource _cts = new();
        private readonly ConcurrentDictionary<IPEndPoint, uint> _udpSessions = new();
        private readonly ConcurrentDictionary<uint, ConcurrentQueue<byte[]>> _pendingUdp = new();
        private readonly ConcurrentDictionary<uint, byte> _openingUdp = new();
        private TcpListener? _tcp;
        private UdpClient? _udp;

        public LocalForwardEndpoint(PortForwardChannel owner, PortForwardRule rule)
        {
            _owner = owner;
            Rule = rule;
        }

        public PortForwardRule Rule { get; }

        public string? LastError { get; private set; }

        public bool Start()
        {
            try
            {
                if (Rule.Protocol != PortForwardProtocol.Udp)
                {
                    _tcp = new TcpListener(IPAddress.Any, Rule.ListenPort);
                    _tcp.Start();
                    _ = Task.Run(AcceptTcpLoopAsync);
                }

                if (Rule.Protocol != PortForwardProtocol.Tcp)
                {
                    _udp = new UdpClient(new IPEndPoint(IPAddress.Any, Rule.ListenPort));
                    _ = Task.Run(ReceiveUdpLoopAsync);
                }

                return true;
            }
            catch (Exception ex)
            {
                LastError = ex.Message;
                _owner._log?.Warn($"Port forward listen {Rule.ListenPort} failed: {ex.Message}");
                return false;
            }
        }

        private async Task AcceptTcpLoopAsync()
        {
            while (!_cts.IsCancellationRequested)
            {
                try
                {
                    Socket socket = await _tcp!.AcceptSocketAsync(_cts.Token).ConfigureAwait(false);
                    socket.NoDelay = true;
                    _owner.BeginOutgoing(Rule, socket);
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    _owner._log?.Warn($"Port forward accept failed: {ex.Message}");
                    break;
                }
            }
        }

        private async Task ReceiveUdpLoopAsync()
        {
            while (!_cts.IsCancellationRequested)
            {
                try
                {
                    UdpReceiveResult result = await _udp!.ReceiveAsync(_cts.Token).ConfigureAwait(false);
                    IPEndPoint remote = result.RemoteEndPoint;
                    byte[] payload = result.Buffer;

                    uint streamId = _udpSessions.GetOrAdd(remote, _ => _owner.AllocateStreamId());
                    if (_owner._streams.TryGetValue(streamId, out TunnelStream? stream))
                    {
                        stream.PushLocal(payload);
                        continue;
                    }

                    var queue = _pendingUdp.GetOrAdd(streamId, _ => new ConcurrentQueue<byte[]>());
                    queue.Enqueue(payload);
                    while (queue.Count > 32 && queue.TryDequeue(out byte[]? dropped))
                    {
                    }

                    if (!_openingUdp.TryAdd(streamId, 0))
                    {
                        continue;
                    }

                    _ = _owner.OpenTunnelAsync(Rule.TargetHost, Rule.TargetPort, isUdp: true, null, _udp, remote)
                        .ContinueWith(openTask =>
                        {
                            _openingUdp.TryRemove(streamId, out byte removedFlag);
                            if (_owner._streams.TryGetValue(streamId, out TunnelStream? opened))
                            {
                                while (queue.TryDequeue(out byte[]? pending))
                                {
                                    opened.PushLocal(pending);
                                }
                            }
                            else
                            {
                                while (queue.TryDequeue(out byte[]? lost))
                                {
                                }
                            }
                        }, TaskScheduler.Default);
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    _owner._log?.Warn($"Port forward udp receive failed: {ex.Message}");
                    break;
                }
            }
        }

        public void Dispose()
        {
            try
            {
                _cts.Cancel();
            }
            catch
            {
            }

            try
            {
                _tcp?.Stop();
            }
            catch
            {
            }

            try
            {
                _udp?.Dispose();
            }
            catch
            {
            }

            _udpSessions.Clear();
        }
    }

    // ------------------------------------------------------------------
    // Host listeners (host side, RemoteToLocal)
    // ------------------------------------------------------------------

    private sealed class RemoteListenHost : IDisposable
    {
        private readonly PortForwardChannel _owner;
        private readonly uint _listenId;
        private readonly int _bindPort;
        private readonly bool _isUdp;
        private readonly CancellationTokenSource _cts = new();
        private readonly ConcurrentDictionary<IPEndPoint, uint> _udpSessions = new();
        private TcpListener? _tcp;
        private UdpClient? _udp;

        public RemoteListenHost(PortForwardChannel owner, uint listenId, int bindPort, bool isUdp)
        {
            _owner = owner;
            _listenId = listenId;
            _bindPort = bindPort;
            _isUdp = isUdp;
        }

        public bool Start()
        {
            try
            {
                if (!_isUdp)
                {
                    _tcp = new TcpListener(IPAddress.Any, _bindPort);
                    _tcp.Start();
                }
                else
                {
                    _udp = new UdpClient(new IPEndPoint(IPAddress.Any, _bindPort));
                }

                return true;
            }
            catch (Exception ex)
            {
                _owner._log?.Warn($"Remote listen {_bindPort} failed: {ex.Message}");
                return false;
            }
        }

        public async Task RunAsync()
        {
            if (_udp is not null)
            {
                await ReceiveUdpLoopAsync().ConfigureAwait(false);
                return;
            }

            while (!_cts.IsCancellationRequested)
            {
                try
                {
                    Socket socket = await _tcp!.AcceptSocketAsync(_cts.Token).ConfigureAwait(false);
                    socket.NoDelay = true;
                    uint streamId = _owner.AllocateStreamId();
                    _owner.SendIncoming(_listenId, streamId);
                    _owner.AttachStream(streamId, new TcpTunnelTransport(socket));
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    _owner._log?.Warn($"Remote listen accept failed: {ex.Message}");
                    break;
                }
            }
        }

        private async Task ReceiveUdpLoopAsync()
        {
            while (!_cts.IsCancellationRequested)
            {
                try
                {
                    UdpReceiveResult result = await _udp!.ReceiveAsync(_cts.Token).ConfigureAwait(false);
                    IPEndPoint remote = result.RemoteEndPoint;

                    uint streamId = _udpSessions.GetOrAdd(remote, _ =>
                    {
                        uint id = _owner.AllocateStreamId();
                        _owner.SendIncoming(_listenId, id);
                        return id;
                    });

                    if (!_owner._streams.ContainsKey(streamId))
                    {
                        _owner.AttachStream(streamId, new BoundUdpTransport(_udp, remote));
                    }

                    if (_owner._streams.TryGetValue(streamId, out TunnelStream? stream))
                    {
                        stream.PushLocal(result.Buffer);
                    }
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    _owner._log?.Warn($"Remote listen udp receive failed: {ex.Message}");
                    break;
                }
            }
        }

        public void Dispose()
        {
            try
            {
                _cts.Cancel();
            }
            catch
            {
            }

            try
            {
                _tcp?.Stop();
            }
            catch
            {
            }

            try
            {
                _udp?.Dispose();
            }
            catch
            {
            }

            _udpSessions.Clear();
        }
    }

    // ------------------------------------------------------------------
    // SOCKS5 / HTTP proxy front ends (controller side)
    // ------------------------------------------------------------------

    private enum ProxyKind
    {
        Socks5,
        Http
    }

    private sealed class ProxyListener : IDisposable
    {
        private readonly PortForwardChannel _owner;
        private readonly ProxyKind _kind;
        private readonly int _port;
        private readonly CancellationTokenSource _cts = new();
        private TcpListener? _listener;

        public ProxyListener(PortForwardChannel owner, ProxyKind kind, int port)
        {
            _owner = owner;
            _kind = kind;
            _port = port;
        }

        public void Start()
        {
            try
            {
                _listener = new TcpListener(IPAddress.Loopback, _port);
                _listener.Start();
            }
            catch (Exception ex)
            {
                _owner._log?.Warn($"Proxy {_kind} listen {_port} failed: {ex.Message}");
                lock (_owner._endpointLock)
                {
                    _owner._statuses[$"proxy:{_kind}"] = new PortForwardEndpointStatus(
                        $"proxy:{_kind}", _kind == ProxyKind.Socks5 ? $"SOCKS5 :{_port}" : $"HTTP :{_port}",
                        PortForwardRuleState.Failed, 0, ex.Message);
                }

                _owner.RaiseStatusChanged();
                return;
            }

            lock (_owner._endpointLock)
            {
                _owner._statuses[$"proxy:{_kind}"] = new PortForwardEndpointStatus(
                    $"proxy:{_kind}", _kind == ProxyKind.Socks5 ? $"SOCKS5 :{_port}" : $"HTTP :{_port}",
                    PortForwardRuleState.Listening, 0, null);
            }

            _ = Task.Run(AcceptLoopAsync);
        }

        private async Task AcceptLoopAsync()
        {
            while (!_cts.IsCancellationRequested)
            {
                try
                {
                    Socket socket = await _listener!.AcceptSocketAsync(_cts.Token).ConfigureAwait(false);
                    socket.NoDelay = true;
                    _ = Task.Run(() => HandleClientAsync(socket));
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    break;
                }
            }
        }

        private async Task HandleClientAsync(Socket socket)
        {
            try
            {
                string? host;
                int port;
                using (var cts = new CancellationTokenSource(15000))
                {
                    if (_kind == ProxyKind.Socks5)
                    {
                        (host, port) = await Socks5HandshakeAsync(socket, cts.Token).ConfigureAwait(false);
                    }
                    else
                    {
                        (host, port) = await HttpHandshakeAsync(socket, cts.Token).ConfigureAwait(false);
                    }
                }

                if (string.IsNullOrEmpty(host) || port is <= 0 or > 65535)
                {
                    socket.Dispose();
                    return;
                }

                await _owner.OpenTunnelAsync(host!, port, isUdp: false, socket, null, null).ConfigureAwait(false);
            }
            catch (Exception ex)
            {
                _owner._log?.Warn($"Proxy {_kind} handshake failed: {ex.Message}");
                socket.Dispose();
            }
        }

        private static async Task<(string? Host, int Port)> Socks5HandshakeAsync(Socket socket, CancellationToken ct)
        {
            var head = new byte[2];
            if (!await ReadExactAsync(socket, head, 2, ct).ConfigureAwait(false) || head[0] != 5)
            {
                return (null, 0);
            }

            int methodCount = head[1];
            var methods = new byte[methodCount];
            if (!await ReadExactAsync(socket, methods, methodCount, ct).ConfigureAwait(false))
            {
                return (null, 0);
            }

            await socket.SendAsync(new byte[] { 5, 0 }, SocketFlags.None, ct).ConfigureAwait(false);

            var request = new byte[4];
            if (!await ReadExactAsync(socket, request, 4, ct).ConfigureAwait(false) || request[0] != 5)
            {
                return (null, 0);
            }

            byte command = request[1];
            byte addressType = request[3];
            string host;
            switch (addressType)
            {
                case 1:
                {
                    var ip = new byte[4];
                    if (!await ReadExactAsync(socket, ip, 4, ct).ConfigureAwait(false)) return (null, 0);
                    host = new IPAddress(ip).ToString();
                    break;
                }
                case 4:
                {
                    var ip = new byte[16];
                    if (!await ReadExactAsync(socket, ip, 16, ct).ConfigureAwait(false)) return (null, 0);
                    host = new IPAddress(ip).ToString();
                    break;
                }
                case 3:
                {
                    var length = new byte[1];
                    if (!await ReadExactAsync(socket, length, 1, ct).ConfigureAwait(false)) return (null, 0);
                    var name = new byte[length[0]];
                    if (!await ReadExactAsync(socket, name, name.Length, ct).ConfigureAwait(false)) return (null, 0);
                    host = Encoding.UTF8.GetString(name);
                    break;
                }
                default:
                    return (null, 0);
            }

            var portBytes = new byte[2];
            if (!await ReadExactAsync(socket, portBytes, 2, ct).ConfigureAwait(false)) return (null, 0);
            int port = (portBytes[0] << 8) | portBytes[1];

            if (command != 1)
            {
                // Only CONNECT is supported; UDP ASSOCIATE needs the datagram lane.
                await socket.SendAsync(new byte[] { 5, 7, 0, 1, 0, 0, 0, 0, 0, 0 }, SocketFlags.None, ct)
                    .ConfigureAwait(false);
                return (null, 0);
            }

            await socket.SendAsync(new byte[] { 5, 0, 0, 1, 0, 0, 0, 0, 0, 0 }, SocketFlags.None, ct)
                .ConfigureAwait(false);
            return (host, port);
        }

        private static async Task<(string? Host, int Port)> HttpHandshakeAsync(Socket socket, CancellationToken ct)
        {
            // Peek instead of read: the request has to reach the origin server untouched.
            var probe = new byte[4096];
            int peeked = await socket.ReceiveAsync(probe, SocketFlags.Peek, ct).ConfigureAwait(false);
            if (peeked <= 0) return (null, 0);

            int end = IndexOfHeaderEnd(probe.AsSpan(0, peeked));
            string header = Encoding.ASCII.GetString(probe, 0, end >= 0 ? end : peeked);
            string firstLine = header.Split("\r\n")[0];

            string[] parts = firstLine.Split(' ');
            if (parts.Length < 2) return (null, 0);

            string method = parts[0].ToUpperInvariant();
            string target = parts[1];

            if (method == "CONNECT")
            {
                (string? host, int port) = SplitHostPort(target, 443);
                if (string.IsNullOrEmpty(host)) return (null, 0);

                byte[] ok = Encoding.ASCII.GetBytes("HTTP/1.1 200 Connection Established\r\n\r\n");
                await socket.SendAsync(ok, SocketFlags.None, ct).ConfigureAwait(false);
                return (host, port);
            }

            if (!target.StartsWith("http://", StringComparison.OrdinalIgnoreCase))
            {
                return (null, 0);
            }

            // Absolute-form request: forward verbatim, the origin server must accept that form.
            string withoutScheme = target["http://".Length..];
            int slash = withoutScheme.IndexOf('/');
            string authority = slash >= 0 ? withoutScheme[..slash] : withoutScheme;
            return SplitHostPort(authority, 80);
        }

        private static int IndexOfHeaderEnd(ReadOnlySpan<byte> buffer)
        {
            for (int i = 3; i < buffer.Length; i++)
            {
                if (buffer[i - 3] == 13 && buffer[i - 2] == 10 && buffer[i - 1] == 13 && buffer[i] == 10)
                {
                    return i - 3;
                }
            }

            return -1;
        }

        private static (string? Host, int Port) SplitHostPort(string value, int defaultPort)
        {
            if (string.IsNullOrWhiteSpace(value)) return (null, 0);

            int colon = value.LastIndexOf(':');
            if (colon > 0 && colon < value.Length - 1 && value.IndexOf(']') < colon)
            {
                string host = value[..colon];
                if (host.StartsWith('[') && host.EndsWith(']')) host = host[1..^1];
                if (int.TryParse(value[(colon + 1)..], out int parsed))
                {
                    return (host, parsed);
                }
            }

            return (value, defaultPort);
        }

        private static async Task<bool> ReadExactAsync(Socket socket, byte[] buffer, int count, CancellationToken ct)
        {
            int offset = 0;
            while (offset < count)
            {
                int read = await socket.ReceiveAsync(buffer.AsMemory(offset, count - offset), SocketFlags.None, ct)
                    .ConfigureAwait(false);
                if (read <= 0) return false;
                offset += read;
            }

            return true;
        }

        public void Dispose()
        {
            try
            {
                _cts.Cancel();
            }
            catch
            {
            }

            try
            {
                _listener?.Stop();
            }
            catch
            {
            }
        }
    }
}
