import 'package:flutter/material.dart';
import 'package:flutter_miuix/miuix.dart';

import '../../../core/theme/osmium_motion.dart';
import '../../../core/theme/osmium_theme.dart';

/// Building blocks shared by the glass panels docked beside the session rail.
///
/// The control panel and the touch-layout editor are two faces of the same
/// surface: one frosted shell, section titles, grouped rows, quick tiles,
/// segmented choices, sliders and switches. Keeping the pieces here is what
/// stops the two panels from drifting apart visually.

/// Forces the dark session palette on everything below it.
///
/// Both panels and the modal routes they open (key picker, rule dialog) are
/// inserted above the session page, so they do not inherit the dark Miuix
/// theme the session uses. Without this wrapper the plain Material widgets
/// render in the app's light theme — a light block on top of the dark session.
class SessionDarkTheme extends StatelessWidget {
  const SessionDarkTheme({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return MiuixTheme(
      data: MiuixTheme.of(context).copyWith(
        colors: OsmiumTheme.darkColors(),
        brightness: Brightness.dark,
      ),
      child: Theme(
        data: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          colorScheme: ColorScheme.dark(
            primary: OsmiumColors.accentOnGlass,
            surface: const Color(0xFF171C26),
            onSurface: Colors.white,
          ),
          canvasColor: const Color(0xFF171C26),
          cardColor: const Color(0xFF1D2534),
          dialogTheme: const DialogThemeData(
            backgroundColor: Color(0xFF171C26),
          ),
        ),
        child: child,
      ),
    );
  }
}

/// Frosted surface of a session panel.
///
/// [docked] draws the flush, square-cornered variant that sits against the
/// rail; the floating variant is rounded and casts a shadow, and is used by
/// dialogs such as the power confirmation.
class SessionPanelShell extends StatelessWidget {
  const SessionPanelShell({
    super.key,
    required this.child,
    this.surfaceKey,
    this.docked = false,
    this.isLandscape = false,
  });

  final Widget child;
  final Key? surfaceKey;
  final bool docked;
  final bool isLandscape;

  static const double _radius = 18;

