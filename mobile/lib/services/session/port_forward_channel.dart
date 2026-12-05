import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Direction of a forwarding rule, mirroring the desktop implementation.
enum PortForwardDirection { localToRemote, remoteToLocal }

enum PortForwardProtocol { tcp, udp, tcpAndUdp }

enum PortForwardRuleState { stopped, listening, failed }

class PortForwardRule {
  PortForwardRule({
    required this.id,
    required this.name,
    required this.direction,
    required this.protocol,
    required this.listenPort,
    required this.targetHost,
    required this.targetPort,
    this.enabled = true,
  });

  final String id;
  final String name;
  final PortForwardDirection direction;
  final PortForwardProtocol protocol;
  final int listenPort;
  final String targetHost;
  final int targetPort;
  final bool enabled;

  String get protocolLabel => switch (protocol) {
    PortForwardProtocol.tcp => 'TCP',
    PortForwardProtocol.udp => 'UDP',
    PortForwardProtocol.tcpAndUdp => 'TCP+UDP',
  };

  String get summary => direction == PortForwardDirection.localToRemote
      ? '本机 :$listenPort → 远端 $targetHost:$targetPort'
      : '远端 :$listenPort → 本机 $targetHost:$targetPort';

  String get title => name.isEmpty ? '$protocolLabel · $summary' : name;

  PortForwardRule copyWith({bool? enabled}) => PortForwardRule(
    id: id,
    name: name,
    direction: direction,
    protocol: protocol,
    listenPort: listenPort,
    targetHost: targetHost,
    targetPort: targetPort,
    enabled: enabled ?? this.enabled,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'direction': direction.index,
    'protocol': protocol.index,
    'listenPort': listenPort,
    'targetHost': targetHost,
    'targetPort': targetPort,
    'enabled': enabled,
  };

  static PortForwardRule? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final listenPort = (json['listenPort'] as num?)?.toInt() ?? 0;
    final targetPort = (json['targetPort'] as num?)?.toInt() ?? 0;
    if (id is! String || listenPort <= 0 || targetPort <= 0) return null;

    final directionIndex = ((json['direction'] as num?)?.toInt() ?? 0)
        .clamp(0, PortForwardDirection.values.length - 1)
        .toInt();
    final protocolIndex = ((json['protocol'] as num?)?.toInt() ?? 0)
        .clamp(0, PortForwardProtocol.values.length - 1)
        .toInt();
    return PortForwardRule(
      id: id,
      name: json['name'] is String ? json['name'] as String : '',
      direction: PortForwardDirection.values[directionIndex],
      protocol: PortForwardProtocol.values[protocolIndex],
      listenPort: listenPort,
      targetHost: json['targetHost'] is String ? json['targetHost'] as String : '',
      targetPort: targetPort,
      enabled: json['enabled'] != false,
    );
  }
}

class PortForwardStatus {
  PortForwardStatus(this.key, this.label, this.state, {this.error});

  final String key;
  final String label;
  final PortForwardRuleState state;
  final String? error;

  String get stateText => switch (state) {
    PortForwardRuleState.listening => '监听中',
    PortForwardRuleState.failed => error ?? '失败',
    PortForwardRuleState.stopped => '已停止',
  };
}

class PortForwardProgress {
  PortForwardProgress(this.label, this.connectionCount);

  final String label;
  final int connectionCount;
}

/// Client half of the port forwarding lane. Wire format matches
/// `Osmium.Core.Network.PortForwardChannel` one to one.
class PortForwardChannel {
  PortForwardChannel({required bool Function(Uint8List data) sendRaw})
    : _sendRaw = sendRaw {
    _sweepTimer = Timer.periodic(const Duration(seconds: 15), (_) => _sweep());
  }

  static const int _kindOpen = 0x60;
  static const int _kindOpenAck = 0x61;
  static const int _kindData = 0x62;
  static const int _kindWindow = 0x63;
  static const int _kindClose = 0x64;
  static const int _kindListen = 0x65;
  static const int _kindListenAck = 0x66;
  static const int _kindIncoming = 0x67;
  static const int _kindDatagram = 0x68;

