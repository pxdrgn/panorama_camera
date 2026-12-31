import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:panorama_camera/panorama_camera.dart';
import 'package:panorama_camera_example/capture_page.dart';
import 'package:panorama_camera_example/designs.dart';
import 'package:panorama_camera_example/main.dart';

void main() {
  testWidgets('lists the designs', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ExamplePage()));
    expect(find.byType(ListTile), findsNWidgets(6));
  });

  const states = [
    PanoramaValue(phase: PanoramaPhase.ready),
    PanoramaValue(phase: PanoramaPhase.sweeping, progress: 0.4, drift: 0.7, warning: PanoramaWarning.movedDown),
    PanoramaValue(phase: PanoramaPhase.sweeping, progress: 0.9, warning: PanoramaWarning.reversed),
  ];
  for (final (name, design) in [
    ('material', materialDesign),
    ('shelf', shelfDesign),
    ('home', homeDesign),
    ('inspection', inspectionDesign),
    ('hold', holdDesign),
  ]) {
    testWidgets('$name fits phones and tablets', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const sizes = [Size(360, 640), Size(800, 360), Size(800, 1280), Size(1280, 800), Size(1024, 1366)];
      for (final (size, value) in [
        for (final size in sizes)
          for (final value in states) (size, value),
      ]) {
        tester.view.physicalSize = size;
        tester.view.padding = const FakeViewPadding(top: 28, bottom: 20);
        await tester.pumpWidget(
          MaterialApp(
            home: CapturePage(key: UniqueKey(), design: (context, page, _) => design(context, page, value)),
          ),
        );
        expect(tester.takeException(), isNull);
      }
    });
  }
}
