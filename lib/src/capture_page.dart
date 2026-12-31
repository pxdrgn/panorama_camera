import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'controller.dart';
import 'messages.g.dart';
import 'widgets.dart';

/// The ready-made capture screen. Build your own from [PanoramaController] when it does not fit your design.
abstract final class PanoramaCamera {
  /// Opens the full-screen capture screen and returns the photo, or null when the user cancelled.
  ///
  /// Works in portrait and landscape. Any other camera (for example a `CameraController` of the camera plugin)
  /// must be released first.
  ///
  /// [maxLength] is the largest photo width in pixels, from 2000 to 8000. [labels] are the texts on the screen,
  /// English by default.
  ///
  /// Throws the same `PlatformException`s as [PanoramaController.initialize] and [PanoramaController.start].
  static Future<PanoramaPhoto?> capture(
    BuildContext context, {
    int maxLength = 8000,
    PanoramaLabels labels = const PanoramaLabels(),
  }) async {
    final controller = PanoramaController(maxLength: maxLength);
    try {
      final result = await Navigator.of(context, rootNavigator: true).push<Object>(
        PageRouteBuilder(
          fullscreenDialog: true,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => CapturePage(controller: controller, labels: labels),
        ),
      );
      if (result is PlatformException) throw result;
      return result as PanoramaPhoto?;
    } finally {
      await controller.dispose();
    }
  }
}

/// The texts of the ready-made capture screen.
class PanoramaLabels {
  const PanoramaLabels({
    this.title = 'Panorama',
    this.close = 'Close',
    this.start = 'Start capture',
    this.stop = 'Stop capture',
    this.hintIdle = 'Tap the button, then sweep left or right.\nKeep the arrow on the yellow line.',
    this.hintSweeping = 'Sweep steadily and keep the arrow on the yellow line.',
    this.saving = 'Saving photo…',
    this.progress = '{percent}% of maximum length',
    this.tooFast = 'Slow down',
    this.movedUp = 'Move down',
    this.movedDown = 'Move up',
    this.lowTexture = 'Aim at something with more detail',
    this.reversed = 'Sweeping the wrong way',
  });

  /// Title in the top bar.
  final String title;

  /// Read by screen readers for the close button.
  final String close;

  /// Read by screen readers for the shutter button before the sweep.
  final String start;

  /// Read by screen readers for the shutter button during the sweep.
  final String stop;

  /// Hint above the shutter button before the sweep.
  final String hintIdle;

  /// Hint above the shutter button during the sweep.
  final String hintSweeping;

  /// Hint while the photo is being written.
  final String saving;

  /// `{percent}` is replaced with the number.
  final String progress;

  /// Shown for [PanoramaWarning.tooFast].
  final String tooFast;

  /// Shown for [PanoramaWarning.movedUp].
  final String movedUp;

  /// Shown for [PanoramaWarning.movedDown].
  final String movedDown;

  /// Shown for [PanoramaWarning.lowTexture].
  final String lowTexture;

  /// Shown for [PanoramaWarning.reversed].
  final String reversed;

  String _warning(PanoramaWarning warning) => switch (warning) {
    PanoramaWarning.tooFast => tooFast,
    PanoramaWarning.movedUp => movedUp,
    PanoramaWarning.movedDown => movedDown,
    PanoramaWarning.lowTexture => lowTexture,
    PanoramaWarning.reversed => reversed,
  };
}

const _white = Color(0xFFFFFFFF);
const _amber = Color(0xFFFFB020);
const _red = Color(0xFFF04438);
const _yellow = Color(0xFFFFD60A);

/// Pops with the [PanoramaPhoto], a [PlatformException], or null.
class CapturePage extends StatefulWidget {
  const CapturePage({super.key, required this.controller, required this.labels});

  final PanoramaController controller;
  final PanoramaLabels labels;

  @override
  State<CapturePage> createState() => _CapturePageState();
}