  static const int _maxPayload = 1100;
  static const int _initialCredit = 32 * 1024;
  static const int _windowThreshold = 8 * 1024;
  static const int _connectTimeoutMs = 8000;

  final bool Function(Uint8List data) _sendRaw;
  final Map<int, _TunnelStream> _streams = {};
  final Map<int, _PendingOpen> _pending = {};
  final Map<int, PortForwardRule> _remoteRules = {};
  final List<_LocalEndpoint> _localEndpoints = [];
  final List<int> _remoteListenerIds = [];
  final Map<String, PortForwardStatus> _statuses = {};

  Timer? _sweepTimer;
  int _nextStreamId = 1;
  int _nextListenId = 1;
  bool _disposed = false;

  final _statusCtrl = StreamController<List<PortForwardStatus>>.broadcast();

  Stream<List<PortForwardStatus>> get statusStream => _statusCtrl.stream;

  List<PortForwardStatus> getStatuses() {
    final list = _statuses.values.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return list;
  }

  void _emitStatus() {
    if (!_statusCtrl.isClosed) _statusCtrl.add(getStatuses());
  }

  // ------------------------------------------------------------------
  // Rules
  // ------------------------------------------------------------------

  Future<void> applyRules(List<PortForwardRule> rules) async {
    if (_disposed) return;

    await _stopLocalEndpoints();
    _releaseRemoteListeners();
    _statuses.removeWhere((key, _) => key.startsWith('rule:'));

    final remoteRules = <PortForwardRule>[];
    for (final rule in rules.where((r) => r.enabled)) {
      if (rule.listenPort <= 0 || rule.listenPort > 65535) continue;
      if (rule.direction == PortForwardDirection.localToRemote) {
        await _startLocalEndpoint(rule);
      } else {
        remoteRules.add(rule);
      }
    }

    for (final rule in remoteRules) {
      _requestRemoteListener(rule);
    }

    _emitStatus();
  }

  Future<void> _startLocalEndpoint(PortForwardRule rule) async {
    final endpoint = _LocalEndpoint(this, rule);
    final error = await endpoint.start();
    if (error != null) {
      _statuses['rule:${rule.id}'] = PortForwardStatus(
        'rule:${rule.id}',
        rule.title,
        PortForwardRuleState.failed,
        error: error,
      );
      return;
    }

    _localEndpoints.add(endpoint);
    _statuses['rule:${rule.id}'] = PortForwardStatus(
      'rule:${rule.id}',
      rule.title,
      PortForwardRuleState.listening,
    );
  }

  Future<void> _stopLocalEndpoints() async {
    final endpoints = List<_LocalEndpoint>.from(_localEndpoints);
    _localEndpoints.clear();
    for (final endpoint in endpoints) {
      await endpoint.dispose();
    }
  }

  void _releaseRemoteListeners() {
    for (final id in List<int>.from(_remoteListenerIds)) {
      _remoteRules.remove(id);
      _statuses.remove('remote:$id');
      _sendListen(id, 0, 0, '', 0);
    }
    _remoteListenerIds.clear();
  }

  void _requestRemoteListener(PortForwardRule rule) {
    final id = _nextListenId++;
    _remoteRules[id] = rule;
    _remoteListenerIds.add(id);
    _statuses['remote:$id'] = PortForwardStatus(
      'remote:$id',
      rule.title,
      PortForwardRuleState.listening,
    );
    _sendListen(id, rule.listenPort, rule.targetPort, rule.targetHost, 0);
  }

  void _sendListen(int id, int listenPort, int targetPort, String host, int flags) {
    final hostBytes = _utf8(host);
    final bd = ByteData(8 + 2 + hostBytes.length + 2);
    bd.setUint8(0, _kindListen);
    bd.setUint32(1, id, Endian.little);
    bd.setUint8(5, flags);
    bd.setUint16(6, listenPort, Endian.little);
    bd.setUint16(8, hostBytes.length, Endian.little);
    final out = bd.buffer.asUint8List();
    out.setRange(10, 10 + hostBytes.length, hostBytes);
    final portOffset = 10 + hostBytes.length;
    ByteData.sublistView(out).setUint16(portOffset, targetPort, Endian.little);
    _sendRaw(Uint8List.fromList(out.sublist(0, portOffset + 2)));
  }

