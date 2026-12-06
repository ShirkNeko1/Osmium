import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../core/constants/osmium_strings.dart';
import '../../../core/models/touch_key_layout.dart';
import '../../../core/theme/osmium_motion.dart';
import '../../../core/theme/osmium_theme.dart';
import '../../../services/storage/touch_layout_store.dart';
import 'session_panel_widgets.dart';
import 'session_rail.dart';

/// Result of the key picker: what a new or edited button does.
class TouchBinding {
  const TouchBinding({
    required this.action,
    this.keyLabel = '',
    this.comboLabels = const <String>[],
    this.mouseButton = 0,
    this.stickLabels = const <String>[],
  });

  final TouchButtonAction action;
  final String keyLabel;
  final List<String> comboLabels;
  final int mouseButton;
  final List<String> stickLabels;

  String get label {
    switch (action) {
      case TouchButtonAction.key:
        return keyLabel;
      case TouchButtonAction.combo:
        return comboLabels.join('+');
      case TouchButtonAction.mouse:
        return mouseButton == 1
            ? OsmiumStrings.shortMouseLeft
            : mouseButton == 2
            ? OsmiumStrings.shortMouseMiddle
            : OsmiumStrings.shortMouseRight;
      case TouchButtonAction.joystick:
        return OsmiumStrings.joystick;
    }
  }
}

/// Editor for the virtual touch buttons (#11).
///
/// It manages the presets, the bindings, the size and the opacity of every
/// button. Position is edited by dragging the button on the picture.
///
/// The panel is a sibling of the control panel: it stays mounted and slides
/// out of the rail edge, so the rail's 键位 button toggles it instead of a
/// close icon inside the panel. Tapping empty picture also closes it (see
/// [TouchKeyOverlay]).
class TouchLayoutEditorSheet extends StatefulWidget {
  const TouchLayoutEditorSheet({
    super.key,
    required this.presets,
    required this.activeId,
    required this.editing,
    required this.enabled,
    required this.gameMode,
    required this.onChanged,
    required this.onEditingChanged,
    required this.onEnabledChanged,
    required this.onGameModeChanged,
    required this.onClose,
    this.visible = true,
    this.focusButtonId,
    this.onApply,
  });

  final List<TouchLayoutPreset> presets;
  final String activeId;
  final bool editing;

  /// Whether the buttons are drawn on the remote picture.
  final bool enabled;

  /// Right finger turns the view by dragging and clicks by tapping.
  final bool gameMode;
  final void Function(List<TouchLayoutPreset> presets, String activeId) onChanged;
  final ValueChanged<bool> onEditingChanged;
  final ValueChanged<bool> onEnabledChanged;
  final ValueChanged<bool> onGameModeChanged;
  final VoidCallback onClose;

  /// False keeps the panel mounted only to animate it away.
  final bool visible;

  /// Set by the page when a button is long-pressed while this editor is open;
  /// the editor then shows its detail (level-2) view for that button.
  final String? focusButtonId;

  /// Commits the staged drag positions; used by the drag toggle's second tap.
  /// The commit control itself lives in the rail, where it cannot cover the
  /// buttons being placed.
  final VoidCallback? onApply;

  @override
  State<TouchLayoutEditorSheet> createState() => _TouchLayoutEditorSheetState();
}