class _CapturePageState extends State<CapturePage> {
  PanoramaController get _controller => widget.controller;
  PanoramaLabels get _labels => widget.labels;
  bool _isDone = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_checkError);
    unawaited(_run(_controller.initialize));
  }

  @override
  void dispose() {
    _controller.removeListener(_checkError);
    super.dispose();
  }

  void _checkError() {
    final error = _controller.value.error;
    if (error != null) _finish(error);
  }

  void _finish([Object? result]) {
    if (_isDone || !mounted) return;
    _isDone = true;
    Navigator.of(context).pop(result);
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } on PlatformException catch (e) {
      _finish(e);
    }
  }

  Future<void> _sweep() async {
    final photo = await _controller.start();
    if (photo != null) _finish(photo);
  }

  void _onShutter() {
    switch (_controller.value.phase) {
      case PanoramaPhase.ready:
        unawaited(_run(_sweep));
      case PanoramaPhase.sweeping:
        unawaited(_controller.stop());
      case PanoramaPhase.opening || PanoramaPhase.saving:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: DefaultTextStyle(
        style: const TextStyle(color: _white, fontSize: 13, height: 1.35, decoration: TextDecoration.none),
        child: ColoredBox(
          color: const Color(0xFF000000),
          child: Stack(
            children: [
              Positioned.fill(child: PanoramaPreview(_controller)),
              Positioned.fill(
                child: ValueListenableBuilder(
                  valueListenable: _controller,
                  builder: (context, value, _) => Column(
                    children: [
                      _topBar(safe),
                      if (value.warning case final warning?) _pill(warning),
                      const Spacer(),
                      _panel(value, safe),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _topBar(EdgeInsets safe) {
    return Container(
      color: const Color(0x66000000),
      padding: EdgeInsets.fromLTRB(8 + safe.left, 8 + safe.top, 8 + safe.right, 8),
      child: Row(
        children: [
          Semantics(
            button: true,
            label: _labels.close,
            excludeSemantics: true,
            onTap: _finish,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _finish,
              child: const SizedBox.square(
                dimension: 48,
                child: Center(child: Text('✕', style: TextStyle(fontSize: 20))),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(_labels.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _pill(PanoramaWarning warning) {
    final isError = warning == PanoramaWarning.lowTexture;
    return Semantics(
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(color: isError ? _red : _amber, borderRadius: BorderRadius.circular(20)),
        child: Text(
          _labels._warning(warning),
          textAlign: TextAlign.center,
          style: TextStyle(
            color: isError ? _white : const Color(0xFF000000),
            fontSize: 15,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget _panel(PanoramaValue value, EdgeInsets safe) {
    final percent = (value.progress * 100).floor();
    final status = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Text(
            percent == 0 ? '' : _labels.progress.replaceAll('{percent}', '$percent'),
            style: const TextStyle(fontSize: 12),
          ),
        ),
        const SizedBox(height: 4),
        ColoredBox(
          color: const Color(0x99000000),
          child: CustomPaint(foregroundPainter: _GuidePainter(value), child: PanoramaStrip(_controller)),
        ),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Text(switch (value.phase) {
            PanoramaPhase.opening || PanoramaPhase.ready => _labels.hintIdle,
            PanoramaPhase.sweeping => _labels.hintSweeping,
            PanoramaPhase.saving => _labels.saving,
          }, textAlign: TextAlign.center),
        ),
      ],
    );
    final isWide = MediaQuery.orientationOf(context) == Orientation.landscape;
    return Container(
      color: const Color(0x99000000),
      padding: EdgeInsets.fromLTRB(16 + safe.left, 8, 16 + safe.right, (isWide ? 8 : 24) + safe.bottom),
      child: isWide
          ? Row(
              children: [
                Expanded(child: status),
                const SizedBox(width: 24),
                _shutter(value.phase),
              ],
            )
          : Column(children: [status, const SizedBox(height: 12), _shutter(value.phase)]),
    );
  }

  Widget _shutter(PanoramaPhase phase) {
    final isSweeping = phase == PanoramaPhase.sweeping;
    final isEnabled = isSweeping || phase == PanoramaPhase.ready;
    return Semantics(
      button: true,
      enabled: isEnabled,
      label: isSweeping ? _labels.stop : _labels.start,
      onTap: isEnabled ? _onShutter : null,
      child: GestureDetector(
        onTap: isEnabled ? _onShutter : null,
        child: Opacity(
          opacity: isEnabled ? 1 : 0.4,
          child: Container(
            width: 76,
            height: 76,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: _white, width: 4),
            ),
            child: Container(
              width: isSweeping ? 30 : 60,
              height: isSweeping ? 30 : 60,
              decoration: BoxDecoration(
                color: isSweeping ? _red : _white,
                borderRadius: BorderRadius.circular(isSweeping ? 7 : 30),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The centre line, and the arrow that shows where to sweep and how far the phone drifted.
class _GuidePainter extends CustomPainter {
  _GuidePainter(this._value);

  final PanoramaValue _value;

  @override
  void paint(Canvas canvas, Size size) {
    final centerY = size.height / 2;
    final line = Paint()
      ..color = _yellow
      ..strokeWidth = 1.5;
    for (var x = 0.0; x < size.width; x += 10) {
      canvas.drawLine(Offset(x, centerY), Offset(x + 6, centerY), line);
    }

    const arrow = 9.0;
    final direction = _value.isLeftToRight ? 1 : -1;
    final edge = _value.isLeftToRight ? _value.progress * size.width : (1 - _value.progress) * size.width;
    final tip = (edge + direction * arrow * 2).clamp(0.0, size.width);
    final back = tip - direction * arrow * 1.6;
    final y = centerY + _value.drift * (centerY - arrow);
    canvas.drawPath(
      Path()
        ..moveTo(tip, y)
        ..lineTo(back, y - arrow)
        ..lineTo(back, y + arrow)
        ..close(),
      Paint()..color = _white,
    );
  }

  @override
  bool shouldRepaint(_GuidePainter oldDelegate) => oldDelegate._value != _value;
}