  // ------------------------------------------------------------------
  // Proxy entry points
  // ------------------------------------------------------------------

  void applyProxy({
    required bool socksEnabled,
    required int socksPort,
    required bool httpEnabled,
    required int httpPort,
  }) {
    _proxy?.dispose();
    _proxy = null;
    _statuses.removeWhere((key, _) => key.startsWith('proxy:'));
    if (_disposed) return;

    final servers = <_ProxyServer>[];
    if (socksEnabled && socksPort > 0 && socksPort <= 65535) {
      final server = _ProxyServer(this, _ProxyKind.socks5, socksPort);
      servers.add(server);
    }
    if (httpEnabled && httpPort > 0 && httpPort <= 65535) {
      final server = _ProxyServer(this, _ProxyKind.http, httpPort);
      servers.add(server);
    }

    if (servers.isEmpty) {
      _emitStatus();
      return;
    }

    _proxy = _ProxyGroup(servers);
    for (final server in servers) {
      final key = server.kind == _ProxyKind.socks5 ? 'proxy:socks5' : 'proxy:http';
      _statuses[key] = PortForwardStatus(
        key,
        server.label,
        PortForwardRuleState.listening,
      );
      unawaited(server.start().then((error) {
        if (error == null) return;
        _statuses[key] = PortForwardStatus(
          key,
          server.label,
          PortForwardRuleState.failed,
          error: error,
        );
        _emitStatus();
      }));
    }
    _emitStatus();
  }

  _ProxyGroup? _proxy;

  // ------------------------------------------------------------------
  // Frames in
  // ------------------------------------------------------------------

  bool handleIncomingPacket(Uint8List data) {
    if (_disposed || data.isEmpty) return false;
    final kind = data[0];
    if (kind < _kindOpen || kind > _kindDatagram) return false;

    try {
      switch (kind) {
        case _kindOpenAck:
          _handleOpenAck(data);
          break;
        case _kindData:
        case _kindDatagram:
          _handleData(data);
          break;
        case _kindWindow:
          _handleWindow(data);
          break;
        case _kindClose:
          _handleClose(data);
          break;
        case _kindListenAck:
          _handleListenAck(data);
          break;
        case _kindIncoming:
          _handleIncoming(data);
          break;
      }
    } catch (_) {
      // Malformed frames are dropped; the session keeps running.
    }

    return true;
  }

  void _handleOpenAck(Uint8List data) {
    if (data.length < 6) return;
    final id = ByteData.sublistView(data).getUint32(1, Endian.little);
    final ok = data[5] == 0;
    final pending = _pending.remove(id);
    pending?.completer.complete(ok);
    if (!ok) {
      _streams.remove(id)?.close(notifyPeer: false);
    }
  }

  void _handleData(Uint8List data) {
    if (data.length < 5) return;
    final id = ByteData.sublistView(data).getUint32(1, Endian.little);
    final stream = _streams[id];
    if (stream == null) return;
    stream.onIncoming(Uint8List.fromList(data.sublist(5)));
  }

  void _handleWindow(Uint8List data) {
    if (data.length < 9) return;
    final bd = ByteData.sublistView(data);
    final id = bd.getUint32(1, Endian.little);
    final credit = bd.getUint32(5, Endian.little);
    _streams[id]?.onWindow(credit);
  }

  void _handleClose(Uint8List data) {
    if (data.length < 5) return;
    final id = ByteData.sublistView(data).getUint32(1, Endian.little);
    _pending.remove(id)?.completer.complete(false);
    _streams.remove(id)?.close(notifyPeer: false);
  }

