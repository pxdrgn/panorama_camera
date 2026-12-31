import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'messages.g.dart';
import 'strip_image.dart';

enum PanoramaPhase {
  /// [PanoramaController.initialize] has not finished.
  opening,

  /// The camera is open, no sweep is running.
  ready,

  /// The user is sweeping.
  sweeping,

  /// The sweep ended and the photo is being written.
  saving,
}

/// What a capture screen needs to draw itself.
@immutable
class PanoramaValue {
  const PanoramaValue({
    this.phase = PanoramaPhase.opening,
    this.progress = 0,
    this.drift = 0,
    this.isLeftToRight = true,
    this.warning,
    this.error,
  });

  final PanoramaPhase phase;

  /// Length of the photo so far, from 0 to 1 (the maximum length).
  final double progress;

  /// How far the phone drifted from where the sweep started, from -1 (up) to 1 (down).
  final double drift;

  /// Direction of the sweep. True until the user moved far enough to tell.
  final bool isLeftToRight;

  /// What the user should correct now. Stays for a moment after it is solved, so it can be read.
  final PanoramaWarning? warning;

  /// Set when the camera failed outside a sweep. The controller cannot be used any more.
  final PlatformException? error;
}

/// Owns the camera and runs the sweeps. Build your screen from [value], `PanoramaPreview` and `PanoramaStrip`.
///
/// Works in portrait and landscape; the user should not turn the device during a sweep.
/// Any other camera must be released before [initialize].
/// Only one controller can be open: a new one closes the previous one.
class PanoramaController extends ValueNotifier<PanoramaValue> {
  /// [maxLength] is the largest photo width in pixels, from 2000 to 8000; the sweep ends by itself there.
  PanoramaController({this.maxLength = 8000}) : strip = StripImage(maxLength), super(const PanoramaValue()) {
    RangeError.checkValueInInterval(maxLength, 2000, 8000, 'maxLength');
  }

  static const _warningHold = Duration(milliseconds: 600);
  static PanoramaController? _current;

  final int maxLength;

  @internal
  final StripImage strip;

  final _api = PanoramaCameraApi();
  final _sinceWarning = Stopwatch();
  PreviewInfo? _preview;
  bool _isDisposed = false;

  @internal
  PreviewInfo? get preview => _preview;

  /// Asks for the camera permission and opens the camera.
  ///
  /// Throws a [PlatformException] with one of these codes:
  ///  * `PERMISSION_DENIED`: the user did not allow the camera.
  ///  * `CAMERA_ERROR`: the camera could not be opened.
  ///  * `channel-error`: the platform is not supported.
  Future<void> initialize() async {
    _current = this;
    PanoramaCameraEvents.setUp(_Events(this));
    final PreviewInfo preview;
    try {
      preview = await _api.open(maxLength, strip.scale);
    } on PlatformException {
      if (_isDisposed) return;
      rethrow;
    }
    if (_isDisposed) return _api.close(preview.textureId);
    _preview = preview;
    value = const PanoramaValue(phase: PanoramaPhase.ready);
  }

  /// Runs one sweep and returns the photo. The sweep ends when [stop] is called, at the maximum length, or
  /// when the user sweeps back.
  ///
  /// Returns null when the sweep was dropped: by [cancel], by [dispose], or because the app was interrupted.
  /// Throws a [PlatformException] with the code `CAMERA_ERROR` when the photo could not be made.
  Future<PanoramaPhoto?> start() async {
    if (value.phase != PanoramaPhase.ready || _current != this) {
      throw StateError('start() needs an initialized controller without a running sweep');
    }
    strip.clear();
    value = const PanoramaValue(phase: PanoramaPhase.sweeping);
    try {
      return await _api.sweep();
    } finally {
      if (!_isDisposed) value = PanoramaValue(phase: PanoramaPhase.ready, error: value.error);
    }
  }

  /// Ends the sweep; [start] then returns the photo. Does nothing before the first piece is stitched.
  Future<void> stop() async {
    if (value.phase == PanoramaPhase.sweeping) await _api.stop();
  }

  /// Drops the sweep; [start] then returns null.
  Future<void> cancel() async {
    if (value.phase == PanoramaPhase.sweeping || value.phase == PanoramaPhase.saving) await _api.cancel();
  }

  void _onUpdate(SweepUpdate update) {
    if (value.phase != PanoramaPhase.sweeping) return;
    strip.add(update);
    var warning = update.warning;
    if (warning != null) {
      _sinceWarning
        ..reset()
        ..start();
    } else if (_sinceWarning.elapsed < _warningHold) {
      warning = value.warning;
    }
    value = PanoramaValue(
      phase: PanoramaPhase.sweeping,
      progress: (update.right - update.left) / maxLength,
      drift: update.drift,
      isLeftToRight: update.left == 0,
      warning: warning,
    );
  }

  void _onPreview(PreviewInfo preview) {
    _preview = preview;
    notifyListeners();
  }

  void _onSaving() {
    value = PanoramaValue(phase: PanoramaPhase.saving, progress: value.progress, isLeftToRight: value.isLeftToRight);
  }

  void _onError(String code, String message) {
    value = PanoramaValue(
      phase: value.phase,
      error: PlatformException(code: code, message: message),
    );
  }

  /// Closes the camera. Await it before another plugin opens the camera.
  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    if (_current == this) {
      _current = null;
      PanoramaCameraEvents.setUp(null);
    }
    strip.dispose();
    super.dispose();
    final preview = _preview;
    if (preview != null) await _api.close(preview.textureId);
  }
}

class _Events implements PanoramaCameraEvents {
  _Events(this._controller);

  final PanoramaController _controller;

  @override
  void onUpdate(SweepUpdate update) => _controller._onUpdate(update);

  @override
  void onPreview(PreviewInfo preview) => _controller._onPreview(preview);

  @override
  void onSaving() => _controller._onSaving();

  @override
  void onError(String code, String message) => _controller._onError(code, message);
}
