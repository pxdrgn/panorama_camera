import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:panorama_camera/panorama_camera.dart';
import 'package:panorama_camera/src/messages.g.dart';

/// Plays the platform side.
class FakePlatform {
  FakePlatform() {
    _on('open', (args) {
      calls.add('open ${args![0]}');
      return openError ?? [PreviewInfo(textureId: 7, width: 1080, height: 1920, quarterTurns: 1)];
    });
    _on('sweep', (_) {
      calls.add('sweep');
      return (sweep = Completer()).future;
    });
    _on('stop', (_) {
      calls.add('stop');
      return [null];
    });
    _on('cancel', (_) {
      calls.add('cancel');
      sweep!.complete([null]);
      return [null];
    });
    _on('close', (args) {
      calls.add('close ${args![0]}');
      if (sweep?.isCompleted == false) sweep!.complete([null]);
      return [null];
    });
  }

  final calls = <String>[];
  List<Object?>? openError;
  Completer<List<Object?>>? sweep;

  TestDefaultBinaryMessenger get _messenger => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void _on(String method, FutureOr<List<Object?>> Function(List<Object?>? args) answer) {
    _messenger.setMockDecodedMessageHandler<Object?>(
      BasicMessageChannel(
        'dev.flutter.pigeon.panorama_camera.PanoramaCameraApi.$method',
        PanoramaCameraApi.pigeonChannelCodec,
      ),
      (message) async => answer(message as List<Object?>?),
    );
  }

  Future<void> send(String event, List<Object?> args) => _messenger.handlePlatformMessage(
    'dev.flutter.pigeon.panorama_camera.PanoramaCameraEvents.$event',
    PanoramaCameraEvents.pigeonChannelCodec.encodeMessage(args),
    (_) {},
  );