  void _handleListenAck(Uint8List data) {
    if (data.length < 6) return;
    final id = ByteData.sublistView(data).getUint32(1, Endian.little);
    final ok = data[5] == 0;
    final rule = _remoteRules[id];
    final key = 'remote:$id';
    _statuses[key] = PortForwardStatus(
      key,
      rule?.title ?? '远端监听 $id',
      ok ? PortForwardRuleState.listening : PortForwardRuleState.failed,
      error: ok ? null : (data[5] == 2 ? '被控端已禁止端口转发' : '远端监听端口失败'),
    );
    _emitStatus();
  }

  void _handleIncoming(Uint8List data) {
    if (data.length < 9) return;
    final bd = ByteData.sublistView(data);
    final listenId = bd.getUint32(1, Endian.little);
    final streamId = bd.getUint32(5, Endian.little);
    final rule = _remoteRules[listenId];
    if (rule == null) {
      _sendOpenAck(streamId, 2);
      return;
    }

    unawaited(_connectReverseTarget(streamId, rule));
  }

  Future<void> _connectReverseTarget(int streamId, PortForwardRule rule) async {
    try {
      if (rule.protocol == PortForwardProtocol.udp) {
        final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        final target = await _resolve(rule.targetHost);
        _sendOpenAck(streamId, 0);
        final stream = _TunnelStream(
          this,
          streamId,
          datagram: true,
          udpSocket: udp,
          udpRemote: target,
          udpRemotePort: rule.targetPort,
        );
        _attach(stream);
        stream.startUdp();
        return;
      }

      final socket = await Socket.connect(
        rule.targetHost,
        rule.targetPort,
        timeout: const Duration(milliseconds: _connectTimeoutMs),
      );
      _sendOpenAck(streamId, 0);
      final stream = _TunnelStream(this, streamId, socket: socket);
      _attach(stream);
      stream.startTcp();
    } catch (_) {
      _sendOpenAck(streamId, 1);
    }
  }

  void _sendOpenAck(int streamId, int status) {
    final bd = ByteData(6)
      ..setUint8(0, _kindOpenAck)
      ..setUint32(1, streamId, Endian.little)
      ..setUint8(5, status);
    _sendRaw(Uint8List.fromList(bd.buffer.asUint8List()));
  }

  // ------------------------------------------------------------------
  // Open / attach
  // ------------------------------------------------------------------

  int _allocateStreamId() {
    while (true) {
      final id = _nextStreamId++;
      if (_nextStreamId <= 0) _nextStreamId = 1;
      if (!_streams.containsKey(id) && !_pending.containsKey(id)) return id;
    }
  }

  Future<int?> openTunnel({
    required String host,
    required int port,
    Socket? socket,
    bool datagram = false,
    RawDatagramSocket? udpSocket,
    InternetAddress? udpRemote,
    int udpRemotePort = 0,
    Stream<Uint8List>? input,
  }) async {
    final streamId = _allocateStreamId();
    final pending = _PendingOpen();
    _pending[streamId] = pending;

    final hostBytes = _utf8(host);
    final bd = ByteData(6 + 2 + hostBytes.length + 2);
    bd.setUint8(0, _kindOpen);
    bd.setUint32(1, streamId, Endian.little);
    bd.setUint8(5, datagram ? 1 : 0);
    bd.setUint16(6, hostBytes.length, Endian.little);
    final frame = bd.buffer.asUint8List();
    frame.setRange(8, 8 + hostBytes.length, hostBytes);
    final portOffset = 8 + hostBytes.length;
    ByteData.sublistView(frame).setUint16(portOffset, port, Endian.little);
    _sendRaw(Uint8List.fromList(frame.sublist(0, portOffset + 2)));

    final ok = await pending.completer.future.timeout(
      const Duration(milliseconds: _connectTimeoutMs),
      onTimeout: () => false,
    );
    _pending.remove(streamId);

    if (!ok || _disposed) {
      socket?.destroy();
      return null;
    }

    if (socket != null) {
      final stream = _TunnelStream(this, streamId, socket: socket, input: input);
      _attach(stream);
      stream.startTcp();
    } else if (datagram && udpSocket != null && udpRemote != null) {
      final stream = _TunnelStream(
        this,
        streamId,
        datagram: true,
        udpSocket: udpSocket,
        udpRemote: udpRemote,
        udpRemotePort: udpRemotePort,
        ownsUdp: false,
      );
      _attach(stream);
    }

    return streamId;
  }

