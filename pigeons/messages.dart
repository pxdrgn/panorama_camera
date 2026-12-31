// After editing, regenerate the three outputs with: dart run pigeon --input pigeons/messages.dart
import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartPackageName: 'panorama_camera',
    dartOut: 'lib/src/messages.g.dart',
    kotlinOut: 'android/src/main/kotlin/dev/panorama_camera/Messages.g.kt',
    kotlinOptions: KotlinOptions(package: 'dev.panorama_camera'),
    swiftOut: 'ios/panorama_camera/Sources/panorama_camera/Messages.g.swift',
  ),
)
/// What the user should correct while sweeping.
enum PanoramaWarning {
  /// The sweep is too fast for a sharp photo.
  tooFast,

  /// The phone drifted up; it should move down.
  movedUp,

  /// The phone drifted down; it should move up.
  movedDown,

  /// The camera sees too little detail to follow the movement, for example a blank wall.
  lowTexture,

  /// Sweeping against the direction the sweep started in. Going on ends the sweep.
  reversed,
}

/// A captured panorama.
class PanoramaPhoto {
  PanoramaPhoto({required this.path, required this.width, required this.height});

  /// Path of the JPEG file, in the app's cache or temporary directory. Move it to keep it.
  final String path;

  /// Width in pixels.
  final int width;

  /// Height in pixels.
  final int height;
}

/// [width] and [height] are upright; the texture needs [quarterTurns] clockwise turns to get there.
class PreviewInfo {
  PreviewInfo({required this.textureId, required this.width, required this.height, required this.quarterTurns});
  final int textureId;
  final int width;
  final int height;
  final int quarterTurns;
}

/// State after one camera frame. The edges are the valid area of the stitched image, in its pixels.
class SweepUpdate {
  SweepUpdate({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.drift,
    this.warning,
    this.columns,
  });
  final int left;
  final int top;
  final int right;
  final int bottom;
  final double drift;
  final PanoramaWarning? warning;
  final StripColumns? columns;
}

/// New columns of the preview strip.
class StripColumns {
  StripColumns({required this.start, required this.width, required this.rgba});
  final int start;
  final int width;
  final Uint8List rgba;
}

@HostApi()
abstract class PanoramaCameraApi {
  /// Asks for the permission and opens the camera. Closes a camera opened earlier.
  /// The preview strip is the stitched image shrunk [stripScale] times, an even number.
  @async
  PreviewInfo open(int maxLength, int stripScale);

  /// Returns when the sweep ended: the photo, or null when it was cancelled.
  @async
  PanoramaPhoto? sweep();

  void stop();

  void cancel();

  /// Does nothing when another camera was opened since.
  @async
  void close(int textureId);
}

@FlutterApi()
abstract class PanoramaCameraEvents {
  void onUpdate(SweepUpdate update);

  /// The display was turned, so the camera picture has to be drawn another way.
  void onPreview(PreviewInfo preview);

  /// The sweep ended and the photo is being written.
  void onSaving();

  /// The camera failed outside a sweep.
  void onError(String code, String message);
}
