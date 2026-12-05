import 'dart:async';

import 'package:flutter/material.dart';

import '../../../services/session/port_forward_channel.dart';
import '../../../services/session/session_tools.dart';

class PortForwardPage extends StatefulWidget {
  const PortForwardPage({
    super.key,
    required this.deviceId,
    required this.deviceName,
  });

  final String deviceId;
  final String deviceName;

  @override
  State<PortForwardPage> createState() => _PortForwardPageState();
}

class _PortForwardPageState extends State<PortForwardPage> {
  late List<PortForwardRule> _rules;
  late bool _socksEnabled;
  late int _socksPort;
  late bool _httpEnabled;
  late int _httpPort;

  @override
  void initState() {
    super.initState();
    _reload();
    SessionTools.revision.addListener(_onSessionChanged);
    unawaited(SessionTools.restore().then((_) {
      if (!mounted) return;
      setState(_reload);
      _apply();
    }));
  }

  void _reload() {
    _rules = List<PortForwardRule>.from(SessionTools.rulesFor(widget.deviceId));
    _socksEnabled = SessionTools.socksEnabled;
    _socksPort = SessionTools.socksPort;
    _httpEnabled = SessionTools.httpEnabled;
    _httpPort = SessionTools.httpPort;
  }

  @override
  void dispose() {
    SessionTools.revision.removeListener(_onSessionChanged);
    super.dispose();
  }

  void _onSessionChanged() {
    if (mounted) setState(() {});
  }

  PortForwardChannel? get _channel => SessionTools.portForward;

  bool get _connected => _channel != null && SessionTools.matches(widget.deviceId);