  void pushLocal(int streamId, Uint8List payload) {
    _streams[streamId]?.writeLocal(payload);
  }

  void _attach(_TunnelStream stream) {
    if (_disposed) {
      stream.close(notifyPeer: false);
      return;
    }
    _streams[stream.id] = stream;
    _emitStatus();
  }

  void _sendData(int streamId, Uint8List payload, {bool datagram = false}) {
    final chunk = payload.length > _maxPayload ? payload.sublist(0, _maxPayload) : payload;
    final frame = Uint8List(5 + chunk.length);
    final bd = ByteData.sublistView(frame);
    frame[0] = datagram ? _kindDatagram : _kindData;
    bd.setUint32(1, streamId, Endian.little);
    frame.setRange(5, 5 + chunk.length, chunk);
    _sendRaw(frame);
  }

  void sendWindow(int streamId, int credit) {
    if (credit <= 0) return;
    final bd = ByteData(9)
      ..setUint8(0, _kindWindow)
      ..setUint32(1, streamId, Endian.little)
      ..setUint32(5, credit, Endian.little);
    _sendRaw(Uint8List.fromList(bd.buffer.asUint8List()));
  }

  void _sendClose(int streamId) {
    final bd = ByteData(5)
      ..setUint8(0, _kindClose)
      ..setUint32(1, streamId, Endian.little);
    _sendRaw(Uint8List.fromList(bd.buffer.asUint8List()));
  }

  void onStreamClosed(int streamId, {required bool notifyPeer}) {
    _streams.remove(streamId);
    if (notifyPeer) _sendClose(streamId);
    _emitStatus();
  }

  void _sweep() {
    final now = DateTime.now();
    for (final entry in _streams.entries.toList()) {
      if (entry.value.isDatagram &&
          now.difference(entry.value.lastActivity) >
              const Duration(seconds: 60)) {
        entry.value.close(notifyPeer: true);
      }
    }
  }

  Future<InternetAddress> _resolve(String host) async {
    final literal = InternetAddress.tryParse(host);
    if (literal != null) return literal;
    final list = await InternetAddress.lookup(host);
    return list.isEmpty ? InternetAddress.loopbackIPv4 : list.first;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sweepTimer?.cancel();
    _sweepTimer = null;
    _proxy?.dispose();
    _proxy = null;
    for (final endpoint in _localEndpoints) {
      unawaited(endpoint.dispose());
    }
    _localEndpoints.clear();
    for (final stream in _streams.values.toList()) {
      stream.close(notifyPeer: false);
    }
    _streams.clear();
    for (final pending in _pending.values.toList()) {
      pending.completer.complete(false);
    }
    _pending.clear();
    _remoteRules.clear();
    _remoteListenerIds.clear();
    _statuses.clear();
    _statusCtrl.close();
  }

  static Uint8List _utf8(String value) => Uint8List.fromList(utf8.encode(value));
}

class _PendingOpen {
  final completer = Completer<bool>();
}

// ----------------------------------------------------------------------
// Tunnel stream
// ----------------------------------------------------------------------

class _TunnelStream {
  _TunnelStream(
    this.owner,
    this.id, {
    this.socket,
    this.input,
    this.datagram = false,
    this.udpSocket,
    this.udpRemote,
    this.udpRemotePort = 0,
    this.ownsUdp = true,
  }) : lastActivity = DateTime.now();

  static const int _maxPayload = 1100;

  final PortForwardChannel owner;
  final int id;
  final Socket? socket;

  /// Alternate upload source when a proxy handshake already consumed the socket stream.
  final Stream<Uint8List>? input;
  final bool datagram;
  final bool ownsUdp;
  RawDatagramSocket? udpSocket;
  InternetAddress? udpRemote;
  int udpRemotePort;
  DateTime lastActivity;

