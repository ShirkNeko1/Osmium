import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'port_forward_channel.dart';

/// Holds the auxiliary lanes of the session the user is currently controlling so the
/// port forwarding and file pages can reach them.
class SessionTools {
  static PortForwardChannel? portForward;
  static String? deviceId;

  /// Bumped whenever a session starts or ends so pages can refresh.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// Rules and proxy settings are restored from disk once and applied on every connect.
  static final Map<String, List<PortForwardRule>> rulesByDevice = {};

  static bool socksEnabled = false;
  static int socksPort = 1080;
  static bool httpEnabled = false;
  static int httpPort = 8080;

  static const String _storeKey = 'session_tools.port_forward';
  static Future<void>? _restoreTask;

  static List<PortForwardRule> rulesFor(String deviceId) =>
      rulesByDevice.putIfAbsent(deviceId, () => <PortForwardRule>[]);

  static bool get hasSession => portForward != null;

  static bool matches(String deviceId) =>
      SessionTools.deviceId == null ||
      SessionTools.deviceId == deviceId ||
      SessionTools.deviceId!.toUpperCase() == deviceId.toUpperCase();

  /// Reads the saved rules and proxy switches; safe to call repeatedly.
  static Future<void> restore() => _restoreTask ??= _restoreImpl();

  static Future<void> _restoreImpl() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storeKey);
      if (raw == null || raw.isEmpty) return;

      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;

      socksEnabled = decoded['socksEnabled'] == true;
      socksPort = (decoded['socksPort'] as num?)?.toInt() ?? 1080;
      httpEnabled = decoded['httpEnabled'] == true;
      httpPort = (decoded['httpPort'] as num?)?.toInt() ?? 8080;

      final rules = decoded['rules'];
      if (rules is Map<String, dynamic>) {
        rules.forEach((key, value) {
          if (value is! List) return;
          final parsed = <PortForwardRule>[];
          for (final item in value) {
            if (item is Map<String, dynamic>) {
              final rule = PortForwardRule.fromJson(item);
              if (rule != null) parsed.add(rule);
            }
          }
          rulesByDevice[key] = parsed;
        });
      }
    } catch (_) {
      // A corrupt store just means defaults; the user can re-add rules.
    }
  }

  /// Writes the current rules and proxy switches back to disk.
  static void persist() {
    unawaited(_persistImpl());
  }

  static Future<void> _persistImpl() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _storeKey,
        jsonEncode({
          'socksEnabled': socksEnabled,
          'socksPort': socksPort,
          'httpEnabled': httpEnabled,
          'httpPort': httpPort,
          'rules': rulesByDevice.map(
            (key, value) => MapEntry(key, value.map((r) => r.toJson()).toList()),
          ),
        }),
      );
    } catch (_) {}
  }

  static void attach({
    required String? deviceId,
    required PortForwardChannel portForwardChannel,
  }) {
    portForward = portForwardChannel;
    SessionTools.deviceId = deviceId;
    revision.value++;
  }

  static void clear(PortForwardChannel? portForwardChannel) {
    if (portForwardChannel != null && !identical(portForward, portForwardChannel)) {
      return;
    }
    portForward = null;
    deviceId = null;
    revision.value++;
  }
}