  @override
  Widget build(BuildContext context) {
    if (docked) {
      final border = isLandscape
          ? const Border(
              left: BorderSide(
                color: OsmiumColors.sessionGlassBorder,
                width: 0.75,
              ),
            )
          : const Border(
              top: BorderSide(
                color: OsmiumColors.sessionGlassBorder,
                width: 0.75,
              ),
            );
      return ClipRect(
        key: surfaceKey,
        child: BackdropFilter(
          filter: OsmiumGlass.filter(28),
          child: ColoredBox(
            color: OsmiumColors.sessionGlassPanelFill,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.white.withValues(alpha: 0.06),
                    Colors.transparent,
                  ],
                  stops: const [0, 0.35],
                ),
                border: border,
              ),
              child: child,
            ),
          ),
        ),
      );
    }

    final shape = BorderRadius.circular(_radius);
    return DecoratedBox(
      key: surfaceKey,
      decoration: BoxDecoration(
        borderRadius: shape,
        boxShadow: const [
          BoxShadow(
            color: Color(0x5A000000),
            blurRadius: 30,
            offset: Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: shape,
        child: BackdropFilter(
          filter: OsmiumGlass.filter(28),
          child: ColoredBox(
            color: OsmiumColors.sessionGlassPanelFill,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: shape,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.white.withValues(alpha: 0.08),
                    Colors.transparent,
                  ],
                  stops: const [0, 0.4],
                ),
                border: Border.all(
                  color: OsmiumColors.sessionGlassBorder,
                  width: 0.85,
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Small dim caption that opens a group of rows inside a scroll area.
class SessionSectionTitle extends StatelessWidget {
  const SessionSectionTitle(this.text, {super.key, this.first = false});

  final String text;
  final bool first;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(4, first ? 2 : 18, 4, 8),
      child: Text(
        text,
        style: TextStyle(
          fontFamily: OsmiumTheme.fontFamily,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: Colors.white.withValues(alpha: 0.5),
        ),
      ),
    );
  }
}

/// A rounded glass card holding one section's rows.
class SessionGroup extends StatelessWidget {
  const SessionGroup({
    super.key,
    required this.children,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
  });

  final List<Widget> children;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.055),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: OsmiumColors.sessionGlassHairline,
          width: 0.75,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

/// One square action in the row of tiles under a panel header.
class SessionQuickTile extends StatelessWidget {
  const SessionQuickTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.active = false,
    this.danger = false,
    this.compact = false,
  });

  final IconData icon;
  final String label;

  /// Null shows the tile in its current state without taking taps.
  final VoidCallback? onTap;

  /// Secondary action, e.g. unveiling an extra control for this tile.
  final VoidCallback? onLongPress;
  final bool active;
  final bool danger;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final off = onTap == null;
    final bg = off
        ? Colors.white.withValues(alpha: 0.03)
        : danger
        ? OsmiumColors.dangerBgDark.withValues(alpha: 0.6)
        : active
        ? OsmiumColors.accentOnGlass.withValues(alpha: 0.2)
        : Colors.white.withValues(alpha: compact ? 0.06 : 0.075);
    final borderColor = off
        ? OsmiumColors.sessionGlassHairline
        : danger
        ? OsmiumColors.dangerFgDark.withValues(alpha: 0.28)
        : active
        ? OsmiumColors.accentOnGlass.withValues(alpha: 0.5)
        : OsmiumColors.sessionGlassHairline;
    final fg = off
        ? Colors.white.withValues(alpha: 0.32)
        : danger
        ? OsmiumColors.dangerFgDark
        : active
        ? OsmiumColors.accentOnGlass
        : Colors.white.withValues(alpha: 0.9);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap == null
          ? null
          : () {
              OsmiumHaptics.selection();
              onTap!();
            },
      onLongPress: onLongPress == null
          ? null
          : () {
              OsmiumHaptics.selection();
              onLongPress!();
            },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: compact ? 54 : 62,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(compact ? 10 : 13),
          border: Border.all(color: borderColor, width: 0.75),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: compact ? 18 : 21, color: fg),
            SizedBox(height: compact ? 4 : 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: OsmiumTheme.fontFamily,
                fontSize: compact ? 11 : 10.5,
                fontWeight: FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Flat button row inside a [SessionGroup]; a null [onTap] dims and disables it.
class SessionGroupButton extends StatelessWidget {
  const SessionGroupButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  /// Destructive actions keep the red tint of the panel's danger tiles.
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final off = onTap == null;
    final fg = off
        ? Colors.white.withValues(alpha: 0.34)
        : danger
        ? OsmiumColors.dangerFgDark
        : Colors.white.withValues(alpha: 0.82);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: off
          ? null
          : () {
              OsmiumHaptics.selection();
              onTap!();
            },
      child: Container(
        height: 40,
        decoration: BoxDecoration(
          color: danger && !off
              ? OsmiumColors.dangerBgDark.withValues(alpha: 0.5)
              : Colors.white.withValues(alpha: off ? 0.03 : 0.07),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: danger && !off
                ? OsmiumColors.dangerFgDark.withValues(alpha: 0.26)
                : OsmiumColors.sessionGlassHairline,
            width: 0.75,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: OsmiumTheme.fontFamily,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: off ? fg : danger ? fg : Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Small round icon button for destructive or navigational actions.
class SessionIconButton extends StatelessWidget {
  const SessionIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.size = 32,
    this.iconSize = 18,
    this.danger = false,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;

  /// Renders in the panel's red danger tint instead of white.
  final bool danger;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final off = onTap == null;
    final fg = danger
        ? OsmiumColors.dangerFgDark.withValues(alpha: off ? 0.4 : 1)
        : Colors.white.withValues(alpha: off ? 0.24 : 0.72);
    final button = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: off
          ? null
          : () {
              OsmiumHaptics.selection();
              onTap!();
            },
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: danger
              ? OsmiumColors.dangerBgDark.withValues(alpha: off ? 0.2 : 0.55)
              : Colors.white.withValues(alpha: off ? 0.03 : 0.08),
          shape: BoxShape.circle,
          border: Border.all(
            color: danger
                ? OsmiumColors.dangerFgDark.withValues(alpha: off ? 0.1 : 0.24)
                : OsmiumColors.sessionGlassHairline,
            width: 0.75,
          ),
        ),
        child: Icon(icon, size: iconSize, color: fg),
      ),
    );
    if (tooltip == null) return button;
    return Tooltip(message: tooltip!, child: button);
  }
}

/// Equal-width segmented choice; [selected] of -1 highlights nothing.
class SessionSegmented extends StatelessWidget {
  const SessionSegmented({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelect,
    this.icons,
    this.height = 32,
    this.mono = false,
  });

  final List<String> labels;
  final List<IconData>? icons;
  final int selected;
  final ValueChanged<int> onSelect;
  final double height;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: OsmiumColors.sessionGlassHairline,
          width: 0.75,
        ),
      ),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (i == selected) return;
                  OsmiumHaptics.selection();
                  onSelect(i);
                },
                child: AnimatedContainer(
                  duration: OsmiumMotion.durationOr(
                    context,
                    OsmiumMotion.quick,
                  ),
                  curve: MiuixMotion.standardDecelerate,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: i == selected
                        ? Colors.white.withValues(alpha: 0.16)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(7.5),
                    border: Border.all(
                      color: i == selected
                          ? Colors.white.withValues(alpha: 0.1)
                          : Colors.transparent,
                      width: 0.75,
                    ),
                  ),
                  child: _segmentLabel(i),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _segmentLabel(int i) {
    final on = i == selected;
    final color = on ? Colors.white : Colors.white.withValues(alpha: 0.58);
    final text = Text(
      labels[i],
      maxLines: 1,
      overflow: TextOverflow.clip,
      style: mono
          ? OsmiumTheme.monoStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: color,
            )
          : TextStyle(
              fontFamily: OsmiumTheme.fontFamily,
              fontSize: 12.5,
              fontWeight: on ? FontWeight.w600 : FontWeight.w500,
              color: color,
            ),
    );
    final icon = icons?[i];
    if (icon == null) return text;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 15, color: on ? OsmiumColors.accentOnGlass : color),
        const SizedBox(width: 6),
        Flexible(child: text),
      ],
    );
  }
}