  int _credit = PortForwardChannel._initialCredit;
  int _unreported = 0;
  bool _closed = false;
  final List<Uint8List> _inbound = [];
  Completer<void>? _creditWaiter;
  StreamSubscription<RawSocketEvent>? _udpSub;

  bool get isDatagram => datagram;

  void startTcp() {
    final s = socket;
    if (s == null) return;
    final source = input ?? s;

    source.listen(
      (chunk) {
        lastActivity = DateTime.now();
        unawaited(_writeTunnel(Uint8List.fromList(chunk)));
      },
      onError: (_) => close(notifyPeer: true),
      onDone: () => close(notifyPeer: true),
      cancelOnError: true,
    );
  }

  void startUdp() {
    final udp = udpSocket;
    if (udp == null || !ownsUdp) return;
    _udpSub = udp.listen(
      (event) {
        if (event != RawSocketEvent.read) return;
        final packet = udp.receive();
        if (packet == null) return;
        lastActivity = DateTime.now();
        unawaited(_writeTunnel(Uint8List.fromList(packet.data), datagram: true));
      },
      onDone: () => close(notifyPeer: true),
    );
  }

  void writeLocal(Uint8List payload) {
    if (_closed) return;
    lastActivity = DateTime.now();
    unawaited(_writeTunnel(payload, datagram: isDatagram));
  }

  Future<void> _writeTunnel(Uint8List data, {bool datagram = false}) async {    var offset = 0;
    while (offset < data.length && !_closed) {
      if (datagram) {
        owner._sendData(id, data.sublist(offset), datagram: true);
        return;
      }

      while (_credit <= 0 && !_closed) {
        _creditWaiter ??= Completer<void>();
        await _creditWaiter!.future;
      }

      final size = min(_credit, min(_maxPayload, data.length - offset));
      if (size <= 0) break;
      _credit -= size;
      owner._sendData(id, data.sublist(offset, offset + size));
      offset += size;
    }
  }

  void onWindow(int credit) {    if (credit <= 0) return;
    _credit += credit;
    final waiter = _creditWaiter;
    _creditWaiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  void onIncoming(Uint8List payload) {
    if (_closed) return;
    lastActivity = DateTime.now();

    if (datagram) {
      _sendDatagram(payload);
      return;
    }

    _inbound.add(payload);
    _flushInbound();
  }

  bool _flushing = false;

  void _flushInbound() {
    if (_flushing) return;
    _flushing = true;
    try {
      while (_inbound.isNotEmpty) {
        final chunk = _inbound.removeAt(0);
        if (datagram) {
          _sendDatagram(chunk);
        } else {
          socket?.add(chunk);
        }
        _unreported += chunk.length;
        if (!datagram && _unreported >= PortForwardChannel._windowThreshold) {
          owner.sendWindow(id, _unreported);
          _unreported = 0;
        }
      }
    } catch (_) {
      close(notifyPeer: true);
    } finally {
      _flushing = false;
    }
  }

  void _sendDatagram(Uint8List payload) {
    final udp = udpSocket;
    final remote = udpRemote;
    if (udp == null || remote == null) return;
    udp.send(payload, remote, udpRemotePort);
    lastActivity = DateTime.now();
  }

  void close({required bool notifyPeer}) {
    if (_closed) return;
    _closed = true;
    try {
      socket?.destroy();
    } catch (_) {}
    unawaited(_udpSub?.cancel());
    if (ownsUdp) udpSocket?.close();
    owner.onStreamClosed(id, notifyPeer: notifyPeer);
  }
}

// ----------------------------------------------------------------------
// Local listeners (LocalToRemote rules)
// ----------------------------------------------------------------------

class _LocalEndpoint {
  _LocalEndpoint(this.owner, this.rule);

  final PortForwardChannel owner;
  final PortForwardRule rule;

  ServerSocket? _server;
  RawDatagramSocket? _udp;
  bool _disposed = false;

