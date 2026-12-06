import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/models/port_mapping_rule.dart';
import '../../../services/session/port_mapping_client.dart';
import '../../../services/session/remote_session_controller.dart';
import '../../../services/storage/port_mapping_store.dart';

/// Port mapping for the current session: listen on a loopback port here and
/// let the host dial the target on its side, like `ssh -L`.
class PortMappingSheet extends StatefulWidget {
  const PortMappingSheet({super.key, required this.controller});

  final RemoteSessionController controller;

  @override
  State<PortMappingSheet> createState() => _PortMappingSheetState();
}

class _PortMappingSheetState extends State<PortMappingSheet> {
  static const _surface = Color(0xFF141A24);

  final PortMappingStore _store = PortMappingStore();
  final Set<String> _busy = <String>{};

  List<PortMappingRule> _rules = const [];
  bool _loading = true;
  String? _error;

  String get _deviceId => widget.controller.targetDeviceId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rules = await _store.load(_deviceId);
    if (!mounted) return;
    setState(() {
      _rules = rules;
      _loading = false;
    });
  }

  Future<void> _persist(List<PortMappingRule> rules) async {
    setState(() => _rules = rules);
    await _store.save(_deviceId, rules);
  }

  Future<void> _toggle(PortMappingRule rule, bool enabled) async {
    setState(() {
      _busy.add(rule.id);
      _error = null;
    });
    String? error;
    if (enabled) {
      error = await widget.controller.startPortMapping(rule);
    } else {
      widget.controller.stopPortMapping(rule.id);
    }
    if (!mounted) return;
    setState(() {
      _busy.remove(rule.id);
      _error = error;
    });
  }

  Future<void> _addOrEdit([PortMappingRule? existing]) async {
    final result = await showDialog<PortMappingRule>(
      context: context,
      builder: (_) => _RuleDialog(existing: existing, deviceId: _deviceId),
    );
    if (result == null || !mounted) return;
    final rules = List<PortMappingRule>.of(_rules);
    final index = rules.indexWhere((rule) => rule.id == result.id);
    final wasEnabled =
        existing != null && widget.controller.isPortMappingEnabled(existing.id);
    if (wasEnabled) widget.controller.stopPortMapping(existing.id);
    if (index >= 0) {
      rules[index] = result;
    } else {
      rules.add(result);
    }
    await _persist(rules);
    if (wasEnabled) await _toggle(result, true);
  }

  Future<void> _delete(PortMappingRule rule) async {
    widget.controller.stopPortMapping(rule.id);
    await _persist(_rules.where((item) => item.id != rule.id).toList());
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return Container(
      decoration: const BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      padding: EdgeInsets.only(bottom: media.padding.bottom + 12),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
              child: Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '端口映射',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          '只监听本机 127.0.0.1，由被控端连接目标地址',
                          style: TextStyle(fontSize: 12, color: Colors.white54),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Row(
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      size: 16,
                      color: Color(0xFFFF6E61),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFFFF6E61),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Flexible(
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  : _rules.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.fromLTRB(20, 28, 20, 28),
                      child: Text(
                        '还没有规则。新增一条后，本机的端口会被转发到被控端的地址。',
                        style: TextStyle(fontSize: 13, color: Colors.white38),
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: media.size.height * 0.5,
                      ),
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        itemCount: _rules.length,
                        separatorBuilder: (context, index) =>
                            const Divider(height: 1, color: Colors.white12),
                        itemBuilder: (context, index) {
                          final rule = _rules[index];
                          final enabled = widget.controller
                              .isPortMappingEnabled(rule.id);
                          final busy = _busy.contains(rule.id);
                          return ListTile(
                            dense: true,
                            title: Text(
                              rule.name.isEmpty ? rule.summary : rule.name,
                              style: const TextStyle(fontSize: 14),
                            ),
                            subtitle: Text(
                              rule.name.isEmpty
                                  ? (enabled ? '监听中' : '已停止')
                                  : '${rule.summary}  ${enabled ? '· 监听中' : ''}',
                              style: const TextStyle(
                                fontSize: 11,
                                color: Colors.white54,
                              ),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (busy)
                                  const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                else
                                  Switch.adaptive(
                                    value: enabled,
                                    onChanged: (value) => _toggle(rule, value),
                                  ),
                                PopupMenuButton<String>(
                                  tooltip: '更多',
                                  icon: const Icon(
                                    Icons.more_vert_rounded,
                                    size: 18,
                                  ),
                                  onSelected: (value) {
                                    if (value == 'edit') {
                                      _addOrEdit(rule);
                                    } else if (value == 'delete') {
                                      _delete(rule);
                                    }
                                  },
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                      value: 'edit',
                                      child: Text('编辑'),
                                    ),
                                    PopupMenuItem(
                                      value: 'delete',
                                      child: Text('删除'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            onTap: () => _addOrEdit(rule),
                          );
                        },
                      ),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => _addOrEdit(),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('新增规则'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RuleDialog extends StatefulWidget {
  const _RuleDialog({required this.deviceId, this.existing});

  final String deviceId;
  final PortMappingRule? existing;

  @override
  State<_RuleDialog> createState() => _RuleDialogState();
}

class _RuleDialogState extends State<_RuleDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final TextEditingController _localPort = TextEditingController(
    text: widget.existing?.localPort.toString() ?? '',
  );
  late final TextEditingController _targetAddress = TextEditingController(
    text: widget.existing?.targetAddress ?? '127.0.0.1',
  );
  late final TextEditingController _targetPort = TextEditingController(
    text: widget.existing?.targetPort.toString() ?? '',
  );
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _localPort.dispose();
    _targetAddress.dispose();
    _targetPort.dispose();
    super.dispose();
  }

  void _submit() {
    final localPort = int.tryParse(_localPort.text.trim()) ?? 0;
    final targetPort = int.tryParse(_targetPort.text.trim()) ?? 0;
    final address = _targetAddress.text.trim();
    if (localPort < 1 || localPort > 65535) {
      setState(() => _error = '本机端口需在 1-65535 之间');
      return;
    }
    if (targetPort < 1 || targetPort > 65535) {
      setState(() => _error = '目标端口需在 1-65535 之间');
      return;
    }
    if (!PortMappingClient.isValidTargetAddress(address)) {
      setState(() => _error = '目标地址不是有效的 IP 或域名');
      return;
    }
    final existing = widget.existing;
    Navigator.of(context).pop(
      PortMappingRule(
        id: existing?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
        deviceId: widget.deviceId,
        name: _name.text.trim(),
        localPort: localPort,
        targetAddress: address,
        targetPort: targetPort,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? '新增端口映射' : '编辑端口映射'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _localPort,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: '本机端口',
                hintText: '例如 8080',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _targetAddress,
              decoration: const InputDecoration(labelText: '目标地址'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _targetPort,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: '目标端口',
                hintText: '例如 80',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _name,
              decoration: const InputDecoration(
                labelText: '名称（可选）',
                hintText: '例如 内网面板',
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  _error!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFFFF6E61),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}
