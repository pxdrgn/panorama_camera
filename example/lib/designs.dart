import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:panorama_camera/panorama_camera.dart';

import 'capture_page.dart';

String _percent(PanoramaValue value) => '${(value.progress * 100).round()}%';

bool _isWide(BuildContext context) => MediaQuery.orientationOf(context) == Orientation.landscape;

/// Plain Material: follows the app's theme.
Widget materialDesign(BuildContext context, CapturePageState page, PanoramaValue value) {
  final theme = Theme.of(context);
  final hint = switch (value.warning) {
    PanoramaWarning.tooFast => 'Easy, slow down',
    PanoramaWarning.movedUp => 'Lower the phone a little',
    PanoramaWarning.movedDown => 'Raise the phone a little',
    PanoramaWarning.lowTexture => 'Nothing to follow here',
    PanoramaWarning.reversed => 'Keep going the same way',
    null => switch (value.phase) {
      PanoramaPhase.opening => 'Opening camera…',
      PanoramaPhase.ready => 'Tap Start, then sweep left or right',
      PanoramaPhase.sweeping => 'Looking good',
      PanoramaPhase.saving => 'Saving…',
    },
  };
  final camera = ClipRRect(borderRadius: BorderRadius.circular(24), child: PanoramaPreview(page.controller));
  final controls = [
    ColoredBox(color: theme.colorScheme.surfaceContainerHighest, child: PanoramaStrip(page.controller)),
    LinearProgressIndicator(value: value.progress),
    Text(hint, style: theme.textTheme.titleMedium),
    FilledButton(onPressed: page.onShutter, child: Text(value.phase == PanoramaPhase.sweeping ? 'Done' : 'Start')),
  ];
  return Scaffold(
    appBar: _isWide(context) ? null : AppBar(title: const Text('Panorama')),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: _isWide(context)
            ? Row(
                spacing: 16,
                children: [
                  Expanded(flex: 3, child: camera),
                  Expanded(
                    flex: 2,
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, spacing: 16, children: controls),
                  ),
                ],
              )
            : Column(
                spacing: 16,
                children: [
                  Expanded(child: camera),
                  ...controls,
                ],
              ),
      ),
    ),
  );
}

/// A sales app that checks shelves: the camera is one block of a form.
Widget shelfDesign(BuildContext context, CapturePageState page, PanoramaValue value) {
  const blue = Color(0xFF1B3DF5);
  const ink = Color(0xFF101828);
  final isSweeping = value.phase == PanoramaPhase.sweeping;
  final warning = switch (value.warning) {
    PanoramaWarning.tooFast => 'Walk slower, the product labels are blurred.',
    PanoramaWarning.movedUp => 'The phone is too high, lower it a little.',
    PanoramaWarning.movedDown => 'The phone is too low, raise it a little.',
    PanoramaWarning.lowTexture => 'Point the camera at the products.',
    PanoramaWarning.reversed => 'You are walking back, the photo will end here.',
    null => null,
  };
  final hint = switch (value.phase) {
    PanoramaPhase.saving => 'Saving the shelf photo…',
    PanoramaPhase.sweeping => 'Walk along the shelf and hold the phone straight.',
    _ => 'Stand 1 metre away and start at one end of the shelf.',
  };
  final header = Row(
    children: [
      IconButton(onPressed: page.close, tooltip: 'Close', color: blue, icon: const Icon(Icons.close)),
      const Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Shelf photo', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            Text('Soft drinks', style: TextStyle(color: Color(0xFF5B667A), fontSize: 13)),
          ],
        ),
      ),
    ],
  );
  final camera = Padding(
    padding: const EdgeInsets.all(12),
    child: ClipRRect(borderRadius: BorderRadius.circular(14), child: PanoramaPreview(page.controller)),
  );
  final controls = Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Photo so far', style: TextStyle(fontWeight: FontWeight.w700)),
            Text(_percent(value), style: const TextStyle(fontWeight: FontWeight.w700)),
          ],
        ),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: ColoredBox(color: const Color(0xFFE8ECF4), child: PanoramaStrip(page.controller)),
        ),
        Container(
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: warning == null ? const Color(0xFFEEF1FF) : const Color(0xFFFFE3B0),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            warning ?? hint,
            style: TextStyle(fontWeight: warning == null ? FontWeight.w400 : FontWeight.w700),
          ),
        ),
        FilledButton(
          onPressed: page.onShutter,
          style: FilledButton.styleFrom(
            backgroundColor: isSweeping ? const Color(0xFFC7281C) : blue,
            foregroundColor: Colors.white,
            minimumSize: const Size.fromHeight(52),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          child: Text(isSweeping ? 'Stop and save' : 'Start'),
        ),
      ],
    ),
  );
  return Scaffold(
    backgroundColor: Colors.white,
    body: SafeArea(
      child: DefaultTextStyle.merge(
        style: const TextStyle(color: ink, fontSize: 14),
        child: _isWide(context)
            ? Row(
                children: [
                  Expanded(flex: 3, child: camera),
                  Expanded(flex: 2, child: Column(children: [header, const Spacer(), controls])),
                ],
              )
            : Column(
                children: [
                  header,
                  Expanded(child: camera),
                  controls,
                ],
              ),
      ),
    ),
  );
}