  Future<String?> start() async {
    try {
      if (rule.protocol != PortForwardProtocol.udp) {
        _server = await ServerSocket.bind(InternetAddress.anyIPv4, rule.listenPort);
        _server!.listen((socket) {
          socket.setOption(SocketOption.tcpNoDelay, true);
          unawaited(owner.openTunnel(
            host: rule.targetHost,
            port: rule.targetPort,
            socket: socket,
          ));
        }, onError: (_) {});
      }

      if (rule.protocol != PortForwardProtocol.tcp) {
        _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, rule.listenPort);
        final sessions = <String, int>{};
        _udp!.listen((event) {
          if (event != RawSocketEvent.read) return;
          final packet = _udp!.receive();
          if (packet == null) return;
          final key = '${packet.address.address}:${packet.port}';
          final existing = sessions[key];
          if (existing != null) {
            owner.pushLocal(existing, Uint8List.fromList(packet.data));
            return;
          }

          unawaited(() async {
            final id = await owner.openTunnel(
              host: rule.targetHost,
              port: rule.targetPort,
              datagram: true,
              udpSocket: _udp,
              udpRemote: packet.address,
            );
            if (id == null) return;
            sessions[key] = id;
            owner.pushLocal(id, Uint8List.fromList(packet.data));
          }());
        });
      }

      return null;
    } catch (e) {
      await dispose();
      return e.toString();
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _server?.close();
    _server = null;
    _udp?.close();
    _udp = null;
  }
}

// ----------------------------------------------------------------------
// SOCKS5 / HTTP proxies (controller side)
// ----------------------------------------------------------------------

enum _ProxyKind { socks5, http }

class _ProxyGroup {
  _ProxyGroup(this.servers);

  final List<_ProxyServer> servers;

  void dispose() {
    for (final server in servers) {
      server.dispose();
    }
  }
}

class _ProxyServer {
  _ProxyServer(this.owner, this.kind, this.port);

  final PortForwardChannel owner;
  final _ProxyKind kind;
  final int port;
  ServerSocket? _server;
  bool _disposed = false;

  String get label => kind == _ProxyKind.socks5 ? 'SOCKS5 :$port' : 'HTTP :$port';

