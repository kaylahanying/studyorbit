import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:studyorbit/services/voice_recorder.dart';

void main() {
  late _Microphone mic;
  late VoiceRecorder recorder;
  final recordingError = throwsA(isA<VoiceRecorderException>());

  setUp(() {
    final previous = RecordPlatform.instance;
    mic = _Microphone();
    RecordPlatform.instance = mic;
    recorder = VoiceRecorder();
    addTearDown(() async {
      try {
        await recorder.dispose();
      } finally {
        RecordPlatform.instance = previous;
      }
    });
  });

  Future<void> start({void Function()? onLimit, void Function()? onError}) =>
      recorder.start(
        onLimit: onLimit ?? () => fail('Unexpected recording limit'),
        onError: onError ?? () => fail('Unexpected recording failure'),
      );

  test(
    'minimum WAV includes signed samples split across chunks and stop',
    () async {
      await start();
      expect(mic.config.encoder, AudioEncoder.pcm16bits);
      expect(mic.config.numChannels, 1);
      expect(mic.config.sampleRate, 16000);
      mic.audio.add(Uint8List.fromList([0, 128, 255]));
      mic.audio.add(Uint8List(7995)..[0] = 127);
      mic.tail = Uint8List.fromList([254, 255]);
      final wav = await recorder.stop();
      expect(wav.length, 8044);
      expect(wav.sublist(0, 44), [
        ...'RIFF'.codeUnits,
        0x64,
        0x1f,
        0,
        0,
        ...'WAVEfmt '.codeUnits,
        16,
        0,
        0,
        0,
        1,
        0,
        1,
        0,
        0x80,
        0x3e,
        0,
        0,
        0,
        0x7d,
        0,
        0,
        2,
        0,
        16,
        0,
        ...'data'.codeUnits,
        0x40,
        0x1f,
        0,
        0,
      ]);
      final data = ByteData.sublistView(wav);
      expect(data.getInt16(44, Endian.little), -32768);
      expect(data.getInt16(46, Endian.little), 32767);
      expect(data.getInt16(8042, Endian.little), -2);
      expect(mic.disposed, isTrue);
    },
  );

  for (final length in [0, 7998, 8001]) {
    test(
      'rejects $length bytes instead of padding or emitting broken PCM',
      () async {
        await start();
        mic.audio.add(Uint8List(length));
        await expectLater(recorder.stop(), recordingError);
        expect(mic.disposed, isTrue);
      },
    );
  }

  test(
    'caps an oversized chunk, drains once and preserves the final sample',
    () async {
      var calls = 0;
      final limit = Completer<void>();
      await start(
        onLimit: () {
          calls++;
          limit.complete();
        },
      );
      mic.audio.add(Uint8List(959998));
      mic.audio.add(Uint8List.fromList([1, 2, 3, 4]));
      mic.tail = Uint8List(32);
      await limit.future;
      final wav = await recorder.stop();
      expect(wav.length, 960044);
      expect(ByteData.sublistView(wav).getUint32(40, Endian.little), 960000);
      expect(wav.sublist(960042), [1, 2]);
      expect(calls, 1);
      expect(mic.stops, 1);
    },
  );

  test('time limit releases a stalled microphone before UI response', () async {
    // Advance the recording deadline without putting platform stream teardown
    // and the plugin's own event queue on a simulated Flutter frame clock.
    late void Function() expire;
    var calls = 0;
    await runZoned(
      () => start(onLimit: () => calls++),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          if (duration == const Duration(seconds: 30)) {
            expire = zone.bindCallback(callback);
          }
          return parent.createTimer(zone, duration, callback);
        },
      ),
    );
    mic.audio.add(Uint8List(8000));
    expect(calls, 0);
    expire();
    expect(calls, 1);
    await mic.released.future.timeout(const Duration(seconds: 2));
    expect(mic.recording, isFalse);
    expect(await recorder.stop(), hasLength(8044));
  });

  test(
    'permission denial and unsupported encoders never open capture',
    () async {
      mic.permission = Future.value(false);
      await expectLater(start(), recordingError);
      expect(mic.starts, 0);
      expect(mic.disposed, isTrue);
      mic.supported = false;
      mic.permission = Future.value(true);
      await expectLater(start(), recordingError);
      expect(mic.starts, 0);
    },
  );

  test('dispose during permission request prevents a late start', () async {
    final permission = Completer<bool>();
    mic.permission = permission.future;
    final starting = expectLater(start(), recordingError);
    await mic.requested.future;
    final disposing = recorder.dispose();
    permission.complete(true);
    await starting;
    await disposing;
    expect(mic.starts, 0);
    expect(mic.disposed, isTrue);
    await expectLater(start(), recordingError);
  });

  test('cancel discards audio and a new take starts empty', () async {
    await start();
    mic.audio.add(Uint8List(16000));
    await recorder.cancel();
    expect(mic.cancels, 1);
    await expectLater(recorder.stop(), recordingError);
    await start();
    mic.audio.add(Uint8List(1000));
    await expectLater(recorder.stop(), recordingError);
  });

  test(
    'cancellation during stop cannot return buffered private speech',
    () async {
      await start();
      mic.audio.add(Uint8List(8000));
      final draining = Completer<void>();
      mic.drain = draining.future;
      final stopping = expectLater(recorder.stop(), recordingError);
      await mic.stopping.future;
      final cancelling = recorder.cancel();
      draining.complete();
      await stopping;
      await cancelling;
      expect(mic.disposed, isTrue);
    },
  );

  test(
    'refuses a negotiated fallback rather than mislabeling 48 kHz audio',
    () async {
      mic.effectiveRate = 48000;
      await expectLater(start(), recordingError);
      expect(mic.cancels, 1);
      expect(mic.disposed, isTrue);
    },
  );

  for (final event in ['format change', 'interruption', 'error', 'end']) {
    test(
      '$event aborts capture and never returns a partial recording',
      () async {
        final aborted = Completer<void>();
        await start(onError: aborted.complete);
        mic.audio.add(Uint8List(8000));
        switch (event) {
          case 'format change':
            mic.changed!(mic.config.copyWith(numChannels: 2));
          case 'interruption':
            mic.states.add(RecordState.pause);
          case 'error':
            mic.audio.addError(StateError('private platform details'));
          case 'end':
            await mic.audio.close();
        }
        await aborted.future;
        expect(mic.disposed, isTrue);
        await expectLater(recorder.stop(), recordingError);
      },
    );
  }

  test(
    'native errors do not expose private details or prevent cleanup',
    () async {
      await start();
      final draining = Completer<void>();
      mic.drain = draining.future;
      final result = expectLater(
        recorder.stop(),
        throwsA(
          isA<VoiceRecorderException>().having(
            (e) => e.toString(),
            'display text',
            isNot(contains('private')),
          ),
        ),
      );
      await mic.stopping.future;
      draining.completeError(StateError('private platform details'));
      await result;
      expect(mic.disposed, isTrue);
    },
  );
}