/// A home listing app: full-screen camera, strip on top, progress as a ring around the shutter.
Widget homeDesign(BuildContext context, CapturePageState page, PanoramaValue value) {
  const mint = Color(0xFF9FF0D0);
  const teal = Color(0xFF0B3B3A);
  final isSweeping = value.phase == PanoramaPhase.sweeping;
  final isOff = value.drift.abs() > 0.5;
  final text = switch (value.warning) {
    PanoramaWarning.tooFast => 'Nice and slow',
    PanoramaWarning.movedUp => 'A bit lower',
    PanoramaWarning.movedDown => 'A bit higher',
    PanoramaWarning.lowTexture => 'Skip the blank wall',
    PanoramaWarning.reversed => 'Turning back ends the photo',
    null => switch (value.phase) {
      PanoramaPhase.saving => 'Saving…',
      PanoramaPhase.sweeping => '',
      _ => 'Stand in a corner\nand tap to start',
    },
  };
  final isWide = _isWide(context);
  final shutter = Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Semantics(
        button: true,
        label: isSweeping ? 'Stop' : 'Start',
        excludeSemantics: true,
        onTap: page.onShutter,
        child: GestureDetector(
          onTap: page.onShutter,
          child: SizedBox.square(
            dimension: 92,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CircularProgressIndicator(
                  value: value.progress,
                  strokeWidth: 8,
                  color: mint,
                  backgroundColor: Colors.white38,
                ),
                Container(
                  margin: const EdgeInsets.all(10),
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(color: teal, shape: BoxShape.circle),
                  child: isSweeping
                      ? Text(_percent(value), style: const TextStyle(fontWeight: FontWeight.w800))
                      : const Icon(Icons.panorama_horizontal, color: Colors.white, size: 32),
                ),
              ],
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      const Text('Living room', style: TextStyle(fontWeight: FontWeight.w700)),
    ],
  );
  return Scaffold(
    backgroundColor: teal,
    body: AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: DefaultTextStyle.merge(
        style: const TextStyle(color: Colors.white, shadows: [Shadow(blurRadius: 10)]),
        child: Stack(
          fit: StackFit.expand,
          children: [
            PanoramaPreview(page.controller),
            Align(
              child: SizedBox(
                width: 140,
                height: 170,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(height: 4, color: Colors.white70),
                    Align(
                      alignment: Alignment(0, value.drift),
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: isOff ? const Color(0xFFFF8A5C) : mint,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 3),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SafeArea(
              minimum: const EdgeInsets.all(12),
              child: Column(
                children: [
                  Row(
                    children: [
                      IconButton(
                        onPressed: page.close,
                        tooltip: 'Close',
                        color: Colors.white,
                        icon: const Icon(Icons.close),
                      ),
                      Expanded(
                        child: Container(
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(color: teal, borderRadius: BorderRadius.circular(12)),
                          foregroundDecoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.white, width: 2),
                          ),
                          child: PanoramaStrip(page.controller),
                        ),
                      ),
                      const SizedBox(width: 48),
                    ],
                  ),
                  const Spacer(),
                  Text(
                    text,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 26, height: 1.2, fontWeight: FontWeight.w800),
                  ),
                  if (!isWide) ...[const SizedBox(height: 20), shutter],
                ],
              ),
            ),
            if (isWide)
              SafeArea(
                minimum: const EdgeInsets.all(24),
                child: Align(alignment: Alignment.centerRight, child: shutter),
              ),
          ],
        ),
      ),
    ),
  );
}

