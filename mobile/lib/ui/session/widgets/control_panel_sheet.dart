import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../../core/constants/osmium_constants.dart';
import '../../../core/constants/osmium_strings.dart';
import '../../../core/models/host_status.dart';
import '../../../core/models/osmium_settings.dart';
import '../../../core/theme/osmium_motion.dart';
import '../../../core/theme/osmium_theme.dart';
import '../../../services/session/aux_channel.dart';
import '../../../services/session/remote_session_controller.dart';
import 'session_panel_widgets.dart';
import 'session_signals.dart';
import 'virtual_keyboard_overlay.dart';

/// Frosted session secondary menu docked flush against the [SessionRail].
/// Slides out from the right rail in landscape and up from the bottom rail in portrait.
class ControlPanelSheet extends StatefulWidget {
  static const Key surfaceKey = ValueKey('control-panel-surface');

  const ControlPanelSheet({
    super.key,
    required this.controller,
    required this.signals,
    required this.settings,
    required this.onSettingsChanged,
    required this.onOpenKeyboard,
    required this.onClose,
    required this.onDisconnect,
    this.onOpenChat,
    this.onOpenPortMapping,
    this.chatUnreadCount = 0,
    this.chatSupported = true,
    this.railInset = 0,
    this.visible = true,
  });

  final RemoteSessionController controller;
  final SessionSignals signals;

  /// Thickness occupied by the adjacent docked [SessionRail] along its edge
  /// (width in landscape, height in portrait, including safe-area inset).
  final double railInset;

  /// Kept mounted while false so the sheet can spring away instead of vanishing.
  final bool visible;
  final OsmiumSettings settings;
  final ValueChanged<OsmiumSettings> onSettingsChanged;
  final ValueChanged<KeyboardOverlayMode> onOpenKeyboard;
  final VoidCallback onClose;
  final VoidCallback onDisconnect;
  final VoidCallback? onOpenChat;

  /// Switches to the port mapping page, which is another second-level page of
  /// this panel rather than a modal sheet.
  final VoidCallback? onOpenPortMapping;
  final int chatUnreadCount;
  final bool chatSupported;

  @override
  State<ControlPanelSheet> createState() => _ControlPanelSheetState();
}

