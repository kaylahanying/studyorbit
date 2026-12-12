import 'dart:async';
import 'dart:typed_data';

import 'package:record/record.dart';

class VoiceRecorderException implements Exception {
  const VoiceRecorderException(this.message);
  final String message;

  @override
  String toString() => message;
}

const _unsupported = VoiceRecorderException(
  'This microphone cannot record in the required audio format.',
);
const _interrupted = VoiceRecorderException(
  'Recording was interrupted. Please try again.',
);
const _cancelled = VoiceRecorderException('Recording was canceled.');

class VoiceRecorder {
  _Take? _take;
  bool _disposed = false;

  Future<void> start({
    required void Function() onLimit,
    required void Function() onError,
  }) async {
    if (_disposed || _take != null) {
      throw const VoiceRecorderException('The recorder is not available.');
    }
    final take = _Take(onLimit, () {
      _take = null;
      onError();
    });
    _take = take;
    await take.opened;
    if (take.cancelled) throw _cancelled;
    if (take.error case final error?) {
      await _release(take);
      throw error;
    }
  }

  Future<Uint8List> stop() async {
    final take = _take;
    if (take == null || !take.started || take.stopping) {
      throw const VoiceRecorderException('No recording is in progress.');
    }
    take.stopping = true;
    await _release(take);
    if (take.cancelled) throw _cancelled;
    if (take.error case final error?) throw error;
    return take.wav();
  }

  Future<void> cancel() async {
    final take = _take;
    if (take == null) return;
    take.discard();
    await _release(take);
  }

  Future<void> _release(_Take take) async {
    await take.close();
    if (_take == take) _take = null;
    if (take.cleanupFailed) throw _interrupted;
  }

  Future<void> dispose() {
    _disposed = true;
    return cancel();
  }
}

// Keep callbacks and buffered samples scoped to a single microphone session.
class _Take {
  _Take(this.onLimit, this.onError);

  static const _sampleRate = 16000;
  static const _seconds = 30;
  static const _config = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: _sampleRate,
    numChannels: 1,
    audioRouteChange: AudioRouteChangeMode.stop,
  );
  static const _limit = Duration(seconds: _seconds);
  static const _header = 44;
  static const _bytesPerSecond = _sampleRate * 2;
  static const _maxBytes = _header + _bytesPerSecond * _seconds;

  final void Function() onLimit;
  final void Function() onError;
  final _bytes = BytesBuilder(copy: false)..add(Uint8List(_header));
  final _drained = Completer<void>();
  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _audio;
  StreamSubscription<RecordState>? _states;
  Timer? _timer;
  late final Future<void> opened = _open();
  Future<void>? _closing;
  VoiceRecorderException? error;
  bool cleanupFailed = false;
  bool cancelled = false;
  bool stopping = false;
  bool get started => _audio != null;

  Future<void> _open() async {
    try {
      final recorder = _recorder = AudioRecorder();
      if (!await recorder.isEncoderSupported(_config.encoder)) {
        throw _unsupported;
      }
      if (cancelled) return;
      if (!await recorder.hasPermission()) {
        throw const VoiceRecorderException(
          'Allow microphone access to record your voice.',
        );
      }
      if (cancelled) return;
      _states = recorder.onStateChanged().listen((state) {
        if (state != RecordState.record && _closing == null) {
          _fail(_interrupted);
        }
      }, onError: (Object _) => _fail(_interrupted));
      // The plugin resamples where supported. Never label a negotiated
      // fallback (or a mid-recording format change) as 16 kHz mono PCM.
      await recorder.setOnConfigChanged((actual) {
        if (actual.encoder != _config.encoder ||
            actual.sampleRate != _config.sampleRate ||
            actual.numChannels != _config.numChannels) {
          _fail(_unsupported);
        }
      });
      if (cancelled || error != null) return;
      final stream = await recorder.startStream(_config);
      _audio = stream.listen(
        _append,
        onError: (Object _) => _fail(_interrupted),
        onDone: () {
          _drained.complete();
          if (_closing == null) _fail(_interrupted);
        },
      );
      if (!cancelled && error == null) _timer = Timer(_limit, _finishAtLimit);
    } on VoiceRecorderException catch (e) {
      error = e;
    } catch (_) {
      error = const VoiceRecorderException(
        'Could not start recording. Check your microphone and try again.',
      );
    }
  }

  void _append(Uint8List chunk) {
    if (cancelled || error != null) return;
    final remaining = _maxBytes - _bytes.length;
    if (remaining == 0) return;
    _bytes.add(
      chunk.length <= remaining
          ? chunk
          : Uint8List.sublistView(chunk, 0, remaining),
    );
    if (_bytes.length == _maxBytes) _finishAtLimit();
  }

  void _finishAtLimit() {
    if (_closing != null) return;
    unawaited(close());
    onLimit();
  }

  void _fail(VoiceRecorderException reason) {
    error ??= reason;
    _bytes.clear();
    if (!started || _closing != null) return;
    unawaited(
      close().then((_) {
        if (!cancelled && !stopping) onError();
      }),
    );
  }

  void discard() {
    cancelled = true;
    _bytes.clear();
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _timer?.cancel();
    // Cancellation can race a permission prompt or a pending startStream.
    await opened;
    final recorder = _recorder;
    if (recorder == null) return;
    try {
      await _finish(recorder).whenComplete(recorder.dispose);
    } catch (_) {
      _bytes.clear();
      cleanupFailed = true;
    }
  }

  Future<void> _finish(AudioRecorder recorder) async {
    try {
      if (!started) return;
      if (cancelled || error != null) {
        await recorder.cancel();
      } else {
        await recorder.stop();
        // The last PCM packet can be queued when the platform returns.
        await _drained.future;
      }
    } finally {
      await Future.wait([
        if (_audio != null) _audio!.cancel(),
        if (_states != null) _states!.cancel(),
        if (_states != null) recorder.setOnConfigChanged(null),
      ]);
    }
  }

  Uint8List wav() {
    final size = _bytes.length - _header;
    if (size < _bytesPerSecond ~/ 4) {
      throw const VoiceRecorderException(
        'Recording was too short. Speak a little longer and try again.',
      );
    }
    if (size.isOdd) throw _interrupted;
    final bytes = _bytes.takeBytes();
    bytes.setAll(0, 'RIFF'.codeUnits);
    bytes.setAll(8, 'WAVEfmt '.codeUnits);
    bytes.setAll(36, 'data'.codeUnits);
    ByteData.sublistView(bytes)
      ..setUint32(4, size + 36, Endian.little)
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, _config.numChannels, Endian.little)
      ..setUint32(24, _config.sampleRate, Endian.little)
      ..setUint32(28, _bytesPerSecond, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(40, size, Endian.little);
    return bytes;
  }
}
