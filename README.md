# panorama_camera

Capture wide panorama photos in a Flutter app. The user sweeps the phone left or right, watches the photo grow,
and you get a JPEG file back. Design the camera screen yourself, or use the ready-made one.

This plugin **takes** horizontal panoramas. It does not display 360° images.

* Continuous sweep, no separate shots to line up.
* The live camera and the growing photo are plain widgets: put them in any layout.
* Tells you when the user moves too fast, drifts up or down, or turns back. You choose the words and the look.
* Stitching runs natively on every camera frame; no frame passes through Dart.

| | Android | iOS |
|---|---|---|
| Minimum version | 7.0 (API 24) | 13.0 |

## Setup

**iOS:** add the reason for using the camera to `ios/Runner/Info.plist`. Without it iOS closes the app.

```xml
<key>NSCameraUsageDescription</key>
<string>Take panorama photos</string>
```

**Android:** set `minSdk` to 24 or higher. The plugin adds the camera permission itself.

The camera permission is asked for when the camera opens.

## Ready-made screen

```dart
final photo = await PanoramaCamera.capture(context);
if (photo == null) return; // cancelled
print('${photo.path} ${photo.width}x${photo.height}');
```

The texts can be changed or translated:

```dart
await PanoramaCamera.capture(
  context,
  maxLength: 5000, // photo width in pixels, 2000 to 8000 (default)
  labels: const PanoramaLabels(
    title: 'Shelf photo',
    tooFast: 'Too fast',
    progress: '{percent}% done',
  ),
);
```

## Your own screen

```dart
final controller = PanoramaController();
await controller.initialize(); // asks for the permission, opens the camera

// In build():
Stack(
  children: [
    PanoramaPreview(controller), // live camera
    Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(height: 90, child: PanoramaStrip(controller)), // the photo so far
    ),
    ValueListenableBuilder(
      valueListenable: controller,
      builder: (context, value, _) => switch (value.warning) {
        PanoramaWarning.tooFast => const Text('Slow down'),
        _ => const SizedBox(),
      },
    ),
  ],
);

// On your shutter button:
final photo = await controller.start(); // completes when the sweep ends
// On your stop button:
await controller.stop();

// When leaving the screen:
await controller.dispose();
```

The example app has five designs on the same controller: see `example/lib/capture_page.dart` and
`example/lib/designs.dart`.

| `controller.value` | |
|---|---|
| `phase` | `opening`, `ready`, `sweeping` or `saving` |
| `progress` | Length so far, 0 to 1 |
| `drift` | How far the phone moved up (-1) or down (1) |
| `isLeftToRight` | Direction of the sweep |
| `warning` | `tooFast`, `movedUp`, `movedDown`, `lowTexture`, `reversed`, or null |
| `error` | Set when the camera failed outside a sweep |

A sweep ends when you call `stop()`, at `maxLength`, or when the user sweeps back too far. `start()` returns null
when the sweep was dropped: by `cancel()`, by `dispose()`, or by an interruption such as a call.

## Good to know

The file is in the app's cache or temporary directory. Move it if you want to keep it.

If your app already uses a camera plugin, dispose its controller first: two owners cannot use the camera at once.

Failures are thrown as `PlatformException`:

| Code | Meaning |
|---|---|
| `PERMISSION_DENIED` | The user did not allow the camera. |
| `CAMERA_ERROR` | The camera could not be opened, or the photo could not be made. |
| `channel-error` | The platform is not supported. |

## Limits

* Back camera, horizontal sweep, in portrait or landscape. Do not turn the device during a sweep. In landscape the
  photo is less high.
* A call or switching apps during the sweep cancels it.
* Objects close to the camera can show seams, because the view changes as the phone moves. Moving things may
  appear cut or twice.
* Blank walls have too little detail to follow; `lowTexture` is reported.
* Sharpness in dim light depends on how short an exposure the phone can use.