class _ControlPanelSheetState extends State<ControlPanelSheet>
    with TickerProviderStateMixin {
  late final AnimationController _slide;
  late final AnimationController _dragSpring;
  double _dragExtent = 0;

  /// A restart or shutdown waiting to be confirmed.
  _PendingPower? _confirm;

  /// Set by a long press on the 声音 tile; the level strip then sits under the
  /// tiles until it is long-pressed again or the panel closes.
  bool _volumeOpen = false;

  @override
  void initState() {
    super.initState();
    _slide =
        AnimationController(
          vsync: this,
          duration: OsmiumMotion.pagePush,
          reverseDuration: OsmiumMotion.pagePop,
          value: widget.visible ? 1 : 0,
        )..addStatusListener((status) {
          if (status == AnimationStatus.dismissed &&
              mounted &&
              _dragExtent > 0) {
            setState(() => _dragExtent = 0);
          }
        });
    _dragSpring = AnimationController.unbounded(vsync: this, value: 0)
      ..addListener(() {
        if (mounted) setState(() => _dragExtent = _dragSpring.value);
      });
  }

  @override
  void didUpdateWidget(covariant ControlPanelSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    _confirm = null;
    _volumeOpen = false;
    if (widget.visible) {
      // Reopening: drop any leftover drag offset and come back up.
      _dragSpring.stop();
      setState(() => _dragExtent = 0);
      if (OsmiumMotion.reduced(context)) {
        _slide.value = 1;
      } else {
        _slide.forward();
      }
    } else if (OsmiumMotion.reduced(context)) {
      setState(() => _dragExtent = 0);
      _slide.value = 0;
    } else {
      // Keep the drag offset so a drag-dismiss continues downwards smoothly.
      _slide.reverse();
    }
  }

  @override
  void dispose() {
    _slide.dispose();
    _dragSpring.dispose();
    super.dispose();
  }

  double _panelWidth(Size size) =>
      math.min(348.0, math.max(240.0, size.width - widget.railInset - 40));

  double _portraitMaxHeight(Size size, EdgeInsets pad) => math.min(
    size.height * 0.72,
    math.max(200.0, size.height - widget.railInset - pad.top - 16),
  );

  double get _dismissExtent {
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    return size.width > size.height
        ? _panelWidth(size)
        : _portraitMaxHeight(size, pad);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    final delta = details.primaryDelta ?? 0;
    // Only the dismiss direction resists; the other way is rubber-banded.
    setState(() {
      _dragExtent = _dragExtent + delta > 0 ? _dragExtent + delta : 0;
    });
  }

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (_dragExtent > _dismissExtent * 0.24 || velocity > 700) {
      widget.onClose();
      return;
    }
    if (OsmiumMotion.reduced(context)) {
      setState(() => _dragExtent = 0);
      return;
    }
    _dragSpring.animateWith(
      SpringSimulation(OsmiumMotion.sheetExit, _dragExtent, 0, velocity * 0.35),
    );
  }

  Future<void> _pickAndSendFile() async {
    final result = await FilePicker.platform.pickFiles();
    final path = result?.files.single.path;
    if (path == null || path.isEmpty) return;
    await widget.controller.sendFile(File(path));
    if (mounted) widget.onClose();
  }

  void _openPortMapping() {
    // The page replaces this panel instead of stacking a modal over it.
    widget.onClose();
    widget.onOpenPortMapping?.call();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final isLandscape = size.width > size.height;
    final panelWidth = _panelWidth(size);
    final portraitMaxHeight = _portraitMaxHeight(size, pad);
    final extent = isLandscape ? panelWidth : portraitMaxHeight;

    return AnimatedBuilder(
      animation: Listenable.merge([_slide, _dragSpring]),
      builder: (context, child) {
        final t = _slide.value.clamp(0.0, 1.0);
        if (t == 0 && _dragExtent <= 0) return const SizedBox.shrink();
        final curve = _slide.status == AnimationStatus.reverse
            ? OsmiumMotion.exitCurve
            : OsmiumMotion.pushCurve;
        final eased = curve.transform(t).clamp(0.0, 1.0);
        final offset = (1 - eased) * extent;
        final dx = isLandscape ? offset + _dragExtent : 0.0;
        final dy = isLandscape ? 0.0 : offset + _dragExtent;
        return IgnorePointer(
          ignoring: t < 0.02 && _dragExtent <= 0,
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onClose,
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: 0.36 * eased),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: isLandscape ? widget.railInset : 0,
                bottom: isLandscape ? 0 : widget.railInset,
                child: ClipRect(
                  child: Align(
                    alignment: isLandscape
                        ? Alignment.centerRight
                        : Alignment.bottomCenter,
                    child: Transform.translate(
                      offset: Offset(dx, dy),
                      child: GestureDetector(
                        onTap: () {},
                        onHorizontalDragUpdate: isLandscape
                            ? _onDragUpdate
                            : null,
                        onHorizontalDragEnd: isLandscape ? _onDragEnd : null,
                        onVerticalDragUpdate: isLandscape
                            ? null
                            : _onDragUpdate,
                        onVerticalDragEnd: isLandscape ? null : _onDragEnd,
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
              AnimatedSwitcher(
                duration: OsmiumMotion.durationOr(context, OsmiumMotion.small),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.94, end: 1).animate(animation),
                    child: child,
                  ),
                ),
                child: switch (_confirm) {
                  null => const SizedBox.shrink(),
                  final pending => _PowerConfirm(
                    key: ValueKey(pending),
                    pending: pending,
                    hostName: widget.signals.hostName.value,
                    onCancel: () => setState(() => _confirm = null),
                    onConfirm: () {
                      if (_confirm != pending) return;
                      OsmiumHaptics.confirm();
                      widget.controller.sendSystemAction(pending.code);
                      setState(() => _confirm = null);
                      widget.onClose();
                    },
                  ),
                },
              ),
            ],
          ),
        );
      },
      child: ListenableBuilder(
        listenable: widget.signals.revision,
        builder: (context, _) {
          final scrollView = SingleChildScrollView(
            padding: EdgeInsets.only(
              top: 10,
              bottom: (isLandscape ? pad.bottom : 0) + 14,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SessionSectionTitle('操作', first: true),
                _buildControlGroup(),
                const SessionSectionTitle('显示'),
                _buildDisplayGroup(),
                const SessionSectionTitle('声音与传输'),
                _buildAudioTransferGroup(),
                const SessionSectionTitle('系统'),
                _buildSystemGroup(),
              ],
            ),
          );

          return SizedBox(
            width: isLandscape ? panelWidth : double.infinity,
            height: isLandscape ? double.infinity : null,
            child: ConstrainedBox(
              constraints: isLandscape
                  ? const BoxConstraints.expand()
                  : BoxConstraints(maxHeight: portraitMaxHeight),
              child: SessionPanelShell(
                surfaceKey: ControlPanelSheet.surfaceKey,
                docked: true,
                isLandscape: isLandscape,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    14,
                    isLandscape ? pad.top + 14 : 8,
                    14,
                    0,
                  ),
                  child: Column(
                    mainAxisSize: isLandscape
                        ? MainAxisSize.max
                        : MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!isLandscape) ...[
                        Center(
                          child: Container(
                            width: 32,
                            height: 4,
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.24),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      _buildHeader(),
                      const SizedBox(height: 14),
                      _buildQuickTiles(),
                      if (_volumeOpen) ...[
                        const SizedBox(height: 10),
                        _buildVolumeGroup(),
                      ],
                      const SizedBox(height: 12),
                      Container(
                        height: 0.75,
                        color: OsmiumColors.sessionGlassHairline,
                      ),
                      if (isLandscape)
                        Expanded(child: scrollView)
                      else
                        Flexible(child: scrollView),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      children: [
        Expanded(
          child: ValueListenableBuilder<String>(
            valueListenable: widget.signals.hostName,
            builder: (context, name, _) => Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: OsmiumTheme.fontFamily,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                height: 1.25,
                color: Colors.white,
              ),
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
          child: ValueListenableBuilder<SessionStatsSnapshot>(
            valueListenable: widget.signals.stats,
            builder: (context, stats, _) => Text(
              '${stats.routeLabel} ${stats.rttMs}ms',
              style: OsmiumTheme.monoStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: OsmiumColors.accentOnGlass,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildQuickTiles() {
    final ctrl = widget.controller;
    final tiles = [
      SessionQuickTile(
        icon: Icons.logout_rounded,
        label: '退出远控',
        danger: true,
        onTap: widget.onDisconnect,
      ),
      SessionQuickTile(
        icon: Icons.screen_rotation_rounded,
        label: switch (ctrl.orientationMode) {
          1 => '竖屏',
          2 => '横屏',
          _ => '跟随系统',
        },
        active: ctrl.orientationMode != 0,
        onTap: ctrl.cycleOrientation,
      ),
      SessionQuickTile(
        icon: ctrl.audioMuted
            ? Icons.volume_off_rounded
            : Icons.volume_up_rounded,
        label: '声音',
        active: !ctrl.audioMuted,
        onTap: ctrl.toggleMute,
        // Long press is the mute button's second job: the volume level.
        onLongPress: () => setState(() => _volumeOpen = !_volumeOpen),
      ),
      SessionQuickTile(
        icon: ctrl.viewOnly
            ? Icons.visibility_rounded
            : Icons.visibility_outlined,
        label: '仅观看',
        active: ctrl.viewOnly,
        onTap: ctrl.viewOnlyLocked ? null : ctrl.toggleViewOnly,
      ),
      SessionQuickTile(
        icon: Icons.refresh_rounded,
        label: '刷新画面',
        onTap: () {
          ctrl.requestIdr();
          widget.onClose();
        },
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

  /// Revealed by a long press on the 声音 tile: the controller-side level,
  /// not the host's own mixer.
  Widget _buildVolumeGroup() {
    final ctrl = widget.controller;
    return SessionGroup(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      children: [
        SessionSliderRow(
          label: OsmiumStrings.volume,
          valueText: ctrl.audioMuted
              ? OsmiumStrings.muted
              : '${(ctrl.audioVolume * 100).round()}%',
          value: ctrl.audioVolume,
          min: 0,
          max: 1,
          onChanged: ctrl.setAudioVolume,
        ),
      ],
    );
  }

  Widget _buildControlGroup() {
    final s = widget.settings;
    final ctrl = widget.controller;
    final isDirect = s.controlMode == ControlMode.directTouch;

    return SessionGroup(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: SessionSegmented(
            height: 38,
            labels: const ['屏幕触控', '鼠标指针'],
            icons: const [Icons.touch_app_rounded, Icons.near_me_rounded],
            selected: isDirect ? 0 : 1,
            onSelect: (i) => widget.onSettingsChanged(
              s.copyWith(
                controlMode: i == 0
                    ? ControlMode.directTouch
                    : ControlMode.precisionMouse,
              ),
            ),
          ),
        ),
        SessionSliderRow(
          label: OsmiumStrings.lookSpeed,
          valueText: '${s.gameLookSpeed.toStringAsFixed(2)}x',
          value: s.gameLookSpeed,
          min: 0.4,
          max: 3.0,
          onChanged: (v) =>
              widget.onSettingsChanged(s.copyWith(gameLookSpeed: v)),
        ),
        SessionSliderRow(
          label: OsmiumStrings.lookSensitivity,
          valueText: '${s.gameLookSensitivity.toStringAsFixed(2)}x',
          value: s.gameLookSensitivity,
          min: 0.4,
          max: 2.5,
          onChanged: (v) =>
              widget.onSettingsChanged(s.copyWith(gameLookSensitivity: v)),
        ),
        if (!isDirect) ...[
          SessionSliderRow(
            label: '指针速度',
            valueText: '${s.cursorSensitivity.toStringAsFixed(2)}x',
            value: s.cursorSensitivity,
            min: 0.4,
            max: 2.5,
            onChanged: (v) =>
                widget.onSettingsChanged(s.copyWith(cursorSensitivity: v)),
          ),
          SessionSliderRow(
            label: '指针大小',
            valueText: '${(s.cursorScale * 100).round()}%',
            value: s.cursorScale,
            min: OsmiumSettings.minCursorScale,
            max: OsmiumSettings.maxCursorScale,
            onChanged: (v) =>
                widget.onSettingsChanged(s.copyWith(cursorScale: v)),
          ),
          SessionToggleRow(
            label: '放大镜',
            value: s.precisionMagnifierEnabled,
            onChanged: (v) => widget.onSettingsChanged(
              s.copyWith(precisionMagnifierEnabled: v),
            ),
          ),
          SessionToggleRow(
            label: '底部鼠标栏',
            value: s.precisionDockEnabled,
            onChanged: (v) =>
                widget.onSettingsChanged(s.copyWith(precisionDockEnabled: v)),
          ),
        ],
        SessionToggleRow(
          label: '双指缩放',
          value: s.pinchZoomEnabled,
          onChanged: (v) =>
              widget.onSettingsChanged(s.copyWith(pinchZoomEnabled: v)),
        ),
        SessionToggleRow(
          label: '自动唤起输入法',
          value: s.autoShowIme,
          onChanged: (v) =>
              widget.onSettingsChanged(s.copyWith(autoShowIme: v)),
        ),
        SessionToggleRow(
          label: '外接鼠标捕获',
          value: ctrl.pointerCaptureActive,
          onChanged: (_) => ctrl.togglePointerCapture(),
        ),
        if (ctrl.pointerCaptureActive)
          SessionSliderRow(
            label: '外接鼠标灵敏度',
            valueText: '${s.capturedMouseSensitivity.toStringAsFixed(2)}x',
            value: s.capturedMouseSensitivity,
            min: 0.4,
            max: 2.5,
            onChanged: (v) => widget.onSettingsChanged(
              s.copyWith(capturedMouseSensitivity: v),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 8),
          child: Row(
            children: [
              Expanded(
                child: SessionGroupButton(
                  icon: Icons.keyboard_alt_outlined,
                  label: '输入法',
                  onTap: () {
                    widget.onClose();
                    widget.onOpenKeyboard(KeyboardOverlayMode.systemIme);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SessionGroupButton(
                  icon: Icons.keyboard_rounded,
                  label: 'PC键盘',
                  onTap: () {
                    widget.onClose();
                    widget.onOpenKeyboard(KeyboardOverlayMode.pcFull);
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDisplayGroup() {
    final s = widget.settings;
    final ctrl = widget.controller;
    final displays = ctrl.hostStatus.displays;
    const resolutions = [
      (1280, 720, '720P'),
      (1920, 1080, '1080P'),
      (2560, 1440, '2K'),
      (3840, 2160, '4K'),
    ];
    const fps = OsmiumConstants.fpsPresets;

    void applyVideo(OsmiumSettings next) {
      widget.onSettingsChanged(next);
      ctrl.applySettings(next, updateVideo: true);
    }

    return SessionGroup(
      children: [
        if (displays.length > 1)
          _LabeledRow(
            label: '显示器',
            child: SessionSegmented(
              labels: [for (final d in displays) '${d.index + 1}'],
              selected: displays.indexWhere(
                (d) => d.index == ctrl.hostStatus.activeDisplayIndex,
              ),
              onSelect: (i) => ctrl.switchDisplay(displays[i].index),
            ),
          ),
        _LabeledRow(
          label: OsmiumStrings.screenRatio,
          child: SessionSegmented(
            labels: OsmiumStrings.displayModes,
            selected: DisplayMode.values.indexOf(s.displayMode),
            onSelect: (i) => widget.onSettingsChanged(
              s.copyWith(displayMode: DisplayMode.values[i]),
            ),
          ),
        ),
        _LabeledRow(
          label: '串流分辨率',
          child: SessionSegmented(
            mono: true,
            labels: [for (final r in resolutions) r.$3],
            selected: resolutions.indexWhere(
              (r) => s.desiredWidth == r.$1 && s.desiredHeight == r.$2,
            ),
            onSelect: (i) => applyVideo(
              s.copyWith(
                desiredWidth: resolutions[i].$1,
                desiredHeight: resolutions[i].$2,
              ),
            ),
          ),
        ),
        _LabeledRow(
          label: '帧率',
          child: SessionSegmented(
            mono: true,
            labels: [for (final f in fps) '$f'],
            selected: fps.indexOf(s.desiredFps),
            onSelect: (i) => applyVideo(s.copyWith(desiredFps: fps[i])),
          ),
        ),
        SessionToggleRow(
          label: '自动码率',
          value: s.autoBitrate,
          onChanged: (v) => applyVideo(
            s.copyWith(
              autoBitrate: v,
              desiredBitrateKbps: v
                  ? null
                  : s.streamBitrateKbps.clamp(2000, s.maxBitrateKbps),
            ),
          ),
        ),
        SessionToggleRow(
          label: '解锁 500M 上限',
          value: s.unlockBitrate,
          onChanged: (v) {
            final cap = v
                ? OsmiumSettings.unlockedMaxBitrateKbps
                : OsmiumSettings.defaultMaxBitrateKbps;
            applyVideo(
              s.copyWith(
                unlockBitrate: v,
                desiredBitrateKbps: s.desiredBitrateKbps.clamp(2000, cap),
              ),
            );
          },
        ),
        if (!s.autoBitrate)
          SessionSliderRow(
            label: '码率',
            valueText:
                '${(s.desiredBitrateKbps.clamp(2000, s.maxBitrateKbps) / 1000).toStringAsFixed(0)} Mbps',
            value: (s.desiredBitrateKbps / 1000.0).clamp(2.0, s.maxBitrateMbps),
            min: 2.0,
            max: s.maxBitrateMbps,
            onChanged: (v) =>
                applyVideo(s.copyWith(desiredBitrateKbps: v.round() * 1000)),
          ),
        SessionToggleRow(
          label: 'HDR',
          value: s.enableHdr,
          onChanged: (v) => applyVideo(s.copyWith(enableHdr: v)),
        ),
        SessionToggleRow(
          label: 'YUV 4:4:4',
          value: s.enableYuv444,
          onChanged: (v) => applyVideo(s.copyWith(enableYuv444: v)),
        ),
        _LabeledRow(
          label: 'OSD',
          child: SessionSegmented(
            labels: const ['关', '简', '标', '详'],
            selected: OsdLevel.values.indexOf(s.osdLevel),
            onSelect: (i) => widget.onSettingsChanged(
              s.copyWith(osdLevel: OsdLevel.values[i]),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAudioTransferGroup() {
    final ctrl = widget.controller;

    return SessionGroup(
      children: [
        SessionToggleRow(
          label: '麦克风',
          value: ctrl.micEnabled,
          onChanged: (_) => ctrl.toggleMicPassthrough(),
        ),
        SessionToggleRow(
          label: '虚拟声卡',
          value: ctrl.virtualSpeaker,
          onChanged: (_) => ctrl.toggleVirtualSpeaker(),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 8),
          child: Row(
            children: [
              Expanded(
                child: SessionGroupButton(
                  icon: Icons.content_paste_go_rounded,
                  label: '发送剪贴板',
                  onTap: () {
                    ctrl.pushLocalClipboard();
                    widget.onClose();
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SessionGroupButton(
                  icon: Icons.upload_file_rounded,
                  label: '发送文件',
                  onTap: _pickAndSendFile,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: SessionGroupButton(
            icon: Icons.alt_route_rounded,
            label: '端口映射',
            onTap: _openPortMapping,
          ),
        ),
        if (widget.onOpenChat != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _ChatLaunchButton(
              enabled: widget.settings.enableRemoteChat && widget.chatSupported,
              disabledHint: !widget.settings.enableRemoteChat
                  ? '已在设置中关闭'
                  : (!widget.chatSupported ? '对方暂不支持' : null),
              unreadCount: widget.chatUnreadCount,
              onTap: widget.onOpenChat!,
            ),
          ),
        ValueListenableBuilder<AuxTransferProgressEvent?>(
          valueListenable: widget.signals.transfer,
          builder: (context, progress, _) {
            return AnimatedSize(
              duration: OsmiumMotion.durationOr(context, OsmiumMotion.small),
              curve: MiuixMotion.standardDecelerate,
              alignment: Alignment.topCenter,
              child: progress == null
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _TransferProgress(progress: progress),
                    ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildSystemGroup() {
    final ctrl = widget.controller;

    Widget action(
      IconData icon,
      String label,
      VoidCallback onTap, {
      bool danger = false,
    }) => Expanded(
      child: SessionQuickTile(
        icon: icon,
        label: label,
        danger: danger,
        compact: true,
        onTap: onTap,
      ),
    );

    void sendAndClose(int code) {
      ctrl.sendSystemAction(code);
      widget.onClose();
    }

    return SessionGroup(
      padding: const EdgeInsets.all(8),
      children: [
        if (ctrl.hostStatus.allowPrivacyScreen) ...[
          SessionQuickTile(
            icon: Icons.privacy_tip_outlined,
            label: '隐私屏',
            compact: true,
            active: ctrl.hostStatus.privacyScreenActive,
            onTap: ctrl.canTogglePrivacyScreen
                ? ctrl.togglePrivacyScreen
                : null,
          ),
          const SizedBox(height: 8),
        ],
        Row(
          children: [
            action(
              Icons.security_rounded,
              'Ctrl+Alt+Del',
              () => sendAndClose(1),
            ),
            const SizedBox(width: 8),
            action(Icons.analytics_outlined, '任务管理器', () => sendAndClose(2)),
            const SizedBox(width: 8),
            action(Icons.lock_outline_rounded, '锁屏', () => sendAndClose(3)),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            action(
              Icons.restart_alt_rounded,
              '重启主机',
              () => setState(() => _confirm = _PendingPower.restart),
              danger: true,
            ),
            const SizedBox(width: 8),
            action(
              Icons.power_settings_new_rounded,
              '关机',
              () => setState(() => _confirm = _PendingPower.shutdown),
              danger: true,
            ),
          ],
        ),
      ],
    );
  }
}

enum _PendingPower {
  restart(4, Icons.restart_alt_rounded, '重启', '重启'),
  shutdown(5, Icons.power_settings_new_rounded, '关闭', '关机');

  const _PendingPower(this.code, this.icon, this.verb, this.action);

  /// System action code sent to the host.
  final int code;
  final IconData icon;
  final String verb;
  final String action;
}

/// Second step before a restart or shutdown reaches the host.
class _PowerConfirm extends StatelessWidget {
  const _PowerConfirm({
    super.key,
    required this.pending,
    required this.hostName,
    required this.onCancel,
    required this.onConfirm,
  });

  final _PendingPower pending;
  final String hostName;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final target = hostName.isEmpty ? '远程主机' : hostName;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onCancel,
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.32),
        child: Center(
          child: GestureDetector(
            onTap: () {},
            child: SizedBox(
              width: 296,
              child: SessionPanelShell(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        pending.icon,
                        size: 30,
                        color: OsmiumColors.dangerFgDark,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '${pending.verb} $target？',
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: OsmiumTheme.fontFamily,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 22),
                      Row(
                        children: [
                          Expanded(
                            child: _ConfirmButton(
                              label: '取消',
                              onTap: onCancel,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _ConfirmButton(
                              key: const ValueKey('power-confirm'),
                              label: pending.action,
                              danger: true,
                              onTap: onConfirm,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ConfirmButton extends StatelessWidget {
  const _ConfirmButton({
    super.key,
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: danger
              ? OsmiumColors.dangerFgDark.withValues(alpha: 0.9)
              : Colors.white.withValues(alpha: 0.09),
          borderRadius: BorderRadius.circular(12),
          border: danger
              ? null
              : Border.all(
                  color: OsmiumColors.sessionGlassHairline,
                  width: 0.75,
                ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: OsmiumTheme.fontFamily,
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: danger ? Colors.white : Colors.white.withValues(alpha: 0.9),
          ),
        ),
      ),
    );
  }
}

class _LabeledRow extends StatelessWidget {
  const _LabeledRow({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          SizedBox(
            width: 50,
            child: Text(
              label,
              style: TextStyle(
                fontFamily: OsmiumTheme.fontFamily,
                fontSize: 13.5,
                color: Colors.white.withValues(alpha: 0.86),
              ),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _TransferProgress extends StatelessWidget {
  const _TransferProgress({required this.progress});

  final AuxTransferProgressEvent progress;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: OsmiumColors.sessionGlassHairline,
          width: 0.75,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  progress.summaryName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: OsmiumTheme.fontFamily,
                    fontSize: 12.5,
                    color: Colors.white,
                  ),
                ),
              ),
              Text(
                progress.failed
                    ? '失败'
                    : progress.completed
                    ? '已完成'
                    : '${(progress.progress * 100).round()}%',
                style: OsmiumTheme.monoStyle(
                  fontSize: 11.5,
                  color: progress.failed
                      ? OsmiumColors.dangerFgDark
                      : OsmiumColors.accentOnGlass,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: progress.progress,
              minHeight: 4,
              backgroundColor: Colors.white12,
              valueColor: const AlwaysStoppedAnimation(
                OsmiumColors.accentOnGlass,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatLaunchButton extends StatelessWidget {
  const _ChatLaunchButton({
    required this.enabled,
    required this.disabledHint,
    required this.unreadCount,
    required this.onTap,
  });

  final bool enabled;
  final String? disabledHint;
  final int unreadCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = enabled ? Colors.white : Colors.white.withValues(alpha: 0.42);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        OsmiumHaptics.selection();
        onTap();
      },
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: enabled
              ? OsmiumColors.accentOnGlass.withValues(alpha: 0.14)
              : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: enabled
                ? OsmiumColors.accentOnGlass.withValues(alpha: 0.3)
                : OsmiumColors.sessionGlassHairline,
            width: 0.75,
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.chat_bubble_outline_rounded,
              size: 18,
              color: enabled ? OsmiumColors.accentOnGlass : fg,
            ),
            const SizedBox(width: 8),
            Text(
              '远程聊天',
              style: TextStyle(
                fontFamily: OsmiumTheme.fontFamily,
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: fg,
              ),
            ),
            const Spacer(),
            if (disabledHint != null)
              Text(
                disabledHint!,
                style: TextStyle(
                  fontFamily: OsmiumTheme.fontFamily,
                  fontSize: 11,
                  color: Colors.white.withValues(alpha: 0.45),
                ),
              )
            else if (unreadCount > 0)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFEF4444),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  unreadCount > 99 ? '99+' : '$unreadCount',
                  style: const TextStyle(
                    fontFamily: OsmiumTheme.fontFamily,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              )
            else
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: Colors.white.withValues(alpha: 0.56),
              ),
          ],
        ),
      ),
    );
  }
}