/// Caption row with a blue mono readout above a Miuix slider.
///
/// Miuix already draws the thick accent track and the white knob, so this only
/// adds the label/value header. [enabled] false dims the row and drops input,
/// which is how read-only built-in presets are shown.
class SessionSliderRow extends StatelessWidget {
  const SessionSliderRow({
    super.key,
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.enabled = true,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Column(
        // The slider sizes to its constraints; loose ones collapse it to zero.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                label,
                style: TextStyle(
                  fontFamily: OsmiumTheme.fontFamily,
                  fontSize: 13.5,
                  color: Colors.white.withValues(alpha: 0.86),
                ),
              ),
              const Spacer(),
              Text(
                valueText,
                style: OsmiumTheme.monoStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: OsmiumColors.accentOnGlass,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          MiuixSlider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            height: 24,
            onValueChanged: onChanged,
          ),
        ],
      ),
    );
    if (enabled) return row;
    return Opacity(opacity: 0.45, child: IgnorePointer(child: row));
  }
}

/// Label on the left, switch on the right.
class SessionToggleRow extends StatelessWidget {
  const SessionToggleRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 46,
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: OsmiumTheme.fontFamily,
                fontSize: 13.5,
                color: Colors.white.withValues(alpha: 0.92),
              ),
            ),
          ),
          MiuixSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}