/// A site inspection tool: every value the plugin reports, and a frame that lights up on a warning.
Widget inspectionDesign(BuildContext context, CapturePageState page, PanoramaValue value) {
  const yellow = Color(0xFFFFD400);
  const orange = Color(0xFFFF5B1F);
  final isSweeping = value.phase == PanoramaPhase.sweeping;
  final warning = switch (value.warning) {
    PanoramaWarning.tooFast => 'Too fast',
    PanoramaWarning.movedUp => 'Above line',
    PanoramaWarning.movedDown => 'Below line',
    PanoramaWarning.lowTexture => 'No detail',
    PanoramaWarning.reversed => 'Reversing',
    null => null,
  };
  final status = switch (value.phase) {
    PanoramaPhase.opening => 'Opening',
    PanoramaPhase.ready => 'Ready',
    PanoramaPhase.sweeping => 'Recording',
    PanoramaPhase.saving => 'Saving',
  };
  Widget readout(String name, String text) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        Text(
          text,
          style: const TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.w600,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ],
    ),
  );
  final readouts = [
    readout('Length', '${(value.progress * page.controller.maxLength).round()} px'),
    readout('Drift', '${(value.drift * 100).round()}%'),
    readout('Direction', !isSweeping ? '–' : (value.isLeftToRight ? 'Right' : 'Left')),
  ];
  final close = IconButton(onPressed: page.close, tooltip: 'Close', color: Colors.white, icon: const Icon(Icons.close));
  final frame = Container(
    foregroundDecoration: BoxDecoration(
      border: Border.all(color: warning == null ? Colors.white24 : orange, width: warning == null ? 1 : 6),
    ),
    child: Stack(
      fit: StackFit.expand,
      children: [
        PanoramaPreview(page.controller),
        CustomPaint(painter: _RulerPainter(value.drift, warning == null ? yellow : orange)),
        if (warning != null)
          Align(
            alignment: Alignment.topLeft,
            child: Container(
              color: orange,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Text(
                warning,
                style: const TextStyle(color: Colors.black, fontSize: 22, fontWeight: FontWeight.w700),
              ),
            ),
          ),
      ],
    ),
  );
  final strip = [
    PanoramaStrip(page.controller),
    LinearProgressIndicator(value: value.progress, color: yellow, backgroundColor: Colors.white24),
  ];
  final statusText = Text(status, style: const TextStyle(fontSize: 19));
  final button = FilledButton(
    onPressed: page.onShutter,
    style: FilledButton.styleFrom(
      backgroundColor: yellow,
      foregroundColor: Colors.black,
      minimumSize: const Size(150, 56),
      shape: const RoundedRectangleBorder(),
    ),
    child: Text(isSweeping ? 'Stop' : 'Record'),
  );
  return Scaffold(
    backgroundColor: Colors.black,
    body: AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: SafeArea(
        child: DefaultTextStyle.merge(
          style: const TextStyle(color: Colors.white),
          child: _isWide(context)
              ? Row(
                  children: [
                    Expanded(
                      child: Column(
                        children: [
                          Expanded(child: frame),
                          ...strip,
                        ],
                      ),
                    ),
                    Container(
                      width: 190,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Align(alignment: Alignment.centerRight, child: close),
                          ...readouts,
                          statusText,
                          button,
                        ],
                      ),
                    ),
                  ],
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
                      child: Row(children: [...readouts, close]),
                    ),
                    Expanded(child: frame),
                    ...strip,
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          Expanded(child: statusText),
                          button,
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ),
    ),
  );
}

