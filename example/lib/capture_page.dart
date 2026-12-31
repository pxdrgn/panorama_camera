import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:panorama_camera/panorama_camera.dart';

/// Draws one capture screen. See designs.dart.
typedef CaptureDesign = Widget Function(BuildContext context, CapturePageState page, PanoramaValue value);

/// Everything a capture screen does, without any look: opens the camera, runs the sweep, pops with the photo.
class CapturePage extends StatefulWidget {
  const CapturePage({super.key, required this.design, this.maxLength = 8000});

  final CaptureDesign design;
  final int maxLength;

  @override
  State<CapturePage> createState() => CapturePageState();
}

class CapturePageState extends State<CapturePage> {
  late final controller = PanoramaController(maxLength: widget.maxLength);
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_guard(controller.initialize));
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void start() {
    if (controller.value.phase != PanoramaPhase.ready) return;
    unawaited(
      _guard(() async {
        final photo = await controller.start();
        if (photo != null && mounted) Navigator.of(context).pop(photo);
      }),
    );
  }

  /// Nothing to save yet when the user stops at once.
  void stop() => unawaited(controller.value.progress == 0 ? controller.cancel() : controller.stop());

  /// For a shutter button; null while it should be disabled.
  VoidCallback? get onShutter => switch (controller.value.phase) {
    PanoramaPhase.ready => start,
    PanoramaPhase.sweeping => stop,
    _ => null,
  };

  void close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: controller,
      builder: (context, value, _) {
        final error = _error ?? value.error?.message;
        if (error != null) {
          return Scaffold(
            appBar: AppBar(),
            body: Center(
              child: Padding(padding: const EdgeInsets.all(24), child: Text(error)),
            ),
          );
        }
        return widget.design(context, this, value);
      },
    );
  }
}