  void _apply() {
    SessionTools.rulesFor(widget.deviceId)
      ..clear()
      ..addAll(_rules);
    SessionTools.socksEnabled = _socksEnabled;
    SessionTools.socksPort = _socksPort;
    SessionTools.httpEnabled = _httpEnabled;
    SessionTools.httpPort = _httpPort;
    SessionTools.persist();

    final channel = _channel;
    if (channel == null) return;
    unawaited(channel.applyRules(_rules));
    channel.applyProxy(
      socksEnabled: _socksEnabled,
      socksPort: _socksPort,
      httpEnabled: _httpEnabled,
      httpPort: _httpPort,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('端口转发', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            Text(
              widget.deviceName,
              style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(child: _StatusPill(connected: _connected)),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          if (!_connected) _offlineCard(theme),
          _buildProxyCard(theme),
          const SizedBox(height: 12),
          _buildRulesCard(theme),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addRule,
        icon: const Icon(Icons.add_rounded),
        label: const Text('新增规则'),
      ),
    );
  }

  Widget _offlineCard(ThemeData theme) {
    return Card(
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(Icons.info_outline_rounded, size: 18, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '端口转发依附于远程会话，请先连接该设备后再启用规则。',
                style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProxyCard(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('代理入口', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(
              '在本机提供 SOCKS5 / HTTP 代理，流量经会话转发到对端网络。',
              style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            _proxyRow(
              label: 'SOCKS5',
              value: _socksEnabled,
              port: _socksPort,
              onChanged: (v) {
                setState(() => _socksEnabled = v);
                _apply();
              },
              onPort: (p) {
                _socksPort = p;
                _apply();
              },
            ),
            _proxyRow(
              label: 'HTTP',
              value: _httpEnabled,
              port: _httpPort,
              onChanged: (v) {
                setState(() => _httpEnabled = v);
                _apply();
              },
              onPort: (p) {
                _httpPort = p;
                _apply();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _proxyRow({
    required String label,
    required bool value,
    required int port,
    required ValueChanged<bool> onChanged,
    required ValueChanged<int> onPort,
  }) {
    return Row(
      children: [
        SizedBox(width: 68, child: Text(label, style: const TextStyle(fontSize: 13))),
        Switch(value: value, onChanged: onChanged),
        const SizedBox(width: 8),
        SizedBox(
          width: 96,
          child: TextFormField(
            initialValue: '$port',
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(isDense: true, labelText: '端口'),
            onFieldSubmitted: (text) {
              final parsed = int.tryParse(text);
              if (parsed != null && parsed > 0 && parsed <= 65535) onPort(parsed);
            },
          ),
        ),
        const Spacer(),
        Text('127.0.0.1', style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ],
    );
  }

  Widget _buildRulesCard(ThemeData theme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('转发规则', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(
              '“本机→远端”在手机上监听，“远端→本机”在电脑上监听。',
              style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            if (_rules.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    '还没有规则，点击右下角新建。',
                    style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
              )
            else
              for (final rule in _rules) _buildRuleRow(theme, rule),
          ],
        ),
      ),
    );
  }

  Widget _buildRuleRow(ThemeData theme, PortForwardRule rule) {
    final channel = _channel;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(rule.title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
                Text(
                  rule.summary,
                  style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurfaceVariant),
                ),
                if (channel != null)
                  StreamBuilder<List<PortForwardStatus>>(
                    stream: channel.statusStream,
                    initialData: channel.getStatuses(),
                    builder: (context, snapshot) {
                      final statuses = snapshot.data ?? const <PortForwardStatus>[];
                      final match = statuses.where((s) => s.label == rule.title || s.key.endsWith(rule.id));
                      final status = match.isEmpty ? null : match.first;
                      return Text(
                        status?.stateText ?? '未启动',
                        style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant),
                      );
                    },
                  ),
              ],
            ),
          ),
          Switch(
            value: rule.enabled,
            onChanged: (v) {
              setState(() {
                final index = _rules.indexWhere((r) => r.id == rule.id);
                if (index >= 0) _rules[index] = rule.copyWith(enabled: v);
              });
              _apply();
            },
          ),
          IconButton(
            onPressed: () {
              setState(() => _rules.removeWhere((r) => r.id == rule.id));
              _apply();
            },
            icon: const Icon(Icons.delete_outline_rounded, size: 20),
          ),
        ],
      ),
    );
  }

  Future<void> _addRule() async {
    var direction = PortForwardDirection.localToRemote;
    var protocol = PortForwardProtocol.tcp;
    final nameCtrl = TextEditingController();
    final listenCtrl = TextEditingController(text: '8080');
    final hostCtrl = TextEditingController(text: '127.0.0.1');
    final targetCtrl = TextEditingController(text: '80');

    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('新增转发规则'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<PortForwardDirection>(
                  initialValue: direction,
                  decoration: const InputDecoration(labelText: '方向'),
                  items: const [
                    DropdownMenuItem(
                      value: PortForwardDirection.localToRemote,
                      child: Text('本机监听 → 远端'),
                    ),
                    DropdownMenuItem(
                      value: PortForwardDirection.remoteToLocal,
                      child: Text('远端监听 → 本机'),
                    ),
                  ],
                  onChanged: (v) => setDialogState(() => direction = v ?? direction),
                ),
                DropdownButtonFormField<PortForwardProtocol>(
                  initialValue: protocol,
                  decoration: const InputDecoration(labelText: '协议'),
                  items: const [
                    DropdownMenuItem(value: PortForwardProtocol.tcp, child: Text('TCP')),
                    DropdownMenuItem(value: PortForwardProtocol.udp, child: Text('UDP')),
                    DropdownMenuItem(value: PortForwardProtocol.tcpAndUdp, child: Text('TCP + UDP')),
                  ],
                  onChanged: (v) => setDialogState(() => protocol = v ?? protocol),
                ),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '名称（可选）'),
                ),
                TextField(
                  controller: listenCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: '监听端口'),
                ),
                TextField(
                  controller: hostCtrl,
                  decoration: const InputDecoration(labelText: '目标地址'),
                ),
                TextField(
                  controller: targetCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: '目标端口'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );

    if (created != true) return;

    final listenPort = int.tryParse(listenCtrl.text) ?? 0;
    final targetPort = int.tryParse(targetCtrl.text) ?? 0;
    if (listenPort <= 0 || listenPort > 65535 || targetPort <= 0 || targetPort > 65535) {
      _toast('端口范围是 1-65535');
      return;
    }

    setState(() {
      _rules.add(PortForwardRule(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        name: nameCtrl.text.trim(),
        direction: direction,
        protocol: protocol,
        listenPort: listenPort,
        targetHost: hostCtrl.text.trim().isEmpty ? '127.0.0.1' : hostCtrl.text.trim(),
        targetPort: targetPort,
      ));
    });
    _apply();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.connected});

  final bool connected;

  @override
  Widget build(BuildContext context) {
    final color = connected ? const Color(0xFF2E7D32) : Theme.of(context).colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        connected ? '已连接' : '未连接',
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
      ),
    );
  }
}