// Exercise record's actual stream forwarding and teardown without a device.
class _Microphone extends Fake implements RecordPlatform {
  late StreamController<Uint8List> audio;
  late StreamController<RecordState> states;
  late RecordConfig config;
  void Function(RecordConfig)? changed;
  final requested = Completer<void>();
  final stopping = Completer<void>();
  late Completer<void> released;
  Future<bool>? permission;
  Future<void>? drain;
  Uint8List? tail;
  int? effectiveRate;
  bool supported = true;
  bool disposed = false;
  bool recording = false;
  int starts = 0;
  int stops = 0;
  int cancels = 0;

  @override
  Future<void> create(String recorderId) async {
    disposed = false;
    released = Completer<void>();
    audio = StreamController.broadcast(sync: true);
    states = StreamController.broadcast(sync: true);
  }

  @override
  Future<bool> isEncoderSupported(
    String recorderId,
    AudioEncoder encoder,
  ) async => supported;

  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) {
    if (!requested.isCompleted) requested.complete();
    return permission ?? Future.value(true);
  }

  @override
  void setOnConfigChanged(
    String recorderId,
    void Function(RecordConfig)? handler,
  ) {
    changed = handler;
  }

  @override
  Stream<RecordState> onStateChanged(String recorderId) => states.stream;

  @override
  Stream<RecordStop> onStopped(String recorderId) => const Stream.empty();

  @override
  Future<Stream<Uint8List>> startStream(
    String recorderId,
    RecordConfig config,
  ) async {
    starts++;
    recording = true;
    this.config = config;
    if (effectiveRate != null) {
      changed!(config.copyWith(sampleRate: effectiveRate));
    }
    return audio.stream;
  }

  @override
  Future<String?> stop(String recorderId) async {
    stops++;
    recording = false;
    if (!stopping.isCompleted) stopping.complete();
    await drain;
    if (tail case final bytes?) audio.add(bytes);
    await audio.close();
    return null;
  }

  @override
  Future<void> cancel(String recorderId) async {
    cancels++;
    recording = false;
    await audio.close();
  }

  @override
  Future<bool> isRecording(String recorderId) async => recording;

  @override
  Future<void> dispose(String recorderId) async {
    await audio.close();
    await states.close();
    disposed = true;
    released.complete();
  }
}
