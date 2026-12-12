import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:studyorbit/app.dart';
import 'package:studyorbit/services/study_controller.dart';
import 'package:studyorbit/services/hosted_ai.dart';
import 'package:studyorbit/services/voice_recorder.dart';

import 'ui_test_support.dart';

const speech = MethodChannel('si.studyorbit/offline_speech');

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  late FakeHostedGateway gateway;
  setUp(() => gateway = FakeHostedGateway());

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, null);
  });

  Future<void> openVoice(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = StudyController(repository: MemoryStudyRepository(), gateway: gateway);
    await store.load();
    await tester.pumpWidget(
      MaterialApp(home: CapturePage(mode: 2, deletePhotos: true, store: store)),
    );
    await tester.tap(find.text('On device'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Start voice input'));
  }

  Future<void> nativeEvent(
    WidgetTester tester,
    String method, [
    Object? arguments,
  ]) async {
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      speech.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
      (_) {},
    );
    await tester.pump();
  }

  Finder studyText() => find.widgetWithText(TextField, 'Study tasks / Recognized text');
  Finder reviewText() => find.widgetWithText(TextField, 'Review voice transcript');

  String fieldText(WidgetTester tester, Finder finder) =>
      tester.widget<TextField>(finder).controller!.text;

  Future<void> tapText(WidgetTester tester, String label) async {
    final button = find.text(label);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
  }

  testWidgets('Bottom mic opens voice from Calendar without starting or changing tabs', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = StudyController(repository: MemoryStudyRepository(), gateway: gateway);
    await store.load();
    final result = Completer<String?>();
    final calls = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, (call) async {
      calls.add(call.method);
      if (call.method == 'recognize') return result.future;
      if (call.method == 'stop') result.complete('Review calculus tomorrow');
      return null;
    });
    await tester.pumpWidget(StudyOrbitApp(store: store));
    await tester.tap(find.text('Add study tasks'));
    await tester.pumpAndSettle();
    expect(find.text('Tap to record'), findsOneWidget);
    expect(calls, isEmpty);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Calendar'));
    await tester.pumpAndSettle();
    final mic = find.byTooltip('Voice input');
    expect(tester.getCenter(mic).dx, closeTo(375 / 2, 1));
    expect(tester.getCenter(mic).dy, greaterThan(730));
    await tester.tap(mic);
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(find.text('Tap to record'), findsOneWidget);
    await tapText(tester, 'On device');
    await tester.pumpAndSettle();
    final circle = find.byKey(const ValueKey('voice-circle'));
    await tester.tap(circle);
    await tester.pump();
    await nativeEvent(tester, 'listening');
    expect(calls, ['recognize']);
    await tester.tap(circle);
    await tester.pumpAndSettle();
    expect(calls, ['recognize', 'stop']);
    expect(fieldText(tester, reviewText()), 'Review calculus tomorrow');
    expect(fieldText(tester, studyText()), isEmpty);
    expect(gateway.requests, isEmpty);
    expect(store.tasks, isEmpty);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Next month'), findsOneWidget);
  }, variant: TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS, TargetPlatform.android}));

  testWidgets('Model clips require approval; retry and transcript review preserve typed work', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final provider = _SpeechGateway();
    final recorder = _TestRecorder();
    final store = StudyController(repository: MemoryStudyRepository(), gateway: provider);
    await store.load();
    await tester.pumpWidget(MaterialApp(home: CapturePage(mode: 0, deletePhotos: true,
        store: store, createRecorder: () => recorder)));
    await tester.enterText(studyText(), 'Read chapter 3');
    await tapText(tester, 'Voice');
    await tester.pumpAndSettle();
    final circle = find.byKey(const ValueKey('voice-circle'));
    expect(tester.getSize(circle).shortestSide, greaterThanOrEqualTo(150));
    expect(recorder.started, isFalse);
    await tester.tap(circle);
    await tester.pump();
    expect(recorder.started, isTrue);
    await tester.tap(circle);
    await tester.pumpAndSettle();
    expect(provider.uploads, isEmpty);
    await tapText(tester, 'Discard recording');
    await tester.pumpAndSettle();
    expect(provider.uploads, isEmpty);
    await tester.tap(circle);
    await tester.pump();
    recorder.limit!();
    await tester.pumpAndSettle();
    expect(provider.uploads, isEmpty);
    expect(find.textContaining('dashscope-intl.aliyuncs.com'), findsOneWidget);
    expect(find.textContaining('Alibaba Cloud in Singapore'), findsOneWidget);
    await tapText(tester, 'Send this recording once');
    await tester.pumpAndSettle();
    expect(find.text('Service busy'), findsOneWidget);
    expect(provider.uploads, hasLength(1));
    await tapText(tester, 'Send this recording once');
    await tester.pumpAndSettle();
    expect(provider.uploads, hasLength(2));
    expect(provider.uploads.first, same(provider.uploads.last));
    expect(fieldText(tester, reviewText()), '明晚复习数学');
    expect(store.tasks, isEmpty);
    await tester.enterText(reviewText(), '明晚复习数学半小时');
    await tapText(tester, 'Add reviewed transcript');
    await tester.pumpAndSettle();
    expect(fieldText(tester, studyText()), 'Read chapter 3\n明晚复习数学半小时');
    expect(provider.requests, isEmpty);
    expect(store.evidence, isEmpty);
  });

  testWidgets('Narrow phone: backgrounding a recording discards the clip without uploading', (tester) async {
    tester.view.physicalSize = const Size(320, 650);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final provider = _SpeechGateway();
    final recorder = _TestRecorder();
    final store = StudyController(repository: MemoryStudyRepository(), gateway: provider);
    await store.load();
    await tester.pumpWidget(MaterialApp(home: CapturePage(mode: 2, deletePhotos: true,
        store: store, createRecorder: () => recorder)));
    final mic = find.byKey(const ValueKey('voice-circle'));
    await tester.ensureVisible(mic);
    await tester.tap(mic);
    await tester.pump();
    expect(recorder.started, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(recorder.started, isFalse);
    expect(find.text('Send this recording once'), findsNothing);
    expect(find.textContaining('Recording interrupted'), findsOneWidget);
    expect(provider.uploads, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Final voice text must be edited or confirmed before extraction', (
    tester,
  ) async {
    final result = Completer<Map<String, String>>();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, (call) async {
      if (call.method == 'recognize') {
        expect(call.arguments, {'locale': 'en-US'});
        return result.future;
      }
      if (call.method == 'stop') {
        result.complete({
          'text': 'Math review tomorrow, 30 minutes',
          'quality': 'final',
          'end': 'stopped',
        });
      }
      return null;
    });
    await openVoice(tester);
    await tester.enterText(studyText(), '  Existing task\n');
    await tapText(tester, 'Start voice input');
    expect(find.text('Cancel voice setup'), findsOneWidget);
    await nativeEvent(tester, 'listening');
    expect(find.text('Listening. Speak now, then tap Stop recording.'), findsOneWidget);
    expect(find.text('Stop recording'), findsOneWidget);
    await nativeEvent(tester, 'partialResult', 'Math review');
    expect(find.text('Math review'), findsOneWidget);
    expect(fieldText(tester, studyText()), '  Existing task\n');
    await tapText(tester, 'Stop recording');
    await tester.pumpAndSettle();

    expect(fieldText(tester, studyText()), '  Existing task\n');
    expect(fieldText(tester, reviewText()), 'Math review tomorrow, 30 minutes');
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Extract tasks with AI')).onPressed, isNull);
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Create basic drafts locally')).onPressed, isNull);
    expect(gateway.requests, isEmpty);
    expect(gateway.statusCalls, 0);
    await tester.enterText(reviewText(), 'Math review tomorrow, 45 minutes');
    await tapText(tester, 'Add reviewed transcript');
    expect(reviewText(), findsNothing);
    expect(
      fieldText(tester, studyText()),
      '  Existing task\nMath review tomorrow, 45 minutes',
    );
    expect(gateway.requests, isEmpty);
    expect(gateway.statusCalls, 0);
    await tapText(tester, 'Extract tasks with AI');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Share text for AI task extraction?'), findsOneWidget);
    expect(find.textContaining('Provider: Test provider'), findsOneWidget);
    expect(gateway.requests, isEmpty);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(gateway.requests, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Recording limit is distinct from final transcription quality', (tester) async {
    final result = Completer<Map<String, String>>();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, (call) async {
      if (call.method == 'recognize') return result.future;
      return null;
    });
    await openVoice(tester);
    await tapText(tester, 'Start voice input');
    await nativeEvent(tester, 'listening', 50);
    expect(find.textContaining('Recording stops after 50 seconds.'), findsOneWidget);
    await nativeEvent(tester, 'processing');
    expect(find.text('Transcribing on this device…'), findsOneWidget);
    result.complete({'text': 'Read page nine', 'quality': 'final', 'end': 'limit'});
    await tester.pumpAndSettle();
    expect(find.textContaining('Recording reached the time limit.'), findsOneWidget);
    expect(find.textContaining('incomplete transcript'), findsNothing);
    expect(fieldText(tester, studyText()), isEmpty);
    expect(fieldText(tester, reviewText()), 'Read page nine');
    expect(gateway.requests, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('An interrupted recording without words reports the native failure', (tester) async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, (call) async {
      if (call.method == 'recognize') {
        return {
          'text': '',
          'quality': 'incomplete',
          'end': 'interrupted',
          'message': 'Speech recognition did not finish.',
        };
      }
      return null;
    });
    await openVoice(tester);
    await tester.enterText(studyText(), 'Typed task');
    await tapText(tester, 'Start voice input');
    await tester.pumpAndSettle();
    expect(find.text('Recording was interrupted. Speech recognition did not finish.'), findsOneWidget);
    expect(reviewText(), findsNothing);
    expect(fieldText(tester, studyText()), 'Typed task');
    expect(gateway.requests, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Interrupted incomplete speech can be discarded without changing typed text', (tester) async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, (call) async {
      if (call.method == 'recognize') {
        return {'text': 'Submit the lab', 'quality': 'incomplete', 'end': 'interrupted'};
      }
      return null;
    });
    await openVoice(tester);
    await tester.enterText(studyText(), 'Existing text');
    await tapText(tester, 'Start voice input');
    await tester.pumpAndSettle();
    expect(find.textContaining('Recording was interrupted.'), findsOneWidget);
    expect(find.textContaining('incomplete transcript'), findsOneWidget);
    expect(fieldText(tester, reviewText()), 'Submit the lab');
    await tapText(tester, 'Discard transcript');
    expect(reviewText(), findsNothing);
    expect(fieldText(tester, studyText()), 'Existing text');
    expect(gateway.requests, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Android string results require review without claiming they were finalized', (tester) async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, (call) async {
      if (call.method == 'recognize') return 'Keep two examples';
      return null;
    });
    await openVoice(tester);
    await tapText(tester, 'Start voice input');
    await tester.pumpAndSettle();
    expect(find.textContaining('did not report whether the transcript is complete'), findsOneWidget);
    expect(fieldText(tester, studyText()), isEmpty);
    await tapText(tester, 'Add reviewed transcript');
    expect(fieldText(tester, studyText()), 'Keep two examples');
    expect(gateway.requests, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'Denied permission appears beside voice controls with Settings recovery',
    (tester) async {
      var openedSettings = false;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, (
        call,
      ) async {
        if (call.method == 'recognize') {
          throw PlatformException(
            code: 'permission_denied',
            message: 'Enable Microphone for this app in Settings.',
          );
        }
        if (call.method == 'openSettings') openedSettings = true;
        return null;
      });
      await openVoice(tester);
      await tester.tap(find.text('Start voice input'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enable Microphone for this app in Settings.'),
        findsOneWidget,
      );
      expect(
        tester
            .getTopLeft(
              find.text('Enable Microphone for this app in Settings.'),
            )
            .dy,
        lessThan(tester.getTopLeft(find.byType(TextField)).dy),
      );
      await tester.ensureVisible(find.text('Open Settings'));
      await tester.tap(find.text('Open Settings'));
      await tester.pumpAndSettle();
      expect(openedSettings, isTrue);
      expect(find.text('Start voice input'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'Stopping errors cancel capture without trapping the recording UI',
    (tester) async {
      final result = Completer<String?>();
      var cancelled = false;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, (
        call,
      ) async {
        if (call.method == 'recognize') return result.future;
        if (call.method == 'stop') {
          throw PlatformException(
            code: 'stop_failed',
            message: 'Unable to stop recording. Please try again.',
          );
        }
        if (call.method == 'cancel') {
          cancelled = true;
          result.complete(null);
        }
        return null;
      });
      await openVoice(tester);
      await tester.tap(find.text('Start voice input'));
      await tester.pump();
      await nativeEvent(tester, 'listening');
      await tester.tap(find.text('Stop recording'));
      await tester.pumpAndSettle();
      expect(cancelled, isTrue);
      expect(find.text('Start voice input'), findsOneWidget);
      expect(
        find.text('Unable to stop recording. Please try again.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('Cancelling voice setup leaves typed text and no transcript or error', (tester) async {
    final result = Completer<Object?>();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, (call) async {
      if (call.method == 'recognize') return result.future;
      if (call.method == 'cancel') result.complete(null);
      return null;
    });
    await openVoice(tester);
    await tester.enterText(studyText(), 'Typed task');
    await tapText(tester, 'Start voice input');
    await tapText(tester, 'Cancel voice setup');
    await tester.pumpAndSettle();
    expect(find.text('Start voice input'), findsOneWidget);
    expect(reviewText(), findsNothing);
    expect(find.textContaining('No speech was recognized'), findsNothing);
    expect(fieldText(tester, studyText()), 'Typed task');
    expect(gateway.requests, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('A silent native session times out and releases voice controls', (
    tester,
  ) async {
    final result = Completer<String?>();
    var cancelled = false;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(speech, (
      call,
    ) async {
      if (call.method == 'recognize') return result.future;
      if (call.method == 'cancel') {
        cancelled = true;
        result.complete(null);
      }
      return null;
    });
    await openVoice(tester);
    await tester.tap(find.text('Start voice input'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 76));
    await tester.pumpAndSettle();
    expect(cancelled, isTrue);
    expect(find.text('Start voice input'), findsOneWidget);
    expect(
      find.text(
        'Voice input timed out. Check microphone permissions and try again.',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}

class _SpeechGateway extends FakeHostedGateway {
  final uploads = <Uint8List>[];
  @override
  Future<String> transcribe(Uint8List wav, {required bool consent}) async {
    expect(consent, isTrue);
    uploads.add(wav);
    if (uploads.length == 1) throw const HostedAiException('provider', 'Service busy');
    return '明晚复习数学';
  }
}

class _TestRecorder implements VoiceRecorder {
  bool started = false;
  void Function()? limit;
  @override
  Future<void> start({required void Function() onLimit, required void Function() onError}) async {
    limit = onLimit;
    started = true;
  }
  @override
  Future<Uint8List> stop() async {
    started = false;
    return Uint8List(32044);
  }
  @override
  Future<void> cancel() async { started = false; }
  @override
  Future<void> dispose() => cancel();
}
