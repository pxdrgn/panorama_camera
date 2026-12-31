import 'package:flutter/widgets.dart';

import 'controller.dart';
import 'strip_image.dart';

/// The live camera picture. Fills its parent; empty until the controller is initialized.
class PanoramaPreview extends StatelessWidget {
  const PanoramaPreview(this.controller, {super.key, this.fit = BoxFit.cover});

  final PanoramaController controller;

  /// How the picture, 9:16 in portrait and 16:9 in landscape, is fitted into the available space.
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: controller,
      builder: (context, value, picture) {
        final preview = controller.preview;
        if (preview == null) return const SizedBox.expand();
        return SizedBox.expand(
          child: FittedBox(
            fit: fit,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              width: preview.width.toDouble(),
              height: preview.height.toDouble(),
              child: RotatedBox(
                quarterTurns: preview.quarterTurns,
                child: Texture(textureId: preview.textureId),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The photo so far, growing in the direction of the sweep.
///
/// Has the shape of the longest photo, and fills as much of its parent as that allows. In landscape the photo is
/// less high, so the strip is too.
class PanoramaStrip extends StatelessWidget {
  const PanoramaStrip(this.controller, {super.key});

  final PanoramaController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: controller,
      builder: (context, _, strip) {
        final preview = controller.preview;
        final isWide = preview != null && preview.width > preview.height;
        return AspectRatio(aspectRatio: controller.maxLength / (isWide ? 1080 : 1920), child: strip);
      },
      child: CustomPaint(painter: _StripPainter(controller.strip), size: Size.infinite, willChange: true),
    );
  }
}

class _StripPainter extends CustomPainter {
  _StripPainter(this._strip) : super(repaint: _strip);

  final StripImage _strip;

  @override
  void paint(Canvas canvas, Size size) {
    final image = _strip.image;
    final filled = _strip.filled;
    if (image == null || filled.isEmpty) return;
    final full = Size(image.width.toDouble(), image.height.toDouble());
    final fitted = applyBoxFit(BoxFit.contain, full, size).destination;
    final area = Alignment.center.inscribe(fitted, Offset.zero & size);
    final scale = fitted.width / full.width;
    final target = Rect.fromLTRB(
      area.left + filled.left * scale,
      area.top + filled.top * scale,
      area.left + filled.right * scale,
      area.top + filled.bottom * scale,
    );
    canvas.drawImageRect(image, filled, target, Paint()..filterQuality = FilterQuality.medium);
  }

  @override
  bool shouldRepaint(_StripPainter oldDelegate) => oldDelegate._strip != _strip;
}
