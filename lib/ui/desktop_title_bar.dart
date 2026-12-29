import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import 'theme.dart';

/// Unified Windows 11-style integrated title bar (48px height).
///
/// Combines brand identity, optional sync status, app actions, drag/double-click
/// window manipulation, and Fluent-styled window caption buttons into a single
/// bar so desktop screens never stack two title bars.
class DesktopTitleBar extends StatelessWidget {
  const DesktopTitleBar({
    super.key,
    required this.app,
    this.status,
    this.actions = const [],
    this.transparent = false,
  });

  static const double height = 48;

  final AppController app;
  final Widget? status;
  final List<Widget> actions;
  final bool transparent;

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final active = app.desktop.windowActive;
    final maximized = app.desktop.windowMaximized;
    final foreground = Theme.of(context).colorScheme.onSurface;

    return Container(
      key: const Key('desktop-title-bar'),
      height: height,
      decoration: transparent
          ? null
          : BoxDecoration(
              color: c.panel.withValues(alpha: dark ? .84 : .88),
              border: Border(
                bottom: BorderSide(color: c.line.withValues(alpha: .65)),
              ),
            ),
      child: AnimatedOpacity(
        opacity: active ? 1 : .65,
        duration: const Duration(milliseconds: 120),
        child: Row(
          children: [
            Expanded(
              child: GestureDetector(
                key: const Key('desktop-title-drag-area'),
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => unawaited(app.desktop.startWindowDrag()),
                onDoubleTap: () => unawaited(app.desktop.toggleMaximizeWindow()),
                child: Padding(
                  padding: const EdgeInsets.only(left: 16, right: 8),
                  child: Row(
                    children: [
                      const StarMark(size: 28),
                      const SizedBox(width: 10),
                      Text(
                        '星记',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -.2,
                          color: foreground,
                        ),
                      ),
                      if (status != null) ...[
                        const SizedBox(width: 16),
                        Expanded(child: status!),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (actions.isNotEmpty) ...[
              IconTheme(
                data: IconThemeData(size: 19, color: foreground),
                child: Row(mainAxisSize: MainAxisSize.min, children: actions),
              ),
              Container(
                width: 1,
                height: 18,
                margin: const EdgeInsets.symmetric(horizontal: 6),
                color: c.line.withValues(alpha: .85),
              ),
            ],
            _WindowCaptionButton(
              key: const Key('window-minimize'),
              tooltip: '最小化',
              glyph: _CaptionGlyph.minimize,
              foreground: foreground,
              dark: dark,
              onPressed: () => unawaited(app.desktop.minimizeWindow()),
            ),
            _WindowCaptionButton(
              key: const Key('window-maximize'),
              tooltip: maximized ? '还原' : '最大化',
              glyph: maximized ? _CaptionGlyph.restore : _CaptionGlyph.maximize,
              foreground: foreground,
              dark: dark,
              onPressed: () => unawaited(app.desktop.toggleMaximizeWindow()),
            ),
            _WindowCaptionButton(
              key: const Key('window-close'),
              tooltip: '关闭',
              glyph: _CaptionGlyph.close,
              foreground: foreground,
              dark: dark,
              isClose: true,
              onPressed: () => unawaited(app.desktop.closeWindow()),
            ),
          ],
        ),
      ),
    );
  }
}

enum _CaptionGlyph { minimize, maximize, restore, close }

class _WindowCaptionButton extends StatefulWidget {
  const _WindowCaptionButton({
    super.key,
    required this.tooltip,
    required this.glyph,
    required this.foreground,
    required this.dark,
    required this.onPressed,
    this.isClose = false,
  });

  final String tooltip;
  final _CaptionGlyph glyph;
  final Color foreground;
  final bool dark;
  final bool isClose;
  final VoidCallback onPressed;

  @override
  State<_WindowCaptionButton> createState() => _WindowCaptionButtonState();
}

class _WindowCaptionButtonState extends State<_WindowCaptionButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final Color background;
    final Color iconColor;
    if (widget.isClose) {
      background = _pressed
          ? const Color(0xFFB02517)
          : _hovered
          ? const Color(0xFFC42B1C)
          : Colors.transparent;
      iconColor = (_hovered || _pressed) ? Colors.white : widget.foreground;
    } else {
      background = _pressed
          ? widget.foreground.withValues(alpha: widget.dark ? .13 : .10)
          : _hovered
          ? widget.foreground.withValues(alpha: widget.dark ? .08 : .06)
          : Colors.transparent;
      iconColor = widget.foreground;
    }

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 90),
            width: 46,
            height: DesktopTitleBar.height,
            color: background,
            alignment: Alignment.center,
            child: CustomPaint(
              size: const Size(10, 10),
              painter: _CaptionGlyphPainter(widget.glyph, iconColor),
            ),
          ),
        ),
      ),
    );
  }
}

class _CaptionGlyphPainter extends CustomPainter {
  const _CaptionGlyphPainter(this.glyph, this.color);
  final _CaptionGlyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (glyph) {
      case _CaptionGlyph.minimize:
        final y = size.height / 2;
        canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
      case _CaptionGlyph.maximize:
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(0.5, 0.5, size.width - 1, size.height - 1),
            const Radius.circular(1.4),
          ),
          paint,
        );
      case _CaptionGlyph.restore:
        // Front square (bottom-left)
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(0.5, 2.5, size.width - 3, size.height - 3),
            const Radius.circular(1.2),
          ),
          paint,
        );
        // Back square top-right L-corner
        final back = Path()
          ..moveTo(2.5, 2.5)
          ..lineTo(2.5, 1.3)
          ..quadraticBezierTo(2.5, 0.5, 3.3, 0.5)
          ..lineTo(size.width - 1.3, 0.5)
          ..quadraticBezierTo(size.width - 0.5, 0.5, size.width - 0.5, 1.3)
          ..lineTo(size.width - 0.5, size.height - 3.3)
          ..quadraticBezierTo(
            size.width - 0.5,
            size.height - 2.5,
            size.width - 1.3,
            size.height - 2.5,
          )
          ..lineTo(size.width - 2.5, size.height - 2.5);
        canvas.drawPath(back, paint);
      case _CaptionGlyph.close:
        canvas.drawLine(
          const Offset(0.5, 0.5),
          Offset(size.width - 0.5, size.height - 0.5),
          paint,
        );
        canvas.drawLine(
          Offset(size.width - 0.5, 0.5),
          Offset(0.5, size.height - 0.5),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(_CaptionGlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph || oldDelegate.color != color;
}