  Future<String?> start() async {
    try {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
      if (_disposed) {
        await server.close();
        return null;
      }
      _server = server;
      server.listen((socket) {
        socket.setOption(SocketOption.tcpNoDelay, true);
        unawaited(_handleClient(socket));
      }, onError: (_) {});
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  Future<void> _handleClient(Socket socket) async {
    final reader = _SocketReader(socket);
    try {
      final target = kind == _ProxyKind.socks5
          ? await _socks5Handshake(socket, reader)
          : await _httpHandshake(socket, reader);
      if (target == null) {
        socket.destroy();
        return;
      }

      final id = await owner.openTunnel(
        host: target.$1,
        port: target.$2,
        socket: socket,
        input: reader.startForwarding(),
      );
      if (id == null) socket.destroy();
    } catch (_) {
      socket.destroy();
    }
  }

  Future<(String, int)?> _socks5Handshake(Socket socket, _SocketReader reader) async {
    final head = await reader.readExact(2);
    if (head == null || head[0] != 5) return null;

    final methods = await reader.readExact(head[1]);
    if (methods == null) return null;

    socket.add(Uint8List.fromList([5, 0]));

    final request = await reader.readExact(4);
    if (request == null || request[0] != 5) return null;

    final command = request[1];
    final addressType = request[3];
    String host;
    switch (addressType) {
      case 1:
        {
          final ip = await reader.readExact(4);
          if (ip == null) return null;
          host = ip.join('.');
          break;
        }
      case 4:
        {
          final ip = await reader.readExact(16);
          if (ip == null) return null;
          host = InternetAddress.fromRawAddress(Uint8List.fromList(ip)).address;
          break;
        }
      case 3:
        {
          final length = await reader.readExact(1);
          if (length == null) return null;
          final name = await reader.readExact(length[0]);
          if (name == null) return null;
          host = String.fromCharCodes(name);
          break;
        }
      default:
        return null;
    }

    final portBytes = await reader.readExact(2);
    if (portBytes == null) return null;
    final targetPort = (portBytes[0] << 8) | portBytes[1];

    if (command != 1) {
      socket.add(Uint8List.fromList([5, 7, 0, 1, 0, 0, 0, 0, 0, 0]));
      return null;
    }

    socket.add(Uint8List.fromList([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]));
    return (host, targetPort);
  }

  Future<(String, int)?> _httpHandshake(Socket socket, _SocketReader reader) async {
    final header = await reader.readHeader();
    if (header == null) return null;

    final lines = header.split('\r\n');
    if (lines.isEmpty) return null;
    final parts = lines[0].split(' ');
    if (parts.length < 2) return null;

    final method = parts[0].toUpperCase();
    final target = parts[1];

    if (method == 'CONNECT') {
      final parsed = _splitHostPort(target, 443);
      if (parsed == null) return null;
      socket.add(Uint8List.fromList('HTTP/1.1 200 Connection Established\r\n\r\n'.codeUnits));
      return parsed;
    }

    if (!target.toLowerCase().startsWith('http://')) return null;
    final withoutScheme = target.substring(7);
    final slash = withoutScheme.indexOf('/');
    final authority = slash >= 0 ? withoutScheme.substring(0, slash) : withoutScheme;
    return _splitHostPort(authority, 80);
  }

  static (String, int)? _splitHostPort(String value, int defaultPort) {
    if (value.isEmpty) return null;
    final colon = value.lastIndexOf(':');
    if (colon > 0 && colon < value.length - 1) {
      final host = value.substring(0, colon);
      final port = int.tryParse(value.substring(colon + 1));
      if (port != null) return (host, port);
    }
    return (value, defaultPort);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _server?.close();
    _server = null;
  }
}

/// Buffers socket bytes so a proxy handshake can consume exactly its header.
class _SocketReader {
  _SocketReader(this.socket) {
    socket.listen(
      (chunk) {
        _buffer.addAll(chunk);
        if (_forwarding && !_ctrl.isClosed) {
          _ctrl.add(Uint8List.fromList(chunk));
        }
        _wake();
      },
      onError: (_) => _wake(),
      onDone: () {
        _wake();
        if (_forwarding && !_ctrl.isClosed) _ctrl.close();
      },
      cancelOnError: false,
    );
  }

  final Socket socket;
  final List<int> _buffer = [];
  final List<Completer<void>> _waiters = [];
  final StreamController<Uint8List> _ctrl = StreamController<Uint8List>();
  bool _forwarding = false;

  /// Hands whatever was buffered plus all later bytes to the tunnel.
  Stream<Uint8List> startForwarding() {
    _forwarding = true;
    if (_buffer.isNotEmpty) {
      _ctrl.add(Uint8List.fromList(_buffer));
      _buffer.clear();
    }
    return _ctrl.stream;
  }

  void _wake() {
    for (final waiter in _waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _waiters.clear();
  }

  Future<Uint8List?> readExact(int count) async {
    if (count <= 0) return Uint8List(0);
    while (_buffer.length < count) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future.timeout(const Duration(seconds: 15), onTimeout: () {});
      if (_buffer.length < count) return null;
    }

    final out = Uint8List.fromList(_buffer.sublist(0, count));
    _buffer.removeRange(0, count);
    return out;
  }

  Future<String?> readHeader() async {
    while (true) {
      for (var i = 3; i < _buffer.length; i++) {
        if (_buffer[i - 3] == 13 &&
            _buffer[i - 2] == 10 &&
            _buffer[i - 1] == 13 &&
            _buffer[i] == 10) {
          final text = String.fromCharCodes(_buffer.sublist(0, i - 3));
          _buffer.removeRange(0, i + 1);
          return text;
        }
      }

      if (_buffer.length > 32768) return null;
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future.timeout(const Duration(seconds: 15), onTimeout: () {});
    }
  }
}
