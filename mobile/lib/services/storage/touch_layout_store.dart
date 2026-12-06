import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/osmium_strings.dart';
import '../../core/models/touch_key_layout.dart';

/// Persists the virtual touch button layouts (#11).
///
/// Layouts live next to the settings but in their own key: they are a list of
/// presets, not a flat setting, and they are shared by every session.
class TouchLayoutStore {
  static const _kLayouts = 'osmium_touch_layouts_v1';

  SharedPreferences? _prefs;

  Future<SharedPreferences> _ensurePrefs() async {
    return _prefs ??= await SharedPreferences.getInstance();
  }

  /// The stored presets, the active one, and whether the buttons are drawn.
  /// The buttons are opt-in: a fresh install must not cover the remote picture.
  Future<({List<TouchLayoutPreset> presets, String activeId, bool enabled, bool gameMode})> load() async {
    final prefs = await _ensurePrefs();
    final raw = prefs.getString(_kLayouts);
    if (raw == null || raw.isEmpty) return _defaults();
    try {
      final config = TouchLayoutConfig.decode(raw);
      // Ensure built-in presets are always present, even in configs saved
      // before they were added (e.g. an existing install upgrading).
      final presets = List<TouchLayoutPreset>.of(config.presets);
      for (final builtIn in defaultTouchLayoutPresets()) {
        final idx = presets.indexWhere((p) => p.id == builtIn.id);
        if (idx < 0) {
          presets.add(builtIn);
        } else {
          // Keep the shipped definition authoritative for built-ins.
          presets[idx] = builtIn;
        }
      }
      return (
        presets: presets,
        activeId: config.activeId,
        enabled: config.enabled,
        gameMode: config.gameMode,
      );
    } catch (_) {
      return _defaults();
    }
  }

  ({List<TouchLayoutPreset> presets, String activeId, bool enabled, bool gameMode})
      _defaults() => (
        presets: defaultTouchLayoutPresets(),
        activeId: defaultTouchLayoutId,
        enabled: false,
        gameMode: true,
      );

  Future<void> save(
    List<TouchLayoutPreset> presets,
    String activeId, {
    required bool enabled,
    required bool gameMode,
  }) async {
    final prefs = await _ensurePrefs();
    final config = TouchLayoutConfig(
      presets: presets,
      activeId: activeId,
      enabled: enabled,
      gameMode: gameMode,
    );
    await prefs.setString(_kLayouts, config.encode());
  }
}

/// Portable representation of the whole touch layout setup.
///
/// The same format is used for the on-device SharedPreferences entry and for
/// files exported from / imported into the layout editor, so a backup can be
/// restored on another device.
class TouchLayoutConfig {
  const TouchLayoutConfig({
    required this.presets,
    required this.activeId,
    required this.enabled,
    required this.gameMode,
  });

  final List<TouchLayoutPreset> presets;
  final String activeId;
  final bool enabled;
  final bool gameMode;

  static const int formatVersion = 1;
  static const int _maxPresets = 50;
  static const int _maxButtonsPerPreset = 100;
  static const int _maxNameLength = 48;
  static const int _maxLabelLength = 32;

  static const String _errNotObject = 'Config is not a JSON object';
  static const String _errVersion = 'Unsupported config version';
  static const String _errNoPresets = 'Config has no valid presets';

  Map<String, dynamic> toJson() => {
    'version': formatVersion,
    'active': activeId,
    'enabled': enabled,
    'gameMode': gameMode,
    'presets': presets.map((p) => p.toJson()).toList(),
  };

  String encode() => jsonEncode(toJson());

  /// Parses a config saved by this app or supplied by the user.
  ///
  /// External files are untrusted: cap sizes, drop malformed entries and fall
  /// back to the first preset when the active id does not exist. Throws
  /// [FormatException] only when the file cannot be used at all.
  static TouchLayoutConfig decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw const FormatException(_errNotObject);
    final map = Map<String, dynamic>.from(decoded);

    final version = (map['version'] as num?)?.toInt() ?? 1;
    if (version < 1 || version > formatVersion) {
      throw const FormatException(_errVersion);
    }

