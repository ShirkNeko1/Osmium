import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/models/port_mapping_rule.dart';

/// Keeps the port mapping rules per remote device.
///
/// Rules are tiny and device scoped, so they live in one JSON blob instead of
/// a table: editing a rule rewrites the whole map.
class PortMappingStore {
  static const _kRules = 'osmium_port_mapping_v1';

  SharedPreferences? _prefs;

  Future<SharedPreferences> _ensurePrefs() async {
    return _prefs ??= await SharedPreferences.getInstance();
  }

  Future<List<PortMappingRule>> load(String deviceId) async {
    if (deviceId.isEmpty) return const [];
    final prefs = await _ensurePrefs();
    final raw = prefs.getString(_kRules);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return const [];
      final list = map[deviceId];
      if (list is! List) return const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(PortMappingRule.fromJson)
          .whereType<PortMappingRule>()
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> save(String deviceId, List<PortMappingRule> rules) async {
    if (deviceId.isEmpty) return;
    final prefs = await _ensurePrefs();
    Map<String, dynamic> map = {};
    final raw = prefs.getString(_kRules);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) map = decoded;
      } catch (_) {}
    }
    if (rules.isEmpty) {
      map.remove(deviceId);
    } else {
      map[deviceId] = rules.map((rule) => rule.toJson()).toList();
    }
    await prefs.setString(_kRules, jsonEncode(map));
  }
}