  Future<void> update({
    int left = 0,
    int right = 2000,
    double drift = 0,
    PanoramaWarning? warning,
    StripColumns? columns,
  }) => send('onUpdate', [
    SweepUpdate(left: left, top: 0, right: right, bottom: 1920, drift: drift, warning: warning, columns: columns),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakePlatform platform;
  final photo = PanoramaPhoto(path: '/tmp/p.jpg', width: 5317, height: 1920);

  setUp(() => platform = FakePlatform());

  group('controller', () {
    test('opens, sweeps, saves and returns the photo', () async {
      final controller = PanoramaController(maxLength: 4000);
      expect(controller.value.phase, PanoramaPhase.opening);
      await controller.initialize();
      expect(controller.value.phase, PanoramaPhase.ready);

      final result = controller.start();
      expect(controller.value.phase, PanoramaPhase.sweeping);
      await platform.update(left: 3000, right: 4000, drift: -0.7, warning: PanoramaWarning.movedUp);
      expect(controller.value.progress, 0.25);
      expect(controller.value.drift, -0.7);
      expect(controller.value.isLeftToRight, isFalse);
      expect(controller.value.warning, PanoramaWarning.movedUp);

      await controller.stop();
      await platform.send('onSaving', []);
      expect(controller.value.phase, PanoramaPhase.saving);
      platform.sweep!.complete([photo]);
      expect(await result, photo);
      expect(controller.value.phase, PanoramaPhase.ready);

      await controller.dispose();
      expect(platform.calls, ['open 4000', 'sweep', 'stop', 'close 7']);
    });

    test('holds a warning so it can be read', () async {
      final controller = PanoramaController();
      await controller.initialize();
      unawaited(controller.start());
      await platform.update(warning: PanoramaWarning.tooFast);
      await platform.update();
      expect(controller.value.warning, PanoramaWarning.tooFast);
      await Future<void>.delayed(const Duration(milliseconds: 650));
      await platform.update();
      expect(controller.value.warning, isNull);
      await controller.dispose();
    });

    test('returns null when cancelled or disposed, and can sweep again', () async {
      final controller = PanoramaController();
      await controller.initialize();
      final first = controller.start();
      await controller.cancel();
      expect(await first, isNull);
      final second = controller.start();
      await pumpEventQueue();
      await controller.dispose();
      expect(await second, isNull);
    });

    test('reports a camera failure outside a sweep', () async {
      final controller = PanoramaController();
      await controller.initialize();
      await platform.send('onError', ['CAMERA_ERROR', 'gone']);
      expect(controller.value.error?.message, 'gone');
      await controller.dispose();
    });

    test('start needs an open camera and no running sweep', () async {
      final controller = PanoramaController();
      await expectLater(controller.start(), throwsStateError);
      await controller.initialize();
      unawaited(controller.start());
      await expectLater(controller.start(), throwsStateError);
      await controller.dispose();
    });

    test('rejects a maxLength out of range', () {
      expect(() => PanoramaController(maxLength: 1999), throwsRangeError);
      expect(() => PanoramaController(maxLength: 8001), throwsRangeError);
    });
  });

  testWidgets('strip puts the columns together', (tester) async {
    await tester.runAsync(() async {
      final controller = PanoramaController(maxLength: 2000); // 500 wide, shrunk 4 times
      await controller.initialize();
      unawaited(controller.start());
      Uint8List pixels(int width, int value) => Uint8List(width * 480 * 4)..fillRange(0, width * 480 * 4, value);
      await platform.update(right: 40, columns: StripColumns(start: 0, width: 10, rgba: pixels(10, 255)));
      await platform.update(right: 48, columns: StripColumns(start: 10, width: 2, rgba: pixels(2, 254)));
      await Future<void>.delayed(const Duration(milliseconds: 200));

      final image = controller.strip.image!;
      expect((image.width, image.height), (500, 480));
      expect(controller.strip.filled, const Rect.fromLTRB(0, 0, 12, 480));
      final bytes = (await image.toByteData())!;
      int alpha(int x) => bytes.getUint8((479 * 500 + x) * 4 + 3);
      expect([alpha(9), alpha(10), alpha(11), alpha(12)], [255, 254, 254, 0]);
      await controller.dispose();
    });
  });

  group('ready-made screen', () {
    Future<Future<PanoramaPhoto?>> open(WidgetTester tester, {PanoramaLabels labels = const PanoramaLabels()}) async {
      late BuildContext context;
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFF000000),
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(settings: settings, pageBuilder: (context, _, _) => builder(context)),
          home: Builder(
            builder: (inner) {
              context = inner;
              return const Text('home');
            },
          ),
        ),
      );
      final result = PanoramaCamera.capture(context, labels: labels);
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('captures a photo', (tester) async {
      final semantics = tester.ensureSemantics();
      final result = await open(tester, labels: const PanoramaLabels(tooFast: 'Too fast'));
      expect(find.byType(Texture), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Start capture'));
      await tester.pump();
      await platform.update(right: 2000, warning: PanoramaWarning.tooFast);
      await tester.pump();
      expect(find.text('Too fast'), findsOneWidget);
      expect(find.text('25% of maximum length'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Stop capture'));
      await platform.send('onSaving', []);
      await tester.pump();
      expect(find.text('Saving photo…'), findsOneWidget);
      platform.sweep!.complete([photo]);
      await tester.pumpAndSettle();
      expect(await result, photo);
      expect(find.text('home'), findsOneWidget);
      expect(platform.calls.last, 'close 7');
      semantics.dispose();
    }, semanticsEnabled: false);

    testWidgets('returns null when closed during a sweep', (tester) async {
      final result = await open(tester);
      await tester.tap(find.bySemanticsLabel('Start capture'));
      await tester.pump();
      expect(platform.calls.last, 'sweep');
      await tester.tap(find.text('✕'));
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(platform.calls.last, 'close 7');
    });

    testWidgets('passes platform errors on', (tester) async {
      platform.openError = ['PERMISSION_DENIED', 'Camera permission denied', null];
      late Future<PanoramaPhoto?> result;
      Object? error;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(),
            child: Navigator(
              onGenerateRoute: (_) => PageRouteBuilder<void>(
                pageBuilder: (context, _, _) => GestureDetector(
                  onTap: () {
                    result = PanoramaCamera.capture(context);
                    result.then<void>((_) {}, onError: (Object e) => error = e);
                  },
                  child: const Text('home'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('home'));
      await tester.pumpAndSettle();
      expect(error, isA<PlatformException>().having((e) => e.code, 'code', 'PERMISSION_DENIED'));
      expect(find.text('home'), findsOneWidget);
    });
  });
}