    final rawPresets = map['presets'];
    if (rawPresets is! List) {
      throw const FormatException(_errNoPresets);
    }
    final presets = <TouchLayoutPreset>[];
    for (final item in rawPresets.take(_maxPresets)) {
      if (item is! Map) continue;
      final preset = TouchLayoutPreset.fromJson(Map<String, dynamic>.from(item));
      if (preset.id.isEmpty || preset.name.isEmpty) continue;
      presets.add(
        preset.copyWith(
          name: _clip(preset.name, _maxNameLength),
          buttons: [
            for (final button in preset.buttons.take(_maxButtonsPerPreset))
              button.copyWith(label: _clip(button.label, _maxLabelLength)),
          ],
        ),
      );
    }
    if (presets.isEmpty) throw const FormatException(_errNoPresets);

    var activeId = (map['active'] ?? '').toString();
    if (!presets.any((p) => p.id == activeId)) activeId = presets.first.id;

    return TouchLayoutConfig(
      presets: presets,
      activeId: activeId,
      enabled: map['enabled'] == true,
      gameMode: map['gameMode'] == true,
    );
  }

  static String _clip(String value, int max) =>
      value.length > max ? value.substring(0, max) : value;
}

/// Id of the preset that ships with the app.
const String defaultTouchLayoutId = 'default';
const String vrchatTouchLayoutId = 'vrchat';

/// The starter layout: a stick plus a few common keys.
List<TouchLayoutPreset> defaultTouchLayoutPresets() => [
      TouchLayoutPreset(
        id: defaultTouchLayoutId,
        name: OsmiumStrings.defaultPreset,
        builtIn: true,
        buttons: [
          TouchButtonSpec(
            id: 'default-stick',
            label: OsmiumStrings.joystick,
            action: TouchButtonAction.joystick,
            stickLabels: touchStickPalette,
            x: 0.22,
            y: 0.72,
            size: 0.26,
          ),
          TouchButtonSpec(
            id: 'default-esc',
            label: 'Esc',
            action: TouchButtonAction.key,
            keyLabel: 'Esc',
            x: 0.86,
            y: 0.80,
            size: 0.13,
          ),
          TouchButtonSpec(
            id: 'default-ctrl-c',
            label: 'Ctrl+C',
            action: TouchButtonAction.combo,
            comboLabels: const ['Ctrl', 'C'],
            x: 0.72,
            y: 0.86,
            size: 0.15,
          ),
        ],
      ),
      _vrchatPreset(),
    ];

TouchLayoutPreset _vrchatPreset() {
  TouchButtonSpec key(
    String id,
    String label,
    String keyLabel,
    double x,
    double y, [
    double size = 0.11,
  ]) =>
      TouchButtonSpec(
        id: 'vr-$id',
        label: label,
        action: TouchButtonAction.key,
        keyLabel: keyLabel,
        x: x,
        y: y,
        size: size,
      );
  return TouchLayoutPreset(
    id: vrchatTouchLayoutId,
    name: OsmiumStrings.vrchatPreset,
    builtIn: true,
    buttons: [
      // Left: movement stick only.
      TouchButtonSpec(
        id: 'vr-move',
        label: OsmiumStrings.joystick,
        action: TouchButtonAction.joystick,
        stickLabels: touchStickPalette,
        sprintShift: true,
        x: 0.11,
        y: 0.78,
        size: 0.30,
      ),
      // Right edge column, below the top-right safety menu.
      key('chatbubble', '气泡', 'Y', 0.93, 0.38, 0.10),
      key('radial', '圆盘', 'R', 0.93, 0.53, 0.10),
      key('mic', '麦', 'V', 0.93, 0.68, 0.10),
      // Top row: menu first, then third-person toggle.
      key('menu', '菜单', 'Esc', 0.35, 0.10, 0.10),
      key('thirdperson', '第三人称', 'F5', 0.50, 0.10, 0.10),
      // Bottom row: movement, left to right.
      key('crouch', '蹲', 'C', 0.38, 0.93, 0.10),
      key('prone', '趴', 'Z', 0.52, 0.93, 0.10),
      key('jump', '跳', 'Space', 0.66, 0.93, 0.11),
    ],
  );
}
