import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'messages.g.dart';

/// The stitched image shrunk [scale] times, put together from the columns the platform sends.
class StripImage extends ChangeNotifier {
  StripImage(int maxLength) : this._(maxLength, (maxLength ~/ 2000 * 2).clamp(4, 8));

  StripImage._(int maxLength, this.scale) : width = maxLength ~/ scale;

  /// 4 to 8, even: keeps the strip about 1000 pixels wide, as sharp as a phone can show it.
  final int scale;

  /// Width of the strip at the maximum length.
  final int width;

  int _height = 0;
  Uint8List? _pixels;
  ui.Image? _image;
  ui.Rect _filled = ui.Rect.zero;
  bool _isDecoding = false;
  bool _isStale = false;
  bool _isDisposed = false;

  ui.Image? get image => _image;

  /// The part of [image] that holds the photo so far.
  ui.Rect get filled => _filled;

  void add(SweepUpdate update) {
    final columns = update.columns;
    if (columns != null) {
      final rowBytes = columns.width * 4;
      _height = columns.rgba.length ~/ rowBytes;
      final pixels = _pixels ??= Uint8List(width * _height * 4);
      for (var row = 0; row < _height; row++) {
        final target = (row * width + columns.start) * 4;
        pixels.setRange(target, target + rowBytes, columns.rgba, row * rowBytes);
      }
      unawaited(_decode());
    }
    _filled = ui.Rect.fromLTRB(
      (update.left / scale).ceilToDouble(),
      (update.top / scale).ceilToDouble(),
      (update.right / scale).floorToDouble(),
      (update.bottom / scale).floorToDouble(),
    );
    notifyListeners();
  }

  void clear() {
    _pixels = null;
    _filled = ui.Rect.zero;
    _replace(null);
  }

  /// One at a time; columns that arrive meanwhile are in the next one.
  Future<void> _decode() async {
    if (_isDecoding) {
      _isStale = true;
      return;
    }
    _isDecoding = true;
    do {
      _isStale = false;
      final pixels = _pixels;
      if (pixels == null) break;
      final decoded = Completer<ui.Image>();
      ui.decodeImageFromPixels(pixels, width, _height, ui.PixelFormat.rgba8888, decoded.complete);
      final image = await decoded.future;
      if (_isDisposed || !identical(pixels, _pixels)) {
        image.dispose();
      } else {
        _replace(image);
      }
    } while (_isStale && !_isDisposed);
    _isDecoding = false;
  }

  void _replace(ui.Image? image) {
    _image?.dispose();
    _image = image;
    notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _image?.dispose();
    _image = null;
    super.dispose();
  }
}