class _TouchLayoutEditorSheetState extends State<TouchLayoutEditorSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _slide;
  int _counter = 0;

  /// Non-null while the level-2 single-button view is shown.
  String? _detailButtonId;

  // The panel outlives the page's open/close flag, so every switch is kept in
  // local state instead of widget.* or it would snap back on the next build.
  late bool _enabled = widget.enabled;
  late bool _gameMode = widget.gameMode;
  late List<TouchLayoutPreset> _presets = List.of(widget.presets);
  late String _activeId = widget.activeId;

  /// Feedback shown inside the panel; a SnackBar would be hidden behind it.
  String? _notice;

  @override
  void initState() {
    super.initState();
    _slide = AnimationController(
      vsync: this,
      duration: OsmiumMotion.pagePush,
      reverseDuration: OsmiumMotion.pagePop,
      value: widget.visible ? 1 : 0,
    );
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant TouchLayoutEditorSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      if (widget.visible) {
        // A fresh opening always starts on the preset list, without leftovers,
        // and takes the page's copy of the layout: the panel was closed while
        // the buttons may have been dragged or resized on the picture.
        _notice = null;
        _detailButtonId = null;
        _presets = List.of(widget.presets);
        _activeId = widget.activeId;
        _enabled = widget.enabled;
        _gameMode = widget.gameMode;
        if (OsmiumMotion.reduced(context)) {
          _slide.value = 1;
        } else {
          _slide.forward();
        }
      } else if (OsmiumMotion.reduced(context)) {
        _slide.value = 0;
      } else {
        _slide.reverse();
      }
    }
    if (oldWidget.enabled != widget.enabled) _enabled = widget.enabled;
    if (oldWidget.gameMode != widget.gameMode) _gameMode = widget.gameMode;
    if (!_samePresets(oldWidget.presets, widget.presets)) {
      _presets = List.of(widget.presets);
    }
    if (oldWidget.activeId != widget.activeId) _activeId = widget.activeId;
    if (widget.focusButtonId != null &&
        widget.focusButtonId != oldWidget.focusButtonId &&
        !_active.builtIn) {
      setState(() => _detailButtonId = widget.focusButtonId);
    }
  }

  static bool _samePresets(List<TouchLayoutPreset> a, List<TouchLayoutPreset> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id ||
          a[i].name != b[i].name ||
          a[i].buttons.length != b[i].buttons.length) {
        return false;
      }
    }
    return true;
  }

  TouchLayoutPreset get _active {
    for (final preset in _presets) {
      if (preset.id == _activeId) return preset;
    }
    return _presets.isEmpty
        ? TouchLayoutPreset(id: 'default', name: OsmiumStrings.defaultPreset)
        : _presets.first;
  }

  void _emit(List<TouchLayoutPreset> presets, String activeId) {
    setState(() {
      _presets = List.of(presets);
      _activeId = activeId;
    });
    widget.onChanged(presets, activeId);
  }

  Future<void> _addButton() async {
    final binding = await showModalBottomSheet<TouchBinding>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _KeyPickerSheet(),
    );
    if (binding == null || !mounted) return;

    _counter++;
    final button = TouchButtonSpec(
      id: 'btn-${DateTime.now().microsecondsSinceEpoch}',
      label: binding.label,
      action: binding.action,
      keyLabel: binding.keyLabel,
      comboLabels: binding.comboLabels,
      mouseButton: binding.mouseButton,
      stickLabels: binding.stickLabels,
      // Spread new buttons over a grid so they never stack in one spot.
      x: 0.28 + (_counter % 5) * 0.11,
      y: 0.32 + ((_counter ~/ 5) % 5) * 0.11,
      size: binding.action == TouchButtonAction.joystick ? 0.24 : 0.13,
    );
    final presets = _presets
        .map((p) => p.id == _active.id
            ? p.copyWith(buttons: [...p.buttons, button])
            : p)
        .toList();
    _emit(presets, _activeId);
    // Enter edit mode so the new button can be dragged into place at once.
    widget.onEditingChanged(true);
    _showNotice(OsmiumStrings.placementHint);
  }

  Future<void> _changeBinding(
    TouchButtonSpec current,
    ValueChanged<TouchButtonSpec> apply,
  ) async {
    final binding = await showModalBottomSheet<TouchBinding>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _KeyPickerSheet(),
    );
    if (binding == null || !mounted) return;
    apply(
      current.copyWith(
        label: binding.label,
        action: binding.action,
        keyLabel: binding.keyLabel,
        comboLabels: binding.comboLabels,
        mouseButton: binding.mouseButton,
        stickLabels: binding.stickLabels,
        size: binding.action == TouchButtonAction.joystick && current.size < 0.20
            ? 0.20
            : current.size,
      ),
    );
  }

  void _removeButton(String buttonId) {
    final presets = _presets
        .map((p) => p.id == _active.id
            ? p.copyWith(
                buttons: p.buttons.where((b) => b.id != buttonId).toList(),
              )
            : p)
        .toList();
    _emit(presets, _activeId);
  }

  void _updateButton(TouchButtonSpec updated) {
    final presets = _presets
        .map((p) => p.id == _active.id
            ? p.copyWith(
                buttons: p.buttons
                    .map((b) => b.id == updated.id ? updated : b)
                    .toList(),
              )
            : p)
        .toList();
    _emit(presets, _activeId);
  }

  Future<void> _createPreset() async {
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => _NameDialog(
        initial: '${OsmiumStrings.presetNumberPrefix}${_presets.length + 1}',
      ),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    final preset = TouchLayoutPreset(
      id: 'preset-${DateTime.now().microsecondsSinceEpoch}',
      name: name.trim(),
    );
    _emit([..._presets, preset], preset.id);
  }

  Future<void> _copyPreset() async {
    final source = _active;
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => _NameDialog(initial: '${source.name} 副本'),
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    final copy = TouchLayoutPreset(
      id: 'preset-${DateTime.now().microsecondsSinceEpoch}',
      name: name.trim(),
      buttons: [
        for (final b in source.buttons)
          b.copyWith(id: 'btn-${DateTime.now().microsecondsSinceEpoch}-${b.id}'),
      ],
    );
    _emit([..._presets, copy], copy.id);
  }

  void _deletePreset() {
    if (_active.builtIn || _presets.length <= 1) return;
    final presets = _presets.where((p) => p.id != _activeId).toList();
    _emit(presets, presets.first.id);
  }

  void _showNotice(String message) {
    if (!mounted) return;
    setState(() => _notice = message);
  }

  /// Writes every preset plus the current switches to a local JSON file.
  Future<void> _exportConfig() async {
    final config = TouchLayoutConfig(
      presets: _presets,
      activeId: _activeId,
      enabled: _enabled,
      gameMode: _gameMode,
    );
    try {
      final path = await FilePicker.platform.saveFile(
        dialogTitle: OsmiumStrings.exportDialogTitle,
        fileName: OsmiumStrings.configFileName,
        type: FileType.custom,
        allowedExtensions: const ['json'],
        bytes: utf8.encode(config.encode()),
      );
      if (path != null) _showNotice(OsmiumStrings.exportSuccess);
    } catch (_) {
      _showNotice(OsmiumStrings.exportFailed);
    }
  }

  /// Restores presets and switches from a JSON file exported by this app.
  Future<void> _importConfig() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: OsmiumStrings.importDialogTitle,
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    final path = result?.files.firstOrNull?.path;
    if (path == null) return;
    try {
      final config = TouchLayoutConfig.decode(await File(path).readAsString());
      if (!mounted) return;
      // Built-in presets always stay available and undeletable, even if the
      // imported file omitted them.
      final imported = List<TouchLayoutPreset>.of(config.presets);
      for (final builtIn in defaultTouchLayoutPresets()) {
        if (!imported.any((p) => p.id == builtIn.id)) {
          imported.add(builtIn);
        }
      }
      var activeId = config.activeId;
      if (!imported.any((p) => p.id == activeId)) {
        activeId = imported.first.id;
      }
      setState(() {
        _presets = imported;
        _activeId = activeId;
        _enabled = config.enabled;
        _gameMode = config.gameMode;
        _notice = OsmiumStrings.importSuccess;
      });
      widget.onChanged(imported, activeId);
      if (config.enabled != widget.enabled) {
        widget.onEnabledChanged(config.enabled);
      }
      if (config.gameMode != widget.gameMode) {
        widget.onGameModeChanged(config.gameMode);
      }
    } catch (_) {
      _showNotice(OsmiumStrings.importFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final isLandscape = size.width > size.height;
    // The rail is always docked while the editor is open, so the panel parks
    // flush against its inner edge and needs no other gap.
    final railInset = isLandscape
        ? SessionRail.landscapeWidth + pad.right
        : SessionRail.portraitHeight + pad.bottom;
    final panelWidth = math.min(
      348.0,
      math.max(240.0, size.width - railInset - 40),
    );
    final portraitMaxHeight = math.min(
      size.height * 0.72,
      math.max(200.0, size.height - railInset - pad.top - 16),
    );
    final extent = isLandscape ? panelWidth : portraitMaxHeight;

    return AnimatedBuilder(
      animation: _slide,
      builder: (context, child) {
        final t = _slide.value.clamp(0.0, 1.0);
        if (t <= 0) return const SizedBox.shrink();
        final curve = _slide.status == AnimationStatus.reverse
            ? OsmiumMotion.exitCurve
            : OsmiumMotion.pushCurve;
        final eased = curve.transform(t).clamp(0.0, 1.0);
        final travel = (1 - eased) * extent;
        return IgnorePointer(
          ignoring: t < 0.02,
          child: Padding(
            padding: EdgeInsets.only(
              right: isLandscape ? railInset : 0,
              bottom: isLandscape ? 0 : railInset,
            ),
            child: ClipRect(
              child: Align(
                alignment: isLandscape
                    ? Alignment.centerRight
                    : Alignment.bottomCenter,
                child: Transform.translate(
                  offset: isLandscape ? Offset(travel, 0) : Offset(0, travel),
                  child: SizedBox(
                    width: isLandscape ? panelWidth : double.infinity,
                    height: isLandscape ? double.infinity : null,
                    child: ConstrainedBox(
                      constraints: isLandscape
                          ? const BoxConstraints.expand()
                          : BoxConstraints(maxHeight: portraitMaxHeight),
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      child: SessionDarkTheme(
        // The panel is a sibling of the session view, not a child of it, so it
        // needs the dark Miuix theme itself for the sliders and switches.
        child: SessionPanelShell(
          docked: true,
          isLandscape: isLandscape,
          child: _detailButtonId != null
              ? _buildDetail(isLandscape, pad)
              : _buildMain(isLandscape, pad),
        ),
      ),
    );
  }

  Widget _buildMain(bool isLandscape, EdgeInsets pad) {
    final preset = _active;
    return Padding(
      padding: EdgeInsets.fromLTRB(14, isLandscape ? pad.top + 14 : 8, 14, 0),
      child: Column(
        mainAxisSize: isLandscape ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!isLandscape) ...[
            _grabber(),
            const SizedBox(height: 12),
          ],
          _buildHeader(preset),
          const SizedBox(height: 14),
          _buildQuickTiles(preset),
          const SizedBox(height: 12),
          Container(height: 0.75, color: OsmiumColors.sessionGlassHairline),
          if (isLandscape)
            Expanded(child: _buildScroll(preset, isLandscape, pad))
          else
            Flexible(child: _buildScroll(preset, isLandscape, pad)),
        ],
      ),
    );
  }

  Widget _grabber() {
    return Center(
      child: Container(
        width: 32,
        height: 4,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.24),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  Widget _buildHeader(TouchLayoutPreset preset) {
    return Row(
      children: [
        Expanded(
          child: Text(
            OsmiumStrings.touchLayoutTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: OsmiumTheme.fontFamily,
              fontSize: 20,
              fontWeight: FontWeight.w700,
              height: 1.25,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: OsmiumColors.accentOnGlass.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: OsmiumColors.accentOnGlass.withValues(alpha: 0.28),
              width: 0.75,
            ),
          ),
          child: Text(
            '${preset.buttons.length} 按键',
            style: TextStyle(
              fontFamily: OsmiumTheme.fontFamily,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: OsmiumColors.accentOnGlass,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildQuickTiles(TouchLayoutPreset preset) {
    final deletable = !preset.builtIn && _presets.length > 1;
    final tiles = [
      SessionQuickTile(
        icon: _enabled ? Icons.visibility_rounded : Icons.visibility_off_rounded,
        label: OsmiumStrings.showButtons,
        compact: true,
        active: _enabled,
        onTap: () {
          setState(() => _enabled = !_enabled);
          widget.onEnabledChanged(_enabled);
        },
      ),
      SessionQuickTile(
        icon: Icons.open_with_rounded,
        label: OsmiumStrings.dragLayout,
        compact: true,
        active: widget.editing,
        onTap: () {
          if (widget.editing) {
            // Second tap commits what was dragged and leaves edit mode.
            widget.onApply?.call();
          } else {
            widget.onEditingChanged(true);
          }
          widget.onClose();
        },
      ),
      SessionQuickTile(
        icon: Icons.add_rounded,
        label: OsmiumStrings.newPreset,
        compact: true,
        onTap: _createPreset,
      ),
      SessionQuickTile(
        icon: Icons.copy_all_rounded,
        label: OsmiumStrings.copyPresetShort,
        compact: true,
        onTap: _copyPreset,
      ),
      SessionQuickTile(
        icon: Icons.delete_outline_rounded,
        label: OsmiumStrings.deletePresetShort,
        compact: true,
        danger: true,
        onTap: deletable ? _deletePreset : null,
      ),
    ];
    return Row(
      children: [
        for (var i = 0; i < tiles.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: tiles[i]),
        ],
      ],
    );
  }

  Widget _buildScroll(
    TouchLayoutPreset preset,
    bool isLandscape,
    EdgeInsets pad,
  ) {
    return SingleChildScrollView(
      padding: EdgeInsets.only(
        top: 10,
        bottom: (isLandscape ? pad.bottom : 0) + 14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SessionSectionTitle('方案', first: true),
          SessionGroup(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: _buildPresetRow(),
              ),
              if (preset.builtIn)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    OsmiumStrings.builtInPresetNotice,
                    style: TextStyle(
                      fontFamily: OsmiumTheme.fontFamily,
                      fontSize: 11,
                      height: 1.4,
                      color: Colors.white.withValues(alpha: 0.45),
                    ),
                  ),
                ),
            ],
          ),
          const SessionSectionTitle('当前按键'),
          SessionGroup(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            children: [
              for (final button in preset.buttons)
                _buildButtonCard(button, preset.builtIn),
              if (preset.buttons.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 12, 4, 22),
                  child: Text(
                    OsmiumStrings.emptyPreset,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: OsmiumTheme.fontFamily,
                      fontSize: 11.5,
                      height: 1.5,
                      color: Colors.white.withValues(alpha: 0.45),
                    ),
                  ),
                ),
            ],
          ),
          const SessionSectionTitle('编辑'),
          SessionGroup(
            padding: const EdgeInsets.all(8),
            children: [
              if (preset.builtIn)
                SessionGroupButton(
                  icon: Icons.copy_all_rounded,
                  label: OsmiumStrings.copyPreset,
                  onTap: _copyPreset,
                )
              else
                Row(
                  children: [
                    Expanded(
                      child: SessionGroupButton(
                        icon: Icons.add_rounded,
                        label: OsmiumStrings.addButton,
                        onTap: _addButton,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SessionGroupButton(
                        icon: Icons.open_with_rounded,
                        label: OsmiumStrings.editPictureButtons,
                        onTap: () {
                          widget.onEditingChanged(true);
                          widget.onClose();
                        },
                      ),
                    ),
                  ],
                ),
            ],
          ),
          const SessionSectionTitle('配置'),
          SessionGroup(
            padding: const EdgeInsets.all(8),
            children: [
              Row(
                children: [
                  Expanded(
                    child: SessionGroupButton(
                      icon: Icons.save_outlined,
                      label: OsmiumStrings.exportConfig,
                      onTap: _exportConfig,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SessionGroupButton(
                      icon: Icons.folder_open_outlined,
                      label: OsmiumStrings.importConfig,
                      onTap: _importConfig,
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (_notice != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                _notice!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: OsmiumTheme.fontFamily,
                  fontSize: 11.5,
                  color: OsmiumColors.accentOnGlass,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPresetRow() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < _presets.length; i++)
            Padding(
              padding: EdgeInsets.only(
                right: i == _presets.length - 1 ? 0.0 : 6.0,
              ),
              child: _PresetPill(
                label: _presets[i].name,
                selected: _presets[i].id == _activeId,
                onTap: () => _emit(_presets, _presets[i].id),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildButtonCard(TouchButtonSpec button, bool readOnly) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 10, 6, 2),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: OsmiumColors.sessionGlassHairline,
          width: 0.75,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: OsmiumColors.accentOnGlass.withValues(alpha: 0.16),
                  border: Border.all(
                    color: OsmiumColors.accentOnGlass.withValues(alpha: 0.34),
                    width: 0.75,
                  ),
                ),
                alignment: Alignment.center,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Text(
                      button.label,
                      maxLines: 1,
                      style: const TextStyle(
                        fontFamily: OsmiumTheme.fontFamily,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      button.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: OsmiumTheme.fontFamily,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      describeTouchButton(button),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: OsmiumTheme.fontFamily,
                        fontSize: 11.5,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
                    ),
                  ],
                ),
              ),
              SessionIconButton(size: 30, iconSize: 17, 
                icon: Icons.delete_outline_rounded,
                onTap: readOnly ? null : () => _removeButton(button.id),
              ),
            ],
          ),
          SessionSliderRow(
            label: OsmiumStrings.size,
            valueText: '${(button.size * 100).round()}%',
            value: button.size.clamp(0.06, 0.34).toDouble(),
            min: 0.06,
            max: 0.34,
            enabled: !readOnly,
            onChanged: (v) => _updateButton(button.copyWith(size: v)),
          ),
          SessionSliderRow(
            label: OsmiumStrings.opacity,
            valueText: '${(button.opacity * 100).round()}%',
            value: button.opacity.clamp(0.2, 1.0).toDouble(),
            min: 0.2,
            max: 1.0,
            enabled: !readOnly,
            onChanged: (v) => _updateButton(button.copyWith(opacity: v)),
          ),
        ],
      ),
    );
  }

  Widget _buildDetail(bool isLandscape, EdgeInsets pad) {
    final id = _detailButtonId!;
    TouchButtonSpec? found;
    for (final b in _active.buttons) {
      if (b.id == id) {
        found = b;
        break;
      }
    }
    if (found == null) {
      // The button was removed elsewhere; go back to the main view.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _detailButtonId != null) {
          setState(() => _detailButtonId = null);
        }
      });
      return _buildMain(isLandscape, pad);
    }
    final current = found;

    void apply(TouchButtonSpec next) {
      final presets = _presets
          .map(
            (p) => p.id == _activeId
                ? p.copyWith(
                    buttons: p.buttons
                        .map((b) => b.id == next.id ? next : b)
                        .toList(),
                  )
                : p,
          )
          .toList();
      _emit(presets, _activeId);
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(14, isLandscape ? pad.top + 14 : 8, 14, 0),
      child: Column(
        mainAxisSize: isLandscape ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!isLandscape) ...[
            _grabber(),
            const SizedBox(height: 12),
          ],
          Row(
            children: [
              SessionIconButton(size: 30, iconSize: 17, 
                icon: Icons.arrow_back_rounded,
                onTap: () => setState(() => _detailButtonId = null),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  OsmiumStrings.editButton,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: OsmiumTheme.fontFamily,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            describeTouchButton(current),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: OsmiumTheme.fontFamily,
              fontSize: 12.5,
              color: Colors.white.withValues(alpha: 0.6),
            ),
          ),
          const SizedBox(height: 12),
          Container(height: 0.75, color: OsmiumColors.sessionGlassHairline),
          if (isLandscape)
            Expanded(child: _buildDetailScroll(current, apply, isLandscape, pad))
          else
            Flexible(
              child: _buildDetailScroll(current, apply, isLandscape, pad),
            ),
        ],
      ),
    );
  }

  Widget _buildDetailScroll(
    TouchButtonSpec current,
    ValueChanged<TouchButtonSpec> apply,
    bool isLandscape,
    EdgeInsets pad,
  ) {
    return SingleChildScrollView(
      padding: EdgeInsets.only(
        top: 10,
        bottom: (isLandscape ? pad.bottom : 0) + 14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SessionGroup(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: SessionGroupButton(
                  icon: Icons.keyboard_outlined,
                  label: OsmiumStrings.changeBinding,
                  onTap: () => _changeBinding(current, apply),
                ),
              ),
              if (current.action == TouchButtonAction.joystick) ...[
                SessionToggleRow(
                  label: OsmiumStrings.sprintShift,
                  value: current.sprintShift,
                  onChanged: (v) => apply(current.copyWith(sprintShift: v)),
                ),
                SessionToggleRow(
                  label: OsmiumStrings.stickAsWheel,
                  value: current.stickAsWheel,
                  onChanged: (v) => apply(current.copyWith(stickAsWheel: v)),
                ),
                const SizedBox(height: 6),
              ],
            ],
          ),
          const SessionSectionTitle('删除'),
          SessionGroup(
            padding: const EdgeInsets.all(8),
            children: [
              SessionGroupButton(
                icon: Icons.delete_outline_rounded,
                label: OsmiumStrings.deleteButton,
                danger: true,
                onTap: () {
                  _removeButton(current.id);
                  setState(() => _detailButtonId = null);
                },
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              OsmiumStrings.dragToReposition,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: OsmiumTheme.fontFamily,
                fontSize: 11,
                color: Colors.white.withValues(alpha: 0.42),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One preset in the horizontal selector, with the blue accent of the session
/// panel for the active one.
class _PresetPill extends StatelessWidget {
  const _PresetPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (selected) return;
        OsmiumHaptics.selection();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: selected
              ? OsmiumColors.accentOnGlass.withValues(alpha: 0.2)
              : Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: selected
                ? OsmiumColors.accentOnGlass.withValues(alpha: 0.5)
                : OsmiumColors.sessionGlassHairline,
            width: 0.75,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected) ...[
              const Icon(
                Icons.check_rounded,
                size: 14,
                color: OsmiumColors.accentOnGlass,
              ),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontFamily: OsmiumTheme.fontFamily,
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected
                    ? Colors.white
                    : Colors.white.withValues(alpha: 0.66),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.initial});

  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SessionDarkTheme(
      child: AlertDialog(
        title: Text(OsmiumStrings.presetName),
        content: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(labelText: OsmiumStrings.name),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(OsmiumStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_controller.text),
            child: Text(OsmiumStrings.confirm),
          ),
        ],
      ),
    );
  }
}

/// QWERTY-inspired rows for the picker, sized like a phone soft keyboard.
const List<List<String>> _keyboardRows = <List<String>>[
  ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'],
  ['Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P'],
  ['A', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L'],
  ['Z', 'X', 'C', 'V', 'B', 'N', 'M'],
  ['F1', 'F2', 'F3', 'F4', 'F5', 'F6'],
  ['F7', 'F8', 'F9', 'F10', 'F11', 'F12'],
  ['Space', 'Esc', 'Enter', 'Tab', 'Backspace'],
  ['Delete', 'Up', 'Down', 'Left', 'Right'],
];

/// Picks what a button does: one key, a combination, a mouse button or a stick.
class _KeyPickerSheet extends StatefulWidget {
  const _KeyPickerSheet();

  @override
  State<_KeyPickerSheet> createState() => _KeyPickerSheetState();
}

class _KeyPickerSheetState extends State<_KeyPickerSheet> {
  final Set<String> _modifiers = <String>{};

  @override
  Widget build(BuildContext context) {
    final colors = OsmiumTheme.darkColors();
    return SessionDarkTheme(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.72,
        ),
        child: Container(
          decoration: const BoxDecoration(
            color: Color(0xEE151A24),
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            border: Border(
              top: BorderSide(
                color: OsmiumColors.sessionGlassBorder,
                width: 0.8,
              ),
            ),
          ),
          // A TabBar without a controller renders an empty strip in release
          // builds (the assertion is compiled out), which is why "add button"
          // looked like an empty sheet.
          child: DefaultTabController(
            length: 4,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      OsmiumStrings.pickKey,
                      style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TabBar(
                      tabs: [
                        Tab(text: OsmiumStrings.singleKey),
                        Tab(text: OsmiumStrings.comboKey),
                        Tab(text: OsmiumStrings.mouse),
                        Tab(text: OsmiumStrings.joystick),
                      ],
                    ),
                    Flexible(
                      child: TabBarView(
                        children: [
                          _keyGrid(),
                          _comboGrid(),
                          _mouseGrid(),
                          _stickGrid(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Rows mirror a soft keyboard: ten compact keys per row, shorter rows
  /// centred by indentation instead of being stretched to full width.
  Widget _keyGrid({void Function(String label)? onKey}) {
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.only(top: 10),
      children: [
        for (final row in _keyboardRows)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: row.length < 10 ? 14 : 0,
              vertical: 1,
            ),
            child: Row(
              children: [
                for (final label in row)
                  Expanded(
                    child: _KeyChip(
                      label: label,
                      onTap: () {
                        final picked = onKey;
                        if (picked != null) {
                          picked(label);
                        } else {
                          Navigator.of(context).pop(
                            TouchBinding(
                              action: TouchButtonAction.key,
                              keyLabel: label,
                            ),
                          );
                        }
                      },
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _comboGrid() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 6,
          children: [
            for (final modifier in touchModifierPalette)
              FilterChip(
                label: Text(modifier),
                selected: _modifiers.contains(modifier),
                onSelected: (selected) {
                  setState(() {
                    if (selected) {
                      _modifiers.add(modifier);
                    } else {
                      _modifiers.remove(modifier);
                    }
                  });
                },
              ),
          ],
        ),
        const SizedBox(height: 8),
        Flexible(
          child: _keyGrid(
            onKey: (label) {
              Navigator.of(context).pop(
                TouchBinding(
                  action: TouchButtonAction.combo,
                  comboLabels: <String>[..._modifiers, label],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _mouseGrid() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final entry in const [
          (1, OsmiumStrings.mouseLeft),
          (2, OsmiumStrings.mouseMiddle),
          (3, OsmiumStrings.mouseRight),
        ])
          ListTile(
            leading: const Icon(Icons.mouse),
            title: Text(entry.$2),
            onTap: () => Navigator.of(context).pop(
              TouchBinding(
                action: TouchButtonAction.mouse,
                mouseButton: entry.$1,
              ),
            ),
          ),
      ],
    );
  }

  Widget _stickGrid() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final set in const [
          ['W', 'A', 'S', 'D'],
          ['Up', 'Left', 'Down', 'Right'],
        ])
          ListTile(
            leading: const Icon(Icons.gamepad),
            title: Text(set.join(' / ')),
            onTap: () => Navigator.of(context).pop(
              TouchBinding(
                action: TouchButtonAction.joystick,
                stickLabels: set,
              ),
            ),
          ),
      ],
    );
  }
}

/// One key in the picker grid.
class _KeyChip extends StatelessWidget {
  const _KeyChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1.5, vertical: 2),
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
          minimumSize: const Size(0, 34),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: const TextStyle(fontSize: 11),
        ),
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }
}