class _RulerPainter extends CustomPainter {
  _RulerPainter(this._drift, this._color);

  final double _drift;
  final Color _color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.height / 2;
    final reach = size.height * 0.3;
    final ticks = Paint()
      ..color = Colors.white
      ..strokeWidth = 2;
    for (var i = -5; i <= 5; i++) {
      final y = center + reach * i / 5;
      canvas.drawLine(Offset(size.width - (i == 0 ? 44 : 22), y), Offset(size.width - 8, y), ticks);
    }
    final y = center + reach * _drift;
    canvas.drawPath(
      Path()
        ..moveTo(size.width - 48, y)
        ..lineTo(size.width - 68, y - 11)
        ..lineTo(size.width - 68, y + 11)
        ..close(),
      Paint()..color = _color,
    );
  }

  @override
  bool shouldRepaint(_RulerPainter oldDelegate) => oldDelegate._drift != _drift || oldDelegate._color != _color;
}

/// A travel diary: the photo is the main thing, and the user holds the button while sweeping.
Widget holdDesign(BuildContext context, CapturePageState page, PanoramaValue value) {
  const ink = Color(0xFF10243E);
  const coral = Color(0xFFFF5A3C);
  final isSweeping = value.phase == PanoramaPhase.sweeping;
  final text = switch (value.warning) {
    PanoramaWarning.tooFast => 'Slow down and enjoy the view',
    PanoramaWarning.movedUp => 'Down a little',
    PanoramaWarning.movedDown => 'Up a little',
    PanoramaWarning.lowTexture => 'Find something to look at',
    PanoramaWarning.reversed => 'Keep the same direction',
    null => switch (value.phase) {
      PanoramaPhase.saving => 'Adding it to your diary…',
      PanoramaPhase.sweeping => 'Let go to finish',
      _ => 'What are you looking at?',
    },
  };
  final isWide = _isWide(context);
  final close = IconButton(onPressed: page.close, tooltip: 'Close', color: ink, icon: const Icon(Icons.close));
  final camera = AspectRatio(
    aspectRatio: isWide ? 16 / 9 : 9 / 16,
    child: ClipRRect(borderRadius: BorderRadius.circular(120), child: PanoramaPreview(page.controller)),
  );
  final controls = [
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(color: ink, fontSize: 22, fontWeight: FontWeight.w600),
      ),
    ),
    Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(vertical: 10),
      alignment: Alignment.center,
      // A quarter of the screen at most, for tablets.
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height / 4),
      child: ColoredBox(color: const Color(0xFFE9F2FB), child: PanoramaStrip(page.controller)),
    ),
    const SizedBox(height: 20),
    Semantics(
      button: true,
      label: isSweeping ? 'Finish' : 'Start',
      excludeSemantics: true,
      onTap: page.onShutter,
      child: Listener(
        onPointerDown: (_) => page.start(),
        onPointerUp: (_) => page.stop(),
        onPointerCancel: (_) => page.stop(),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: isSweeping ? 300 : 240,
          height: 72,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: isSweeping ? ink : coral, borderRadius: BorderRadius.circular(36)),
          child: Text(
            isSweeping ? 'Sweeping' : 'Hold and sweep',
            style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w700),
          ),
        ),
      ),
    ),
  ];
  return Scaffold(
    backgroundColor: const Color(0xFFCFE4FA),
    body: SafeArea(
      minimum: const EdgeInsets.only(bottom: 20),
      child: isWide
          ? Row(
              children: [
                Align(alignment: Alignment.topCenter, child: close),
                Expanded(flex: 3, child: Center(child: camera)),
                Expanded(
                  flex: 2,
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: controls),
                ),
              ],
            )
          : Column(
              children: [
                Align(alignment: Alignment.centerRight, child: close),
                Expanded(child: camera),
                ...controls,
              ],
            ),
    ),
  );
}
